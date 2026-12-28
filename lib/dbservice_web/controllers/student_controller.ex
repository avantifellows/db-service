defmodule DbserviceWeb.StudentController do
  use DbserviceWeb, :controller

  alias Dbservice.Utils.Pagination

  import Ecto.Query
  alias Dbservice.Repo
  alias Dbservice.Users.User
  alias Dbservice.Groups
  alias Dbservice.EnrollmentRecords
  alias Dbservice.Schools
  alias Dbservice.Grades
  alias Dbservice.Users
  alias Dbservice.Users.Student
  alias Dbservice.EnrollmentRecords.EnrollmentRecord
  alias Dbservice.GroupUsers
  alias DbserviceWeb.EnrollmentRecordJSON
  alias Dbservice.Statuses
  alias Dbservice.Services.BatchEnrollmentService
  alias Dbservice.Services.StudentUpdateService
  alias Dbservice.Services.DropoutService
  alias Dbservice.Services.ReEnrollmentService
  alias Dbservice.Utils.ChangesetFormatter
  alias Dbservice.LmsStudentIngestion
  alias Dbservice.LmsStudentUpdate

  action_fallback(DbserviceWeb.FallbackController)

  use PhoenixSwagger

  alias DbserviceWeb.SwaggerSchema.Student, as: SwaggerSchemaStudent

  def swagger_definitions do
    # merge the required definitions in a pair at a time using the Map.merge/2 function
    Map.merge(
      Map.merge(
        Map.merge(
          SwaggerSchemaStudent.student(),
          SwaggerSchemaStudent.students()
        ),
        SwaggerSchemaStudent.student_with_user()
      ),
      Map.merge(
        Map.merge(
          SwaggerSchemaStudent.student_id_generation(),
          SwaggerSchemaStudent.student_id_generation_response()
        )
        |> Map.merge(SwaggerSchemaStudent.verify_student_request())
        |> Map.merge(SwaggerSchemaStudent.verification_result())
        |> Map.merge(SwaggerSchemaStudent.verification_params())
        |> Map.merge(SwaggerSchemaStudent.student_with_enrollments())
        |> Map.merge(SwaggerSchemaStudent.lms_student_bulk_create_request())
        |> Map.merge(SwaggerSchemaStudent.lms_student_update_request())
        |> Map.merge(SwaggerSchemaStudent.registration_mode_mismatch_response()),
        %{}
      )
    )
  end

  swagger_path :index do
    get("/api/student")

    parameters do
      params(:query, :string, "The id of the student", required: false, name: "student_id")
      params(:query, :string, "The stream of the student", required: false, name: "stream")

      params(:query, :string, "The father's name of the student",
        required: false,
        name: "father_name"
      )
    end

    response(200, "OK", Schema.ref(:Students))
  end

  def index(conn, %{"id" => id, "group" => group} = _params) do
    case Users.get_student_by_id_and_group(id, group) do
      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{errors: Users.ambiguous_student_api_message(reason)})

      nil ->
        render(conn, :index, student: [])

      student ->
        render(conn, :index, student: [student])
    end
  end

  def index(conn, params) do
    # `student_id` is only unique within an auth group. When an `auth_group` (name) or
    # `auth_group_id` filter is supplied, scope the result to students that currently
    # belong to that auth group (via their auth_group enrollment record). Remaining params
    # are treated as direct Student column filters.
    {auth_group_id, params} = pop_auth_group_filter(params)
    {include_inactive, params} = Map.pop(params, "include_inactive")

    base =
      from(m in Student,
        order_by: [asc: m.id],
        offset: ^Pagination.offset(params),
        limit: ^Pagination.limit(params)
      )

    base = maybe_scope_to_auth_group(base, auth_group_id, include_inactive == "true")

    query =
      Enum.reduce(params, base, fn {key, value}, acc ->
        case String.to_existing_atom(key) do
          :offset -> acc
          :limit -> acc
          atom -> from(u in acc, where: field(u, ^atom) == ^value)
        end
      end)

    student = Repo.all(query)
    render(conn, :index, student: student)
  end

  # Removes the auth-group filter keys from params and resolves them to an auth_group id.
  defp pop_auth_group_filter(params) do
    {auth_group_id, params} = Map.pop(params, "auth_group_id")
    {auth_group_name, params} = Map.pop(params, "auth_group")

    resolved =
      Users.resolve_auth_group_id(%{
        "auth_group_id" => auth_group_id,
        "auth_group" => auth_group_name
      })

    {resolved, params}
  end

  defp maybe_scope_to_auth_group(query, nil, _include_inactive), do: query

  defp maybe_scope_to_auth_group(query, auth_group_id, true) do
    from(s in query,
      where:
        s.user_id in subquery(
          from(er in EnrollmentRecord,
            where: er.group_type == "auth_group" and er.group_id == ^auth_group_id,
            select: er.user_id
          )
        )
    )
  end

  defp maybe_scope_to_auth_group(query, auth_group_id, false) do
    from(s in query,
      join: er in EnrollmentRecord,
      on: er.user_id == s.user_id,
      where:
        er.group_type == "auth_group" and
          er.group_id == ^auth_group_id and
          er.is_current == true
    )
  end

  swagger_path :create do
    post("/api/student")

    parameters do
      body(:body, Schema.ref(:StudentWithUser), "Student to create along with user",
        required: true
      )
    end

    response(201, "Created", Schema.ref(:StudentWithUser))
  end

  def create(conn, params) do
    case Users.create_or_update_student(params) do
      {:ok, student} ->
        conn
        |> put_status(:ok)
        |> render(:show, student: student)

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: reason})
    end
  end

  def lms_update_with_enrollments(conn, %{"student_id" => student_id} = params) do
    case LmsStudentUpdate.update(student_id, conn.body_params || params) do
      {:ok, result} ->
        json(conn, result)

      {:error, %{"status" => status} = error} ->
        conn
        |> put_status(status)
        |> json(%{"error" => Map.delete(error, "status")})
    end
  end

  swagger_path :show do
    get("/api/student/{id}")

    parameters do
      id(:path, :integer, "The id of the student record", required: true)
    end

    response(200, "OK", Schema.ref(:Student))
  end

  def show(conn, %{"id" => id}) do
    try do
      student = Users.get_student!(String.to_integer(id))
      render(conn, :show, student: student)
    rescue
      Ecto.NoResultsError ->
        conn
        |> put_status(:not_found)
        |> put_view(DbserviceWeb.ErrorJSON)
        |> render(:"404")
    end
  end

  swagger_path :update do
    patch("/api/student/{id}")

    parameters do
      id(:path, :integer, "The id of the student record", required: true)
      body(:body, Schema.ref(:Student), "Student to update along with user", required: true)
    end

    response(200, "Updated", Schema.ref(:Student))
  end

  def update(conn, params) do
    student = Users.get_student!(params["id"])

    with {:ok, %Student{} = student} <-
           StudentUpdateService.update_student_with_user_data(student, params) do
      conn
      |> put_status(:ok)
      |> render(:show, student: student)
    end
  end

  swagger_path :delete do
    PhoenixSwagger.Path.delete("/api/student/{id}")

    parameters do
      id(:path, :integer, "The id of the student record", required: true)
    end

    response(204, "No Content")
  end

  def delete(conn, %{"id" => id}) do
    student = Users.get_student!(id)

    with {:ok, %Student{}} <- Users.delete_student(student) do
      send_resp(conn, :no_content, "")
    end
  end

  def dropout(conn, params) do
    %{
      "start_date" => dropout_start_date,
      "academic_year" => academic_year
    } = params

    student = Users.get_student_by_id_pen_or_apaar_id(params)

    case student do
      {:error, :conflicting_identifiers} ->
        conn
        |> put_status(:bad_request)
        |> json(%{errors: "Conflicting student identifiers"})

      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{errors: Users.ambiguous_student_api_message(reason)})

      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{errors: "Student not found with the provided identifier"})

      student ->
        case DropoutService.process_dropout(student, dropout_start_date, academic_year, params) do
          {:ok, updated_student} ->
            render(conn, :show, student: updated_student)

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{errors: reason})
        end
    end
  end

  def undo_program_dropout(conn, params) do
    student = Users.get_student_by_id_pen_or_apaar_id(params)

    case student do
      {:error, :conflicting_identifiers} ->
        conn
        |> put_status(:bad_request)
        |> json(%{errors: "Conflicting student identifiers"})

      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{errors: Users.ambiguous_student_api_message(reason)})

      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{errors: "Student not found with the provided identifier"})

      student ->
        case DropoutService.undo_program_dropout(student, params) do
          {:ok, updated_student} ->
            render(conn, :show, student: updated_student)

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{errors: reason})
        end
    end
  end

  def re_enroll(conn, params) do
    # Get student by either student_id or apaar_id
    student = Users.get_student_by_id_or_apaar_id(params)

    case student do
      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{errors: Users.ambiguous_student_api_message(reason)})

      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{errors: "Student not found with the provided identifier"})

      student ->
        case ReEnrollmentService.process_re_enrollment(student, params) do
          {:ok, updated_student} ->
            render(conn, :show, student: updated_student)

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{errors: reason})
        end
    end
  end

  def enrolled(conn, params) do
    case Users.get_student_by_student_id(params["student_id"], params) do
      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{errors: Users.ambiguous_student_api_message(reason)})

      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{errors: "Student not found with the provided identifier"})

      student ->
        case Repo.transaction(fn -> enroll_student(student, params) end) do
          {:ok, updated_student} ->
            render(conn, :show, student: updated_student)

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{errors: inspect(reason)})
        end
    end
  end

  defp enroll_student(student, params) do
    user_id = student.user_id

    # Get start_date from params instead of using current time
    start_date = params["start_date"]

    # Get batch information and enrolled status information
    {batch_group_id, batch_id, batch_group_type} =
      BatchEnrollmentService.get_batch_info(params["batch_id"])

    {status_id, status_group_type} = BatchEnrollmentService.get_enrolled_status_info()

    academic_year = params["academic_year"]

    # Check if the student is already enrolled in the specified batch
    unless BatchEnrollmentService.existing_batch_enrollment?(user_id, batch_id) do
      BatchEnrollmentService.handle_batch_enrollment(
        user_id,
        batch_id,
        batch_group_type,
        academic_year,
        start_date
      )

      # Handle the enrollment process for the status
      BatchEnrollmentService.handle_status_enrollment(
        user_id,
        status_id,
        status_group_type,
        academic_year,
        start_date
      )
    end

    # Only handle grade if it's provided in the params
    if Map.has_key?(params, "grade") do
      {grade_group_id, grade_id, grade_group_type} =
        BatchEnrollmentService.get_grade_info(params["grade"])

      # Check if grade has changed
      if BatchEnrollmentService.grade_changed?(user_id, grade_id) do
        # Handle grade enrollment
        BatchEnrollmentService.handle_grade_enrollment(
          user_id,
          grade_id,
          grade_group_type,
          academic_year,
          start_date
        )

        # Update grade in group_user
        BatchEnrollmentService.update_grade_user(user_id, grade_group_id)

        # Update grade in student table
        BatchEnrollmentService.update_student_grade(student, grade_id)
      end
    end

    # Always update the batch group user
    BatchEnrollmentService.update_batch_user(user_id, batch_group_id)

    # Update the student's status to "enrolled"
    case Users.update_student(student, %{"status" => "enrolled"}) do
      {:ok, %Student{} = updated_student} -> updated_student
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  swagger_path :create_student_id do
    post("/api/student/generate-id")

    parameters do
      body(:body, Schema.ref(:StudentIdGeneration), "Details for generating student ID",
        required: true
      )
    end

    response(201, "Created", Schema.ref(:StudentIdGenerationResponse))
  end

  def create_student_id(conn, params) do
    case generate_student_id(params) do
      {:ok, student_id} ->
        conn
        |> put_status(:created)
        |> json(%{student_id: student_id})

      {:error, message} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: message})
    end
  end

  defp generate_student_id(params) do
    grade = Grades.get_grade_by_params(%{number: params["grade"]})

    existing_students =
      Users.get_students_with_users(
        grade.id,
        params["category"],
        params["date_of_birth"],
        params["gender"],
        params["first_name"]
      )

    case find_existing_student_id(existing_students, params) do
      {:ok, ""} ->
        generate_new_student_id(params)

      {:ok, student_id} ->
        {:ok, student_id}

      {:error, message} ->
        {:error, message}
    end
  end

  defp find_existing_student_id(existing_students, params) do
    Enum.reduce_while(existing_students, {:ok, ""}, fn {student, user}, acc ->
      case check_enrollment_and_get_id(user, student.student_id, params) do
        {:ok, nil} -> {:cont, acc}
        {:ok, student_id} -> {:halt, {:ok, student_id}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp check_enrollment_and_get_id(user, student_id, params) do
    region = if params["region"] == "", do: nil, else: params["region"]

    case Schools.get_school_by_params(%{name: params["school_name"], region: region}) do
      [] ->
        {:error, "No school found with the given name and region"}

      [school] ->
        if check_existing_enrollment(user.id, school.id) do
          {:ok, student_id}
        else
          {:ok, nil}
        end

      _ ->
        {:error, "multiple school found with the given name and region"}
    end
  end

  defp check_existing_enrollment(user_id, school_id) do
    enrollment =
      EnrollmentRecords.get_enrollment_record_by_params(%{
        group_id: school_id,
        group_type: "school",
        user_id: user_id
      })

    enrollment != []
  end

  defp generate_new_student_id(params) do
    counter = 1000

    case get_school_code(params) do
      {:ok, school_code} ->
        try_generate_id(counter, params, school_code)

      {:error, message} ->
        {:error, message}
    end
  end

  defp try_generate_id(0, _params, _school_code) do
    {:error, "Student ID could not be generated. Max attempts hit!"}
  end

  defp try_generate_id(attempts_left, params, school_code) do
    id = generate_new_id(params, school_code)

    if check_if_generated_id_already_exists(id) do
      try_generate_id(attempts_left - 1, params, school_code)
    else
      {:ok, id}
    end
  end

  defp generate_new_id(params, school_code) do
    grade = String.to_integer(params["grade"])
    class_code = get_class_code(grade)
    three_digit_code = generate_three_digit_code()

    class_code <> school_code <> three_digit_code
  end

  defp get_class_code(grade) do
    {current_year, current_month, _day} = :calendar.local_time() |> elem(0)

    academic_year = if current_month < 4, do: current_year - 1, else: current_year

    graduating_year = academic_year + (12 - grade) + 1

    graduating_year
    |> Integer.to_string()
    |> String.slice(-2..-1)
  end

  defp get_school_code(params) do
    region = if params["region"] == "", do: nil, else: params["region"]

    case Schools.get_school_by_params(%{region: region, name: params["school_name"]}) do
      [] ->
        {:error, "No school found with the given name and region"}

      [school] ->
        {:ok, school.code}

      _ ->
        {:error, "multiple school found with the given name and region"}
    end
  end

  defp generate_three_digit_code do
    Enum.reduce(1..3, "", fn _, acc ->
      acc <> Integer.to_string(:rand.uniform(10) - 1)
    end)
  end

  defp check_if_generated_id_already_exists(id) do
    case Users.get_student_by_student_id(id) do
      nil -> false
      _ -> true
    end
  end

  # function to verify student data with the values recieved in the verification params
  swagger_path :verify_student do
    post("/api/student/verify-student")

    parameters do
      body(:body, Schema.ref(:VerifyStudentRequest), "Parameters needed to verify student",
        required: true
      )
    end

    response(200, "OK", Schema.ref(:VerificationResult))
  end

  def verify_student(
        conn,
        %{
          "student_id" => student_id,
          "verification_params" => verification_params
        } = params
      )
      when is_binary(student_id) and is_map(verification_params) do
    # The auth group may travel inside verification_params rather than at the top
    # level; without it the lookup is unscoped and a shared student_id cannot resolve.
    lookup_params = Map.merge(params, verification_params)

    case validate_lookup_auth_group_id(lookup_params) do
      :error ->
        conn
        |> put_status(:ok)
        |> json(%{is_verified: false})

      {:ok, normalized_lookup_params} ->
        verify_student_lookup(conn, student_id, normalized_lookup_params, verification_params)
    end
  end

  def verify_student(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "Invalid verification request"})
  end

  defp verify_student_lookup(conn, student_id, lookup_params, verification_params) do
    case get_student_and_user(student_id, lookup_params) do
      {:ok, student, user} ->
        student_exists = verify_student_and_user_data(student, user, verification_params)

        conn
        |> put_status(:ok)
        |> json(%{is_verified: student_exists})

      # The verification params carry no auth group, so this lookup is unscoped and a
      # student_id shared across auth groups cannot be resolved here. Answering
      # "verified" off whichever student matched first would verify the wrong person.
      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{error: Users.ambiguous_student_api_message(reason)})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Student not found"})
    end
  end

  defp validate_lookup_auth_group_id(params) do
    case Map.get(params, "auth_group_id") do
      id when is_nil(id) or id == "" ->
        {:ok, params}

      id ->
        case parse_int(id) do
          {:ok, parsed_id} -> {:ok, Map.put(params, "auth_group_id", parsed_id)}
          :error -> :error
        end
    end
  end

  defp parse_int(value) when is_integer(value), do: {:ok, value}

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> {:ok, int}
      _ -> :error
    end
  end

  defp parse_int(_value), do: :error

  defp get_student_and_user(student_id, auth_group_params) do
    case Users.get_student_by_student_id(student_id, auth_group_params) do
      {:error, {:ambiguous_student, _, _}} = error ->
        error

      nil ->
        {:error, :not_found}

      student ->
        case Users.get_user!(student.user_id) do
          nil ->
            {:error, :not_found}

          user ->
            {:ok, student, user}
        end
    end
  end

  @allowed_verification_fields %{
    "first_name" => {:user, :first_name},
    "last_name" => {:user, :last_name},
    "phone" => {:user, :phone},
    "whatsapp_phone" => {:user, :whatsapp_phone},
    "email" => {:user, :email},
    "gender" => {:user, :gender},
    "apaar_id" => {:student, :apaar_id},
    "grade_id" => {:student, :grade_id},
    "father_name" => {:student, :father_name},
    "mother_name" => {:student, :mother_name},
    "category" => {:student, :category},
    "stream" => {:student, :stream},
    "board_stream" => {:student, :board_stream},
    "school_medium" => {:student, :school_medium}
  }

  @doc false
  def verify_student_and_user_data(_student, _user, verification_params)
      when not is_map(verification_params) or map_size(verification_params) == 0 do
    false
  end

  def verify_student_and_user_data(student, user, verification_params) do
    Enum.all?(verification_params, fn {key, value} ->
      verify_param(student, user, key, value)
    end)
  end

  defp verify_param(_student, user, "auth_group_id", value) do
    verify_auth_group(user.id, value)
  end

  defp verify_param(_student, user, "date_of_birth", value) do
    verify_date_of_birth(user.date_of_birth, value)
  end

  defp verify_param(student, user, key, value) do
    case Map.get(@allowed_verification_fields, key) do
      {:student, field} -> match_struct_field(student, field, value)
      {:user, field} -> match_struct_field(user, field, value)
      nil -> false
    end
  end

  defp verify_date_of_birth(%Date{} = user_dob, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, parsed_value} -> Date.compare(user_dob, parsed_value) == :eq
      {:error, _} -> false
    end
  end

  defp verify_date_of_birth(_user_dob, _value), do: false

  defp match_struct_field(_record, _field, nil), do: false

  defp match_struct_field(record, field, value) do
    case Map.fetch(record, field) do
      {:ok, actual} when not is_nil(actual) -> actual == value
      _ -> false
    end
  end

  def verify_auth_group(user_id, auth_group_id) do
    case parse_int(auth_group_id) do
      {:ok, parsed_id} ->
        case Groups.get_group_by_child_id_and_type(parsed_id, "auth_group") do
          nil ->
            false

          group ->
            not is_nil(GroupUsers.get_group_user_by_user_id_and_group_id(user_id, group.id))
        end

      :error ->
        false
    end
  end

  def update_user_enrollment_records(conn, params) do
    with %Student{} = student <-
           Users.get_student_by_student_id(params["student_id"]),
         user_id <- student.user_id,
         group_id <- params["group_id"],
         group_type <- params["group_type"] do
      update_attrs = Map.drop(params, ["student_id", "group_id", "group_type"])

      enrollment_response = update_enrollment_record(user_id, group_id, group_type, update_attrs)

      status_response =
        if group_type == "batch" do
          update_status_record(user_id, update_attrs)
        else
          nil
        end

      conn
      |> put_status(:ok)
      |> json(%{
        message: "Enrollment records updated.",
        updated_record: enrollment_response,
        updated_status_record: status_response
      })
    else
      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{message: Users.ambiguous_student_api_message(reason)})

      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Student not found"})
    end
  end

  defp update_enrollment_record(user_id, group_id, group_type, attrs) do
    case Repo.get_by(EnrollmentRecord,
           user_id: user_id,
           group_id: group_id,
           group_type: group_type
         ) do
      nil ->
        %{error: "Enrollment record not found for given group_type and group_id"}

      record ->
        case EnrollmentRecords.update_enrollment_record(record, attrs) do
          {:ok, updated} ->
            EnrollmentRecordJSON.show(%{enrollment_record: updated})

          {:error, _changeset} ->
            %{error: "Failed to update enrollment record"}
        end
    end
  end

  defp update_status_record(user_id, attrs) do
    case Repo.get_by(EnrollmentRecord,
           user_id: user_id,
           group_type: "status",
           is_current: true
         ) do
      nil ->
        %{error: "Status record not found"}

      record ->
        case EnrollmentRecords.update_enrollment_record(record, attrs) do
          {:ok, updated} ->
            EnrollmentRecordJSON.show(%{enrollment_record: updated})

          {:error, _changeset} ->
            %{error: "Failed to update status record"}
        end
    end
  end

  @doc """
  This function removes the dropout status from both the enrollment records and the student table.
  """
  def remove_dropout_status(conn, %{"student_id" => student_id}) do
    case Repo.transaction(fn -> remove_dropout_status_transaction(student_id) end) do
      {:ok, :ok} ->
        conn
        |> put_status(:ok)
        |> json(%{message: "Student status updated successfully"})

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: reason})
    end
  end

  defp remove_dropout_status_transaction(student_id) do
    with {:ok, student} <- get_student(student_id),
         enrollment_records <-
           EnrollmentRecords.get_enrollment_records_by_user_id(student.user_id),
         status_record <- find_status_record(enrollment_records),
         {:ok, _} <- handle_status_record(status_record),
         {:ok, _} <- update_current_status(enrollment_records),
         {:ok, _} <- set_student_status_to_null(student) do
      :ok
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp get_student(student_id) do
    case Users.get_student_by_student_id(student_id) do
      {:error, {:ambiguous_student, _, _} = reason} ->
        {:error, Users.ambiguous_student_api_message(reason)}

      nil ->
        {:error, "Student not found"}

      student ->
        {:ok, student}
    end
  end

  defp find_status_record(enrollment_records) do
    Enum.find(enrollment_records, &(&1.group_type == "status"))
  end

  defp handle_status_record(status_record) do
    status = Statuses.get_status!(status_record.group_id)

    if status.title == :dropout do
      case EnrollmentRecords.delete_enrollment_record(status_record) do
        {:ok, _deleted_record} ->
          {:ok, "Record deleted successfully"}

        {:error, changeset} ->
          {:error, "Failed to delete record: #{inspect(changeset.errors)}"}
      end
    else
      {:ok, status_record}
    end
  end

  defp update_current_status(enrollment_records) do
    Enum.reduce_while(enrollment_records, {:ok, []}, fn record, {:ok, updated_records} ->
      case EnrollmentRecords.update_enrollment_record(record, %{is_current: true}) do
        {:ok, updated_record} -> {:cont, {:ok, [updated_record | updated_records]}}
        {:error, _} -> {:halt, {:error, "Failed to update enrollment record"}}
      end
    end)
  end

  defp set_student_status_to_null(student) do
    Users.update_student(student, %{status: nil})
  end

  def batch_process(conn, %{"data" => batch_data}) do
    results = Enum.map(batch_data, &process_student(&1))

    successful = Enum.count(results, fn {status, _} -> status == :ok end)
    failed = Enum.count(results, fn {status, _} -> status == :error end)

    conn
    |> put_status(:ok)
    |> render(:batch_result, %{
      message: "Batch processing completed",
      successful: successful,
      failed: failed,
      results: results
    })
  end

  defp process_student(student_data) do
    student_data =
      if Map.has_key?(student_data, "grade") do
        grade = Grades.get_grade_by_number(student_data["grade"])

        # Merge the fetched grade_id into student_data if grade is found
        Map.merge(student_data, %{"grade_id" => grade.id})
      else
        student_data
      end

    case Users.get_student_by_student_id(student_data["student_id"]) do
      {:error, {:ambiguous_student, _, _} = reason} ->
        {:error,
         %{
           student_id: student_data["student_id"],
           message: Users.ambiguous_student_api_message(reason)
         }}

      nil ->
        case Users.create_student_with_user(student_data) do
          {:ok, student} ->
            {:ok, student}

          {:error, _changeset} ->
            {:error,
             %{
               student_id: student_data["student_id"],
               message: "Failed to create student with user. Some problem with changeset"
             }}
        end

      existing_student ->
        user = Users.get_user!(existing_student.user_id)

        case Users.update_student_with_user(existing_student, user, student_data) do
          {:ok, student} ->
            {:ok, student}

          {:error, _changeset} ->
            {:error,
             %{
               student_id: student_data["student_id"],
               message: "Failed to update student with user. Some problem with changeset"
             }}
        end
    end
  end

  def get_schema(conn, _params) do
    # Get the list of student fields dynamically from the Student schema
    student_fields = get_fields(Student)

    # Get the list of user fields dynamically from the User schema
    user_fields = get_fields(User)

    combined_fields = student_fields ++ user_fields

    # Return the schema as a JSON response
    json(conn, %{"fields" => combined_fields})
  end

  defp get_fields(module) do
    module.__schema__(:fields)
    |> Enum.map(&Atom.to_string/1)
  end

  swagger_path :update_student_status do
    post("/api/student/{student_id}/status")

    parameters do
      student_id(:path, :string, "The student_id of the student", required: true)
      status(:query, :string, "The status to be updated", required: true)
      academic_year(:query, :string, "The academic year", required: true)
      start_date(:query, :string, "The start date for the status", required: true)
    end

    response(200, "OK", Schema.ref(:Student))
    response(400, "Bad Request")
    response(404, "Not Found")
  end

  def update_student_status(conn, params) do
    with {:ok, status} <- get_status_by_title(params["status"]),
         %Student{} = student <-
           Users.get_student_by_student_id(params["student_id"], params),
         :ok <- check_existing_status(student, status.title),
         {:ok, %Student{} = updated_student} <-
           update_student_status_transaction(student, status, params) do
      conn
      |> put_status(:ok)
      |> render(:show, student: updated_student)
    else
      {:error, :status_not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Status not found"})

      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Student not found"})

      {:error, :status_already_assigned} ->
        conn
        |> put_status(:ok)
        |> json(%{message: "Student already has the requested status"})

      {:error, {:ambiguous_student, _, _} = reason} ->
        conn
        |> put_status(:conflict)
        |> json(%{error: Users.ambiguous_student_api_message(reason)})

      {:error, changeset} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "Failed to update status", details: changeset.errors})
    end
  end

  defp update_student_status_transaction(student, status, params) do
    Repo.transaction(fn ->
      with {:ok, %Student{} = updated_student} <- update_student_status_field(student, status),
           {:ok, _enrollment_record} <-
             create_status_enrollment_record(student, status, params) do
        updated_student
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Helper function to check if student already has the status
  defp check_existing_status(student, status_title) do
    case student.status == Atom.to_string(status_title) do
      true -> {:error, :status_already_assigned}
      false -> :ok
    end
  end

  # Helper function to get status by title
  defp get_status_by_title(status_title) do
    case Statuses.get_status_by_title(status_title) do
      nil -> {:error, :status_not_found}
      status -> {:ok, status}
    end
  end

  # Helper function to update student status
  defp update_student_status_field(student, status) do
    Users.update_student(student, %{status: Atom.to_string(status.title)})
  end

  # Helper function to create new enrollment record
  defp create_status_enrollment_record(student, status, params) do
    # First, update any existing status enrollment records to is_current: false
    update_existing_status_enrollments(student.user_id, params["start_date"])

    enrollment_attrs = %{
      user_id: student.user_id,
      group_id: status.id,
      group_type: "status",
      grade_id: student.grade_id,
      academic_year: params["academic_year"],
      start_date: params["start_date"],
      is_current: true
    }

    EnrollmentRecords.create_enrollment_record(enrollment_attrs)
  end

  # Helper function to close the current status enrollment record for a user
  # This sets `is_current` to false and updates the `end_date` for the record
  defp update_existing_status_enrollments(user_id, end_date) do
    from(e in EnrollmentRecord,
      where: e.user_id == ^user_id and e.group_type == "status" and e.is_current == true,
      update: [set: [is_current: false, end_date: ^end_date]]
    )
    |> Repo.update_all([])

    {:ok, :updated}
  end

  @doc """
  Creates a new student with user data and all enrollment records.
  This endpoint is designed for external services to create students with full enrollment setup.

  Expected params:
  - Student fields: student_id, apaar_id, category, etc.
  - User fields: first_name, last_name, phone, email, date_of_birth, gender, etc.
  - Enrollment fields: auth_group, school_code, batch_id, grade, academic_year, start_date

  Note: If grade number is provided, it will be automatically converted to grade_id.

  Returns the created student with user data or error details.
  """
  swagger_path :create_with_enrollments do
    post("/api/student/create-with-enrollments")

    parameters do
      body(:body, Schema.ref(:StudentWithEnrollments), "Student with user and enrollment data",
        required: true
      )
    end

    response(201, "Created", Schema.ref(:StudentWithUser))
    response(400, "Bad Request")
    response(422, "Unprocessable Entity")
  end

  def create_with_enrollments(conn, params) do
    enriched_params = Users.enrich_student_params(params)

    with :ok <- validate_enrollment_params(enriched_params),
         {:ok, student} <- Users.create_or_update_student(enriched_params),
         student <- Dbservice.Repo.preload(student, [:user]),
         {:ok, _enrollments} <- create_student_enrollments(student.user, enriched_params) do
      conn
      |> put_status(:created)
      |> render(:show, student: student)
    else
      {:error, :missing_enrollment_fields, missing} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          error: "Missing required enrollment fields",
          missing_fields: missing
        })

      {:error, :student_exists, student} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          error: "Student already exists",
          student_id: student.student_id,
          apaar_id: student.apaar_id,
          message:
            "Use the update endpoint or student_update import type to modify existing students"
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          error: "Validation failed",
          details: ChangesetFormatter.map_errors(changeset)
        })

      {:error, reason} when is_binary(reason) ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: reason})

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: inspect(reason)})
    end
  end

  def lms_bulk_create_with_enrollments(conn, params) do
    case LmsStudentIngestion.bulk_create(params) do
      {:ok, response} ->
        json(conn, response)

      {:error, :bad_request, response} ->
        conn
        |> put_status(:bad_request)
        |> json(response)

      {:error, :registration_mode_mismatch, %{"status" => status} = error} ->
        conn
        |> put_status(status)
        |> json(%{"error" => Map.delete(error, "status")})
    end
  end

  swagger_path :lms_bulk_create_with_enrollments do
    post("/api/lms/students/bulk-create-with-enrollments")
    summary("Bulk-create LMS students with enrollments")
    description("Requires the registration-mode handshake before any row processing.")

    parameters do
      body(
        :body,
        Schema.ref(:LmsStudentBulkCreateRequest),
        "LMS student bulk-create request",
        required: true
      )
    end

    response(200, "OK")

    response(
      409,
      "Registration-mode mismatch (error.code = registration_mode_mismatch)",
      Schema.ref(:RegistrationModeMismatchResponse)
    )
  end

  swagger_path :lms_update_with_enrollments do
    patch("/api/lms/students/{student_id}/update-with-enrollments")
    summary("Update an LMS student with enrollments")
    description("Requires the registration-mode handshake before any student processing.")

    parameters do
      student_id(:path, :integer, "Student database primary key", required: true)

      body(
        :body,
        Schema.ref(:LmsStudentUpdateRequest),
        "LMS student update request",
        required: true
      )
    end

    response(200, "Updated")

    response(
      409,
      "Registration-mode mismatch (error.code = registration_mode_mismatch) or phone conflict (error.code = phone_student_id_conflict)",
      Schema.ref(:LmsStudentUpdateErrorResponse)
    )
  end

  # Validates that required enrollment fields are present
  defp validate_enrollment_params(params) do
    required_fields = ["academic_year", "start_date"]
    optional_enrollment_fields = ["auth_group", "school_code", "batch_id", "grade"]

    missing_required =
      Enum.filter(required_fields, fn field ->
        is_nil(params[field]) || params[field] == ""
      end)

    # Check if at least one enrollment field is present
    has_enrollment_field =
      Enum.any?(optional_enrollment_fields, fn field ->
        not is_nil(params[field]) && params[field] != ""
      end)

    cond do
      not Enum.empty?(missing_required) ->
        {:error, :missing_enrollment_fields, missing_required}

      not has_enrollment_field ->
        {:error, :missing_enrollment_fields,
         ["At least one of: auth_group, school_code, batch_id, or grade must be provided"]}

      true ->
        :ok
    end
  end

  # Creates all enrollment records for the student
  defp create_student_enrollments(user, params) do
    Dbservice.DataImport.StudentEnrollment.create_enrollments(user, params)
  end
end
