defmodule Dbservice.LmsStudentIngestion do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Dbservice.Batches.Batch
  alias Dbservice.DataImport.StudentEnrollment
  alias Dbservice.EnrollmentRecords.EnrollmentRecord
  alias Dbservice.G10Boards
  alias Dbservice.Grades.Grade
  alias Dbservice.Grades
  alias Dbservice.Groups
  alias Dbservice.Groups.AuthGroup
  alias Dbservice.Groups.Group
  alias Dbservice.Groups.GroupUser
  alias Dbservice.LmsStudentRegistrationMode
  alias Dbservice.LmsStudentWriteAudit
  alias Dbservice.Programs.Program
  alias Dbservice.Repo
  alias Dbservice.Schools.School
  alias Dbservice.Schools
  alias Dbservice.Users.Student
  alias Dbservice.Users.User
  alias Dbservice.Utils.Util

  @action "student_bulk_create"
  @auth_group "EnableStudents"
  @cbse_board "CBSE"
  @nvs_program_id 64
  @row_concurrency 8
  @duplicate_identifier_labels %{
    "pen_number" => "PEN Number",
    "g10_roll_no" => "Grade 10 Roll no",
    "student_id" => "Generated Student ID"
  }
  @phone_allowed_row_keys ~w(
    row_number
    grade
    student_name
    date_of_birth
    gender
    category
    physically_handicapped
    g10_board
    percentage_in_grade_10_math
    percentage_in_grade_10_science
    board_stream
    stream
    father_name
    phone
    annual_family_income
    student_id
    tshirt_size
    track_pant_size
  )
  @phone_restricted_row_keys ~w(pen_number g10_roll_no)
  @g10_percentage_fields ~w(percentage_in_grade_10_math percentage_in_grade_10_science)
  @g10_percentage_labels %{
    "percentage_in_grade_10_math" => "Maths",
    "percentage_in_grade_10_science" => "Science"
  }
  # Mirrors the student_tshirt_size_check / student_track_pant_size_check constraints. A
  # blank size is "not collected yet", so only a present-but-unsupported value is rejected.
  @uniform_size_fields ~w(tshirt_size track_pant_size)
  @uniform_size_labels %{
    "tshirt_size" => "T-shirt Size",
    "track_pant_size" => "Track Pant Size"
  }
  @empty_totals %{
    "created" => 0,
    "duplicate_in_file" => 0,
    "already_exists" => 0,
    "rejected" => 0
  }

  def bulk_create(params) do
    case LmsStudentRegistrationMode.validate(params) do
      :ok -> do_bulk_create(params)
      {:error, error} -> {:error, :registration_mode_mismatch, error}
    end
  end

  defp do_bulk_create(params) do
    case LmsStudentRegistrationMode.active_mode() do
      "phone" -> do_phone_bulk_create(params)
      _approved -> do_approved_bulk_create(params)
    end
  end

  defp do_approved_bulk_create(%{"rows" => rows} = params) when is_list(rows) do
    school = get_school(params)
    program_id = params["program_id"]

    classified =
      rows
      |> Enum.map(&normalize_row(&1, params["academic_year"]))
      |> classify_rows()

    run_bulk_tasks(classified, params, school, program_id, &process_row/4)
  end

  defp do_approved_bulk_create(_params),
    do: {:error, :bad_request, %{"error" => "rows must be a list"}}

  defp do_phone_bulk_create(%{"rows" => rows} = params) when is_list(rows) do
    classified =
      rows
      |> Enum.map(&normalize_phone_row(&1, params["academic_year"]))
      |> classify_phone_rows()

    school = get_school(params)
    program_id = params["program_id"]

    run_bulk_tasks(classified, params, school, program_id, &process_phone_row/4)
  end

  defp do_phone_bulk_create(_params),
    do: {:error, :bad_request, %{"error" => "rows must be a list"}}

  defp run_bulk_tasks(classified, params, school, program_id, processor) do
    results_with_audits =
      classified
      |> Task.async_stream(
        &process_safely(&1, params, school, program_id, processor),
        max_concurrency: @row_concurrency,
        ordered: true,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, result} -> result end)

    results = Enum.map(results_with_audits, &elem(&1, 0))
    final_totals = totals(results)
    audit_ids = results_with_audits |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1)
    update_audit_counts(audit_ids, final_totals)

    {:ok,
     %{
       "upload_id" => get_in(params, ["upload", "id"]),
       "totals" => final_totals,
       "results" => results
     }}
  end

  defp classify_rows(rows) do
    duplicate_keys =
      rows
      |> Enum.flat_map(&identifier_keys/1)
      |> Enum.frequencies()
      |> Enum.filter(fn {_key, count} -> count > 1 end)
      |> Enum.map(&elem(&1, 0))
      |> MapSet.new()

    Enum.map(rows, fn row ->
      identifiers = identifier_keys(row)

      duplicate_identifiers =
        row
        |> identifiers()
        |> Enum.filter(fn {key, value} ->
          MapSet.member?(duplicate_keys, "#{key}:#{value}")
        end)
        |> Enum.map(fn {key, _value} -> Map.fetch!(@duplicate_identifier_labels, key) end)

      cond do
        identifiers == [] ->
          {:skip, rejected(row, ["PEN Number or Grade 10 Roll no is required"])}

        duplicate_identifiers != [] ->
          {:skip, duplicate_in_file(row, duplicate_identifiers)}

        true ->
          {:process, row}
      end
    end)
  end

  defp classify_phone_rows(rows) do
    duplicate_phones =
      rows
      |> Enum.map(&get_in(&1, ["normalized", "phone"]))
      |> Enum.filter(&valid_phone_mode_value?/1)
      |> Enum.frequencies()
      |> Enum.filter(fn {_phone, count} -> count > 1 end)
      |> Enum.map(&elem(&1, 0))
      |> MapSet.new()

    Enum.map(rows, fn row ->
      phone = get_in(row, ["normalized", "phone"])

      cond do
        phone_mode_restricted_keys(row) != [] ->
          {:skip,
           rejected(
             row,
             [
               "Restricted fields are not allowed in phone mode: " <>
                 Enum.join(phone_mode_restricted_keys(row), ", ")
             ]
           )}

        phone_mode_unknown_keys(row) != [] ->
          {:skip,
           rejected(
             row,
             [
               "Unknown fields are not allowed in phone mode: " <>
                 Enum.join(phone_mode_unknown_keys(row), ", ")
             ]
           )}

        MapSet.member?(duplicate_phones, phone) ->
          {:skip, duplicate_in_file(row, ["Phone"])}

        true ->
          {:process, row}
      end
    end)
  end

  defp process_safely(classified, params, school, program_id, processor) do
    try do
      processor.(classified, params, school, program_id)
    rescue
      _error -> row_processing_failed(classified)
    catch
      _kind, _reason -> row_processing_failed(classified)
    end
  end

  defp process_phone_row({:skip, result}, _params, _school, _program_id), do: {result, nil}

  defp process_phone_row({:process, row}, params, school, program_id) do
    case classify_phone_row(row, school, program_id) do
      {:create, row} -> create_row(params, school, row)
      {:skip, result} -> {result, nil}
    end
  end

  defp classify_phone_row(row, nil, _program_id), do: {:skip, rejected(row, ["School not found"])}

  defp classify_phone_row(row, school, program_id) do
    with :ok <- validate_phone_value(row),
         :ok <- validate_phone_student_id_match(row),
         :ok <- validate_school(row, school, program_id),
         :ok <- validate_grade(row),
         :ok <- validate_academic_year(row),
         :ok <- validate_batch(row, program_id),
         :ok <- validate_phone_g10_board(row),
         :ok <- validate_g10_percentages(row),
         :ok <- validate_uniform_sizes(row),
         :ok <- validate_phone_profile(row),
         {:ok, _existing} <- validate_phone_identifier_match(row, school) do
      {:create, row}
    else
      {:already_exists, existing} -> {:skip, already_exists_phone(row, existing)}
      {:other_school, existing} -> {:skip, rejected_phone_match(row, existing)}
      {:error, message} -> {:skip, rejected(row, [message])}
    end
  end

  defp normalize_phone_row(row, academic_year) when is_map(row) do
    grade = to_int(row["grade"])
    phone = normalize_phone(row["phone"])
    student_name = normalize_name(row["student_name"])
    gender = normalize_gender(row["gender"])
    date_of_birth = normalize_date_of_birth(row["date_of_birth"])
    g10_board = normalize_g10_board(row["g10_board"])
    percentage_in_grade_10_math = normalize_g10_percentage(row["percentage_in_grade_10_math"])

    percentage_in_grade_10_science =
      normalize_g10_percentage(row["percentage_in_grade_10_science"])

    stream = normalize_stream(row["stream"])
    graduating_year = g12_graduating_year(grade, academic_year)

    row
    |> Map.take(@phone_allowed_row_keys)
    |> Map.put("row_number", row["row_number"])
    |> Map.put("phone_mode_restricted_keys", phone_mode_restricted_keys(row))
    |> Map.put("phone_mode_unknown_keys", phone_mode_unknown_keys(row))
    |> Map.put("phone_mode_submitted_student_id", row["student_id"])
    |> Map.put("normalized", %{
      "student_name" => student_name,
      "date_of_birth" => date_of_birth,
      "gender" => gender,
      "category" => row["category"],
      "physically_handicapped" => row["physically_handicapped"],
      "g10_board" => g10_board,
      "percentage_in_grade_10_math" => percentage_in_grade_10_math,
      "percentage_in_grade_10_science" => percentage_in_grade_10_science,
      "board_stream" => row["board_stream"],
      "stream" => stream,
      "father_name" => normalize_name(row["father_name"]),
      "phone" => phone,
      "student_id" => phone,
      "g12_graduating_year" => graduating_year
    })
    |> Map.put("generated_student_id", phone)
    |> Map.put("registration_mode", "phone")
    |> Map.put("user", %{
      "first_name" => student_name,
      "date_of_birth" => date_of_birth,
      "gender" => gender,
      "phone" => phone,
      "role" => "student"
    })
    |> Map.put("student", %{
      "student_id" => phone,
      "category" => row["category"],
      "physically_handicapped" => row["physically_handicapped"],
      "g10_board" => g10_board,
      "percentage_in_grade_10_math" => percentage_in_grade_10_math,
      "percentage_in_grade_10_science" => percentage_in_grade_10_science,
      "board_stream" => row["board_stream"],
      "stream" => stream,
      "father_name" => normalize_name(row["father_name"]),
      "annual_family_income" => row["annual_family_income"],
      "g12_graduating_year" => graduating_year,
      "tshirt_size" => row["tshirt_size"],
      "track_pant_size" => row["track_pant_size"],
      "status" => "enrolled"
    })
  end

  defp normalize_phone_row(_row, _academic_year) do
    %{
      "row_number" => nil,
      "normalized" => %{},
      "generated_student_id" => nil,
      "phone_mode_restricted_keys" => [],
      "phone_mode_unknown_keys" => ["row"],
      "phone_mode_submitted_student_id" => nil,
      "registration_mode" => "phone",
      "user" => %{},
      "student" => %{}
    }
  end

  defp phone_mode_restricted_keys(%{"phone_mode_restricted_keys" => keys}) when is_list(keys),
    do: keys

  defp phone_mode_restricted_keys(row) when is_map(row) do
    row
    |> Map.keys()
    |> Enum.filter(&(&1 in @phone_restricted_row_keys))
    |> Enum.sort()
  end

  defp phone_mode_restricted_keys(_row), do: []

  defp phone_mode_unknown_keys(%{"phone_mode_unknown_keys" => keys}) when is_list(keys),
    do: keys

  defp phone_mode_unknown_keys(row) when is_map(row) do
    row
    |> Map.keys()
    |> Enum.reject(&(&1 in @phone_allowed_row_keys or &1 in @phone_restricted_row_keys))
    |> Enum.sort()
  end

  defp phone_mode_unknown_keys(_row), do: ["row"]

  def normalize_phone(value) when is_binary(value), do: String.trim(value)
  def normalize_phone(_value), do: nil

  def valid_phone_mode_value?(value) when is_binary(value),
    do: Regex.match?(~r/^[6-9][0-9]{9}$/, value)

  def valid_phone_mode_value?(_value), do: false

  @doc false
  def phone_student_match(phone, requested_school_code, excluded_student_id \\ nil) do
    case find_phone_student(phone, excluded_student_id) do
      nil ->
        :none

      existing ->
        {:match, phone_existing_match(existing, requested_school_code)}
    end
  end

  defp validate_phone_value(row) do
    if valid_phone_mode_value?(get_in(row, ["normalized", "phone"])),
      do: :ok,
      else: {:error, "Parents Phone Number must be exactly 10 digits and start with 6-9"}
  end

  defp validate_phone_student_id_match(row) do
    submitted_student_id = row["phone_mode_submitted_student_id"]
    phone = get_in(row, ["normalized", "phone"])

    cond do
      submitted_student_id in [nil, ""] -> :ok
      submitted_student_id == phone -> :ok
      true -> {:error, "Student ID must match the normalized phone number"}
    end
  end

  defp validate_phone_g10_board(row) do
    case row["g10_board"] do
      board when is_binary(board) ->
        if valid_g10_board?(String.trim(board)),
          do: :ok,
          else: {:error, "Grade 10 Board must be one of the listed boards"}

      _ ->
        {:error, "Grade 10 Board must be one of the listed boards"}
    end
  end

  defp validate_phone_profile(row) do
    with :ok <- validate_category_pair(row),
         :ok <- validate_gender(row) do
      validate_date_of_birth(row)
    end
  end

  defp validate_phone_identifier_match(row, school) do
    phone = get_in(row, ["normalized", "phone"])

    case phone_student_match(phone, school.code) do
      :none ->
        {:ok, nil}

      {:match, existing_match} ->
        if existing_match["school_code"] == school.code,
          do: {:already_exists, existing_match},
          else: {:other_school, existing_match}
    end
  end

  defp find_phone_student(phone, excluded_student_id) do
    from(s in Student,
      join: gu in GroupUser,
      on: gu.user_id == s.user_id,
      join: g in Group,
      on: g.id == gu.group_id and g.type == "auth_group",
      join: ag in AuthGroup,
      on: ag.id == g.child_id and ag.name == ^@auth_group,
      left_join: e in EnrollmentRecord,
      on:
        e.user_id == s.user_id and e.is_current == true and
          e.group_type in ["school", "batch"],
      where: s.student_id == ^phone,
      group_by: s.id,
      order_by: [desc: count(e.id), desc: s.id],
      select: s.id
    )
    |> Repo.all()
    |> Enum.reject(&(&1 == excluded_student_id))
    |> List.first()
    |> case do
      nil -> nil
      student_id -> Repo.get!(Student, student_id)
    end
  end

  defp phone_existing_match(existing, requested_school_code) do
    school = existing_school(existing.user_id, requested_school_code)
    grade = optional_get(Grade, existing.grade_id)
    batch = phone_existing_batch(existing.user_id)

    %{
      "school_code" => optional_field(school, :code),
      "school_name" => optional_field(school, :name),
      "udise_code" => optional_field(school, :udise_code),
      "district" => optional_field(school, :district),
      "state" => optional_field(school, :state),
      "grade" => optional_field(grade, :number),
      "program" => optional_field(batch, :program),
      "stream" => optional_field(batch, :stream) || existing.stream
    }
  end

  defp phone_existing_batch(user_id) do
    from(e in EnrollmentRecord,
      join: b in Batch,
      on: b.id == e.group_id,
      join: p in Program,
      on: p.id == b.program_id,
      where: e.user_id == ^user_id and e.group_type == "batch",
      order_by: [
        desc: e.is_current,
        desc: fragment("? = ?", p.id, ^@nvs_program_id),
        desc: e.inserted_at,
        desc: e.id
      ],
      select: %{
        program: p.name,
        stream: fragment("?->>'stream'", b.metadata)
      },
      limit: 1
    )
    |> Repo.one()
  end

  defp already_exists_phone(row, existing_match) do
    row
    |> result("already_exists")
    |> Map.put("existing_match", existing_match)
  end

  defp rejected_phone_match(row, existing_match) do
    row
    |> rejected(["Phone is already registered in another school"])
    |> Map.put("existing_match", existing_match)
  end

  defp process_row({:skip, result}, _params, _school, _program_id), do: {result, nil}

  defp process_row({:process, row}, params, school, program_id) do
    case classify_row(row, school, program_id) do
      {:create, row} -> create_row(params, school, row)
      {:skip, result} -> {result, nil}
    end
  end

  defp row_processing_failed({:process, row}) do
    {rejected(row, ["Student could not be created. Please contact the admin"]), nil}
  end

  defp row_processing_failed({:skip, result}), do: {result, nil}

  defp classify_row(row, nil, _program_id), do: {:skip, rejected(row, ["School not found"])}

  defp classify_row(row, school, program_id) do
    with :ok <- validate_school(row, school, program_id),
         :ok <- validate_grade(row),
         :ok <- validate_academic_year(row),
         :ok <- validate_batch(row, program_id),
         :ok <- validate_pen(row),
         :ok <- validate_g10_board(row),
         :ok <- validate_g10_roll(row),
         :ok <- validate_g10_percentages(row),
         :ok <- validate_uniform_sizes(row),
         :ok <- validate_profile(row),
         :ok <- validate_identifier_match(row) do
      {:create, row}
    else
      {:already_exists, existing} -> {:skip, already_exists(row, existing, school.code)}
      {:error, message} -> {:skip, rejected(row, [message])}
    end
  end

  defp create_row(params, school, row) do
    with {:ok, grade} <- fetch_grade(row),
         {:ok, batch} <- fetch_batch(row, params["program_id"]) do
      enrollment_params = %{
        "auth_group" => @auth_group,
        "school_code" => school.code,
        "batch_id" => batch.batch_id,
        "grade_id" => grade.id,
        "academic_year" => params["academic_year"],
        "start_date" => params["start_date"]
      }

      student_attrs =
        row["student"]
        |> Map.put("grade_id", grade.id)

      Multi.new()
      |> Multi.insert(:user, user_changeset(row["user"]))
      |> Multi.insert(:student, fn %{user: user} ->
        Student.changeset(%Student{}, Map.put(student_attrs, "user_id", user.id))
      end)
      |> Multi.run(:enrollments, fn _repo, %{user: user} ->
        StudentEnrollment.create_enrollments(user, enrollment_params)
      end)
      |> Multi.run(:status_enrollment, fn _repo, %{user: user} ->
        Dbservice.EnrollmentRecords.create_status_enrollment(
          user.id,
          "enrolled",
          params["start_date"],
          params["academic_year"],
          NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
        )
      end)
      |> Multi.insert(:audit, fn %{
                                   user: user,
                                   student: student,
                                   status_enrollment: status_enrollment
                                 } ->
        LmsStudentWriteAudit.changeset(%LmsStudentWriteAudit{}, %{
          action: @action,
          actor_user_id: get_in(params, ["actor", "user_id"]),
          actor_email: get_in(params, ["actor", "email"]),
          actor_login_type: get_in(params, ["actor", "login_type"]),
          actor_role: get_in(params, ["actor", "role"]),
          school_code: school.code,
          school_udise_code: school.udise_code,
          program_id: params["program_id"],
          upload_id: get_in(params, ["upload", "id"]),
          upload_filename: get_in(params, ["upload", "filename"]),
          row_number: row["row_number"],
          row_counts: @empty_totals,
          affected_identifiers: audit_identifiers_for_row(row, user, student),
          created_values:
            row["user"]
            |> Map.merge(row["student"])
            |> Map.merge(audit_identifiers_for_row(row, user, student))
            |> Map.merge(%{
              "status_enrollment_id" => status_enrollment.id,
              "school_id" => school.id,
              "grade_id" => grade.id,
              "batch_id" => batch.batch_id,
              "batch_pk_id" => batch.id
            })
        })
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{user: user, student: student, audit: audit}} ->
          result =
            row
            |> result("created")
            |> Map.merge(%{
              "student_pk_id" => student.id,
              "user_id" => user.id,
              "student_id" => student.student_id,
              "pen_number" => student.pen_number,
              "apaar_id" => student.apaar_id,
              "batch_id" => batch.batch_id,
              "batch_pk_id" => batch.id,
              "audit_id" => audit.id
            })

          {result, audit.id}

        {:error, :student, _changeset, _changes} ->
          result =
            case existing_student(row) do
              nil -> rejected(row, ["Student could not be created. Please contact the admin"])
              existing -> already_exists(row, existing, school.code)
            end

          {result, nil}

        {:error, _step, _reason, _changes} ->
          {rejected(row, ["Student could not be created. Please contact the admin"]), nil}
      end
    else
      {:error, message} -> {rejected(row, [message]), nil}
    end
  end

  defp normalize_row(row, academic_year) do
    grade = to_int(row["grade"])
    pen_number = trim_blank_to_nil(row["pen_number"])
    g10_board = normalize_g10_board(row["g10_board"])
    g10_roll_no = normalize_g10_roll(row["g10_roll_no"], g10_board)
    percentage_in_grade_10_math = normalize_g10_percentage(row["percentage_in_grade_10_math"])

    percentage_in_grade_10_science =
      normalize_g10_percentage(row["percentage_in_grade_10_science"])

    graduating_year = g12_graduating_year(grade, academic_year)
    student_id = generated_student_id(graduating_year, g10_roll_no)
    student_name = normalize_name(row["student_name"])
    gender = normalize_gender(row["gender"])
    date_of_birth = normalize_date_of_birth(row["date_of_birth"])

    row
    |> Map.put("row_number", row["row_number"])
    |> Map.put("normalized", %{
      "student_name" => student_name,
      "pen_number" => pen_number,
      "g10_roll_no" => g10_roll_no,
      "student_id" => student_id,
      "g10_board" => g10_board,
      "percentage_in_grade_10_math" => percentage_in_grade_10_math,
      "percentage_in_grade_10_science" => percentage_in_grade_10_science,
      "gender" => gender,
      "date_of_birth" => date_of_birth,
      "category" => row["category"],
      "physically_handicapped" => row["physically_handicapped"],
      "stream" => normalize_stream(row["stream"]),
      "g12_graduating_year" => graduating_year
    })
    |> Map.put("generated_student_id", student_id)
    |> Map.put("user", %{
      "first_name" => student_name,
      "date_of_birth" => date_of_birth,
      "gender" => gender,
      "phone" => row["phone"],
      "role" => "student"
    })
    |> Map.put("student", %{
      "student_id" => student_id,
      "pen_number" => pen_number,
      "category" => row["category"],
      "physically_handicapped" => row["physically_handicapped"],
      "g10_board" => g10_board,
      "g10_roll_no" => blank_to_nil(g10_roll_no),
      "percentage_in_grade_10_math" => percentage_in_grade_10_math,
      "percentage_in_grade_10_science" => percentage_in_grade_10_science,
      "board_stream" => row["board_stream"],
      "stream" => normalize_stream(row["stream"]),
      "father_name" => normalize_name(row["father_name"]),
      "annual_family_income" => row["annual_family_income"],
      "g12_graduating_year" => graduating_year,
      "tshirt_size" => row["tshirt_size"],
      "track_pant_size" => row["track_pant_size"],
      "status" => "enrolled"
    })
  end

  defp user_changeset(attrs), do: User.changeset(%User{}, attrs)

  def normalize_g10_roll(value, @cbse_board) when is_binary(value), do: String.trim(value)

  def normalize_g10_roll(value, _board) when is_binary(value) do
    value
    |> String.replace(~r/[^A-Za-z0-9]/, "")
    |> String.upcase()
    |> String.trim_leading("0")
  end

  def normalize_g10_roll(_value, _board), do: nil

  def normalize_g10_board(value) when is_binary(value) do
    case String.trim(value) do
      "CBSE" -> @cbse_board
      "Others" -> nil
      "" -> nil
      board -> board
    end
  end

  def normalize_g10_board(value), do: value

  defp normalize_name(value) when is_binary(value) do
    value
    |> String.replace(".", "")
    |> String.split()
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp normalize_name(_value), do: nil

  defp generated_student_id(_graduating_year, value) when value in [nil, ""], do: nil
  defp generated_student_id(year, roll) when is_integer(year), do: "#{year}#{roll}"
  defp generated_student_id(_graduating_year, roll), do: roll

  defp g12_graduating_year(grade, academic_year) when grade in [11, 12] do
    case Regex.run(~r/^(\d{4})-(\d{4})$/, to_string(academic_year)) do
      [_, start_year, end_year] ->
        start_year = String.to_integer(start_year)
        end_year = String.to_integer(end_year)
        if end_year == start_year + 1, do: end_year + (12 - grade), else: nil

      _ ->
        nil
    end
  end

  defp g12_graduating_year(_grade, _academic_year), do: nil

  defp validate_school(_row, _school, program_id) do
    if current_nvs_program?(to_int(program_id)) do
      :ok
    else
      {:error, "Program must be a current NVS program"}
    end
  end

  def current_nvs_program?(nil), do: false

  def current_nvs_program?(program_id) do
    from(p in Program,
      where: p.id == ^program_id and p.id == @nvs_program_id and p.is_current == true
    )
    |> Repo.exists?()
  end

  defp validate_grade(row) do
    case to_int(row["grade"]) do
      grade when grade in [11, 12] -> :ok
      _ -> {:error, "Grade must be 11 or 12"}
    end
  end

  defp validate_academic_year(row) do
    if is_integer(get_in(row, ["student", "g12_graduating_year"])),
      do: :ok,
      else: {:error, "Academic year must be YYYY-YYYY"}
  end

  defp validate_batch(row, program_id) do
    case fetch_batch(row, program_id) do
      {:ok, _batch} -> :ok
      error -> error
    end
  end

  defp validate_g10_roll(row) do
    g10_roll_no = get_in(row, ["student", "g10_roll_no"])
    supplied_roll = row["g10_roll_no"]

    if supplied_roll in [nil, ""] or
         (is_binary(supplied_roll) and String.trim(supplied_roll) == "") do
      :ok
    else
      validate_nonblank_g10_roll(g10_roll_no, get_in(row, ["student", "g10_board"]))
    end
  end

  defp validate_nonblank_g10_roll(g10_roll_no, g10_board) do
    cond do
      g10_board == @cbse_board and is_binary(g10_roll_no) and
          Regex.match?(~r/^[1-9]\d{7}$/, g10_roll_no) ->
        :ok

      g10_board == @cbse_board ->
        {:error, "CBSE Grade 10 Roll no must be exactly 8 digits and cannot start with zero"}

      is_binary(g10_roll_no) and Regex.match?(~r/^[A-Z0-9]{4,10}$/, g10_roll_no) ->
        :ok

      true ->
        {:error, "Grade 10 Roll no must be 4 to 10 characters"}
    end
  end

  defp validate_g10_board(row) do
    board =
      if is_binary(row["g10_board"]), do: String.trim(row["g10_board"]), else: row["g10_board"]

    roll = get_in(row, ["student", "g10_roll_no"])

    if valid_g10_board?(board) or (roll in [nil, ""] and board in [nil, ""]),
      do: :ok,
      else: {:error, "Grade 10 Board must be one of the listed boards"}
  end

  @doc false
  def g10_percentage_fields, do: @g10_percentage_fields

  @doc false
  def valid_g10_board?("Others"), do: true
  def valid_g10_board?(board) when is_binary(board), do: G10Boards.active_code?(board)
  def valid_g10_board?(_board), do: false

  defp validate_g10_percentages(row) do
    Enum.reduce_while(@g10_percentage_fields, :ok, fn field, _acc ->
      case parse_optional_g10_percentage(row[field]) do
        {:ok, _normalized} -> {:cont, :ok}
        :error -> {:halt, {:error, g10_percentage_error_message(field)}}
      end
    end)
  end

  @doc false
  def g10_percentage_error_message(field) do
    "Grade 10 % in #{@g10_percentage_labels[field]} must be a whole number from 0 to 100"
  end

  @doc false
  def parse_g10_percentage(value) when is_integer(value) and value >= 0 and value <= 100 do
    {:ok, Integer.to_string(value)}
  end

  def parse_g10_percentage(value) when is_binary(value) do
    trimmed = String.trim(value)

    if Regex.match?(~r/\A[0-9]+\z/, trimmed) do
      int = String.to_integer(trimmed)
      if int <= 100, do: {:ok, Integer.to_string(int)}, else: :error
    else
      :error
    end
  end

  def parse_g10_percentage(_value), do: :error

  defp parse_optional_g10_percentage(nil), do: {:ok, nil}

  defp parse_optional_g10_percentage(value) when is_binary(value) do
    if String.trim(value) == "", do: {:ok, nil}, else: parse_g10_percentage(value)
  end

  defp parse_optional_g10_percentage(value), do: parse_g10_percentage(value)

  defp normalize_g10_percentage(value) do
    case parse_optional_g10_percentage(value) do
      {:ok, normalized} -> normalized
      :error -> nil
    end
  end

  defp validate_pen(row) do
    case {row["pen_number"], get_in(row, ["student", "pen_number"])} do
      {value, _normalized} when not is_nil(value) and not is_binary(value) ->
        {:error, "PEN Number must be exactly 11 digits"}

      {_input, nil} ->
        :ok

      {_input, pen} when is_binary(pen) ->
        if Regex.match?(~r/^[0-9]{11}$/, pen),
          do: :ok,
          else: {:error, "PEN Number must be exactly 11 digits"}

      _ ->
        {:error, "PEN Number must be exactly 11 digits"}
    end
  end

  defp validate_profile(row) do
    with :ok <- validate_category_pair(row),
         :ok <- validate_gender(row),
         :ok <- validate_phone(row) do
      validate_date_of_birth(row)
    end
  end

  defp validate_phone(row) do
    if Regex.match?(~r/^[1-9]\d{9}$/, get_in(row, ["user", "phone"]) || ""),
      do: :ok,
      else: {:error, "Parents Phone Number must be exactly 10 digits and cannot start with zero"}
  end

  defp validate_category_pair(row) do
    category = get_in(row, ["student", "category"])
    cwsn = get_in(row, ["student", "physically_handicapped"])

    cond do
      cwsn == false and category not in ~w(Gen Gen-EWS OBC SC ST) ->
        {:error, "Category does not match CWSN status"}

      cwsn == true and category not in ~w(PWD-Gen PWD-EWS PWD-OBC PWD-SC PWD-ST) ->
        {:error, "Category does not match CWSN status"}

      cwsn not in [true, false] ->
        {:error, "CWSN status must be true or false"}

      true ->
        :ok
    end
  end

  defp validate_uniform_sizes(row) do
    Enum.reduce_while(@uniform_size_fields, :ok, fn field, _acc ->
      case get_in(row, ["student", field]) do
        value when value in [nil, ""] ->
          {:cont, :ok}

        value when is_binary(value) ->
          if String.trim(value) in Util.valid_uniform_sizes(),
            do: {:cont, :ok},
            else: {:halt, {:error, uniform_size_error(field)}}

        _ ->
          {:halt, {:error, uniform_size_error(field)}}
      end
    end)
  end

  defp uniform_size_error(field) do
    "#{@uniform_size_labels[field]} must be one of " <>
      Enum.join(Util.valid_uniform_sizes(), ", ")
  end

  defp validate_gender(row) do
    if get_in(row, ["user", "gender"]) in ~w(Male Female Other),
      do: :ok,
      else: {:error, "Gender must be Male, Female, or Other"}
  end

  defp validate_date_of_birth(row) do
    case get_in(row, ["user", "date_of_birth"]) do
      %Date{} = date ->
        if Date.compare(date, ~D[2000-01-01]) != :lt and
             Date.compare(date, ~D[2015-12-31]) != :gt,
           do: :ok,
           else: {:error, "Date of Birth must be a valid date between 2000-01-01 and 2015-12-31"}

      _ ->
        {:error, "Date of Birth must be a valid date between 2000-01-01 and 2015-12-31"}
    end
  end

  defp validate_identifier_match(row) do
    student_id = get_in(row, ["student", "student_id"])
    pen_number = get_in(row, ["student", "pen_number"])
    student_by_id = find_student("student_id", student_id)
    student_by_pen = find_student("pen_number", pen_number)
    existing = student_by_id || student_by_pen

    case {identifier_conflict(student_by_id, student_by_pen, student_id, pen_number), existing} do
      {nil, nil} -> :ok
      {nil, student} -> {:already_exists, student}
      {error, _student} -> {:error, error}
    end
  end

  defp identifier_conflict(student_by_id, student_by_pen, student_id, pen_number) do
    cond do
      student_by_id && student_by_pen && student_by_id.id != student_by_pen.id ->
        "The PEN Number and the Student ID generated from Grade and Grade 10 Roll no match different existing records. Correct the PEN Number, Grade, or Grade 10 Roll no."

      student_by_id && conflicting_identifier?(student_by_id.pen_number, pen_number) ->
        "The Grade 10 Roll no already exists for a student with a different PEN Number. Correct or remove the Grade 10 Roll no to proceed using the PEN Number."

      student_by_pen && conflicting_identifier?(student_by_pen.student_id, student_id) ->
        "The PEN Number already exists with a different Student ID. Correct or remove the PEN Number to proceed using the Grade 10 Roll no."

      true ->
        nil
    end
  end

  defp conflicting_identifier?(stored, supplied) do
    stored not in [nil, ""] and supplied not in [nil, ""] and stored != supplied
  end

  defp fetch_grade(row) do
    case Grades.get_grade_by_number(to_int(row["grade"])) do
      nil -> {:error, "Grade not found"}
      grade -> {:ok, grade}
    end
  end

  defp fetch_batch(row, program_id) do
    grade = to_int(row["grade"])
    stream = get_in(row, ["student", "stream"]) || normalize_stream(row["stream"])
    batches = matching_batches(grade, stream, program_id)

    case batches do
      [batch] ->
        case Groups.get_group_by_child_id_and_type(batch.id, "batch") do
          nil -> {:error, "Batch group not found"}
          _group -> {:ok, batch}
        end

      [] ->
        {:error, "No matching batch found"}

      _ ->
        {:error, "Multiple matching batches found"}
    end
  end

  def matching_batches(grade, stream, program_id) do
    from(b in Batch,
      where:
        b.program_id == ^program_id and
          fragment("?->>'grade' = ?", b.metadata, ^to_string(grade)) and
          fragment("?->>'stream' = ?", b.metadata, ^stream)
    )
    |> Repo.all()
  end

  defp get_school(%{"school" => %{"code" => code, "udise_code" => udise_code}}) do
    case Schools.get_school_by_code(code) do
      %{udise_code: ^udise_code} = school -> school
      _ -> nil
    end
  end

  defp get_school(_params), do: nil

  defp find_student(_field, value) when value in [nil, ""], do: nil
  defp find_student("student_id", value), do: Repo.get_by(Student, student_id: value)
  defp find_student("pen_number", value), do: Repo.get_by(Student, pen_number: value)

  defp existing_student(row) do
    find_student("student_id", get_in(row, ["student", "student_id"])) ||
      find_student("pen_number", get_in(row, ["student", "pen_number"]))
  end

  defp identifier_keys(row) do
    identifiers(row)
    |> Enum.map(fn {key, value} -> "#{key}:#{value}" end)
  end

  defp identifiers(row) do
    [
      {"pen_number", get_in(row, ["student", "pen_number"])},
      {"g10_roll_no", get_in(row, ["student", "g10_roll_no"])},
      {"student_id", get_in(row, ["student", "student_id"])}
    ]
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
  end

  defp audit_identifiers(row, user, student) do
    %{
      "student_pk_id" => student.id,
      "user_id" => user.id,
      "student_id" => student.student_id,
      "pen_number" => student.pen_number,
      "apaar_id" => student.apaar_id,
      "g10_roll_no" => get_in(row, ["student", "g10_roll_no"])
    }
  end

  defp audit_identifiers_for_row(%{"registration_mode" => "phone"}, user, student) do
    %{
      "student_pk_id" => student.id,
      "user_id" => user.id,
      "student_id" => student.student_id
    }
  end

  defp audit_identifiers_for_row(row, user, student),
    do: audit_identifiers(row, user, student)

  defp already_exists(row, existing, requested_school_code) do
    user = Repo.get(User, existing.user_id)
    grade = optional_get(Grade, existing.grade_id)
    school = existing_school(existing.user_id, requested_school_code)
    batch = existing_batch(existing.user_id)

    row
    |> result("already_exists")
    |> Map.put("existing_match", %{
      "student_pk_id" => existing.id,
      "user_id" => existing.user_id,
      "student_id" => existing.student_id,
      "pen_number" => existing.pen_number,
      "apaar_id" => existing.apaar_id,
      "g10_roll_no" => existing.g10_roll_no,
      "matched_identifier" => matched_identifier(row, existing),
      "student_name" => user_name(user),
      "school_name" => optional_field(school, :name),
      "school_code" => optional_field(school, :code),
      "udise_code" => optional_field(school, :udise_code),
      "district" => optional_field(school, :district),
      "state" => optional_field(school, :state),
      "grade" => optional_field(grade, :number),
      "program" => optional_field(batch, :program),
      "stream" => optional_field(batch, :stream) || existing.stream
    })
  end

  defp optional_get(_schema, nil), do: nil
  defp optional_get(schema, id), do: Repo.get(schema, id)
  defp optional_field(nil, _field), do: nil
  defp optional_field(record, field), do: Map.get(record, field)

  defp existing_school(user_id, requested_school_code) do
    from(e in EnrollmentRecord,
      join: s in School,
      on: s.id == e.group_id,
      where: e.user_id == ^user_id and e.group_type == "school",
      order_by: [
        desc: e.is_current,
        desc: fragment("? = ?", s.code, ^requested_school_code),
        desc: e.inserted_at,
        desc: e.id
      ],
      select: s,
      limit: 1
    )
    |> Repo.one()
  end

  defp existing_batch(user_id) do
    from(e in EnrollmentRecord,
      join: b in Batch,
      on: b.id == e.group_id,
      join: p in Program,
      on: p.id == b.program_id,
      where: e.user_id == ^user_id and e.group_type == "batch",
      order_by: [desc: e.is_current, desc: e.inserted_at, desc: e.id],
      select: %{
        program: p.name,
        stream: fragment("?->>'stream'", b.metadata)
      },
      limit: 1
    )
    |> Repo.one()
  end

  defp matched_identifier(row, existing) do
    [
      matched_identifier_value(
        get_in(row, ["student", "student_id"]),
        existing.student_id,
        "Student ID"
      ),
      matched_identifier_value(
        get_in(row, ["student", "pen_number"]),
        existing.pen_number,
        "PEN Number"
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" + ")
  end

  defp matched_identifier_value(value, _stored, _label) when value in [nil, ""], do: nil
  defp matched_identifier_value(value, value, label), do: label
  defp matched_identifier_value(_value, _stored, _label), do: nil

  defp user_name(nil), do: nil

  defp user_name(user) do
    [user.first_name, user.last_name]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  defp rejected(row, errors), do: row |> result("rejected") |> Map.put("row_errors", errors)

  defp duplicate_in_file(row, identifiers) do
    row
    |> result("duplicate_in_file")
    |> Map.put("duplicate_identifiers", identifiers)
  end

  defp result(row, status) do
    %{
      "row_number" => row["row_number"],
      "status" => status,
      "generated_student_id" => row["generated_student_id"],
      "normalized" => row["normalized"],
      "field_errors" => %{},
      "row_errors" => [],
      "existing_match" => nil
    }
  end

  defp totals(results) do
    status_counts =
      Enum.reduce(results, @empty_totals, fn result, acc ->
        Map.update!(acc, result["status"], &(&1 + 1))
      end)

    Map.put(status_counts, "total", length(results))
  end

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp to_int(_value), do: nil

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  defp trim_blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_blank_to_nil(_value), do: nil

  defp normalize_gender("Others"), do: "Other"
  defp normalize_gender(value), do: value

  @doc false
  def normalize_date_of_birth(value) when is_binary(value) do
    with {:error, _} <- Date.from_iso8601(value),
         [day, month, year] <- String.split(value, ~r{[/-]}),
         {day, ""} <- Integer.parse(day),
         {month, ""} <- Integer.parse(month),
         {year, ""} <- Integer.parse(year),
         {:ok, date} <- Date.new(year, month, day) do
      date
    else
      {:ok, date} -> date
      _ -> nil
    end
  end

  def normalize_date_of_birth(_value), do: nil

  @doc false
  def normalize_stream(value) when is_binary(value) do
    trimmed = String.trim(value)

    Enum.find(Dbservice.Utils.Util.valid_streams(), trimmed, fn valid ->
      String.downcase(valid) == String.downcase(trimmed)
    end)
  end

  def normalize_stream(value), do: value

  defp update_audit_counts([], _row_counts), do: :ok

  defp update_audit_counts(audit_ids, row_counts) do
    from(a in LmsStudentWriteAudit, where: a.id in ^audit_ids)
    |> Repo.update_all(set: [row_counts: row_counts])

    :ok
  end
end
