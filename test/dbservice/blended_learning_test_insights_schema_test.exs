defmodule Dbservice.BlendedLearningTestInsightsSchemaTest do
  use Dbservice.DataCase, async: false

  @requests "ai_test_insight_requests"
  @conversations "blended_learning_conversations"

  @conversation %{
    kind: "conversation",
    academic_year: "2026-2027",
    logged_by_email: "mentor@example.org",
    occurred_on: ~D[2026-12-16],
    mode: "call",
    spoke_with: "student",
    duration_minutes: 25,
    summary: "Reviewed mock test areas together."
  }

  @attempt %{
    kind: "attempt",
    academic_year: "2026-2027",
    logged_by_email: "mentor@example.org",
    occurred_on: ~D[2026-12-16]
  }

  test "Insight Requests carry a NOT NULL source column with default ai_test_insights and nullable school_id guarded by CHECK" do
    cols = columns(@requests)
    assert ["source", "text", nil, "NO", "'ai_test_insights'::text"] in cols
    assert ["school_id", "bigint", nil, "YES", nil] in cols
    assert "ati_requests_source_check" in check_names(@requests)
    assert "ati_requests_school_required_check" in check_names(@requests)
  end

  test "Blended Learning Conversations carry insight_request_id with composite FK, kind CHECK and partial unique index" do
    assert ["insight_request_id", "bigint", nil, "YES", nil] in columns(@conversations)

    assert [
             "blended_learning_conversations_insight_request_id_fkey",
             ["insight_request_id", "student_id"],
             @requests,
             ["id", "student_id"],
             "a",
             "s"
           ] in foreign_keys(@conversations)

    assert [
             "bl_conversations_insight_request_unique",
             "CREATE UNIQUE INDEX bl_conversations_insight_request_unique " <>
               "ON public.blended_learning_conversations USING btree (insight_request_id) " <>
               "WHERE (insight_request_id IS NOT NULL)"
           ] in indexes(@conversations)

    assert "bl_conversations_insight_request_check" in check_names(@conversations)
  end

  describe "ai_test_insight_requests.source" do
    test "defaults to ai_test_insights, accepts blended_learning, and rejects unknown or null values" do
      scope = insert_scope()

      default_id = scope |> insert_request() |> inserted_id()

      blended_id =
        scope
        |> insert_request(%{student_id: scope.other_student_id, source: "blended_learning"})
        |> inserted_id()

      assert Repo.query!(
               "SELECT id, source FROM #{@requests} WHERE id = ANY($1) ORDER BY id",
               [[default_id, blended_id]]
             ).rows == [[default_id, "ai_test_insights"], [blended_id, "blended_learning"]]

      for bad_source <- ["", "blended", "Blended_Learning", "physical_centre"] do
        assert_constraint(:check_violation, "ati_requests_source_check", fn ->
          insert_request(scope, %{
            student_id: insert_student!(),
            source: bad_source
          })
        end)
      end

      assert_not_null(fn ->
        insert_request(scope, %{student_id: insert_student!(), source: nil})
      end)
    end

    test "allows NULL school_id only for blended_learning requests and rejects NULL school_id for ai_test_insights" do
      scope = insert_scope()

      blended_no_school_id =
        scope
        |> insert_request(%{source: "blended_learning", school_id: nil})
        |> inserted_id()

      blended_with_school_id =
        scope
        |> insert_request(%{
          student_id: scope.other_student_id,
          source: "blended_learning",
          school_id: scope.school_id
        })
        |> inserted_id()

      assert Repo.query!(
               "SELECT id, school_id FROM #{@requests} WHERE id = ANY($1) ORDER BY id",
               [[blended_no_school_id, blended_with_school_id]]
             ).rows == [[blended_no_school_id, nil], [blended_with_school_id, scope.school_id]]

      for attrs <- [
            %{student_id: insert_student!(), school_id: nil},
            %{student_id: insert_student!(), source: "ai_test_insights", school_id: nil}
          ] do
        assert_constraint(:check_violation, "ati_requests_school_required_check", fn ->
          insert_request(scope, attrs)
        end)
      end
    end
  end

  describe "blended_learning_conversations.insight_request_id" do
    test "allows NULL on multiple Conversations and Attempts, and links a Conversation to one same-Student request" do
      scope = insert_scope()
      request_id = scope |> insert_request(%{source: "blended_learning"}) |> inserted_id()

      assert {:ok, %{rows: [[linked_id]]}} =
               insert_conversation(scope, %{insight_request_id: request_id})

      assert {:ok, _} = insert_conversation(scope, %{insight_request_id: nil})
      assert {:ok, _} = insert_conversation(scope, %{})
      assert {:ok, _} = insert_attempt(scope, %{insight_request_id: nil})
      assert {:ok, _} = insert_attempt(scope, %{})

      assert Repo.query!(
               "SELECT insight_request_id FROM #{@conversations} WHERE id = $1",
               [linked_id]
             ).rows == [[request_id]]
    end

    test "rejects linking an Attempt to an Insight Request" do
      scope = insert_scope()
      request_id = scope |> insert_request(%{source: "blended_learning"}) |> inserted_id()

      assert_constraint(:check_violation, "bl_conversations_insight_request_check", fn ->
        insert_attempt(scope, %{insight_request_id: request_id})
      end)
    end

    test "allows each Insight Request to attach to at most one Conversation" do
      scope = insert_scope()
      request_id = scope |> insert_request(%{source: "blended_learning"}) |> inserted_id()

      assert {:ok, _} = insert_conversation(scope, %{insight_request_id: request_id})

      assert_constraint(:unique_violation, "bl_conversations_insight_request_unique", fn ->
        insert_conversation(scope, %{insight_request_id: request_id})
      end)
    end

    test "rejects another Student's Insight Request, a missing request, and deleting a linked request" do
      scope = insert_scope()
      own_request_id = scope |> insert_request(%{source: "blended_learning"}) |> inserted_id()

      other_request_id =
        scope
        |> insert_request(%{student_id: scope.other_student_id, source: "blended_learning"})
        |> inserted_id()

      assert_constraint(
        :foreign_key_violation,
        "blended_learning_conversations_insight_request_id_fkey",
        fn -> insert_conversation(scope, %{insight_request_id: other_request_id}) end
      )

      assert_constraint(
        :foreign_key_violation,
        "blended_learning_conversations_insight_request_id_fkey",
        fn -> insert_conversation(scope, %{insight_request_id: own_request_id + 1_000_000}) end
      )

      assert {:ok, _} = insert_conversation(scope, %{insight_request_id: own_request_id})

      assert_constraint(
        :foreign_key_violation,
        "blended_learning_conversations_insight_request_id_fkey",
        fn -> Repo.query("DELETE FROM #{@requests} WHERE id = $1", [own_request_id]) end
      )
    end

    test "cannot be updated after the Conversation is saved" do
      scope = insert_scope()
      request_id = scope |> insert_request(%{source: "blended_learning"}) |> inserted_id()
      {:ok, %{rows: [[conversation_id]]}} = insert_conversation(scope, %{})

      assert {:error,
              {:error,
               %Postgrex.Error{
                 postgres: %{
                   code: :check_violation,
                   message: "Blended Learning Conversations and Attempts are append-only"
                 }
               }}} =
               Repo.transaction(
                 fn ->
                   Repo.rollback(
                     Repo.query(
                       "UPDATE #{@conversations} SET insight_request_id = $2 WHERE id = $1",
                       [conversation_id, request_id]
                     )
                   )
                 end,
                 mode: :savepoint
               )
    end
  end

  defp insert_scope do
    [[student_user_id], [other_student_user_id], [mentor_user_id]] =
      Repo.query!("""
      INSERT INTO "user" (inserted_at, updated_at)
      VALUES (now(), now()), (now(), now()), (now(), now())
      RETURNING id
      """).rows

    [[student_id], [other_student_id]] =
      Repo.query!(
        """
        INSERT INTO student (user_id, inserted_at, updated_at)
        VALUES ($1, now(), now()), ($2, now(), now())
        RETURNING id
        """,
        [student_user_id, other_student_user_id]
      ).rows

    [[school_id]] =
      Repo.query!(
        "INSERT INTO school (inserted_at, updated_at) VALUES (now(), now()) RETURNING id"
      ).rows

    [[product_id]] =
      Repo.query!(
        "INSERT INTO product (name, inserted_at, updated_at) VALUES ('BL Test Insights', now(), now()) RETURNING id"
      ).rows

    [[program_id]] =
      Repo.query!(
        "INSERT INTO program (name, product_id, inserted_at, updated_at) VALUES ('BL Test Insights', $1, now(), now()) RETURNING id",
        [product_id]
      ).rows

    %{
      mentor_user_id: mentor_user_id,
      other_student_id: other_student_id,
      program_id: program_id,
      school_id: school_id,
      student_id: student_id
    }
  end

  defp insert_student! do
    [[user_id]] =
      Repo.query!(
        "INSERT INTO \"user\" (inserted_at, updated_at) VALUES (now(), now()) RETURNING id"
      ).rows

    [[student_id]] =
      Repo.query!(
        "INSERT INTO student (user_id, inserted_at, updated_at) VALUES ($1, now(), now()) RETURNING id",
        [user_id]
      ).rows

    student_id
  end

  defp insert_request(scope, attrs \\ %{}) do
    insert_row(
      @requests,
      Map.merge(
        %{
          request_key: "bl-request-#{System.unique_integer([:positive])}",
          student_id: scope.student_id,
          school_id: scope.school_id,
          program_id: scope.program_id,
          academic_year: "2026-2027",
          requested_by_user_id: scope.mentor_user_id,
          selected_test_ids: ["test-2", "test-1"]
        },
        attrs
      )
    )
  end

  defp insert_conversation(scope, attrs),
    do: insert_entry(scope, Map.merge(@conversation, attrs))

  defp insert_attempt(scope, attrs),
    do: insert_entry(scope, Map.merge(@attempt, attrs))

  defp insert_entry(scope, attrs) do
    insert_row(
      @conversations,
      %{student_id: scope.student_id, program_id: scope.program_id}
      |> Map.put(:mentor_user_id, scope.mentor_user_id)
      |> Map.merge(attrs)
    )
  end

  defp inserted_id({:ok, %{rows: [[id]]}}), do: id

  defp insert_row(table, attrs) do
    {columns, values} = attrs |> Enum.sort() |> Enum.unzip()
    placeholders = Enum.map_join(1..length(values), ", ", &"$#{&1}")

    Repo.query(
      "INSERT INTO #{table} (#{Enum.join(columns, ", ")}) VALUES (#{placeholders}) RETURNING id",
      values
    )
  end

  defp assert_constraint(code, constraint, query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: ^code, constraint: ^constraint}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end

  defp assert_not_null(query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: :not_null_violation}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end

  defp columns(table) do
    Repo.query!(
      """
      SELECT column_name::text, data_type::text, datetime_precision,
             is_nullable::text, column_default::text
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
