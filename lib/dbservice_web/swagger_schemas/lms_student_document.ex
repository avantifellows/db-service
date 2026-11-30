defmodule DbserviceWeb.SwaggerSchema.LmsStudentDocument do
  @moduledoc false

  use PhoenixSwagger

  def lms_student_document do
    %{
      LmsStudentDocument:
        swagger_schema do
          title("LmsStudentDocument")
          description("A document (e.g. research consent) tagged to a student")

          properties do
            id(:integer, "Document ID")
            student_id(:integer, "Student ID", required: true)
            document_type(:string, "Document type", required: true)
            pages(:array, "Array of {s3_key, page_number, mime_type, byte_size}", required: true)
            metadata(:object, "Per-type extensible fields")

            student_exam_record_id(
              :integer,
              "Exam registration the document belongs to; required for, and only allowed on, exam_acknowledgement"
            )

            exam_session(
              :integer,
              "Sitting of the exam (e.g. JEE Main Session 1 or 2); one of the registration's sessions_applied, or null if it has none"
            )

            uploaded_by(:string, "Email of the uploading user", required: true)

            history_source(
              :string,
              "Optional caller or screen name (e.g. exams_tab, bl_jee_form) recorded in student_exam_record_history for exam acknowledgements; not stored on the document"
            )

            history_actor_email(
              :string,
              "Optional email of the user making the change, recorded in student_exam_record_history for exam acknowledgements (falls back to uploaded_by on upload); not stored on the document"
            )

            deleted_at(:string, "Soft-delete timestamp", format: "ISO-8601")
            inserted_at(:string, "Created timestamp", format: "ISO-8601")
            updated_at(:string, "Updated timestamp", format: "ISO-8601")
          end

          example(%{
            id: 1,
            student_id: 12_345,
            document_type: "research_consent",
            pages: [
              %{
                s3_key: "students/12345/research_consent/abc-def/page-1.jpg",
                page_number: 1,
                mime_type: "image/jpeg",
                byte_size: 245_678
              }
            ],
            metadata: %{consent_version: "v1"},
            uploaded_by: "teacher@avantifellows.org"
          })
        end
    }
  end

  def lms_student_documents do
    %{
      LmsStudentDocuments:
        swagger_schema do
          title("LmsStudentDocuments")
          description("A collection of student documents")
          type(:array)
          items(Schema.ref(:LmsStudentDocument))
        end
    }
  end
end
