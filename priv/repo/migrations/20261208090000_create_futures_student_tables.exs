defmodule Dbservice.Repo.Migrations.CreateFuturesStudentTables do
  use Ecto.Migration

  # What a signed-in student keeps on Futures (futures.avantifellows.org, the
  # avantifellows/college-predictor repo). Until now it lived in DynamoDB
  # (futures_student_saves); it moves here so it sits next to the student's
  # school, grade and enrollment and reaches BigQuery through the af-db Airbyte
  # sync like everything else. db-service owns the schema; the Futures app reads
  # and writes these tables directly with SQL, same pattern as
  # career_catalyst_permissions. There is no context/schema for them here.
  #
  # Futures signs in with its own Postgres role, granted SELECT/INSERT/UPDATE/
  # DELETE on these five tables (and USAGE on their id sequences) and nothing
  # else. The role and its password are created by hand on each database, not
  # here, so no password is ever in this repo.
  #
  # Every row belongs to one af-db user (the student's portal user id, which
  # Futures takes from its signed-in session, never from the request) and is
  # deleted with that user. Rows hold ids and display labels only, no personal
  # data. Colleges, careers, exams and scholarships are not af-db tables yet, so
  # they are referred to by the ids Futures already uses (AISHE code, career and
  # exam slugs); the id format check below matches Futures' own.
  def change do
    # Get started answers: one row per student. Values are Futures' option ids
    # (student_class "10" | "11" | "12" | "drop" | "college" | "none", stream
    # "pcm" | "pcb" | ..., exams = predictor keys such as "JoSAA"). Futures checks
    # them against its option lists; they are not CHECKed here so a new option
    # does not need a migration.
    create table(:futures_student_answers) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :student_class, :text
      add :stream, :text
      add :state, :text
      add :exams, {:array, :text}, null: false, default: []
      add :skipped, :boolean, null: false, default: false

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_answers, [:user_id])

    create constraint(:futures_student_answers, :futures_student_answers_lengths,
             check: """
             char_length(coalesce(student_class, '')) <= 20
             AND char_length(coalesce(stream, '')) <= 20
             AND char_length(coalesce(state, '')) <= 60
             AND cardinality(exams) <= 8
             """
           )

    # Things the student really did on the site, one row per student per
    # action: "predictor:JoSAA" (results shown), "mock:josaa" (a round run),
    # "career-quiz" (results reached), "career:<id>" / "exam:<id>" (page
    # opened), "scholarship", "backup-finder", ... first_at is when it was first
    # recorded; NULL for actions carried over from DynamoDB, which kept no dates.
    create table(:futures_student_activity) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :action, :text, null: false
      add :first_at, :utc_datetime_usec

      timestamps(
        type: :utc_datetime_usec,
        default: fragment("now()"),
        null: false,
        updated_at: false
      )
    end

    create unique_index(:futures_student_activity, [:user_id, :action])

    create constraint(:futures_student_activity, :futures_student_activity_action_format,
             check: ~S"action ~ '^[a-z-]{1,20}(:[A-Za-z0-9 .-]{1,100})?$'"
           )

    # Bookmarks (the "Starred" button in Futures). Removing a bookmark deletes the row.
    create table(:futures_student_bookmark) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :ref_id, :text, null: false
      add :label, :text
      # a few known fields only: a college card's aishe_code, a scholarship's
      # deadline, a short meta line
      add :extra, :map

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_bookmark, [:user_id, :kind, :ref_id])

    create constraint(:futures_student_bookmark, :futures_student_bookmark_kind_values,
             check: "kind IN ('college', 'career', 'exam', 'scholarship')"
           )

    create constraint(:futures_student_bookmark, :futures_student_bookmark_ref_id_format,
             check: ~S"ref_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$'"
           )

    create constraint(:futures_student_bookmark, :futures_student_bookmark_label_length,
             check: "char_length(coalesce(label, '')) <= 300"
           )

    # Student Corner plans: chains of career -> exam -> college (-> branch), up
    # to 10, in order (position 0 is the main plan). plan_key is Futures' own id
    # for a plan, kept across saves so inserted_at stays the plan's first save.
    # career_is_any / branch = 'any': the student doesn't mind which.
    create table(:futures_student_plan) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :position, :smallint, null: false
      add :plan_key, :text, null: false
      add :career_id, :text
      add :career_label, :text
      add :career_is_any, :boolean, null: false, default: false
      add :exam_id, :text
      add :exam_label, :text
      add :college_id, :text
      add :college_label, :text
      add :branch, :text

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_plan, [:user_id, :plan_key])

    # DEFERRABLE so a reorder can rewrite positions inside one transaction.
    execute(
      """
      ALTER TABLE futures_student_plan
        ADD CONSTRAINT futures_student_plan_user_id_position_index
        UNIQUE (user_id, position) DEFERRABLE INITIALLY DEFERRED
      """,
      """
      ALTER TABLE futures_student_plan
        DROP CONSTRAINT futures_student_plan_user_id_position_index
      """
    )

    create constraint(:futures_student_plan, :futures_student_plan_position_range,
             check: "position BETWEEN 0 AND 9"
           )

    create constraint(:futures_student_plan, :futures_student_plan_ref_formats,
             check: ~S"""
             plan_key ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$'
             AND (career_id IS NULL OR career_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$')
             AND (exam_id IS NULL OR exam_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$')
             AND (college_id IS NULL OR college_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$')
             AND NOT (career_is_any AND career_id IS NOT NULL)
             """
           )

    create constraint(:futures_student_plan, :futures_student_plan_label_lengths,
             check: """
             char_length(coalesce(career_label, '')) <= 300
             AND char_length(coalesce(exam_label, '')) <= 300
             AND char_length(coalesce(college_label, '')) <= 300
             AND char_length(coalesce(branch, '')) <= 200
             """
           )

    # The latest career quiz result the student chose to save: the answers (so
    # the results page can be rebuilt), the interest profile and the top careers
    # ([{id, label}]). updated_at is when it was saved.
    create table(:futures_student_quiz) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :quiz_version, :text
      add :answers, :map, null: false
      add :profile, :map, null: false
      add :top_careers, :map, null: false

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_quiz, [:user_id])
  end
end
