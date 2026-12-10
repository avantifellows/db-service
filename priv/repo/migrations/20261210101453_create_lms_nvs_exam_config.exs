defmodule Dbservice.Repo.Migrations.CreateLmsNvsExamConfig do
  use Ecto.Migration

  # LMS-owned NVS Exam Data config (avantifellows/af_lms#613, #629).
  # db-service owns the DDL and initial seed; af_lms reads and writes this table
  # directly. There is no Ecto schema, context, controller or API here.
  #
  # Runs after #915's exam_occurrence migration because the idempotent seed relies
  # on `exam_occurrence_exam_id_year_session_unique_index` over
  # `(exam_id, year, COALESCE(exam_session, 0))`.
  #
  # Timestamps are `timestamp(0) without time zone` holding UTC via
  # `(now() AT TIME ZONE 'UTC')`.
  def up do
    # The foreign key briefly locks writes on `exam_occurrence`. Bound lock wait
    # so a deploy fails fast instead of queueing traffic behind a long transaction.
    execute("SET LOCAL lock_timeout = '5s'")

    create table(:lms_nvs_exam_config) do
      add :exam_occurrence_id, references(:exam_occurrence, on_delete: :nothing), null: false
      add :exam_preparing_for, :string
      add :visible, :boolean, null: false, default: true
      add :to_record_off, :boolean, null: false, default: false
      add :updated_by, :string

      timestamps(default: fragment("(now() AT TIME ZONE 'UTC')"), null: false)
    end

    create unique_index(:lms_nvs_exam_config, [:exam_occurrence_id],
             name: :lms_nvs_exam_config_exam_occurrence_id_index
           )

    create constraint(
             :lms_nvs_exam_config,
             :lms_nvs_exam_config_exam_preparing_for_check,
             check:
               "exam_preparing_for IS NULL OR exam_preparing_for IN ('Engineering', 'Medical', 'CA', 'CLAT', 'NDA')"
           )

    execute(seed_exam_occurrences_sql())
    execute(seed_nvs_exam_config_sql())
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")
    # Leave `exam_occurrence` rows untouched: that table is shared.
    drop table(:lms_nvs_exam_config)
  end

  # Seeds the 15 starting NVS Exam occurrences for exam year 2027 (no dates set).
  # Existing occurrences are reused via ON CONFLICT DO NOTHING; missing exam names
  # are skipped without failing the migration.
  def seed_exam_occurrences_sql do
    """
    INSERT INTO exam_occurrence (exam_id, year, exam_session, inserted_at, updated_at)
    SELECT e.id, 2027, s.exam_session, now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC'
    FROM (
      VALUES
        ('JEE Mains', 1),
        ('JEE Mains', 2),
        ('JEE Advanced', NULL::integer),
        ('KCET', NULL::integer),
        ('MHT CET', NULL::integer),
        ('GUJCET', NULL::integer),
        ('WBJEE', NULL::integer),
        ('NEET', NULL::integer),
        ('CA', NULL::integer),
        ('CLAT', NULL::integer),
        ('NDA', NULL::integer),
        ('CUET', NULL::integer),
        ('NIFTEE', NULL::integer),
        ('NCHMJEE', NULL::integer),
        ('NEST', NULL::integer)
    ) AS s(exam_name, exam_session)
    JOIN (
      SELECT DISTINCT ON (name) id, name
      FROM exam
      ORDER BY name, id
    ) e ON e.name = s.exam_name
    ON CONFLICT (exam_id, year, COALESCE(exam_session, 0)) DO NOTHING
    """
  end

  # Seeds the matching 15 `lms_nvs_exam_config` rows (visible, override off).
  # Idempotent: existing config rows are left untouched.
  def seed_nvs_exam_config_sql do
    """
    INSERT INTO lms_nvs_exam_config (
      exam_occurrence_id,
      exam_preparing_for,
      visible,
      to_record_off,
      inserted_at,
      updated_at
    )
    SELECT
      eo.id,
      s.exam_preparing_for,
      true,
      false,
      now() AT TIME ZONE 'UTC',
      now() AT TIME ZONE 'UTC'
    FROM (
      VALUES
        ('JEE Mains', 1, 'Engineering'),
        ('JEE Mains', 2, 'Engineering'),
        ('JEE Advanced', NULL::integer, 'Engineering'),
        ('KCET', NULL::integer, 'Engineering'),
        ('MHT CET', NULL::integer, 'Engineering'),
        ('GUJCET', NULL::integer, 'Engineering'),
        ('WBJEE', NULL::integer, 'Engineering'),
        ('NEET', NULL::integer, 'Medical'),
        ('CA', NULL::integer, 'CA'),
        ('CLAT', NULL::integer, 'CLAT'),
        ('NDA', NULL::integer, 'NDA'),
        ('CUET', NULL::integer, NULL::varchar),
        ('NIFTEE', NULL::integer, NULL::varchar),
        ('NCHMJEE', NULL::integer, NULL::varchar),
        ('NEST', NULL::integer, NULL::varchar)
    ) AS s(exam_name, exam_session, exam_preparing_for)
    JOIN (
      SELECT DISTINCT ON (name) id, name
      FROM exam
      ORDER BY name, id
    ) e ON e.name = s.exam_name
    JOIN exam_occurrence eo
      ON eo.exam_id = e.id
     AND eo.year = 2027
     AND COALESCE(eo.exam_session, 0) = COALESCE(s.exam_session, 0)
    ON CONFLICT (exam_occurrence_id) DO NOTHING
    """
  end
end
