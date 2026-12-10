defmodule DbserviceWeb.SwaggerSchema.StudentExamRecord do
  @moduledoc false

  use PhoenixSwagger

  def student_exam_record do
    %{
      StudentExamRecord:
        swagger_schema do
          title("Student Exam Record")
          description("A record of a student's exam details")

          properties do
            id(:integer, "Record ID", required: true)
            student_id(:integer, "Student ID", required: true)
            exam_id(:integer, "Exam ID", required: true)

            application_number(
              :string,
              "Application number on the exam portal. Required when application_status is " <>
                "applied; must be blank when it is not_applied, and is cleared when a record " <>
                "is changed to not_applied"
            )

            application_status(
              :string,
              "Whether the student applied for the exam. Defaults to applied on create; " <>
                "left out of an update, it is unchanged. Null and blank are rejected",
              enum: ["applied", "not_applied"],
              default: "applied"
            )

            not_applied_reason(
              :string,
              "Optional reason the student did not apply (at most 1000 characters). " <>
                "Cleared whenever application_status is applied"
            )

            application_password(
              :string,
              "Deprecated plaintext exam-portal password, kept only until the KMS backfill; " <>
                "cleared by any write that sends application_password_ciphertext"
            )

            application_password_ciphertext(
              :string,
              "Base64 AWS KMS ciphertext of the exam-portal password. Encrypted and decrypted " <>
                "by AF LMS; this service never sees the plaintext"
            )

            date(:string, "Date of the exam", format: "date")
            score(:number, "Score obtained")
            percentile(:number, "Percentile obtained")
            all_india_rank(:integer, "All India rank")
            category_rank(:integer, "Rank within the student's category")

            sessions_applied(
              Schema.array(:integer),
              "Session numbers the student applied for, for an exam that runs more than once " <>
                "a year. Must be empty when application_status is not_applied, and is cleared " <>
                "when a record is changed to not_applied"
            )

            session_not_applied(
              :object,
              "Sessions the student did not apply for, for an exam that runs more than once a " <>
                "year: session number (\"1\" to \"4\") to {\"reason\": string or null}. " <>
                "Must not name a session that is in sessions_applied. An empty object is " <>
                "stored as null"
            )

            exam_email(:string, "Email ID the student registered for the exam with")
            exam_phone(:string, "Contact number the student registered for the exam with")
            exam_roll_no(:string, "Roll number issued for the exam")
            exam_year(:integer, "Year in which the exam took place")

            history_source(
              :string,
              "Optional caller or screen name (e.g. exams_tab, bl_jee_form) recorded in student_exam_record_history; not stored on the record"
            )

            history_actor_email(
              :string,
              "Optional email of the user making the change, recorded in student_exam_record_history; not stored on the record"
            )
          end

          example(%{
            id: 1,
            student_id: 123,
            exam_id: 456,
            application_number: "JEE2026001234",
            application_status: "applied",
            not_applied_reason: nil,
            application_password: nil,
            application_password_ciphertext: "AQICAHh0ZXN0LWNpcGhlcnRleHQ=",
            date: "2026-01-24",
            score: 212.0,
            percentile: 98.76,
            all_india_rank: 15_432,
            category_rank: 2301,
            sessions_applied: [1],
            session_not_applied: %{"2" => %{"reason" => "Fee not paid"}},
            exam_email: "student@example.com",
            exam_phone: "9876543210",
            exam_roll_no: "JE26010234",
            exam_year: 2026
          })
        end
    }
  end

  def student_exam_records do
    %{
      StudentExamRecords:
        swagger_schema do
          title("List of Student Exam Records")
          description("A collection of student exam records")
          type(:array)
          items(Schema.ref(:StudentExamRecord))
        end
    }
  end
end
