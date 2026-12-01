defmodule Dbservice.Repo.Migrations.AddExamAcknowledgementRecordCheckToLmsStudentDocuments do
  use Ecto.Migration

  def up do
    # A live exam acknowledgement must always belong to an exam registration.
    # Deleting a registration soft-deletes its acknowledgements first (setting
    # deleted_at) before the FK ON DELETE SET NULL clears student_exam_record_id,
    # so the constraint continues to hold through deletes while blocking any
    # path that would leave a live acknowledgement unlinked.
    create constraint(
             :lms_student_documents,
             :lms_student_documents_exam_acknowledgement_record_check,
             check:
               "document_type <> 'exam_acknowledgement' OR deleted_at IS NOT NULL OR student_exam_record_id IS NOT NULL"
           )
  end

  def down do
    drop_if_exists constraint(
                     :lms_student_documents,
                     :lms_student_documents_exam_acknowledgement_record_check
                   )
  end
end
