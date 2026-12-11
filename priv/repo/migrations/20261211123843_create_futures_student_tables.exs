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
  # here, so no password is ever in this repo. Its grants are in
  # priv/repo/futures_app_grants.sql; run that again after a rollback and
  # re-migrate, or a production-to-staging refresh, which both drop them.
  #
  # Every row belongs to one af-db user (the student's portal user id, which
  # Futures takes from its signed-in session, never from the request) and is
  # deleted with that user. Rows hold ids and display labels only, no personal
  # data. Colleges, careers, exams and scholarships are not af-db tables yet, so
  # they are referred to by the ids Futures already uses (AISHE code, career and
  # exam slugs); the id format check below matches Futures' own.
  def change do
    # Each table's foreign key takes a SHARE ROW EXCLUSIVE lock on "user" until
    # the migration's transaction ends. A bounded lock_timeout, set first, makes
    # the migration give up (and the deploy retry) instead of waiting behind a
    # long write on "user", such as an import, with every later write to
    # "user" queued behind it. SET LOCAL is scoped to the migration transaction.
    execute("SET LOCAL lock_timeout = '5s'", "SET LOCAL lock_timeout = '5s'")

    # What the student told Futures on "Get started": one row per student.
    # Values are Futures' option ids, checked against its option lists in
    # Futures, not CHECKed here, so a new option does not need a migration.
    #   student_class  what the student picked: "10" | "11" | "12" | "drop" |
    #                  "college" | "none". Not af-db's grade.
    #   stream         "pcm" | "pcb" | "pcmb" | "commerce" | "arts" | "unsure"
    #   state          starts as the student's user.state; the student can
    #                  change it on Get started
    #   target_exams   predictor keys such as "JoSAA", main one first
    #   skipped        the student skipped the questions
    #   answered_at    the last time the student finished the questions ("See
    #                  my plan"); NULL if they only skipped, and for rows
    #                  carried over from DynamoDB, which did not record it
    # A row exists only once the student has been through Get started (finished
    # or skipped); recording an action does not create one.
    create table(:futures_student_profiles) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :student_class, :text
      add :stream, :text
      add :state, :text
      add :target_exams, {:array, :text}, null: false, default: []
      add :skipped, :boolean, null: false, default: false
      add :answered_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_profiles, [:user_id])

    create constraint(:futures_student_profiles, :futures_student_profiles_lengths,
             check: """
             char_length(coalesce(student_class, '')) <= 20
             AND char_length(coalesce(stream, '')) <= 20
             AND char_length(coalesce(state, '')) <= 60
             AND cardinality(target_exams) <= 8
             """
           )

    # Things the student really did on the site, one row per student per
    # action: "predictor:JoSAA" (results shown), "mock:josaa" (a round run),
    # "career-quiz" (results reached), "career:<id>" / "exam:<id>" (page
    # opened), "scholarship", "backup-finder", ... first_done_at is when it was
    # first recorded, last_done_at the latest time (once per page visit), so a
    # repeat during a counsellor's visit shows. Both are NULL for actions
    # carried over from DynamoDB, which kept no dates.
    create table(:futures_student_activity) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :action, :text, null: false
      add :first_done_at, :utc_datetime_usec
      add :last_done_at, :utc_datetime_usec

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
    # item_id is the college's / career's / exam's / scholarship's id in Futures.
    create table(:futures_student_bookmarks) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :item_type, :text, null: false
      add :item_id, :text, null: false
      add :label, :text
      # a few known fields only: a college card's aishe_code, a scholarship's
      # deadline, a short meta line
      add :extra, :map

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_bookmarks, [:user_id, :item_type, :item_id])

    create constraint(:futures_student_bookmarks, :futures_student_bookmarks_item_type_values,
             check: "item_type IN ('college', 'career', 'exam', 'scholarship')"
           )

    create constraint(:futures_student_bookmarks, :futures_student_bookmarks_item_id_format,
             check: ~S"item_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$'"
           )

    create constraint(:futures_student_bookmarks, :futures_student_bookmarks_label_length,
             check: "char_length(coalesce(label, '')) <= 300"
           )

    # Student Corner plans: chains of career -> exam -> college (-> branch), up
    # to 10, in order (position 0 is the main plan). plan_key is Futures' own id
    # for a plan, kept across saves so inserted_at stays the plan's first save.
    # career_is_any / branch = 'any': the student doesn't mind which.
    create table(:futures_student_plans) do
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

    create unique_index(:futures_student_plans, [:user_id, :plan_key])

    # DEFERRABLE so a reorder can rewrite positions inside one transaction.
    execute(
      """
      ALTER TABLE futures_student_plans
        ADD CONSTRAINT futures_student_plans_user_id_position_unique
        UNIQUE (user_id, position) DEFERRABLE INITIALLY DEFERRED
      """,
      """
      ALTER TABLE futures_student_plans
        DROP CONSTRAINT futures_student_plans_user_id_position_unique
      """
    )

    create constraint(:futures_student_plans, :futures_student_plans_position_range,
             check: "position BETWEEN 0 AND 9"
           )

    create constraint(:futures_student_plans, :futures_student_plans_ref_formats,
             check: ~S"""
             plan_key ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$'
             AND (career_id IS NULL OR career_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$')
             AND (exam_id IS NULL OR exam_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$')
             AND (college_id IS NULL OR college_id ~ '^[A-Za-z0-9][A-Za-z0-9:._\- ]{0,119}$')
             AND NOT (career_is_any AND career_id IS NOT NULL)
             """
           )

    create constraint(:futures_student_plans, :futures_student_plans_label_lengths,
             check: """
             char_length(coalesce(career_label, '')) <= 300
             AND char_length(coalesce(exam_label, '')) <= 300
             AND char_length(coalesce(college_label, '')) <= 300
             AND char_length(coalesce(branch, '')) <= 200
             """
           )

    # The latest career quiz result the student chose to save: the answers (so
    # the results page can be rebuilt), the interest profile (RIASEC scores) and
    # the top careers ([{id, label}]). updated_at is when it was saved.
    create table(:futures_student_career_quiz_results) do
      add :user_id, references(:user, on_delete: :delete_all), null: false
      add :quiz_version, :text
      add :answers, :map, null: false
      add :interest_profile, :map, null: false
      add :top_careers, :map, null: false

      timestamps(type: :utc_datetime_usec, default: fragment("now()"), null: false)
    end

    create unique_index(:futures_student_career_quiz_results, [:user_id])
  end
end
