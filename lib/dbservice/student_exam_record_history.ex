defmodule Dbservice.StudentExamRecordHistory do
  @moduledoc """
  Append-only history for `student_exam_record` changes and their linked
  `exam_acknowledgement` documents.

  Every write helper here is meant to be called inside the same database
  transaction as the mutation it records. Password values (both legacy
  plaintext `application_password` and `application_password_ciphertext`) are
  never stored in `changes`; password mutations are recorded only as
  `"application_password" => "changed"`.
  """

  import Ecto.Query, warn: false

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.Exams.StudentExamRecordHistoryEntry
  alias Dbservice.LmsStudentDocuments.LmsStudentDocument
  alias Dbservice.Repo

  @tracked_fields [
    :student_id,
    :exam_id,
    :application_number,
    :application_status,
    :not_applied_reason,
    :session_not_applied,
    :date,
    :score,
    :percentile,
    :all_india_rank,
    :category_rank,
    :sessions_applied,
    :exam_email,
    :exam_phone,
    :exam_roll_no,
    :exam_year
  ]

  @password_fields [:application_password, :application_password_ciphertext]
  @max_metadata_length 255

  @doc """
  Extracts optional `history_source` and `history_actor_email` params from a
  controller or context params map into history keyword options.
  """
  def extract_opts(params) when is_map(params) do
    source = params["history_source"] || params[:history_source]
    actor_email = params["history_actor_email"] || params[:history_actor_email]

    [
      source: normalize_optional_string(source),
      actor_email: normalize_optional_string(actor_email)
    ]
  end

  def extract_opts(_), do: [source: nil, actor_email: nil]

  @doc """
  Merges explicit keyword `opts` with any `history_source` /
  `history_actor_email` keys present in `attrs`, with explicit `opts` taking
  precedence.
  """
  def merge_opts(attrs, opts) when is_list(opts) do
    from_attrs = extract_opts(attrs)

    source =
      case Keyword.fetch(opts, :source) do
        {:ok, val} -> normalize_optional_string(val)
        :error -> from_attrs[:source]
      end

    actor_email =
      case Keyword.fetch(opts, :actor_email) do
        {:ok, val} -> normalize_optional_string(val)
        :error -> from_attrs[:actor_email]
      end

    [source: source, actor_email: actor_email]
  end

  @doc """
  Lists history entries for an exam registration in insertion order.
  """
  def list_for_record(student_exam_record_id) do
    StudentExamRecordHistoryEntry
    |> where([h], h.student_exam_record_id == ^student_exam_record_id)
    |> order_by([h], asc: h.id)
    |> Repo.all()
  end

  @doc """
  Records creation of a `StudentExamRecord`.
  """
  def record_created(%StudentExamRecord{} = record, opts \\ []) do
    changes =
      record
      |> non_nil_field_changes(fn val -> [nil, serialize_value(val)] end)
      |> maybe_put_password_changed(password_present?(record))

    insert_entry!(%{
      student_exam_record_id: record.id,
      student_id: record.student_id,
      action: "created",
      changes: changes,
      source: opt_string(opts, :source),
      actor_email: opt_string(opts, :actor_email)
    })
  end

  @doc """
  Records an update to a `StudentExamRecord`.

  Logs only fields that actually changed; a no-op update writes no row and
  returns `:noop`.
  """
  def record_updated(
        %StudentExamRecord{} = before,
        %Ecto.Changeset{} = changeset,
        %StudentExamRecord{} = updated,
        opts \\ []
      ) do
    changes = build_update_changes(before, changeset)

    if map_size(changes) == 0 do
      :noop
    else
      insert_entry!(%{
        student_exam_record_id: updated.id,
        student_id: updated.student_id,
        action: "updated",
        changes: changes,
        source: opt_string(opts, :source),
        actor_email: opt_string(opts, :actor_email)
      })
    end
  end

  @doc """
  Records deletion of a `StudentExamRecord`.
  """
  def record_deleted(%StudentExamRecord{} = record, opts \\ []) do
    changes = non_nil_field_changes(record, fn val -> [serialize_value(val), nil] end)

    insert_entry!(%{
      student_exam_record_id: record.id,
      student_id: record.student_id,
      action: "deleted",
      changes: changes,
      source: opt_string(opts, :source),
      actor_email: opt_string(opts, :actor_email)
    })
  end

  @doc """
  Records a newly added `exam_acknowledgement` document.
  """
  def document_added(%LmsStudentDocument{} = doc, opts \\ []) do
    insert_entry!(%{
      student_exam_record_id: doc.student_exam_record_id,
      student_id: doc.student_id,
      action: "document_added",
      document_id: doc.id,
      changes: %{
        "document_id" => doc.id,
        "exam_session" => doc.exam_session
      },
      source: opt_string(opts, :source),
      actor_email: opt_string(opts, :actor_email) || normalize_optional_string(doc.uploaded_by)
    })
  end

  @doc """
  Records an `exam_acknowledgement` upload that replaced an older live document
  in the same registration and session slot.
  """
  def document_replaced(%LmsStudentDocument{} = doc, replaced_document_id, opts \\ []) do
    insert_entry!(%{
      student_exam_record_id: doc.student_exam_record_id,
      student_id: doc.student_id,
      action: "document_replaced",
      document_id: doc.id,
      changes: %{
        "document_id" => doc.id,
        "replaced_document_id" => replaced_document_id,
        "exam_session" => doc.exam_session
      },
      source: opt_string(opts, :source),
      actor_email: opt_string(opts, :actor_email) || normalize_optional_string(doc.uploaded_by)
    })
  end

  @doc """
  Records an `exam_acknowledgement` retired by a registration update or delete.
  """
  def document_retired(
        %StudentExamRecord{} = record,
        %{id: doc_id, exam_session: exam_session},
        reason,
        opts \\ []
      ) do
    insert_entry!(%{
      student_exam_record_id: record.id,
      student_id: record.student_id,
      action: "document_retired",
      document_id: doc_id,
      changes: %{
        "document_id" => doc_id,
        "exam_session" => exam_session,
        "reason" => reason
      },
      source: opt_string(opts, :source),
      actor_email: opt_string(opts, :actor_email)
    })
  end

  @doc """
  Records an `exam_acknowledgement` soft-deleted through the document delete
  endpoint.
  """
  def document_removed(%LmsStudentDocument{} = doc, opts \\ []) do
    insert_entry!(%{
      student_exam_record_id: doc.student_exam_record_id,
      student_id: doc.student_id,
      action: "document_removed",
      document_id: doc.id,
      changes: %{
        "document_id" => doc.id,
        "exam_session" => doc.exam_session
      },
      source: opt_string(opts, :source),
      actor_email: opt_string(opts, :actor_email)
    })
  end

  defp insert_entry!(attrs) do
    %StudentExamRecordHistoryEntry{}
    |> StudentExamRecordHistoryEntry.changeset(attrs)
    |> Repo.insert!()
  end

  defp build_update_changes(before, changeset) do
    field_changes =
      Enum.reduce(@tracked_fields, %{}, fn field, acc ->
        case Map.fetch(changeset.changes, field) do
          {:ok, new_val} ->
            old_val = Map.get(before, field)

            Map.put(acc, Atom.to_string(field), [
              serialize_value(old_val),
              serialize_value(new_val)
            ])

          :error ->
            acc
        end
      end)

    password_changed? = Enum.any?(@password_fields, &Map.has_key?(changeset.changes, &1))
    maybe_put_password_changed(field_changes, password_changed?)
  end

  defp non_nil_field_changes(record, pair_fn) do
    Enum.reduce(@tracked_fields, %{}, fn field, acc ->
      case Map.get(record, field) do
        nil -> acc
        val -> Map.put(acc, Atom.to_string(field), pair_fn.(val))
      end
    end)
  end

  defp password_present?(record) do
    not is_nil(record.application_password) or not is_nil(record.application_password_ciphertext)
  end

  defp maybe_put_password_changed(changes, true),
    do: Map.put(changes, "application_password", "changed")

  defp maybe_put_password_changed(changes, false), do: changes

  defp serialize_value(%Date{} = date), do: Date.to_iso8601(date)
  defp serialize_value(%NaiveDateTime{} = dt), do: NaiveDateTime.to_iso8601(dt)
  defp serialize_value(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  # Everything else is already JSON: numbers, strings, the `sessions_applied`
  # list, and the `session_not_applied` map, whose keys and values are strings.
  defp serialize_value(value), do: value

  defp opt_string(opts, key) when is_list(opts) do
    opts |> Keyword.get(key) |> normalize_optional_string()
  end

  defp opt_string(_, _), do: nil

  defp normalize_optional_string(value) when is_binary(value) do
    case String.trim(value) do
      "" ->
        nil

      trimmed when byte_size(trimmed) <= @max_metadata_length ->
        trimmed

      trimmed ->
        trimmed |> String.codepoints() |> Enum.take(@max_metadata_length) |> Enum.join()
    end
  end

  defp normalize_optional_string(_), do: nil
end
