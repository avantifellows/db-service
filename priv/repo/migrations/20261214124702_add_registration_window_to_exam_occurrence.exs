defmodule Dbservice.Repo.Migrations.AddRegistrationWindowToExamOccurrence do
  use Ecto.Migration

  @unique_index :exam_occurrence_exam_id_year_session_unique_index

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    # An exam's registration window is the pair of dates it opens and closes
    # on. The closing date was already here, but as free text; the opening date
    # was not here at all. Both are now real dates, so a window can be compared
    # with today and with itself.
    alter table(:exam_occurrence) do
      add :registration_start_date, :date
    end

    # A blank string becomes NULL. Anything else must already be a date
    # Postgres can read (ISO 8601, e.g. "2026-11-28"); a value that is not
    # stops the migration rather than being dropped, so it can be fixed by
    # hand. Production has no rows in this table.
    execute("""
    ALTER TABLE exam_occurrence
      ALTER COLUMN registration_end_date TYPE date
      USING NULLIF(btrim(registration_end_date), '')::date
    """)

    # One occurrence per exam, year and session. An exam that runs once a year
    # has no session number, and NULLs never collide in a unique index, so the
    # missing session is indexed as 0 to keep that case unique as well.
    create unique_index(:exam_occurrence, [:exam_id, :year, "COALESCE(exam_session, 0)"],
             name: @unique_index
           )
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    drop_if_exists index(:exam_occurrence, [], name: @unique_index)

    execute("""
    ALTER TABLE exam_occurrence
      ALTER COLUMN registration_end_date TYPE varchar(255)
      USING registration_end_date::text
    """)

    alter table(:exam_occurrence) do
      remove :registration_start_date
    end
  end
end
