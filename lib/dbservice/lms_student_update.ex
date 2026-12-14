defmodule Dbservice.LmsStudentUpdate do
  @moduledoc """
  Atomic LMS student correction flow.

  Grade changes here are corrections to bad current data. They are not the annual
  Grade 11 -> Grade 12 promotion flow, where the G12 graduating year stays stable.
  """

  import Ecto.Query

  alias Dbservice.Batches.Batch
  alias Dbservice.EnrollmentRecords.EnrollmentRecord
  alias Dbservice.G10Boards
  alias Dbservice.Grades
  alias Dbservice.GroupUsers
  alias Dbservice.Groups
  alias Dbservice.Groups.AuthGroup
  alias Dbservice.Groups.GroupUser
  alias Dbservice.LmsStudentIngestion
  alias Dbservice.LmsStudentRegistrationMode
  alias Dbservice.LmsStudentWriteAudit
  alias Dbservice.Repo
  alias Dbservice.Schools
  alias Dbservice.Users
  alias Dbservice.Users.Student
  alias Dbservice.Users.User

  @action "student_update"
  @cbse_board "CBSE"
  @enable_students_auth_group "EnableStudents"
  @nvs_program_id 64
  # Contact details the Enrollment tab shows on a Student card. AF LMS #431:
  # the card displayed them while Edit Student could not change them, so a
  # teacher could see data they had no way to correct.
  @contact_user_fields [
    "email",
    "whatsapp_phone",
    "address",
    "city",
    "district",
    "state",
    "pincode"
  ]
  @user_fields ["first_name", "last_name", "gender", "date_of_birth", "phone"] ++
                 @contact_user_fields
  # The rest of the household the card shows, same reason.
  @family_student_fields [
    "father_phone",
    "father_profession",
    "father_education_level",
    "mother_name",
    "mother_phone",
    "mother_profession",
    "mother_education_level",
    "guardian_name",
    "guardian_relation",
    "guardian_phone",
    "guardian_profession",
    "guardian_education_level",
    "monthly_family_income"
  ]
  @student_fields [
                    "category",
                    "physically_handicapped",
                    "board_stream",
                    "stream",
                    "father_name",
                    "annual_family_income",
                    "g10_board",
                    "percentage_in_grade_10_math",
                    "percentage_in_grade_10_science",
                    "pen_number",
                    "g10_roll_no",
                    "tshirt_size",
                    "track_pant_size"
                  ] ++ @family_student_fields
  @g10_percentage_fields ["percentage_in_grade_10_math", "percentage_in_grade_10_science"]
  # Optional details a teacher clears by emptying the box. Without this an
  # erased value would be stored as "", which reads as set-but-empty
  # everywhere downstream. Only the fields added for #431: `last_name` is
  # deliberately blanked by the name edit, not cleared.
  @blankable_fields @contact_user_fields ++ @family_student_fields
  # Ten digits and no leading zero, like the Student's own phone. Checked here
  # as well as in the LMS so a direct call can't store a number nobody can
  # ring. Not narrowed to [6-9]: a parent's number may still be a landline.
  @contact_phone_fields ["whatsapp_phone", "father_phone", "mother_phone", "guardian_phone"]
  # The varchar(255) columns among the editable fields. Postgres raises 22001
  # for an over-long value, which would surface as a 500, so the length is
  # checked here instead. `address` is a TEXT column and needs no cap;
  # `father_name` predates this change but has the same column and the same
  # problem.
  @length_capped_fields (@contact_user_fields -- ["address"]) ++
                          @family_student_fields ++ ["father_name"]
  @max_text_length 255
  # Contact and household details are collected for physical centres only.
  # JNV NVS PMU did not ask for them, and HQ approved Annual Family Income only
  # for the Phone-mode cohort (AF LMS #645); Monthly Family Income and other
  # contact/household details remain centre-only. The LMS hides them under that
  # program; this refuses them, so a direct call cannot write them either.
  @centre_only_fields @contact_user_fields ++ @family_student_fields
  # What a teacher calls these fields, so a message that does reach one reads
  # like the rest of them rather than like a column name.
  @field_labels %{
    "email" => "Email",
    "whatsapp_phone" => "WhatsApp Number",
    "address" => "Address",
    "city" => "City",
    "district" => "District",
    "state" => "State",
    "pincode" => "Pincode",
    "father_name" => "Father Name",
    "father_phone" => "Father Phone",
    "father_profession" => "Father Profession",
    "father_education_level" => "Father Education Level",
    "mother_name" => "Mother Name",
    "mother_phone" => "Mother Phone",
    "mother_profession" => "Mother Profession",
    "mother_education_level" => "Mother Education Level",
    "guardian_name" => "Guardian Name",
    "guardian_relation" => "Guardian Relation",
    "guardian_phone" => "Guardian Phone",
    "guardian_profession" => "Guardian Profession",
    "guardian_education_level" => "Guardian Education Level",
    "monthly_family_income" => "Monthly Family Income"
  }
  @locked_fields [
    "apaar_id",
    "auth_group",
    "batch_group_id",
    "batch_id",
    "grade_id",
    "group_id",
    "school_code",
    "student_id",
    "udise_code",
    "user_id"
  ]
  @metadata_fields [
    "actor",
    "school",
    "program_id",
    "academic_year",
    "start_date",
    "registration_mode",
    "registration_mode_version"
  ]
  @editable_fields @user_fields ++ @student_fields ++ ["grade"]
  @backfill_fields ["pen_number", "g10_roll_no"]
  @deferred_identifier_fields @backfill_fields ++ ["annual_family_income"]
  # HQ approved Annual Family Income only (AF LMS #645); PEN, Grade 10 Roll no,
  # and Monthly Family Income stay refused for the phone-registered cohort in
  # phone mode. The NVS gate keys on the program, so a cohort Student also in a
  # centre program could otherwise have monthly_family_income written under that
  # program. Monthly income is not a backfill field, so it stays out of the
  # approved-mode backfill trigger.
  @phone_mode_locked_fields @backfill_fields ++ ["monthly_family_income"]

  def update(student_pk_id, params) do
    with :ok <- LmsStudentRegistrationMode.validate(params) do
      do_update(student_pk_id, params)
    end
  end

  defp do_update(student_pk_id, params) do
    Repo.transaction(fn ->
      active_mode = LmsStudentRegistrationMode.active_mode()

      with :ok <- reject_unsupported_fields(params),
           params = trim_g10_board(params),
           :ok <- validate_canonical_inputs(params),
           params = normalize_params(params),
           {:ok, student} <- fetch_student(student_pk_id),
           {:ok, school} <- fetch_school(params),
           :ok <- validate_school_scope(student, school, params["program_id"]),
           :ok <- reject_centre_only_fields(params),
           {:ok, user} <- fetch_user(student),
           cohort? = phone_cohort?(student, user, school),
           :ok <- reject_locked_fields(params, active_mode, cohort?),
           {:ok, params} <- prepare_backfill(student, params, active_mode, cohort?),
           params = normalize_phone_for_cohort(params, cohort?),
           :ok <- validate_profile_fields(student, params, cohort?),
           :ok <- validate_phone_correction(student, school, params, cohort?),
           :ok <- validate_g10_board(student, params, active_mode, cohort?),
           {:ok, plan} <- enrollment_plan(student, params, cohort?),
           {:ok, changed_values} <- changed_values(user, student, params, plan, cohort?),
           {:ok, user} <- update_user(user, params),
           {:ok, student} <- update_student(student, params, plan, cohort?),
           {:ok, _enrollments} <- replace_enrollments(student.user_id, plan, params),
           # An edit that changes nothing is not an edit: re-sending the same
           # payload used to add an audit row with an empty change set.
           {:ok, audit_id} <-
             maybe_insert_audit(user, student, school, params, changed_values) do
        %{
          "status" => "updated",
          "student_pk_id" => student.id,
          "changed_fields" => changed_values |> Map.keys() |> Enum.sort(),
          "audit_id" => audit_id
        }
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, result} -> {:ok, result}
      {:error, reason} -> {:error, reason}
    end
  end

  defp reject_locked_fields(params, mode, cohort?) do
    deferred_locked_fields =
      case {cohort?, mode} do
        {false, _mode} -> @backfill_fields
        {true, "phone"} -> @phone_mode_locked_fields
        _ -> []
      end

    fields =
      params
      |> present_fields(@locked_fields ++ deferred_locked_fields)
      |> Enum.uniq()
      |> Enum.sort()

    case fields do
      [] -> :ok
      fields -> {:error, error("locked_fields", "Locked fields cannot be updated", 422, fields)}
    end
  end

  defp reject_unsupported_fields(params) do
    nvs_fields =
      if to_int(params["program_id"]) == @nvs_program_id, do: @g10_percentage_fields, else: []

    allowed =
      @metadata_fields ++
        (@editable_fields -- @g10_percentage_fields) ++
        @locked_fields ++
        nvs_fields

    case params |> Map.keys() |> Enum.reject(&(&1 in allowed)) |> Enum.sort() do
      [] ->
        :ok

      fields ->
        {:error, error("unsupported_fields", "Unsupported fields cannot be updated", 422, fields)}
    end
  end

  defp validate_canonical_inputs(params) do
    with :ok <- validate_board_input(params),
         :ok <- validate_g10_percentage_inputs(params),
         :ok <- validate_gender_input(params),
         :ok <- validate_text_lengths(params),
         :ok <- validate_contact_phone_inputs(params),
         :ok <- validate_pincode_input(params),
         :ok <- validate_email_input(params),
         do: validate_stream_input(params)
  end

  # A blank clears the field, so only a value that is actually there is checked.
  defp blank?(value), do: is_nil(value) or (is_binary(value) and String.trim(value) == "")

  defp label(field), do: Map.get(@field_labels, field, field)

  defp reject_centre_only_fields(params) do
    if to_int(params["program_id"]) == @nvs_program_id do
      case params |> Map.keys() |> Enum.filter(&(&1 in @centre_only_fields)) |> Enum.sort() do
        [] ->
          :ok

        fields ->
          {:error,
           error(
             "unsupported_for_nvs",
             "These details are not collected for JNV NVS Students",
             422,
             fields
           )}
      end
    else
      :ok
    end
  end

  # Codepoints, not graphemes: Postgres counts characters, so a name in a
  # script with combining marks can pass a grapheme count and still overflow.
  # Measured as it will be stored: a blank clears the field, and the fields
  # `blank_to_nil/1` trims are measured trimmed. `father_name` is stored as
  # sent, so its padding still counts.
  defp validate_text_lengths(params) do
    params
    |> Map.take(@length_capped_fields)
    |> Enum.reject(fn {_field, value} -> blank?(value) end)
    |> Enum.find(fn {field, value} ->
      is_binary(value) and length(String.codepoints(stored_text(field, value))) > @max_text_length
    end)
    |> case do
      nil ->
        :ok

      {field, _value} ->
        {:error,
         error(
           "field_too_long",
           "#{label(field)} must be #{@max_text_length} characters or fewer",
           422,
           [field]
         )}
    end
  end

  defp stored_text(field, value) when field in @blankable_fields, do: String.trim(value)
  defp stored_text(_field, value), do: value

  defp validate_contact_phone_inputs(params) do
    params
    |> Map.take(@contact_phone_fields)
    |> Enum.reject(fn {_field, value} -> blank?(value) end)
    |> Enum.find(fn {_field, value} ->
      not (is_binary(value) and Regex.match?(~r/\A[1-9]\d{9}\z/, String.trim(value)))
    end)
    |> case do
      nil ->
        :ok

      {field, _value} ->
        {:error,
         error(
           "invalid_phone",
           "#{label(field)} must be exactly 10 digits and cannot start with zero",
           422,
           [field]
         )}
    end
  end

  # Same shape the LMS checks, so the two sides agree on what can reach a
  # mailbox. The `u` flag makes `\s` match Unicode spaces such as NBSP, as the
  # LMS's JavaScript `\s` does; it raises on invalid UTF-8, hence the guard.
  defp validate_email_input(%{"email" => email}) when not is_nil(email) do
    if blank?(email) or
         (is_binary(email) and String.valid?(email) and
            Regex.match?(~r/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/u, String.trim(email))) do
      :ok
    else
      {:error, error("invalid_email", "Email is not valid", 422, ["email"])}
    end
  end

  defp validate_email_input(_params), do: :ok

  defp validate_pincode_input(%{"pincode" => pincode}) when not is_nil(pincode) do
    if blank?(pincode) or
         (is_binary(pincode) and Regex.match?(~r/\A[1-9]\d{5}\z/, String.trim(pincode))) do
      :ok
    else
      {:error,
       error(
         "invalid_pincode",
         "Pincode must be exactly 6 digits and cannot start with zero",
         422,
         ["pincode"]
       )}
    end
  end

  defp validate_pincode_input(_params), do: :ok

  defp validate_board_input(params) when not is_map_key(params, "g10_board"), do: :ok

  defp validate_board_input(%{"g10_board" => "Others"}), do: :ok

  defp validate_board_input(%{"g10_board" => board}) when is_binary(board) do
    if G10Boards.active_code?(board), do: :ok, else: invalid_g10_board_error()
  end

  defp validate_board_input(_params), do: invalid_g10_board_error()

  defp invalid_g10_board_error do
    {:error,
     error(
       "invalid_g10_board",
       "Grade 10 Board must be one of the listed boards",
       422,
       ["g10_board"]
     )}
  end

  defp validate_g10_percentage_inputs(params) do
    Enum.reduce_while(@g10_percentage_fields, :ok, fn field, _acc ->
      case Map.fetch(params, field) do
        :error ->
          {:cont, :ok}

        {:ok, value} ->
          case LmsStudentIngestion.parse_g10_percentage(value) do
            {:ok, _normalized} ->
              {:cont, :ok}

            :error ->
              {:halt,
               {:error,
                error(
                  "invalid_g10_percentage",
                  LmsStudentIngestion.g10_percentage_error_message(field),
                  422,
                  [field]
                )}}
          end
      end
    end)
  end

  defp trim_g10_board(%{"g10_board" => board} = params) when is_binary(board),
    do: Map.put(params, "g10_board", String.trim(board))

  defp trim_g10_board(params), do: params

  defp validate_gender_input(params) when not is_map_key(params, "gender"), do: :ok

  defp validate_gender_input(%{"gender" => nil}),
    do:
      {:error, error("invalid_gender", "Gender must be Male, Female, or Other", 422, ["gender"])}

  defp validate_gender_input(_params), do: :ok

  defp validate_stream_input(params) when not is_map_key(params, "stream"), do: :ok

  defp validate_stream_input(%{"stream" => stream}) do
    if LmsStudentIngestion.normalize_stream(stream) in Dbservice.Utils.Util.valid_streams(),
      do: :ok,
      else: {:error, error("invalid_stream", "Stream is invalid", 422, ["stream"])}
  end

  defp fetch_student(id) do
    case from(s in Student, where: s.id == ^id, lock: "FOR UPDATE") |> Repo.one() do
      nil -> {:error, error("not_found", "Student not found", 404)}
      student -> {:ok, student}
    end
  end

  defp fetch_school(%{"school" => %{"code" => code, "udise_code" => udise_code}}) do
    case Schools.get_school_by_code(code) do
      %{udise_code: ^udise_code} = school -> {:ok, school}
      _ -> {:error, error("school_not_found", "School not found", 404)}
    end
  end

  defp fetch_school(_params), do: {:error, error("school_required", "School is required", 400)}

  defp validate_school_scope(student, school, program_id) do
    program_id = to_int(program_id)
    current_program_batches = current_program_batch_count(student.user_id, program_id)

    cond do
      is_nil(program_id) ->
        {:error, error("program_required", "Program is required", 400)}

      not enrolled?(student.user_id, school.id, "school") ->
        {:error, error("school_mismatch", "Student is not enrolled in this school", 403)}

      # Data-integrity only: the student must be enrolled in the supplied
      # program. We deliberately do NOT enforce "one batch per program per
      # student" here — that is a business invariant owned by the LMS layer, and
      # the batch<->program FK does not guarantee it. A grade/stream change does
      # need a single resolvable batch, but that is checked at the point that
      # operation happens (current_program_batch), not as a blanket precondition
      # that would also block harmless profile-only edits.
      current_program_batches == 0 ->
        {:error, error("program_mismatch", "Student is not enrolled in this program", 403)}

      true ->
        :ok
    end
  end

  defp current_program_batch_count(_user_id, nil), do: 0

  defp current_program_batch_count(user_id, program_id) do
    from(e in EnrollmentRecord,
      join: b in Batch,
      on: b.id == e.group_id,
      where:
        e.user_id == ^user_id and e.group_type == "batch" and e.is_current == true and
          b.program_id == ^program_id
    )
    |> Repo.aggregate(:count)
  end

  defp enrolled?(user_id, group_id, group_type) do
    from(e in EnrollmentRecord,
      where:
        e.user_id == ^user_id and e.group_id == ^group_id and e.group_type == ^group_type and
          e.is_current == true
    )
    |> Repo.exists?()
  end

  defp phone_cohort?(student, user, school) do
    current_nvs_membership?(user.id, school) and
      current_enable_students_membership?(user.id) and
      phone_identity_matches?(student, user)
  end

  defp current_nvs_membership?(user_id, school) do
    nvs_program_id = @nvs_program_id

    LmsStudentIngestion.current_nvs_program?(nvs_program_id) and
      enrolled?(user_id, school.id, "school") and
      Repo.exists?(
        from(e in EnrollmentRecord,
          join: b in Batch,
          on: b.id == e.group_id,
          where:
            e.user_id == ^user_id and e.group_type == "batch" and e.is_current == true and
              b.program_id == ^nvs_program_id
        )
      )
  end

  defp current_enable_students_membership?(user_id) do
    auth_group_name = @enable_students_auth_group

    Repo.exists?(
      from(e in EnrollmentRecord,
        join: auth_group in AuthGroup,
        on: auth_group.id == e.group_id,
        where:
          e.user_id == ^user_id and e.group_type == "auth_group" and e.is_current == true and
            auth_group.name == ^auth_group_name
      )
    )
  end

  defp phone_identity_matches?(student, user) do
    normalized_phone = LmsStudentIngestion.normalize_phone(user.phone)

    student.student_id == user.phone and
      LmsStudentIngestion.valid_phone_mode_value?(normalized_phone)
  end

  defp fetch_user(student) do
    {:ok, Users.get_user!(student.user_id)}
  rescue
    Ecto.NoResultsError -> {:error, error("user_not_found", "Student user not found", 404)}
  end

  defp prepare_backfill(_student, params, _mode, false), do: {:ok, params}

  defp prepare_backfill(_student, params, "phone", true), do: {:ok, params}

  defp prepare_backfill(student, params, "approved", true) do
    backfill_requested? = Enum.any?(@deferred_identifier_fields, &Map.has_key?(params, &1))
    params = normalize_backfill_params(student, params)

    with :ok <- validate_backfill_presence(student, params, backfill_requested?),
         :ok <- validate_backfill_locks(student, params),
         :ok <- validate_pen_backfill(params),
         :ok <- validate_g10_roll_backfill(student, params) do
      {:ok, params}
    end
  end

  defp present_fields(params, fields),
    do: Enum.filter(fields, &Map.has_key?(params, &1))

  defp normalize_backfill_params(student, params) do
    params
    |> normalize_optional_identifier("pen_number")
    |> normalize_optional_g10_roll(student)
  end

  defp normalize_optional_identifier(params, field) do
    case Map.fetch(params, field) do
      :error ->
        params

      {:ok, value} when is_binary(value) ->
        case String.trim(value) do
          "" -> Map.delete(params, field)
          value -> Map.put(params, field, value)
        end

      {:ok, nil} ->
        Map.delete(params, field)

      {:ok, _value} ->
        params
    end
  end

  defp normalize_optional_g10_roll(params, student) do
    case Map.fetch(params, "g10_roll_no") do
      :error ->
        params

      {:ok, value} when is_binary(value) ->
        case String.trim(value) do
          "" ->
            Map.delete(params, "g10_roll_no")

          value ->
            board = effective_g10_board(student, params)
            Map.put(params, "g10_roll_no", LmsStudentIngestion.normalize_g10_roll(value, board))
        end

      {:ok, nil} ->
        Map.delete(params, "g10_roll_no")

      {:ok, _value} ->
        params
    end
  end

  defp validate_backfill_presence(_student, _params, false), do: :ok

  defp validate_backfill_presence(student, params, true) do
    if blank_identifier?(student.pen_number) and blank_identifier?(student.g10_roll_no) and
         not (Map.has_key?(params, "pen_number") or Map.has_key?(params, "g10_roll_no")) do
      {:error,
       error(
         "backfill_identifier_required",
         "PEN Number or Grade 10 Roll no is required",
         422,
         @backfill_fields
       )}
    else
      :ok
    end
  end

  defp validate_backfill_locks(student, params) do
    locked =
      @backfill_fields
      |> Enum.filter(fn field ->
        Map.has_key?(params, field) and
          not blank_identifier?(Map.get(student, String.to_existing_atom(field)))
      end)

    if locked == [], do: :ok, else: {:error, locked_fields_error(locked)}
  end

  defp validate_pen_backfill(params) when not is_map_key(params, "pen_number"), do: :ok

  defp validate_pen_backfill(%{"pen_number" => value}) do
    if is_binary(value) and Regex.match?(~r/^[0-9]{11}$/, value) do
      :ok
    else
      {:error,
       error("invalid_pen_number", "PEN Number must be exactly 11 digits", 422, ["pen_number"])}
    end
  end

  defp validate_g10_roll_backfill(_student, params)
       when not is_map_key(params, "g10_roll_no"),
       do: :ok

  defp validate_g10_roll_backfill(student, %{"g10_roll_no" => value} = params) do
    board = effective_g10_board(student, params)

    cond do
      board == @cbse_board and is_binary(value) and Regex.match?(~r/^[1-9]\d{7}$/, value) ->
        :ok

      board == @cbse_board ->
        {:error,
         error(
           "invalid_g10_roll_for_board",
           "CBSE Grade 10 Roll no must be exactly 8 digits and cannot start with zero",
           422,
           ["g10_roll_no"]
         )}

      is_binary(value) and Regex.match?(~r/^[A-Z0-9]{4,10}$/, value) ->
        :ok

      true ->
        {:error,
         error(
           "invalid_g10_roll_for_board",
           "Grade 10 Roll no must be 4 to 10 characters",
           422,
           ["g10_roll_no"]
         )}
    end
  end

  defp blank_identifier?(nil), do: true
  defp blank_identifier?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank_identifier?(_value), do: false

  defp effective_g10_board(student, params) do
    if Map.has_key?(params, "g10_board"),
      do: params["g10_board"],
      else: stored_g10_board(student.g10_board)
  end

  defp stored_g10_board(value) when is_binary(value) do
    case String.trim(value) |> String.upcase() do
      "CBSE" -> @cbse_board
      "CENTRAL BOARD OF SECONDARY EDUCATION" -> @cbse_board
      _ -> nil
    end
  end

  defp stored_g10_board(_value), do: nil

  defp locked_fields_error(fields),
    do: error("locked_fields", "Locked fields cannot be updated", 422, Enum.sort(fields))

  defp validate_profile_fields(student, params, cohort?) do
    with :ok <- validate_category_pair(student, params),
         :ok <- validate_phone(params, cohort?),
         do: validate_date_of_birth(params)
  end

  defp validate_category_pair(_student, params)
       when not is_map_key(params, "category") and
              not is_map_key(params, "physically_handicapped"),
       do: :ok

  defp validate_category_pair(student, params) do
    category = Map.get(params, "category", student.category)
    cwsn = Map.get(params, "physically_handicapped", student.physically_handicapped)

    valid? =
      (cwsn == false and category in ~w(Gen Gen-EWS OBC SC ST)) or
        (cwsn == true and category in ~w(PWD-Gen PWD-EWS PWD-OBC PWD-SC PWD-ST))

    if valid?,
      do: :ok,
      else:
        {:error,
         error("invalid_category_pair", "Category does not match CWSN status", 422, [
           "category",
           "physically_handicapped"
         ])}
  end

  defp validate_phone(params, _cohort?) when not is_map_key(params, "phone"), do: :ok

  defp validate_phone(%{"phone" => phone}, true) when is_binary(phone) do
    if LmsStudentIngestion.valid_phone_mode_value?(String.trim(phone)),
      do: :ok,
      else:
        {:error,
         error(
           "invalid_phone",
           "Parents Phone Number must be exactly 10 digits and start with 6-9",
           422,
           ["phone"]
         )}
  end

  defp validate_phone(%{"phone" => phone}, false) when is_binary(phone) do
    if Regex.match?(~r/^[1-9]\d{9}$/, phone),
      do: :ok,
      else:
        {:error,
         error(
           "invalid_phone",
           "Parents Phone Number must be exactly 10 digits and cannot start with zero",
           422,
           ["phone"]
         )}
  end

  defp validate_phone(_params, false),
    do:
      {:error,
       error(
         "invalid_phone",
         "Parents Phone Number must be exactly 10 digits and cannot start with zero",
         422,
         ["phone"]
       )}

  defp validate_phone(_params, true),
    do:
      {:error,
       error(
         "invalid_phone",
         "Parents Phone Number must be exactly 10 digits and start with 6-9",
         422,
         ["phone"]
       )}

  defp normalize_phone_for_cohort(%{"phone" => phone} = params, true) when is_binary(phone),
    do: Map.put(params, "phone", String.trim(phone))

  defp normalize_phone_for_cohort(params, _cohort?), do: params

  defp validate_phone_correction(_student, _school, _params, false), do: :ok

  defp validate_phone_correction(student, school, %{"phone" => phone}, true) do
    case LmsStudentIngestion.phone_student_match(phone, school.code, student.id) do
      :none ->
        :ok

      {:match, existing_match} ->
        {:error,
         error(
           "phone_student_id_conflict",
           "Phone is already registered to another EnableStudents Student",
           409,
           ["phone"]
         )
         |> Map.put("existing_match", existing_match)}
    end
  end

  defp validate_phone_correction(_student, _school, _params, true), do: :ok

  defp validate_date_of_birth(params) when not is_map_key(params, "date_of_birth"), do: :ok

  defp validate_date_of_birth(%{"date_of_birth" => %Date{} = date}) do
    if Date.compare(date, ~D[2000-01-01]) != :lt and
         Date.compare(date, ~D[2015-12-31]) != :gt do
      :ok
    else
      invalid_date_of_birth()
    end
  end

  defp validate_date_of_birth(_params), do: invalid_date_of_birth()

  defp invalid_date_of_birth,
    do:
      {:error,
       error("invalid_date_of_birth", "Date of Birth must be between 2000 and 2015", 422, [
         "date_of_birth"
       ])}

  defp validate_g10_board(_student, params, "approved", true)
       when is_map_key(params, "g10_roll_no"),
       do: :ok

  defp validate_g10_board(student, params, _mode, _cohort?),
    do: validate_g10_board(student, params)

  defp validate_g10_board(_student, params) when not is_map_key(params, "g10_board"), do: :ok

  defp validate_g10_board(student, %{"g10_board" => @cbse_board}) do
    if student.g10_roll_no in [nil, ""] or Regex.match?(~r/^\d{8}$/, student.g10_roll_no) do
      :ok
    else
      {:error,
       error(
         "invalid_g10_roll_for_board",
         "CBSE Grade 10 Roll no must be exactly 8 digits",
         422,
         ["g10_board"]
       )}
    end
  end

  defp validate_g10_board(student, %{"g10_board" => board})
       when is_nil(board) or is_binary(board) do
    canonical_roll = LmsStudentIngestion.normalize_g10_roll(student.g10_roll_no, board)

    if student.g10_roll_no in [nil, ""] or
         (Regex.match?(~r/^[A-Z0-9]{4,10}$/, student.g10_roll_no) and
            canonical_roll == student.g10_roll_no) do
      :ok
    else
      {:error,
       error(
         "invalid_g10_roll_for_board",
         "Grade 10 Roll no must be 4 to 10 characters",
         422,
         ["g10_board"]
       )}
    end
  end

  defp validate_g10_board(_student, _params), do: invalid_g10_board_error()

  defp enrollment_plan(student, params, cohort?) do
    current_grade = current_grade_number(student)

    submitted_grade =
      if Map.has_key?(params, "grade"), do: to_int(params["grade"]), else: current_grade

    submitted_stream = LmsStudentIngestion.normalize_stream(params["stream"] || student.stream)
    grade_changed? = Map.has_key?(params, "grade") and submitted_grade != current_grade

    stream_changed? =
      Map.has_key?(params, "stream") and
        submitted_stream != LmsStudentIngestion.normalize_stream(student.stream)

    needs_enrollment_change? = grade_changed? or stream_changed?

    if needs_enrollment_change? do
      with {:ok, grade} <- fetch_grade(submitted_grade),
           {:ok, batch} <-
             fetch_batch(grade.number, submitted_stream, params["program_id"]),
           {:ok, current_batch} <- current_program_batch(student.user_id, params["program_id"]),
           {:ok, graduating_year} <- maybe_graduating_year(grade.number, params, grade_changed?),
           {:ok, student_id} <-
             maybe_generated_student_id(student, graduating_year, grade_changed?, cohort?) do
        {:ok,
         %{
           grade: grade,
           batch: batch,
           current_batch: current_batch,
           grade_changed?: grade_changed?,
           student_attrs:
             student_attrs_for_plan(grade, graduating_year, student_id, grade_changed?),
           changed_values:
             derived_changed_values(
               student,
               grade,
               current_batch,
               batch,
               graduating_year,
               student_id,
               grade_changed?
             )
         }}
      end
    else
      {:ok, %{student_attrs: %{}, changed_values: %{}}}
    end
  end

  defp fetch_grade(grade_number) do
    case Grades.get_grade_by_number(to_int(grade_number)) do
      nil -> {:error, error("grade_not_found", "Grade not found", 422, ["grade"])}
      grade when grade.number in [11, 12] -> {:ok, grade}
      _grade -> {:error, error("invalid_grade", "Grade must be 11 or 12", 422, ["grade"])}
    end
  end

  defp current_grade_number(%{grade_id: nil}), do: nil

  defp current_grade_number(student) do
    case Grades.get_grade(student.grade_id) do
      nil -> nil
      grade -> grade.number
    end
  end

  defp fetch_batch(grade, stream, program_id) do
    batches = LmsStudentIngestion.matching_batches(grade, stream, to_int(program_id))

    case batches do
      [batch] ->
        case Groups.get_group_by_child_id_and_type(batch.id, "batch") do
          nil ->
            {:error, error("batch_group_not_found", "Batch group not found", 422, ["stream"])}

          _group ->
            {:ok, batch}
        end

      [] ->
        {:error, error("batch_not_found", "No matching batch found", 422, ["grade", "stream"])}

      _ ->
        {:error,
         error("multiple_batches", "Multiple matching batches found", 422, ["grade", "stream"])}
    end
  end

  defp current_program_batch(user_id, program_id) do
    program_id = to_int(program_id)

    batches =
      from(e in EnrollmentRecord,
        join: b in Batch,
        on: b.id == e.group_id,
        where:
          e.user_id == ^user_id and e.group_type == "batch" and e.is_current == true and
            b.program_id == ^program_id,
        select: %{enrollment: e, batch: b}
      )
      |> Repo.all()

    case batches do
      [current] ->
        {:ok, current}

      [] ->
        {:error, error("current_batch_not_found", "Current batch not found", 422, ["stream"])}

      _ ->
        {:error,
         error("multiple_current_batches", "Multiple current batches found", 409, ["stream"])}
    end
  end

  defp generated_student_id(%{g10_roll_no: value}, _graduating_year)
       when value in [nil, ""],
       do: {:ok, nil}

  defp generated_student_id(student, graduating_year) do
    student_id = "#{graduating_year}#{student.g10_roll_no}"

    case Repo.get_by(Student, student_id: student_id) do
      nil ->
        {:ok, student_id}

      %{id: id} when id == student.id ->
        {:ok, student_id}

      _student ->
        {:error,
         error("duplicate_student_id", "Generated Student ID already exists", 409, ["grade"])}
    end
  end

  defp maybe_graduating_year(_grade, _params, false), do: {:ok, nil}

  defp maybe_graduating_year(grade, %{"academic_year" => academic_year}, true)
       when is_binary(academic_year) do
    case Regex.run(~r/^(\d{4})-(\d{4})$/, academic_year) do
      [_, start_year, end_year] ->
        start_year = String.to_integer(start_year)
        end_year = String.to_integer(end_year)

        if end_year == start_year + 1 do
          {:ok, if(grade == 11, do: start_year + 2, else: start_year + 1)}
        else
          {:error,
           error("invalid_academic_year", "Academic year must be YYYY-YYYY", 422, [
             "academic_year"
           ])}
        end

      _ ->
        {:error,
         error("invalid_academic_year", "Academic year must be YYYY-YYYY", 422, ["academic_year"])}
    end
  end

  defp maybe_graduating_year(_grade, _params, true),
    do:
      {:error,
       error("invalid_academic_year", "Academic year must be YYYY-YYYY", 422, ["academic_year"])}

  defp maybe_generated_student_id(student, _graduating_year, true, true),
    do: {:ok, student.student_id}

  defp maybe_generated_student_id(student, graduating_year, true, false),
    do: generated_student_id(student, graduating_year)

  defp maybe_generated_student_id(student, _graduating_year, false, _cohort?),
    do: {:ok, student.student_id}

  defp student_attrs_for_plan(grade, graduating_year, student_id, true) do
    %{
      "grade_id" => grade.id,
      "g12_graduating_year" => graduating_year,
      "student_id" => student_id
    }
  end

  defp student_attrs_for_plan(_grade, _graduating_year, _student_id, false), do: %{}

  defp derived_changed_values(
         student,
         grade,
         current_batch,
         batch,
         graduating_year,
         student_id,
         include_grade_values?
       ) do
    current_grade = current_grade_number(student)

    grade_values =
      if include_grade_values? do
        %{
          "grade" => old_new(current_grade, grade.number),
          "g12_graduating_year" => old_new(student.g12_graduating_year, graduating_year),
          "student_id" => old_new(student.student_id, student_id)
        }
      else
        %{}
      end

    grade_values
    |> Map.put("batch_id", old_new(current_batch.batch.id, batch.id))
    |> Enum.reject(fn {_field, %{"old" => old, "new" => new}} -> old == new end)
    |> Map.new()
  end

  defp changed_values(user, student, params, plan, cohort?) do
    values =
      params
      |> Map.take(@user_fields)
      |> Enum.map(fn {field, new} ->
        old = Map.get(user, String.to_existing_atom(field))
        {field, old_new(audit_value(field, old), audit_value(field, new))}
      end)
      |> Kernel.++(
        params
        |> Map.take(@student_fields)
        |> Enum.map(fn {field, new} ->
          old = Map.get(student, String.to_existing_atom(field))
          {field, old_new(audit_value(field, old), audit_value(field, new))}
        end)
      )
      |> Enum.reject(fn {_field, %{"old" => old, "new" => new}} -> old == new end)
      |> Map.new()
      |> Map.merge(plan.changed_values)
      |> maybe_add_phone_student_id_change(student, params, cohort?)

    {:ok, values}
  end

  defp maybe_add_phone_student_id_change(values, _student, _params, false), do: values

  defp maybe_add_phone_student_id_change(values, student, %{"phone" => phone}, true) do
    if student.student_id == phone,
      do: values,
      else: Map.put(values, "student_id", old_new(student.student_id, phone))
  end

  defp maybe_add_phone_student_id_change(values, _student, _params, true), do: values

  defp old_new(old, new), do: %{"old" => old, "new" => new}

  defp update_user(user, params) do
    attrs = Map.take(params, @user_fields)

    result =
      if attrs == %{} do
        {:ok, user}
      else
        user |> User.changeset(attrs) |> Repo.update()
      end

    case result do
      {:ok, user} ->
        {:ok, user}

      {:error, _changeset} ->
        {:error, error("invalid_user_fields", "User fields are invalid", 422)}
    end
  end

  defp update_student(student, params, plan, cohort?) do
    attrs =
      params
      |> Map.take(@student_fields)
      |> Map.merge(plan.student_attrs)
      |> Map.merge(phone_student_attrs(params, cohort?))

    case attrs |> empty_to_ok(student, &Users.update_student/2) do
      {:ok, student} ->
        {:ok, student}

      {:error, _changeset} ->
        {:error, error("invalid_student_fields", "Student fields are invalid", 422)}
    end
  end

  defp phone_student_attrs(%{"phone" => phone}, true), do: %{"student_id" => phone}
  defp phone_student_attrs(_params, _cohort?), do: %{}

  defp empty_to_ok(attrs, schema, update) do
    if attrs == %{}, do: {:ok, schema}, else: update.(schema, attrs)
  end

  defp replace_enrollments(_user_id, plan, _params) when not is_map_key(plan, :batch),
    do: {:ok, :unchanged}

  defp replace_enrollments(
         user_id,
         %{grade: grade, batch: batch, current_batch: current_batch} = plan,
         params
       ) do
    with {:ok, _grade} <- maybe_replace_grade(user_id, grade, params, plan.grade_changed?),
         {:ok, _batch} <- replace_batch_enrollment(user_id, current_batch, batch, params) do
      {:ok, :replaced}
    end
  end

  defp maybe_replace_grade(_user_id, _grade, _params, false), do: {:ok, :unchanged}

  defp maybe_replace_grade(user_id, grade, params, true) do
    from(e in EnrollmentRecord,
      where: e.user_id == ^user_id and e.group_type == "grade" and e.is_current == true,
      update: [set: [is_current: false, end_date: ^params["start_date"]]]
    )
    |> Repo.update_all([])

    insert_enrollment(user_id, "grade", grade.id, params)
  end

  defp replace_batch_enrollment(
         _user_id,
         %{batch: %{id: batch_id}},
         %{id: batch_id},
         _params
       ),
       do: {:ok, :unchanged}

  defp replace_batch_enrollment(user_id, current, batch, params) do
    from(e in EnrollmentRecord,
      where: e.id == ^current.enrollment.id,
      update: [set: [is_current: false, end_date: ^params["start_date"]]]
    )
    |> Repo.update_all([])

    insert_enrollment(user_id, "batch", batch.id, params)
  end

  defp insert_enrollment(user_id, group_type, group_id, params) do
    with {:ok, enrollment} <-
           %EnrollmentRecord{}
           |> EnrollmentRecord.changeset(%{
             "user_id" => user_id,
             "group_id" => group_id,
             "group_type" => group_type,
             "academic_year" => params["academic_year"],
             "start_date" => params["start_date"],
             "is_current" => true
           })
           |> Repo.insert(),
         {:ok, _group_user} <- replace_group_user(user_id, group_type, group_id) do
      {:ok, enrollment}
    else
      {:error, _reason} ->
        {:error, error("enrollment_update_failed", "Enrollment update failed", 422, [group_type])}
    end
  end

  defp replace_group_user(user_id, "batch", child_id) do
    new_group = Groups.get_group_by_child_id_and_type(child_id, "batch")
    new_batch = Repo.get(Batch, child_id)

    if is_nil(new_group) or is_nil(new_batch) do
      {:error, :missing_group}
    else
      old_group_users =
        from(gu in GroupUser,
          join: g in assoc(gu, :group),
          join: b in Batch,
          on: b.id == g.child_id,
          where:
            gu.user_id == ^user_id and g.type == "batch" and
              b.program_id == ^new_batch.program_id
        )
        |> Repo.all()

      replace_existing_group_user(old_group_users, user_id, new_group.id)
    end
  end

  defp replace_group_user(user_id, group_type, child_id) do
    new_group = Groups.get_group_by_child_id_and_type(child_id, group_type)

    if is_nil(new_group) do
      {:error, :missing_group}
    else
      old_group_users =
        from(gu in GroupUser,
          join: g in assoc(gu, :group),
          where: gu.user_id == ^user_id and g.type == ^group_type
        )
        |> Repo.all()

      replace_existing_group_user(old_group_users, user_id, new_group.id)
    end
  end

  defp replace_existing_group_user([], user_id, new_group_id),
    do: GroupUsers.create_group_user(%{user_id: user_id, group_id: new_group_id})

  defp replace_existing_group_user(old_group_users, _user_id, new_group_id) do
    # Self-heal legacy duplicates instead of erroring: keep one row (preferring one
    # already pointing at the target), repoint it, and delete the rest. Callers scope
    # `old_group_users` (batch by program, other types by type), so collapsing the
    # list to a single row is safe and unblocks grade/stream edits for students who
    # still carry duplicate batch memberships.
    {keep, drop} =
      case Enum.split_with(old_group_users, &(&1.group_id == new_group_id)) do
        {[match | extra], others} -> {match, extra ++ others}
        {[], [first | rest]} -> {first, rest}
      end

    Enum.each(drop, &GroupUsers.delete_group_user/1)

    if keep.group_id == new_group_id do
      {:ok, keep}
    else
      GroupUsers.update_group_user(keep, %{group_id: new_group_id})
    end
  end

  defp maybe_insert_audit(_user, _student, _school, _params, changed_values)
       when map_size(changed_values) == 0,
       do: {:ok, nil}

  defp maybe_insert_audit(user, student, school, params, changed_values) do
    case insert_audit(user, student, school, params, changed_values) do
      {:ok, audit} -> {:ok, audit.id}
      other -> other
    end
  end

  defp insert_audit(user, student, school, params, changed_values) do
    result =
      %LmsStudentWriteAudit{}
      |> LmsStudentWriteAudit.changeset(%{
        action: @action,
        actor_user_id: get_in(params, ["actor", "user_id"]),
        actor_email: get_in(params, ["actor", "email"]),
        actor_login_type: get_in(params, ["actor", "login_type"]),
        actor_role: get_in(params, ["actor", "role"]),
        school_code: school.code,
        school_udise_code: school.udise_code,
        program_id: to_int(params["program_id"]),
        row_counts: %{},
        affected_identifiers: %{
          "student_pk_id" => student.id,
          "user_id" => user.id,
          "student_id" => student.student_id,
          "pen_number" => student.pen_number,
          "apaar_id" => student.apaar_id,
          "g10_roll_no" => student.g10_roll_no
        },
        created_values: %{},
        changed_values: changed_values
      })
      |> Repo.insert()

    case result do
      {:ok, audit} -> {:ok, audit}
      {:error, _changeset} -> {:error, error("audit_update_failed", "Audit update failed", 422)}
    end
  end

  defp error(code, message, status, fields \\ []) do
    %{"code" => code, "message" => message, "status" => status, "fields" => fields}
  end

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp to_int(_value), do: nil

  defp audit_value("last_name", ""), do: nil
  defp audit_value("stream", value), do: LmsStudentIngestion.normalize_stream(value)

  # Mirror what Student.changeset stores (trimmed, blank as nil, upper case), so an
  # unchanged or differently-cased size is not audited as a change.
  defp audit_value(field, value)
       when field in ~w(tshirt_size track_pant_size) and is_binary(value) do
    case String.trim(value) do
      "" -> nil
      size -> String.upcase(size)
    end
  end

  defp audit_value(_field, value), do: value

  # An emptied optional detail is a cleared one, stored as NULL.
  defp blank_to_nil(params) do
    Enum.reduce(@blankable_fields, params, fn field, acc ->
      case Map.fetch(acc, field) do
        {:ok, value} when is_binary(value) ->
          trimmed = String.trim(value)
          Map.put(acc, field, if(trimmed == "", do: nil, else: trimmed))

        _ ->
          acc
      end
    end)
  end

  defp normalize_g10_percentages(params) do
    Enum.reduce(@g10_percentage_fields, params, fn field, acc ->
      case Map.fetch(acc, field) do
        {:ok, value} ->
          case LmsStudentIngestion.parse_g10_percentage(value) do
            {:ok, normalized} -> Map.put(acc, field, normalized)
            :error -> acc
          end

        :error ->
          acc
      end
    end)
  end

  defp normalize_params(params) do
    params
    |> blank_to_nil()
    |> normalize_g10_percentages()
    |> then(fn
      %{"gender" => "Others"} = params -> Map.put(params, "gender", "Other")
      params -> params
    end)
    |> then(fn
      %{"g10_board" => "Others"} = params -> Map.put(params, "g10_board", nil)
      params -> params
    end)
    |> then(fn
      %{"date_of_birth" => value} = params ->
        Map.put(
          params,
          "date_of_birth",
          LmsStudentIngestion.normalize_date_of_birth(value)
        )

      params ->
        params
    end)
    |> then(fn
      %{"stream" => value} = params ->
        Map.put(params, "stream", LmsStudentIngestion.normalize_stream(value))

      params ->
        params
    end)
  end
end
