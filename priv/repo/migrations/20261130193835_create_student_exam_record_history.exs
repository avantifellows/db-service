defmodule Dbservice.Repo.Migrations.CreateStudentExamRecordHistory do
  use Ecto.Migration

  # Append-only audit log for student_exam_record rows and their linked
  # exam_acknowledgement documents.
  #
  # - student_exam_record_id has no FK: history must outlive a deleted
  #   registration, and ON DELETE SET NULL would attempt an UPDATE that the
  #   immutability trigger refuses.
  # - student_id is also a plain bigint (no FK): because history rows cannot be
  #   deleted, an FK with on_delete: :nothing would block legitimate student
  #   cleanup/deletion paths while offering no extra protection over the write
  #   path (which only logs existing records).
  # - document_id has no FK for the same lifecycle independence.

  @table :student_exam_record_history

  @actions ~w(
    created
    updated
    deleted
    document_added
    document_replaced
    document_retired
    document_removed
  )

  def change do
    create table(@table) do
      add :student_exam_record_id, :bigint, null: false
      add :student_id, :bigint, null: false
      add :action, :string, null: false
      add :source, :string
      add :actor_email, :string
      add :changes, :map, default: %{}, null: false
      add :document_id, :bigint

      timestamps(default: fragment("now()"), null: false, updated_at: false)
    end

    create index(@table, [:student_exam_record_id, :id])
    create index(@table, [:student_id, :id])

    create constraint(@table, :student_exam_record_history_action_check,
             check: "action IN (#{action_list()})"
           )

    execute(
      """
      CREATE FUNCTION student_exam_record_history_protect_immutable()
      RETURNS trigger
      LANGUAGE plpgsql
      AS $$
      BEGIN
        RAISE EXCEPTION 'student_exam_record_history rows are append-only'
          USING ERRCODE = '23514';
      END;
      $$;
      """,
      "DROP FUNCTION student_exam_record_history_protect_immutable()"
    )

    execute(
      """
      CREATE TRIGGER student_exam_record_history_immutable
      BEFORE UPDATE OR DELETE ON student_exam_record_history
      FOR EACH ROW EXECUTE FUNCTION student_exam_record_history_protect_immutable()
      """,
      "DROP TRIGGER student_exam_record_history_immutable ON student_exam_record_history"
    )
  end

  defp action_list, do: Enum.map_join(@actions, ", ", &"'#{&1}'")
end
