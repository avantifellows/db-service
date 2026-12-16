defmodule DbserviceWeb.StudentExamRecordController do
  use DbserviceWeb, :controller

  import Ecto.Query

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecordHistory
  alias Dbservice.StudentExamRecords
  alias Dbservice.Utils.Pagination

  action_fallback(DbserviceWeb.FallbackController)

  use PhoenixSwagger

  alias DbserviceWeb.SwaggerSchema.StudentExamRecord, as: SwaggerStudentExamRecord

  def swagger_definitions do
    Map.merge(
      SwaggerStudentExamRecord.student_exam_record(),
      SwaggerStudentExamRecord.student_exam_records()
    )
  end

  swagger_path :index do
    get("/api/student-exam-record")

    parameters do
      params(:query, :integer, "The id of the student", required: false, name: "student_id")
      params(:query, :integer, "The id of the exam", required: false, name: "exam_id")
      params(:query, :integer, "The exam year", required: false, name: "exam_year")

      params(:query, :string, "Only records with this status: applied or not_applied",
        required: false,
        name: "application_status"
      )
    end

    response(200, "OK", Schema.ref(:StudentExamRecords))
  end

  def index(conn, params) do
    query =
      from(m in StudentExamRecord,
        order_by: [asc: m.id],
        offset: ^Pagination.offset(params),
        limit: ^Pagination.limit(params)
      )

    query =
      Enum.reduce(params, query, fn {key, value}, acc ->
        case String.to_existing_atom(key) do
          :offset -> acc
          :limit -> acc
          atom -> from(u in acc, where: field(u, ^atom) == ^value)
        end
      end)

    student_exam_record = Repo.all(query)

    render(conn, :index, student_exam_record: student_exam_record)
  end

  swagger_path :create do
    post("/api/student-exam-record")

    description(
      "Creates a record, or updates the one the request already describes. A not_applied " <>
        "request updates the student's record for that exam and exam_year. An applied " <>
        "request (the default) updates the student's record with that application_number, " <>
        "or else a not_applied record for that exam and exam_year. Otherwise a record is created."
    )

    parameters do
      body(:body, Schema.ref(:StudentExamRecord), "Student Exam Record to create", required: true)
    end

    response(201, "Created", Schema.ref(:StudentExamRecord))
    response(200, "Updated an existing record", Schema.ref(:StudentExamRecord))
    response(422, "Unprocessable Entity")
  end

  # Create doubles as an upsert: see
  # `StudentExamRecords.upsert_student_exam_record/2` for which existing row a
  # request lands on. A new row answers 201, an updated one 200.
  def create(conn, params) do
    history_opts = StudentExamRecordHistory.extract_opts(params)

    with {:ok, {outcome, %StudentExamRecord{} = student_exam_record}} <-
           StudentExamRecords.upsert_student_exam_record(params, history_opts) do
      render_upsert_outcome(conn, outcome, student_exam_record)
    end
  end

  swagger_path :show do
    get("/api/student-exam-record/{recordId}")

    parameters do
      recordId(:path, :integer, "The id of the record", required: true)
    end

    response(200, "OK", Schema.ref(:StudentExamRecord))
  end

  def show(conn, %{"id" => id}) do
    student_exam_record = StudentExamRecords.get_student_exam_record!(id)

    render(conn, :show, student_exam_record: student_exam_record)
  end

  swagger_path :update do
    patch("/api/student-exam-record/{recordId}")

    description(
      "Updates the fields sent. Changing application_status to not_applied clears " <>
        "application_number and sessions_applied and retires the record's exam " <>
        "acknowledgements; changing it to applied requires an application_number."
    )

    parameters do
      recordId(:path, :integer, "The id of the record", required: true)
      body(:body, Schema.ref(:StudentExamRecord), "Record to create", required: true)
    end

    response(200, "Updated", Schema.ref(:StudentExamRecord))
    response(422, "Unprocessable Entity")
  end

  def update(conn, params) do
    student_exam_record = StudentExamRecords.get_student_exam_record!(params["id"])
    history_opts = StudentExamRecordHistory.extract_opts(params)

    with {:ok, %StudentExamRecord{} = student_exam_record} <-
           StudentExamRecords.update_student_exam_record(
             student_exam_record,
             params,
             history_opts
           ) do
      render(conn, :show, student_exam_record: student_exam_record)
    end
  end

  swagger_path :delete do
    PhoenixSwagger.Path.delete("/api/student-exam-record/{recordId}")

    parameters do
      recordId(:path, :integer, "The id of the record", required: true)

      history_source(
        :query,
        :string,
        "Optional caller/screen name recorded in student_exam_record_history",
        required: false
      )

      history_actor_email(
        :query,
        :string,
        "Optional actor email recorded in student_exam_record_history",
        required: false
      )
    end

    response(204, "No Content")
  end

  def delete(conn, %{"id" => id} = params) do
    student_exam_record = StudentExamRecords.get_student_exam_record!(id)
    history_opts = StudentExamRecordHistory.extract_opts(params)

    with {:ok, %StudentExamRecord{}} <-
           StudentExamRecords.delete_student_exam_record(student_exam_record, history_opts) do
      send_resp(conn, :no_content, "")
    end
  end

  defp render_upsert_outcome(conn, :updated, student_exam_record) do
    conn
    |> put_status(:ok)
    |> render(:show, student_exam_record: student_exam_record)
  end

  defp render_upsert_outcome(conn, :created, student_exam_record) do
    conn
    |> put_status(:created)
    |> put_resp_header(
      "location",
      ~p"/api/student-exam-record/#{student_exam_record}"
    )
    |> render(:show, student_exam_record: student_exam_record)
  end
end
