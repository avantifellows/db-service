defmodule Dbservice.Repo.Migrations.FixNvsCwsnStudentCategories do
  @moduledoc """
  One-time fix for NVS (program 64) students marked `physically_handicapped = true`
  whose trimmed `category` is one of the five standard non-PWD values (`Gen`,
  `OBC`, `SC`, `ST`, `Gen-EWS`) (af_lms#645 / db-service#920):

      Gen-EWS     -> PWD-EWS
      <category>  -> PWD-<category>

  Only students with a current batch enrollment (`enrollment_record.group_type = 'batch'`,
  `is_current = true`) in a batch with `program_id = 64` are touched. Before updating,
  the affected `(id, category, updated_at)` rows are snapshotted into
  `bak_20261214123345_student_category`. The update re-checks the live row so any
  concurrent edit between snapshot and update is preserved, and `down/0` restores
  only rows whose current category still matches what the migration wrote before
  dropping the backup table.
  """
  use Ecto.Migration

  require Logger

  @backup_table "bak_20261214123345_student_category"

  def backup_table, do: @backup_table

  def up do
    execute("SET LOCAL lock_timeout = '5s'")
    execute(create_backup_sql())
    flush()

    %{num_rows: updated_count} = repo().query!(update_from_backup_sql())

    Logger.info(
      "FixNvsCwsnStudentCategories: updated #{updated_count} NVS CWSN student category row(s)"
    )
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")
    flush()

    if table_exists?(@backup_table) do
      repo().query!(restore_from_backup_sql())
      repo().query!(drop_backup_sql())
    end
  end

  def create_backup_sql(table_name \\ @backup_table) do
    """
    CREATE TABLE #{table_name} AS
    SELECT s.id, s.category, s.updated_at
    FROM student s
    WHERE s.physically_handicapped = true
      AND s.category IS NOT NULL
      AND btrim(s.category) IN ('Gen', 'OBC', 'SC', 'ST', 'Gen-EWS')
      AND EXISTS (
        SELECT 1
        FROM enrollment_record er
        JOIN batch b ON b.id = er.group_id
        WHERE er.user_id = s.user_id
          AND er.group_type = 'batch'
          AND er.is_current = true
          AND b.program_id = 64
      );
    """
  end

  def update_from_backup_sql(table_name \\ @backup_table) do
    """
    UPDATE student s
    SET category = CASE
          WHEN btrim(b.category) = 'Gen-EWS' THEN 'PWD-EWS'
          ELSE 'PWD-' || btrim(b.category)
        END,
        updated_at = NOW()
    FROM #{table_name} b
    WHERE s.id = b.id
      AND s.category IS NOT DISTINCT FROM b.category
      AND s.physically_handicapped = true;
    """
  end

  def restore_from_backup_sql(table_name \\ @backup_table) do
    """
    UPDATE student s
    SET category = b.category,
        updated_at = b.updated_at
    FROM #{table_name} b
    WHERE s.id = b.id
      AND s.category = CASE
            WHEN btrim(b.category) = 'Gen-EWS' THEN 'PWD-EWS'
            ELSE 'PWD-' || btrim(b.category)
          END;
    """
  end

  def drop_backup_sql(table_name \\ @backup_table) do
    "DROP TABLE IF EXISTS #{table_name};"
  end

  defp table_exists?(table) do
    %{rows: [[exists]]} = repo().query!("SELECT to_regclass($1) IS NOT NULL", [table])
    exists
  end
end
