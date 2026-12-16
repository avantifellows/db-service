defmodule Dbservice.Exams.StudentExamRecord do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset
  import Dbservice.Utils.Util

  alias Dbservice.Exams.Exam
  alias Dbservice.Users.Student

  # JEE Main has run at most four sittings in a year (2021), and no exam we
  # hold records for runs more often. A number outside that range is a typo,
  # not a sitting the student could have applied for.
  @max_exam_session 4

  # The first exam year we would ever hold a record for; anything below this is
  # a typo rather than an old attempt.
  @earliest_exam_year 1990

  # AWS KMS caps an Encrypt plaintext at 4096 bytes and adds a few hundred bytes
  # of envelope; base64 grows that by a third. Anything longer did not come out
  # of KMS.
  @max_password_ciphertext_length 8192

  # Whether the student applied for the exam at all. A row that says
  # "not_applied" records the answer "no" (optionally with a reason) and so
  # holds no application number and no sittings.
  @applied "applied"
  @not_applied "not_applied"
  @application_statuses [@applied, @not_applied]

  # A reason is a sentence or two typed by a school. The columns are text and
  # jsonb, so the cap is ours: it keeps a pasted document out of the row.
  @max_reason_length 1000

  # `session_not_applied` is keyed by session number. JSON object keys are
  # strings, so the stored keys are the strings "1".."4".
  @session_keys Enum.map(1..@max_exam_session, &Integer.to_string/1)

  def applied, do: @applied
  def not_applied, do: @not_applied

  schema "student_exam_record" do
    field :application_number, :string
    field :application_status, :string, default: @applied
    field :not_applied_reason, :string
    # Sittings of a multi-session exam the student did not apply for, kept
    # beside `sessions_applied` so one row can say "applied for Session 1, not
    # for Session 2": %{"2" => %{"reason" => "Fee not paid"}}.
    # A legacy applied JEE row with `sessions_applied = NULL` (recorded outside
    # the NVS Exam Data tab) can still carry `session_not_applied`, so
    # downstream/warehouse readers should not assume `sessions_applied` is
    # always non-null when `session_not_applied` is set.
    field :session_not_applied, :map
    # Legacy plaintext, retired by application_password_ciphertext and dropped
    # once the backfill has re-encrypted every value.
    field :application_password, :string
    # Base64 AWS KMS ciphertext. AF LMS encrypts and decrypts it; this service
    # stores it opaquely and holds no key that could read it.
    field :application_password_ciphertext, :string
    field :date, :date
    field :score, :float
    field :percentile, :float
    field :all_india_rank, :integer
    field :category_rank, :integer
    field :sessions_applied, {:array, :integer}
    field :exam_email, :string
    field :exam_phone, :string
    field :exam_roll_no, :string
    field :exam_year, :integer

    belongs_to(:exam, Exam)
    belongs_to(:student, Student)

    timestamps()
  end

  @doc """
  Builds the changeset for a create or an update.

  `application_status` is "applied" or "not_applied". Left out, it is "applied"
  on a new row and unchanged on an existing one; sent, it must be one of the
  two (null and blank are rejected).

    * "applied" requires `application_number` and clears `not_applied_reason`.
      Flipping an existing "not_applied" row to "applied" also clears any stale
      `application_password`, `application_password_ciphertext`, and
      `exam_roll_no` unless explicitly sent in the request.
    * "not_applied" holds no application: a stored `application_number` and
      `sessions_applied` are cleared, and sending either one non-blank in the
      same request is rejected rather than silently dropped.

  `session_not_applied` maps a session number ("1".."#{@max_exam_session}") to
  `%{"reason" => string | nil}`. It must not name a session that is also in
  `sessions_applied`, and an empty map is stored as NULL.
  """
  def changeset(student_exam_record, attrs) do
    student_exam_record
    |> cast(attrs, [
      :student_id,
      :exam_id,
      :application_number,
      :application_status,
      :not_applied_reason,
      :session_not_applied,
      :application_password,
      :application_password_ciphertext,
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
    ])
    |> validate_required([:student_id, :exam_id])
    |> validate_application_status()
    # Stored trimmed, so the number matches af_lms's (trimmed, case-insensitive)
    # comparison and a stray space never makes a second "different" number.
    |> trim_to_nil(:application_number)
    |> trim_to_nil(:not_applied_reason)
    |> trim_to_nil(:exam_email)
    |> trim_to_nil(:exam_phone)
    |> trim_to_nil(:exam_roll_no)
    # Deliberately loose - the only thing worth rejecting is a value that could
    # not reach a mailbox. The exam portal is the authority on what it accepts.
    |> validate_format(:exam_email, ~r/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/,
      message: "must be a valid email address"
    )
    # Digits only, as on `user.phone` - a value carrying "+91" or spaces has not
    # been normalized, and storing both forms makes the column unsearchable.
    |> validate_format(:exam_phone, ~r/\A\d+\z/, message: "must contain only digits")
    # The columns are varchar, which counts codepoints, so cap on codepoints -
    # otherwise a value in a non-Latin script passes here and fails on insert.
    |> validate_length(:application_number, max: 255, count: :codepoints)
    |> validate_length(:exam_email, max: 255, count: :codepoints)
    |> validate_length(:exam_phone, max: 15, count: :codepoints)
    |> validate_length(:exam_roll_no, max: 50, count: :codepoints)
    # Registration for next year's exam opens in this one, so allow one year
    # ahead; the range exists to catch a mistyped or truncated year.
    |> validate_number(:exam_year,
      greater_than_or_equal_to: @earliest_exam_year,
      less_than_or_equal_to: Date.utc_today().year + 1
    )
    |> normalize_sessions_applied()
    |> validate_sessions_applied()
    |> normalize_session_not_applied()
    |> apply_application_status()
    |> validate_length(:not_applied_reason, max: @max_reason_length)
    |> validate_sessions_disjoint()
    |> validate_password_ciphertext()
    |> retire_superseded_password()
    |> check_constraint(:application_status,
      name: :student_exam_record_application_status_check,
      message: "is invalid"
    )
    |> check_constraint(:application_status,
      name: :student_exam_record_not_applied_fields_check,
      message: "cannot hold application_number or sessions_applied when not_applied"
    )
  end

  # A status that is sent must be one of the two values. `cast/3` would turn a
  # blank string into the column default, which on an existing "not_applied"
  # row would quietly flip it to "applied" - so a blank is treated as the null
  # it stands for, and both are rejected.
  defp validate_application_status(%Ecto.Changeset{params: params} = changeset) do
    changeset =
      case params do
        %{"application_status" => value} when is_binary(value) ->
          if String.trim(value) == "",
            do: force_change(changeset, :application_status, nil),
            else: changeset

        _ ->
          changeset
      end

    changeset
    |> validate_required([:application_status])
    |> validate_inclusion(:application_status, @application_statuses,
      message: "must be one of: #{Enum.join(@application_statuses, ", ")}"
    )
  end

  # Keeps the rest of the row in step with the status. An unrecognised status
  # already carries its own error and is otherwise read as "applied", the
  # default, so the caller also hears about a missing application number.
  defp apply_application_status(changeset) do
    case get_field(changeset, :application_status) do
      @not_applied ->
        changeset
        |> clear_for_not_applied(:application_number, &present_string?/1)
        |> clear_for_not_applied(:sessions_applied, &non_empty_list?/1)

      _applied ->
        changeset
        |> validate_required([:application_number])
        |> put_change(:not_applied_reason, nil)
        |> clear_stale_fields_on_reapply()
    end
  end

  # When an existing "not_applied" row flips back to "applied", any password or
  # roll number left over from an earlier withdrawn application is stale and
  # must not carry into the new application unless the caller sent it. Normal
  # "applied" -> "applied" edits (such as fixing a typo in application_number)
  # leave them untouched.
  defp clear_stale_fields_on_reapply(
         %Ecto.Changeset{data: %__MODULE__{application_status: @not_applied}} = changeset
       ) do
    if get_field(changeset, :application_status) == @applied do
      Enum.reduce(
        [:application_password, :application_password_ciphertext, :exam_roll_no],
        changeset,
        fn field, cs ->
          if param_sent?(cs, field), do: cs, else: put_change(cs, field, nil)
        end
      )
    else
      changeset
    end
  end

  defp clear_stale_fields_on_reapply(changeset), do: changeset

  defp param_sent?(%Ecto.Changeset{params: params}, field) when is_map(params) do
    Map.has_key?(params, Atom.to_string(field)) or Map.has_key?(params, field)
  end

  defp param_sent?(_changeset, _field), do: false

  # What the row already holds is cleared: marking a student "not applied" is
  # how an application is withdrawn. What the request itself sends is not - a
  # caller that sends a number together with "not_applied" has contradicted
  # itself, and dropping the number would hide which half was the mistake.
  defp clear_for_not_applied(%Ecto.Changeset{params: params} = changeset, field, sent?) do
    if sent?.((params || %{})[Atom.to_string(field)]) do
      add_error(changeset, field, "must be blank when application_status is #{@not_applied}")
    else
      put_change(changeset, field, nil)
    end
  end

  defp non_empty_list?(value), do: is_list(value) and value != []

  defp validate_password_ciphertext(changeset) do
    changeset
    |> validate_format(:application_password_ciphertext, ~r/\A[A-Za-z0-9+\/]+={0,2}\z/,
      message: "must be base64-encoded ciphertext"
    )
    |> validate_length(:application_password_ciphertext, max: @max_password_ciphertext_length)
  end

  # Only one of the two password columns may describe the current password.
  #
  # A writer that speaks the ciphertext field - even to clear it - owns the
  # password from then on, so whatever plaintext the row still holds is wiped
  # rather than left beside (or instead of) the encrypted value.
  #
  # A writer that has not moved to ciphertext and sends a new plaintext
  # password has replaced the password, so a ciphertext left from an earlier
  # write is wiped too; otherwise AF LMS would keep revealing the old one. A
  # blank or absent plaintext says nothing about the password, so the
  # ciphertext is kept - a legacy client echoing a whole record must not erase
  # it.
  #
  # `changeset.params` holds the caller's keys as strings whatever form they
  # arrived in.
  defp retire_superseded_password(%Ecto.Changeset{params: params} = changeset) do
    params = params || %{}

    cond do
      Map.has_key?(params, "application_password_ciphertext") ->
        put_change(changeset, :application_password, nil)

      present_string?(params["application_password"]) ->
        put_change(changeset, :application_password_ciphertext, nil)

      true ->
        changeset
    end
  end

  defp present_string?(value) when is_binary(value), do: String.trim(value) != ""
  defp present_string?(_value), do: false

  # The sittings a student applied for are a set: order and repeats carry no
  # meaning, so [2, 1, 2] and [1, 2] are stored as the same value. An empty
  # list says no more than no answer at all, so it is stored as NULL.
  defp normalize_sessions_applied(changeset) do
    update_change(changeset, :sessions_applied, fn
      nil -> nil
      [] -> nil
      sessions -> sessions |> Enum.uniq() |> Enum.sort()
    end)
  end

  defp validate_sessions_applied(changeset) do
    validate_change(changeset, :sessions_applied, fn :sessions_applied, sessions ->
      if Enum.all?(sessions, &(&1 >= 1 and &1 <= @max_exam_session)) do
        []
      else
        [sessions_applied: "must be session numbers between 1 and #{@max_exam_session}"]
      end
    end)
  end

  # Stored in one shape only - %{"2" => %{"reason" => "..." | nil}} - so the
  # same answer always compares equal and a re-save of it is a no-op. An empty
  # map says no more than no answer at all, so it is stored as NULL.
  defp normalize_session_not_applied(changeset) do
    case fetch_change(changeset, :session_not_applied) do
      # The :map type casts a struct as readily as a map, but a struct is not
      # an answer about sittings, and it cannot be enumerated.
      {:ok, sessions} when is_struct(sessions) ->
        add_error(changeset, :session_not_applied, "is invalid")

      {:ok, sessions} when is_map(sessions) ->
        case normalize_session_entries(sessions) do
          {:ok, normalized} -> put_change(changeset, :session_not_applied, normalized)
          {:error, message} -> add_error(changeset, :session_not_applied, message)
        end

      _ ->
        changeset
    end
  end

  defp normalize_session_entries(sessions) do
    sessions
    |> Enum.reduce_while({:ok, %{}}, fn {session, entry}, {:ok, acc} ->
      with :ok <- validate_session_key(session),
           {:ok, reason} <- normalize_session_reason(entry) do
        {:cont, {:ok, Map.put(acc, session, %{"reason" => reason})}}
      else
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
    |> case do
      {:ok, normalized} when map_size(normalized) == 0 -> {:ok, nil}
      result -> result
    end
  end

  defp validate_session_key(session) when session in @session_keys, do: :ok

  defp validate_session_key(_session) do
    {:error, "keys must be session numbers between 1 and #{@max_exam_session}"}
  end

  defp normalize_session_reason(entry) when entry == %{}, do: {:ok, nil}

  defp normalize_session_reason(%{"reason" => nil} = entry) when map_size(entry) == 1,
    do: {:ok, nil}

  defp normalize_session_reason(%{"reason" => reason} = entry)
       when map_size(entry) == 1 and is_binary(reason),
       do: trim_session_reason(reason)

  defp normalize_session_reason(_entry) do
    {:error, ~s(each session must be an object with only an optional "reason" string)}
  end

  defp trim_session_reason(reason) do
    case String.trim(reason) do
      "" ->
        {:ok, nil}

      trimmed ->
        if String.length(trimmed) <= @max_reason_length,
          do: {:ok, trimmed},
          else: {:error, "reasons should be at most #{@max_reason_length} character(s)"}
    end
  end

  # A sitting is either applied for or not. Checked on the row as it will be
  # stored, so a request that changes one side is held against the other side
  # as it stands.
  defp validate_sessions_disjoint(changeset) do
    applied = get_field(changeset, :sessions_applied) || []
    not_applied = get_field(changeset, :session_not_applied) || %{}

    case Enum.filter(applied, &Map.has_key?(not_applied, Integer.to_string(&1))) do
      [] ->
        changeset

      overlap ->
        add_error(
          changeset,
          :session_not_applied,
          "must not include a session that is in sessions_applied (#{Enum.join(overlap, ", ")})"
        )
    end
  end
end
