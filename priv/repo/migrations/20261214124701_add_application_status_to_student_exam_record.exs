defmodule Dbservice.Repo.Migrations.AddApplicationStatusToStudentExamRecord do
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    # Until now a row here meant "this student applied for this exam". NVS
    # schools also record the opposite answer - the student did not apply, and
    # optionally why - so the row needs to say which of the two it is.
    #
    # `application_status` is NOT NULL with a constant default, so every
    # existing row reads "applied" without a rewrite: Postgres stores the
    # default in the catalog and does not touch the table.
    #
    # `session_not_applied` is for an exam that runs more than once a year (JEE
    # Mains): one row can then say "applied for Session 1, not for Session 2".
    # It is keyed by session number, each value holding an optional reason:
    #   {"2": {"reason": "Fee not paid"}}
    alter table(:student_exam_record) do
      add :application_status, :string, null: false, default: "applied"
      add :not_applied_reason, :text
      add :session_not_applied, :map
    end

    create constraint(
             :student_exam_record,
             :student_exam_record_application_status_check,
             check: "application_status IN ('applied', 'not_applied')"
           )
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    drop_if_exists constraint(
                     :student_exam_record,
                     :student_exam_record_application_status_check
                   )

    alter table(:student_exam_record) do
      remove :session_not_applied
      remove :not_applied_reason
      remove :application_status
    end
  end
end
