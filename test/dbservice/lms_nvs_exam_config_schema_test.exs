defmodule Dbservice.LmsNvsExamConfigSchemaTest do
  use Dbservice.DataCase, async: false

  Code.require_file("priv/repo/migrations/20261210101453_create_lms_nvs_exam_config.exs")

  @migration Dbservice.Repo.Migrations.CreateLmsNvsExamConfig
  @migration_version 20_261_210_101_453
  @table "lms_nvs_exam_config"
  @utc_now "(now() AT TIME ZONE 'UTC'::text)"

  @starting_exams [
    {"JEE Mains", 1, "Engineering"},
    {"JEE Mains", 2, "Engineering"},
    {"JEE Advanced", nil, "Engineering"},
    {"KCET", nil, "Engineering"},
    {"MHT CET", nil, "Engineering"},
    {"GUJCET", nil, "Engineering"},
    {"WBJEE", nil, "Engineering"},
    {"NEET", nil, "Medical"},
    {"CA", nil, "CA"},
    {"CLAT", nil, "CLAT"},
    {"NDA", nil, "NDA"},
    {"CUET", nil, nil},
    {"NIFTEE", nil, nil},
    {"NCHMJEE", nil, nil},
    {"NEST", nil, nil}
  ]

  @starting_exam_names @starting_exams |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

  describe "schema catalog" do
    test "has PRD §1 columns, types, nullability and defaults" do
      ts = "timestamp without time zone"

      assert columns(@table) == [
               [
                 "id",
                 "bigint",
                 nil,
                 nil,
                 "NO",
                 "nextval('lms_nvs_exam_config_id_seq'::regclass)"
               ],
               ["exam_occurrence_id", "bigint", nil, nil, "NO", nil],
               ["exam_preparing_for", "character varying", 255, nil, "YES", nil],
               ["visible", "boolean", nil, nil, "NO", "true"],
               ["to_record_off", "boolean", nil, nil, "NO", "false"],
               ["updated_by", "character varying", 255, nil, "YES", nil],
               ["inserted_at", ts, nil, 0, "NO", @utc_now],
               ["updated_at", ts, nil, 0, "NO", @utc_now]
             ]
    end

    test "has the foreign key to exam_occurrence, unique index and CHECK constraint" do
      assert foreign_keys(@table) == [
               [
                 "lms_nvs_exam_config_exam_occurrence_id_fkey",
                 ["exam_occurrence_id"],
                 "exam_occurrence",
                 ["id"],
                 "a",
                 "s"
               ]
             ]

      on = "ON public.lms_nvs_exam_config USING btree"

      assert indexes(@table) == [
               [
                 "lms_nvs_exam_config_exam_occurrence_id_index",
                 "CREATE UNIQUE INDEX lms_nvs_exam_config_exam_occurrence_id_index " <>
                   "#{on} (exam_occurrence_id)"
               ],
               [
                 "lms_nvs_exam_config_pkey",
                 "CREATE UNIQUE INDEX lms_nvs_exam_config_pkey #{on} (id)"
               ]
             ]

      assert check_names(@table) == [
               "lms_nvs_exam_config_exam_preparing_for_check"
             ]
    end
  end

  describe "defaults and constraints" do
    test "defaults visible to true, to_record_off to false, and stamps timestamps in UTC" do
      Repo.query!("SET LOCAL TIME ZONE 'Asia/Kolkata'")
      occ_id = insert_occurrence!()
      utc_now = NaiveDateTime.utc_now()

      assert {:ok, %{rows: [[nil, true, false, nil, inserted_at, updated_at]]}} =
               Repo.query(
                 """
                 INSERT INTO #{@table} (exam_occurrence_id)
                 VALUES ($1)
                 RETURNING exam_preparing_for, visible, to_record_off, updated_by,
                           inserted_at, updated_at
                 """,
                 [occ_id]
               )

      assert abs(NaiveDateTime.diff(inserted_at, utc_now)) < 60
      assert abs(NaiveDateTime.diff(updated_at, utc_now)) < 60
    end

    test "enforces NOT NULL on exam_occurrence_id, visible and to_record_off" do
      occ_id = insert_occurrence!()

      assert_constraint(:not_null_violation, fn ->
        Repo.query("INSERT INTO #{@table} (exam_occurrence_id) VALUES (NULL)")
      end)

      assert_constraint(:not_null_violation, fn ->
        Repo.query(
          "INSERT INTO #{@table} (exam_occurrence_id, visible) VALUES ($1, NULL)",
          [occ_id]
        )
      end)

      assert_constraint(:not_null_violation, fn ->
        Repo.query(
          "INSERT INTO #{@table} (exam_occurrence_id, to_record_off) VALUES ($1, NULL)",
          [occ_id]
        )
      end)
    end

    test "enforces foreign key to exam_occurrence and prevents deleting referenced occurrences" do
      assert_constraint(
        :foreign_key_violation,
        "lms_nvs_exam_config_exam_occurrence_id_fkey",
        fn -> insert_config(-1) end
      )

      occ_id = insert_occurrence!()
      assert {:ok, _} = insert_config(occ_id)

      assert_constraint(
        :foreign_key_violation,
        "lms_nvs_exam_config_exam_occurrence_id_fkey",
        fn -> Repo.query("DELETE FROM exam_occurrence WHERE id = $1", [occ_id]) end
      )
    end

    test "enforces one config row per exam_occurrence" do
      occ_id = insert_occurrence!()
      assert {:ok, _} = insert_config(occ_id)

      assert_constraint(
        :unique_violation,
        "lms_nvs_exam_config_exam_occurrence_id_index",
        fn -> insert_config(occ_id) end
      )
    end

    test "exam_preparing_for accepts the 5 valid streams and NULL, and rejects other values" do
      for stream <- ["Engineering", "Medical", "CA", "CLAT", "NDA", nil] do
        occ_id = insert_occurrence!()
        assert {:ok, _} = insert_config(occ_id, exam_preparing_for: stream)
      end

      occ_id = insert_occurrence!()

      for invalid <- ["engineering", "MEDICAL", "Other", "", "Engineering ", "Commerce"] do
        assert_constraint(
          :check_violation,
          "lms_nvs_exam_config_exam_preparing_for_check",
          fn -> insert_config(occ_id, exam_preparing_for: invalid) end
        )
      end
    end
  end

  describe "starting NVS Exams seed" do
    test "seeds all 15 occurrences and 15 config rows for year 2027 with no dates" do
      insert_exams!(@starting_exam_names)

      run_seed!()

      rows =
        Repo.query!("""
        SELECT e.name, eo.year, eo.exam_session, eo.registration_start_date,
               eo.registration_end_date, c.exam_preparing_for, c.visible,
               c.to_record_off, c.updated_by
        FROM #{@table} c
        JOIN exam_occurrence eo ON eo.id = c.exam_occurrence_id
        JOIN exam e ON e.id = eo.exam_id
        ORDER BY e.name, eo.exam_session NULLS FIRST
        """).rows

      expected =
        @starting_exams
        |> Enum.map(fn {name, session, stream} ->
          [name, 2027, session, nil, nil, stream, true, false, nil]
        end)
        |> Enum.sort_by(fn [name, _, session | _] -> {name, session || 0} end)

      assert length(rows) == 15
      assert rows == expected

      [[jee_count]] =
        Repo.query!("""
        SELECT count(*)
        FROM exam_occurrence eo
        JOIN exam e ON e.id = eo.exam_id
        WHERE e.name = 'JEE Mains' AND eo.year = 2027
        """).rows

      assert jee_count == 2
    end

    test "is idempotent and leaves existing config edits untouched" do
      insert_exams!(@starting_exam_names)
      run_seed!()

      Repo.query!("""
      UPDATE #{@table}
      SET visible = false, to_record_off = true, updated_by = 'admin@avantifellows.org'
      WHERE exam_occurrence_id = (
        SELECT eo.id FROM exam_occurrence eo
        JOIN exam e ON e.id = eo.exam_id
        WHERE e.name = 'NEET' AND eo.year = 2027
      )
      """)

      %{num_rows: occ_inserted} = Repo.query!(@migration.seed_exam_occurrences_sql())
      %{num_rows: cfg_inserted} = Repo.query!(@migration.seed_nvs_exam_config_sql())

      assert occ_inserted == 0
      assert cfg_inserted == 0
      assert count(@table) == 15

      assert Repo.query!("""
             SELECT c.visible, c.to_record_off, c.updated_by
             FROM #{@table} c
             JOIN exam_occurrence eo ON eo.id = c.exam_occurrence_id
             JOIN exam e ON e.id = eo.exam_id
             WHERE e.name = 'NEET' AND eo.year = 2027
             """).rows == [[false, true, "admin@avantifellows.org"]]
    end

    test "skips missing exam names without failing and seeds the remaining ones" do
      present_names = Enum.reject(@starting_exam_names, &(&1 == "WBJEE"))
      insert_exams!(present_names)

      run_seed!()

      assert count(@table) == 14

      assert Repo.query!("""
             SELECT count(*)
             FROM #{@table} c
             JOIN exam_occurrence eo ON eo.id = c.exam_occurrence_id
             JOIN exam e ON e.id = eo.exam_id
             WHERE e.name = 'WBJEE'
             """).rows == [[0]]
    end

    test "reuses a pre-existing exam_occurrence and preserves its ID and registration dates" do
      exam_ids = insert_exams!(@starting_exam_names)
      neet_exam_id = Map.fetch!(exam_ids, "NEET")

      [[existing_occ_id]] =
        Repo.query!(
          """
          INSERT INTO exam_occurrence (
            exam_id, year, exam_session, registration_start_date, registration_end_date,
            inserted_at, updated_at
          )
          VALUES ($1, 2027, NULL, '2026-11-01', '2026-11-28', now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC')
          RETURNING id
          """,
          [neet_exam_id]
        ).rows

      run_seed!()

      assert count(@table) == 15

      assert Repo.query!(
               """
               SELECT eo.id, eo.registration_start_date, eo.registration_end_date,
                      c.exam_preparing_for, c.visible, c.to_record_off
               FROM exam_occurrence eo
               JOIN #{@table} c ON c.exam_occurrence_id = eo.id
               WHERE eo.exam_id = $1 AND eo.year = 2027
               """,
               [neet_exam_id]
             ).rows == [[existing_occ_id, ~D[2026-11-01], ~D[2026-11-28], "Medical", true, false]]
    end

    test "down drops lms_nvs_exam_config while keeping exam_occurrence rows, and up reuses them" do
      insert_exams!(@starting_exam_names)
      run_seed!()

      original_occurrence_ids =
        Repo.query!("SELECT id FROM exam_occurrence WHERE year = 2027 ORDER BY id").rows
        |> List.flatten()

      assert length(original_occurrence_ids) == 15

      :ok =
        Ecto.Migrator.down(Repo, @migration_version, @migration,
          log: false,
          migration_lock: false
        )

      assert Repo.query!("SELECT to_regclass('public.#{@table}')::text").rows == [[nil]]

      surviving_occurrence_ids =
        Repo.query!("SELECT id FROM exam_occurrence WHERE year = 2027 ORDER BY id").rows
        |> List.flatten()

      assert surviving_occurrence_ids == original_occurrence_ids

      :ok =
        Ecto.Migrator.up(Repo, @migration_version, @migration,
          log: false,
          migration_lock: false
        )

      relinked_occurrence_ids =
        Repo.query!("SELECT exam_occurrence_id FROM #{@table} ORDER BY exam_occurrence_id").rows
        |> List.flatten()

      assert relinked_occurrence_ids == original_occurrence_ids
    end
  end

  defp run_seed! do
    Repo.query!(@migration.seed_exam_occurrences_sql())
    Repo.query!(@migration.seed_nvs_exam_config_sql())
  end

  defp insert_exams!(names) do
    Map.new(names, fn name ->
      [[id]] =
        Repo.query!(
          """
          INSERT INTO exam (name, inserted_at, updated_at)
          VALUES ($1, now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC')
          RETURNING id
          """,
          [name]
        ).rows

      {name, id}
    end)
  end

  defp insert_occurrence! do
    suffix = System.unique_integer([:positive])

    [[exam_id]] =
      Repo.query!(
        """
        INSERT INTO exam (name, inserted_at, updated_at)
        VALUES ($1, now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC')
        RETURNING id
        """,
        ["Test Exam #{suffix}"]
      ).rows

    [[occ_id]] =
      Repo.query!(
        """
        INSERT INTO exam_occurrence (exam_id, year, inserted_at, updated_at)
        VALUES ($1, 2027, now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC')
        RETURNING id
        """,
        [exam_id]
      ).rows

    occ_id
  end

  defp insert_config(exam_occurrence_id, opts \\ []) do
    Repo.query(
      """
      INSERT INTO #{@table} (exam_occurrence_id, exam_preparing_for, visible, to_record_off, updated_by)
      VALUES ($1, $2, $3, $4, $5)
      RETURNING id
      """,
      [
        exam_occurrence_id,
        Keyword.get(opts, :exam_preparing_for),
        Keyword.get(opts, :visible, true),
        Keyword.get(opts, :to_record_off, false),
        Keyword.get(opts, :updated_by)
      ]
    )
  end

  defp count(table) do
    [[n]] = Repo.query!("SELECT count(*) FROM #{table}").rows
    n
  end

  defp assert_constraint(code, query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: ^code}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end

  defp assert_constraint(code, constraint, query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: ^code, constraint: ^constraint}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end

  defp columns(table) do
    Repo.query!(
      """
      SELECT column_name::text, data_type::text, character_maximum_length,
             datetime_precision, is_nullable::text, column_default::text
      FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = $1
      ORDER BY ordinal_position
      """,
      [table]
    ).rows
  end

  defp foreign_keys(table) do
    Repo.query!(
      """
      SELECT constraint_record.conname::text,
             array(
               SELECT attribute.attname::text
               FROM unnest(constraint_record.conkey) WITH ORDINALITY AS key(attnum, position)
               JOIN pg_attribute AS attribute
                 ON attribute.attrelid = constraint_record.conrelid
                AND attribute.attnum = key.attnum
               ORDER BY key.position
             ),
             referenced.relname::text,
             array(
               SELECT attribute.attname::text
               FROM unnest(constraint_record.confkey) WITH ORDINALITY AS key(attnum, position)
               JOIN pg_attribute AS attribute
                 ON attribute.attrelid = constraint_record.confrelid
                AND attribute.attnum = key.attnum
               ORDER BY key.position
             ),
             constraint_record.confdeltype::text,
             constraint_record.confmatchtype::text
      FROM pg_constraint AS constraint_record
      JOIN pg_class AS referenced ON referenced.oid = constraint_record.confrelid
      WHERE constraint_record.conrelid = ('public.' || $1)::regclass
        AND constraint_record.contype = 'f'
      ORDER BY constraint_record.conname
      """,
      [table]
    ).rows
  end

  defp indexes(table) do
    Repo.query!(
      """
      SELECT indexname::text, indexdef
      FROM pg_indexes
      WHERE schemaname = 'public' AND tablename = $1
      ORDER BY indexname
      """,
      [table]
    ).rows
  end

  defp check_names(table) do
    Repo.query!(
      """
      SELECT conname::text
      FROM pg_constraint
      WHERE conrelid = ('public.' || $1)::regclass AND contype = 'c'
      ORDER BY conname
      """,
      [table]
    ).rows
    |> List.flatten()
  end
end
