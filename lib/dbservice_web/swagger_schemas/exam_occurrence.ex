defmodule DbserviceWeb.SwaggerSchema.ExamOccurrence do
  @moduledoc false

  use PhoenixSwagger

  def exam_occurrence do
    %{
      ExamOccurrence:
        swagger_schema do
          title("ExamOccurrence")

          description(
            "One sitting of an exam in a year. An exam, year and session can have only one " <>
              "occurrence; an exam that runs once a year has no session"
          )

          properties do
            id(:integer, "The ID of the exam occurrence")
            exam_id(:integer, "The ID of the exam", required: true)
            year(:integer, "The year of the exam occurrence", required: true)

            exam_session(
              :integer,
              "The session number, for an exam that runs more than once a year"
            )

            registration_start_date(:string, "The date registration opens (YYYY-MM-DD)",
              format: "date"
            )

            registration_end_date(
              :string,
              "The date registration closes (YYYY-MM-DD). Cannot be earlier than " <>
                "registration_start_date",
              format: "date"
            )

            session_date(:string, "Session date")
          end

          example(%{
            id: 1,
            exam_id: 1,
            year: 2027,
            exam_session: 1,
            registration_start_date: "2026-11-01",
            registration_end_date: "2026-11-28",
            session_date: "2027-01-22"
          })
        end
    }
  end

  def exam_occurrences do
    %{
      ExamOccurrences:
        swagger_schema do
          title("ExamOccurrences")
          description("All the exam occurrences")
          type(:array)
          items(Schema.ref(:ExamOccurrence))
        end
    }
  end
end
