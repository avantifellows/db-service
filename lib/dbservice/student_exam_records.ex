defmodule Dbservice.StudentExamRecords do
  @moduledoc """
  The StudentExamRecords context.
  """

  import Ecto.Query, warn: false

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.LmsStudentDocuments
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecordHistory

  @doc """
  Returns the list of student_exam_records.

  ## Examples

      iex> list_student_exam_record()
      [%StudentExamRecord{}, ...]

  """
  def list_student_exam_record do
    Repo.all(StudentExamRecord)
  end

  @doc """
  Gets a single student_exam_record.

  Raises `Ecto.NoResultsError` if the StudentExamRecord does not exist.

  ## Examples

      iex> get_student_exam_record!(123)
      %StudentExamRecord{}

      iex> get_student_exam_record!(456)
      ** (Ecto.NoResultsError)

  """
  def get_student_exam_record!(id), do: Repo.get!(StudentExamRecord, id)

  @doc """
  Fetches a single `StudentExamRecord` based on the provided `student_id` and `application_number`.

  Returns `nil` if no matching record is found.

  ## Examples

      iex> get_student_exam_records_by_student_id_and_application_number(123, "APP001")
      %StudentExamRecord{}

      iex> get_student_exam_records_by_student_id_and_application_number(123, "APP999")
      nil

  """
  def get_student_exam_records_by_student_id_and_application_number(
        student_id,
        application_number
      ) do
    Repo.get_by(StudentExamRecord, student_id: student_id, application_number: application_number)
  end

  @doc """
  Creates a student_exam_record.

  ## Examples

      iex> create_student_exam_record(%{field: value})
      {:ok, %StudentExamRecord{}}

      iex> create_student_exam_record(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """

  def create_student_exam_record(attrs \\ %{}, opts \\ []) do
    history_opts = StudentExamRecordHistory.merge_opts(attrs, opts)
    changeset = StudentExamRecord.changeset(%StudentExamRecord{}, attrs)

    if changeset.valid? do
      Repo.transaction(fn ->
        case Repo.insert(changeset) do
          {:ok, record} ->
            StudentExamRecordHistory.record_created(record, history_opts)
            record

          {:error, failed} ->
            Repo.rollback(failed)
        end
      end)
    else
      {:error, changeset}
    end
  end

  @doc """
  Updates a student_exam_record.

  Locks the registration row `FOR UPDATE` before building the changeset so a
  concurrent acknowledgement upload cannot be retired by a stale changeset or
  land in a sitting that is being dropped.

  ## Examples

      iex> update_student_exam_record(student_exam_record, %{field: new_value})
      {:ok, %StudentExamRecord{}}

      iex> update_student_exam_record(student_exam_record, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_student_exam_record(%StudentExamRecord{} = student_exam_record, attrs, opts \\ []) do
    history_opts = StudentExamRecordHistory.merge_opts(attrs, opts)

    Repo.transaction(fn ->
      case lock_record(student_exam_record.id) do
        nil ->
          Repo.rollback(:not_found)

        fresh ->
          apply_locked_update(fresh, attrs, history_opts)
      end
    end)
  end

  @doc """
  Updates a `StudentExamRecord` found by the controller's create-upsert lookup,
  re-verifying under the `FOR UPDATE` lock that the row still belongs to the
  same student and still carries the looked-up application number (compared
  after trimming and lowercasing).

  If a concurrent PATCH moved or renamed that row (or deleted it) between the
  lookup and the lock, leaves that row untouched and inserts a new record
  instead, returning `{:ok, {:created, record}}`. Otherwise updates the locked
  row and returns `{:ok, {:updated, record}}`.
  """
  def upsert_existing_student_exam_record(
        %StudentExamRecord{} = existing,
        attrs,
        opts \\ []
      ) do
    history_opts = StudentExamRecordHistory.merge_opts(attrs, opts)

    case update_if_upsert_key_matches(existing, attrs, history_opts) do
      {:ok, updated} ->
        {:ok, {:updated, updated}}

      {:error, :upsert_key_mismatch} ->
        create_after_upsert_mismatch(attrs, history_opts)

      {:error, failed} ->
        {:error, failed}
    end
  end

  defp update_if_upsert_key_matches(existing, attrs, history_opts) do
    Repo.transaction(fn ->
      fresh = lock_record(existing.id)

      if same_upsert_key?(fresh, existing) do
        apply_locked_update(fresh, attrs, history_opts)
      else
        Repo.rollback(:upsert_key_mismatch)
      end
    end)
  end

  defp create_after_upsert_mismatch(attrs, history_opts) do
    case create_student_exam_record(attrs, history_opts) do
      {:ok, created} -> {:ok, {:created, created}}
      {:error, failed} -> {:error, failed}
    end
  end

  defp same_upsert_key?(%StudentExamRecord{} = fresh, %StudentExamRecord{} = existing) do
    fresh.student_id == existing.student_id and
      normalize_application_number(fresh.application_number) ==
        normalize_application_number(existing.application_number)
  end

  defp same_upsert_key?(_, _), do: false

  defp apply_locked_update(fresh, attrs, history_opts) do
    changeset =
      fresh
      |> StudentExamRecord.changeset(attrs)
      |> reject_student_change_with_active_documents(fresh)

    case Repo.update(changeset) do
      {:ok, updated} ->
        StudentExamRecordHistory.record_updated(fresh, changeset, updated, history_opts)
        retire_documents_for_update(fresh, changeset, updated, history_opts)
        updated

      {:error, failed} ->
        Repo.rollback(failed)
    end
  end

  defp reject_student_change_with_active_documents(changeset, fresh) do
    if Map.has_key?(changeset.changes, :student_id) and
         LmsStudentDocuments.has_active_exam_documents?(fresh.id) do
      Ecto.Changeset.add_error(
        changeset,
        :student_id,
        "cannot be changed while the registration has active exam acknowledgements"
      )
    else
      changeset
    end
  end

  # A registration's exam acknowledgements describe its exam, year, application
  # number, and sittings. Changing exam_id, changing a set exam_year (including
  # clearing it to nil, but not filling it in from nil), or making a real
  # application_number change (ignoring case/whitespace) retires every live
  # acknowledgement; changing sessions_applied retires those outside the new
  # sittings. Everything happens in the same locked transaction as the update.
  defp retire_documents_for_update(fresh, changeset, updated, history_opts) do
    case retirement_plan(fresh, changeset) do
      {:all, reason} ->
        {_count, retired} = LmsStudentDocuments.soft_delete_exam_documents(updated.id)
        log_retired_documents(updated, retired, reason, history_opts)

      {:outside_sessions, reason} ->
        {_count, retired} =
          LmsStudentDocuments.soft_delete_exam_documents_outside_sessions(
            updated.id,
            updated.sessions_applied
          )

        log_retired_documents(updated, retired, reason, history_opts)

      :none ->
        :ok
    end
  end

  defp retirement_plan(fresh, changeset) do
    cond do
      Map.has_key?(changeset.changes, :exam_id) ->
        {:all, "exam_changed"}

      Map.has_key?(changeset.changes, :exam_year) and not is_nil(fresh.exam_year) ->
        {:all, "year_changed"}

      application_number_changed?(fresh, changeset) ->
        {:all, "application_number_changed"}

      Map.has_key?(changeset.changes, :sessions_applied) ->
        {:outside_sessions, "session_unticked"}

      true ->
        :none
    end
  end

  defp application_number_changed?(fresh, changeset) do
    case Map.fetch(changeset.changes, :application_number) do
      {:ok, new_val} ->
        normalize_application_number(fresh.application_number) !=
          normalize_application_number(new_val)

      :error ->
        false
    end
  end

  defp normalize_application_number(value) when is_binary(value) do
    value |> String.trim() |> String.downcase()
  end

  defp normalize_application_number(_), do: nil

  defp log_retired_documents(record, retired_docs, reason, history_opts) do
    Enum.each(retired_docs, fn doc ->
      StudentExamRecordHistory.document_retired(record, doc, reason, history_opts)
    end)
  end

  defp lock_record(id) do
    StudentExamRecord
    |> where([r], r.id == ^id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  @doc """
  Deletes a student_exam_record.

  ## Examples

      iex> delete_student_exam_record(student_exam_record)
      {:ok, %StudentExamRecord{}}

      iex> delete_student_exam_record(student_exam_record)
      {:error, %Ecto.Changeset{}}

  """
  def delete_student_exam_record(%StudentExamRecord{} = student_exam_record, opts \\ []) do
    # The registration's exam acknowledgements go with it. They are
    # soft-deleted, like every LMS document, so the files stay recoverable;
    # the foreign key then clears their link when the row goes.
    #
    # The row is locked first, as an upload locks it: otherwise an upload
    # committing between the soft-delete and the delete would leave a live
    # acknowledgement whose link the delete then clears.
    history_opts = StudentExamRecordHistory.merge_opts(%{}, opts)

    Repo.transaction(fn ->
      case lock_record(student_exam_record.id) do
        nil ->
          Repo.rollback(:not_found)

        fresh ->
          {_count, retired} = LmsStudentDocuments.soft_delete_exam_documents(fresh.id)

          case Repo.delete(fresh) do
            {:ok, record} ->
              log_retired_documents(record, retired, "registration_deleted", history_opts)
              StudentExamRecordHistory.record_deleted(record, history_opts)
              record

            {:error, failed} ->
              Repo.rollback(failed)
          end
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking student_exam_record changes.

  ## Examples

      iex> change_student_exam_record(student_exam_record)
      %Ecto.Changeset{data: %StudentExamRecord{}}

  """
  def change_student_exam_record(%StudentExamRecord{} = student_exam_record, attrs \\ %{}) do
    StudentExamRecord.changeset(student_exam_record, attrs)
  end
end
