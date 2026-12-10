defmodule Dbservice.StudentExamRecords do
  @moduledoc """
  The StudentExamRecords context.
  """

  import Ecto.Query, warn: false

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.LmsStudentDocuments
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecordHistory

  # Names the per-student advisory lock taken by `upsert_student_exam_record/2`.
  # Both keys are hashed (the name, then the student id), so the lock shares no
  # key space with the (student_id, 0) lock Holistic Mentorship takes, and no
  # student id is too large for it. Two students whose ids hash alike merely
  # take turns.
  @upsert_lock_name "student_exam_record_upsert"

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
      Repo.transaction(fn -> insert_record(changeset, history_opts) end)
    else
      {:error, changeset}
    end
  end

  # Runs inside the caller's transaction, which it rolls back on failure.
  defp insert_record(changeset, history_opts) do
    case Repo.insert(changeset) do
      {:ok, record} ->
        StudentExamRecordHistory.record_created(record, history_opts)
        record

      {:error, failed} ->
        Repo.rollback(failed)
    end
  end

  @doc """
  Updates a student_exam_record.

  Locks the registration row `FOR UPDATE` before building the changeset so a
  concurrent acknowledgement upload cannot be retired by a stale changeset or
  land in a sitting that is being dropped. The student's upsert lock is taken
  first, as `upsert_student_exam_record/2` takes it, so a PATCH and a POST for
  one student queue in the same order and cannot deadlock.

  ## Examples

      iex> update_student_exam_record(student_exam_record, %{field: new_value})
      {:ok, %StudentExamRecord{}}

      iex> update_student_exam_record(student_exam_record, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_student_exam_record(%StudentExamRecord{} = student_exam_record, attrs, opts \\ []) do
    history_opts = StudentExamRecordHistory.merge_opts(attrs, opts)

    Repo.transaction(fn ->
      lock_student_for_upsert(student_exam_record.student_id)

      case lock_record(student_exam_record.id) do
        nil ->
          Repo.rollback(:not_found)

        fresh ->
          apply_locked_update(fresh, attrs, history_opts)
      end
    end)
  end

  @doc """
  Creates the record a `POST /api/student-exam-record` describes, or updates
  the one it already describes. Returns `{:ok, {:created, record}}` or
  `{:ok, {:updated, record}}`.

  Which existing row a request means depends on what it carries:

    * "not_applied" has no application number to go by, so it means the
      student's row for that exam and `exam_year` (a missing year matches a row
      with no year). That row is updated whatever its status, so marking an
      applied student "not applied" flips their row instead of adding a second.
    * "applied" (or no status, which is "applied") with an application number
      means the student's row with that number, compared trimmed and
      case-insensitively (the oldest, should there be several). Failing that,
      it claims a "not_applied" row for the same exam and year, so a student
      first recorded as not applied is not left with two rows. An applied row
      with a different number is a different application and is left alone.
    * "applied" without an application number matches nothing and is refused
      by the changeset, as it always was.

  An update changes only the fields the request carries, as a PATCH does, with
  two exceptions: a request that names no status is "applied", whatever the row
  it lands on says; and an applied request that claims a "not_applied" row
  without sending `session_not_applied` drops from the row's
  `session_not_applied` the sittings it now applies for, rather than being
  refused for contradicting an answer it never gave.

  The lookup and the write share one transaction. A per-student advisory lock
  serialises the lookups, so two saves for a student who has no row yet cannot
  both find nothing and both insert; the matched row is read `FOR UPDATE`, so
  it is the row as it stands once any concurrent PATCH has committed.
  """
  def upsert_student_exam_record(attrs, opts \\ []) do
    history_opts = StudentExamRecordHistory.merge_opts(attrs, opts)
    key = upsert_key(attrs)

    Repo.transaction(fn ->
      lock_student_for_upsert(key.student_id)

      case lock_upsert_target(key) do
        nil ->
          changeset = StudentExamRecord.changeset(%StudentExamRecord{}, attrs)
          {:created, insert_record(changeset, history_opts)}

        %StudentExamRecord{} = fresh ->
          attrs =
            attrs
            |> put_status_unless_sent(key.application_status)
            |> release_claimed_sessions(fresh, key)

          {:updated, apply_locked_update(fresh, attrs, history_opts)}
      end
    end)
  end

  # The request's own fields, cast the way the changeset will cast them: a
  # value that does not cast is absent here, matches nothing, and is reported
  # by the insert changeset as a 422.
  defp upsert_key(attrs) do
    probe = StudentExamRecord.changeset(%StudentExamRecord{}, attrs)

    Map.new(
      [
        :student_id,
        :exam_id,
        :exam_year,
        :application_number,
        :application_status,
        :sessions_applied
      ],
      &{&1, Ecto.Changeset.get_field(probe, &1)}
    )
  end

  defp lock_student_for_upsert(nil), do: :ok

  defp lock_student_for_upsert(student_id) do
    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))",
      [@upsert_lock_name, to_string(student_id)]
    )

    :ok
  end

  defp lock_upsert_target(%{student_id: nil}), do: nil

  defp lock_upsert_target(%{application_status: status} = key) do
    cond do
      status == StudentExamRecord.not_applied() ->
        lock_record_for_exam_year(key, :any_status)

      normalize_application_number(key.application_number) in [nil, ""] ->
        nil

      true ->
        lock_record_for_application_number(key) ||
          lock_record_for_exam_year(key, :not_applied_only)
    end
  end

  # Numbers are compared as af_lms compares them - trimmed and
  # case-insensitively - so " case999 " finds the row stored as "CASE999".
  # Nothing in the database stops two rows sharing a number (PATCH never looks
  # for one, and older rows predate the trimming), so every match is locked and
  # the oldest is picked.
  defp lock_record_for_application_number(key) do
    number = normalize_application_number(key.application_number)

    StudentExamRecord
    |> where([r], r.student_id == ^key.student_id)
    |> where([r], fragment("lower(btrim(?)) = ?", r.application_number, ^number))
    |> order_by([r], asc: r.id)
    |> lock("FOR UPDATE")
    |> Repo.all()
    |> List.first()
  end

  defp lock_record_for_exam_year(%{exam_id: nil}, _scope), do: nil

  # Nothing in the database stops two rows for one student, exam and year -
  # two applications with different numbers are two rows - so every match is
  # locked and one is picked: a "not_applied" row before an applied one, so a
  # repeated "not applied" save lands on the row the first one wrote, then the
  # oldest.
  defp lock_record_for_exam_year(key, scope) do
    not_applied = StudentExamRecord.not_applied()

    StudentExamRecord
    |> where([r], r.student_id == ^key.student_id and r.exam_id == ^key.exam_id)
    |> where_exam_year(key.exam_year)
    |> where_upsert_scope(scope)
    |> order_by([r], asc: r.id)
    |> lock("FOR UPDATE")
    |> Repo.all()
    |> Enum.sort_by(&(&1.application_status != not_applied))
    |> List.first()
  end

  defp where_exam_year(query, nil), do: where(query, [r], is_nil(r.exam_year))
  defp where_exam_year(query, exam_year), do: where(query, [r], r.exam_year == ^exam_year)

  defp where_upsert_scope(query, :any_status), do: query

  defp where_upsert_scope(query, :not_applied_only) do
    where(query, [r], r.application_status == ^StudentExamRecord.not_applied())
  end

  # A POST describes the whole application, so one that names no status means
  # "applied" - also when the row it lands on says "not_applied", where the
  # changeset alone would read a missing status as "leave it".
  defp put_status_unless_sent(attrs, status) do
    if sent?(attrs, :application_status),
      do: attrs,
      else: put_attr(attrs, :application_status, status)
  end

  # An applied save that claims a "not_applied" row says which sittings the
  # student applied for. Whatever the row said about those sittings no longer
  # holds, so it is dropped - unless the request also sends
  # `session_not_applied`, in which case it has said what it means and a
  # contradiction is still refused. What the row said about other sittings is
  # kept.
  defp release_claimed_sessions(attrs, fresh, key) do
    not_applied = StudentExamRecord.not_applied()

    with true <- fresh.application_status == not_applied,
         true <- key.application_status != not_applied,
         false <- sent?(attrs, :session_not_applied),
         %{} = stored <- fresh.session_not_applied,
         [_ | _] = sessions <- key.sessions_applied,
         remaining = Map.drop(stored, Enum.map(sessions, &Integer.to_string/1)),
         true <- map_size(remaining) < map_size(stored) do
      put_attr(attrs, :session_not_applied, if(remaining == %{}, do: nil, else: remaining))
    else
      _ -> attrs
    end
  end

  defp sent?(attrs, field) do
    Map.has_key?(attrs, field) or Map.has_key?(attrs, Atom.to_string(field))
  end

  # Ecto refuses params that mix string and atom keys, so a field is added in
  # the form the caller's keys already take.
  defp put_attr(attrs, field, value) do
    if Enum.any?(Map.keys(attrs), &is_binary/1),
      do: Map.put(attrs, Atom.to_string(field), value),
      else: Map.put(attrs, field, value)
  end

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
  # number, and sittings. Marking it "not_applied", changing exam_id, changing
  # a set exam_year (including clearing it to nil, but not filling it in from
  # nil), or making a real application_number change (ignoring case/whitespace)
  # retires every live acknowledgement; changing sessions_applied retires those
  # outside the new sittings. Everything happens in the same locked transaction
  # as the update.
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
      # First, because it also clears the application number and the sittings,
      # and "the student did not apply" is the reason worth recording.
      Map.get(changeset.changes, :application_status) == StudentExamRecord.not_applied() ->
        {:all, "marked_not_applied"}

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
