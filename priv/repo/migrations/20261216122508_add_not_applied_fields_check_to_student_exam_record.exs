defmodule Dbservice.Repo.Migrations.AddNotAppliedFieldsCheckToStudentExamRecord do
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    create constraint(
             :student_exam_record,
             :student_exam_record_not_applied_fields_check,
             check:
               "application_status = 'applied' OR (application_number IS NULL AND sessions_applied IS NULL)"
           )
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    drop_if_exists constraint(
                     :student_exam_record,
                     :student_exam_record_not_applied_fields_check
                   )
  end
end
