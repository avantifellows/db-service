defmodule Dbservice.LmsStudentDocuments do
  @moduledoc """
  The LmsStudentDocuments context.

  Stores documents (e.g. research consent forms, ID proofs) tagged to a student,
  with files held in S3 and metadata + page references stored here as JSONB.
  """

  import Ecto.Query, warn: false

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.LmsStudentDocuments.LmsStudentDocument
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecordHistory

  @doc """
  Lists documents, optionally filtered by student_id and/or document_type.
  Excludes soft-deleted rows.
  """
  def list_lms_student_documents(params \\ %{}) do
    LmsStudentDocument
    |> where([d], is_nil(d.deleted_at))
    |> filter_by(params)
    |> order_by([d], desc: d.inserted_at)
    |> Repo.all()
  end

  defp filter_by(query, params) do
    Enum.reduce(params, query, fn {key, value}, acc ->
      case normalize_key(key) do
        :student_id -> where(acc, [d], d.student_id == ^value)
        :document_type -> where(acc, [d], d.document_type == ^value)
        :student_exam_record_id -> where(acc, [d], d.student_exam_record_id == ^value)
        _ -> acc
      end
    end)
  end

  defp normalize_key(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> :unknown
  end

  defp normalize_key(key), do: key

  @doc """
  Gets a single document. Returns `nil` if not found or soft-deleted.
  """
  def get_lms_student_document(id) do
    LmsStudentDocument
    |> where([d], d.id == ^id and is_nil(d.deleted_at))
    |> Repo.one()
  end

  @doc """
  Creates a document.
  """
  def create_lms_student_document(attrs \\ %{}, opts \\ []) do
    history_opts = StudentExamRecordHistory.merge_opts(attrs, opts)
    changeset = LmsStudentDocument.changeset(%LmsStudentDocument{}, attrs)
    record_id = Ecto.Changeset.get_field(changeset, :student_exam_record_id)

    cond do
      is_nil(record_id) -> Repo.insert(changeset)
      changeset.valid? -> create_exam_document(changeset, record_id, history_opts)
      true -> {:error, changeset}
    end
  end

  # An exam acknowledgement replaces whatever document is current
  # for its registration and sitting, in one transaction: the old one is
  # soft-deleted only if the new one is stored. The registration row is locked
  # so two uploads for the same sitting cannot both pass the check and then
  # trip the unique index.
  defp create_exam_document(changeset, record_id, history_opts) do
    Repo.transaction(fn ->
      record =
        StudentExamRecord
        |> where([r], r.id == ^record_id)
        |> lock("FOR UPDATE")
        |> Repo.one()

      changeset = validate_exam_slot(changeset, record)

      if changeset.valid? do
        {_count, replaced} =
          soft_delete_exam_slot(record_id, Ecto.Changeset.get_field(changeset, :exam_session))

        case Repo.insert(changeset) do
          {:ok, doc} ->
            log_exam_document_created(doc, replaced, history_opts)
            doc

          {:error, failed} ->
            Repo.rollback(failed)
        end
      else
        Repo.rollback(changeset)
      end
    end)
  end

  defp log_exam_document_created(doc, [], history_opts) do
    StudentExamRecordHistory.document_added(doc, history_opts)
  end

  defp log_exam_document_created(doc, [%{id: replaced_id} | _], history_opts) do
    StudentExamRecordHistory.document_replaced(doc, replaced_id, history_opts)
  end

  # The registration must exist, belong to the document's student, and be one
  # the student applied for - a row that says "not_applied" has no application
  # to acknowledge. The sitting must be one the student applied for too: a
  # registration with sittings takes one of them, a registration without takes
  # none.
  defp validate_exam_slot(changeset, nil) do
    Ecto.Changeset.add_error(changeset, :student_exam_record_id, "does not exist")
  end

  defp validate_exam_slot(changeset, %StudentExamRecord{} = record) do
    student_id = Ecto.Changeset.get_field(changeset, :student_id)
    session = Ecto.Changeset.get_field(changeset, :exam_session)
    sessions = record.sessions_applied || []

    cond do
      record.student_id != student_id ->
        Ecto.Changeset.add_error(
          changeset,
          :student_exam_record_id,
          "belongs to another student"
        )

      record.application_status == StudentExamRecord.not_applied() ->
        Ecto.Changeset.add_error(
          changeset,
          :student_exam_record_id,
          "is marked not applied, so it cannot take an exam acknowledgement"
        )

      sessions == [] and not is_nil(session) ->
        Ecto.Changeset.add_error(
          changeset,
          :exam_session,
          "must be empty: the student applied for no sessions of this exam"
        )

      sessions != [] and session not in sessions ->
        Ecto.Changeset.add_error(
          changeset,
          :exam_session,
          "must be one of the sessions the student applied for"
        )

      true ->
        changeset
    end
  end

  defp soft_delete_exam_slot(record_id, nil) do
    record_id
    |> active_exam_documents()
    |> where([d], is_nil(d.exam_session))
    |> soft_delete_all()
  end

  defp soft_delete_exam_slot(record_id, session) do
    record_id
    |> active_exam_documents()
    |> where([d], d.exam_session == ^session)
    |> soft_delete_all()
  end

  @doc """
  Soft-deletes every current document of an exam registration. Called in the
  same transaction that deletes the registration.
  """
  def soft_delete_exam_documents(record_id) do
    record_id
    |> active_exam_documents()
    |> soft_delete_all()
  end

  @doc """
  Soft-deletes the current documents of an exam registration that no longer
  fit its sittings: with sittings, a document for any other sitting or for
  none; without, a document for any sitting. Called in the same transaction
  that changes `sessions_applied`.
  """
  def soft_delete_exam_documents_outside_sessions(record_id, sessions)
      when sessions in [nil, []] do
    record_id
    |> active_exam_documents()
    |> where([d], not is_nil(d.exam_session))
    |> soft_delete_all()
  end

  def soft_delete_exam_documents_outside_sessions(record_id, sessions) do
    record_id
    |> active_exam_documents()
    |> where([d], is_nil(d.exam_session) or d.exam_session not in ^sessions)
    |> soft_delete_all()
  end

  @doc """
  Returns true if the exam registration currently has any live (non-soft-deleted)
  documents linked to it.
  """
  def has_active_exam_documents?(record_id) do
    record_id
    |> active_exam_documents()
    |> Repo.exists?()
  end

  defp active_exam_documents(record_id) do
    where(
      LmsStudentDocument,
      [d],
      d.student_exam_record_id == ^record_id and is_nil(d.deleted_at)
    )
  end

  defp soft_delete_all(query) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    query
    |> select([d], %{id: d.id, exam_session: d.exam_session})
    |> Repo.update_all(set: [deleted_at: now, updated_at: now])
  end

  @doc """
  Soft-deletes a document by setting deleted_at.

  Only `deleted_at` changes, so the full changeset's checks are not re-run:
  removing a document must work even when the row no longer passes them
  (e.g. an exam acknowledgement whose registration has gone).

  For live `exam_acknowledgement` documents linked to a registration, writes a
  `document_removed` history entry in the same transaction.
  """
  def soft_delete_lms_student_document(%LmsStudentDocument{} = doc, opts \\ []) do
    if doc.document_type == LmsStudentDocument.exam_acknowledgement() and
         not is_nil(doc.student_exam_record_id) do
      soft_delete_exam_acknowledgement(doc, opts)
    else
      do_soft_delete_document(doc)
    end
  end

  defp soft_delete_exam_acknowledgement(doc, opts) do
    history_opts = StudentExamRecordHistory.merge_opts(%{}, opts)

    Repo.transaction(fn ->
      # Lock the registration first to match the lock order of upload/update/delete
      # and avoid racing with a concurrent retirement of the same document.
      StudentExamRecord
      |> where([r], r.id == ^doc.student_exam_record_id)
      |> lock("FOR UPDATE")
      |> Repo.one()

      case Repo.get(LmsStudentDocument, doc.id) do
        %LmsStudentDocument{deleted_at: nil} = live_doc ->
          soft_delete_live_acknowledgement(live_doc, history_opts)

        %LmsStudentDocument{} = already_deleted ->
          already_deleted

        nil ->
          Repo.rollback(:not_found)
      end
    end)
  end

  defp soft_delete_live_acknowledgement(live_doc, history_opts) do
    case do_soft_delete_document(live_doc) do
      {:ok, deleted} ->
        if not is_nil(deleted.student_exam_record_id) do
          StudentExamRecordHistory.document_removed(deleted, history_opts)
        end

        deleted

      {:error, failed} ->
        Repo.rollback(failed)
    end
  end

  defp do_soft_delete_document(doc) do
    doc
    |> Ecto.Changeset.change(
      deleted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    )
    |> Repo.update()
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking document changes.
  """
  def change_lms_student_document(%LmsStudentDocument{} = doc, attrs \\ %{}) do
    LmsStudentDocument.changeset(doc, attrs)
  end
end
