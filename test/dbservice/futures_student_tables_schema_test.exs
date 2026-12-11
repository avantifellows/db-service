defmodule Dbservice.FuturesStudentTablesSchemaTest do
  # The futures_student_* tables are written by Futures directly with SQL (see
  # the migration); these tests pin the rules the tables enforce on their own.
  use Dbservice.DataCase, async: false

  import Dbservice.UsersFixtures

  setup do
    %{uid: user_fixture().id}
  end

  test "a profile keeps its answers and when they were given", %{uid: uid} do
    assert {:ok, _} =
             Repo.query(
               """
               INSERT INTO futures_student_profiles
                 (user_id, student_class, stream, state, target_exams, answered_at)
               VALUES ($1, '12', 'pcm', 'Uttar Pradesh', '{JoSAA,UPTAC}', now())
               """,
               [uid]
             )

    assert Repo.query!(
             """
             SELECT student_class, target_exams, skipped, answered_at IS NOT NULL
               FROM futures_student_profiles WHERE user_id = $1
             """,
             [uid]
           ).rows == [["12", ["JoSAA", "UPTAC"], false, true]]

    assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
             Repo.query("INSERT INTO futures_student_profiles (user_id) VALUES ($1)", [uid])
  end

  test "an action is one row per student, its last time updated on repeat", %{uid: uid} do
    record = fn ->
      Repo.query!(
        """
        INSERT INTO futures_student_activity (user_id, action, first_done_at, last_done_at)
        VALUES ($1, 'predictor:JoSAA', now(), now())
        ON CONFLICT (user_id, action) DO UPDATE SET last_done_at = now()
        """,
        [uid]
      )
    end

    record.()
    record.()

    assert Repo.query!(
             "SELECT count(*), bool_and(last_done_at >= first_done_at) FROM futures_student_activity WHERE user_id = $1",
             [uid]
           ).rows == [[1, true]]
  end

  test "rejects an action that is not in the site's format", %{uid: uid} do
    for action <- ["Predictor:JoSAA", "career:<script>", "x'; drop table user; --", ""] do
      assert_check_violation(fn ->
        Repo.query(
          "INSERT INTO futures_student_activity (user_id, action) VALUES ($1, $2)",
          [uid, action]
        )
      end)
    end
  end

  test "rejects an unknown bookmark type or a malformed id", %{uid: uid} do
    insert = fn type, id ->
      Repo.query(
        "INSERT INTO futures_student_bookmarks (user_id, item_type, item_id) VALUES ($1, $2, $3)",
        [uid, type, id]
      )
    end

    assert {:ok, _} = insert.("college", "C-36143")
    assert_check_violation(fn -> insert.("student", "C-1") end)
    assert_check_violation(fn -> insert.("exam", "<b>") end)

    assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
             insert.("college", "C-36143")
  end

  test "plans: position 0-9, no career id with 'any career', reorder in one transaction",
       %{uid: uid} do
    insert = fn position, key, extra ->
      career_id = Keyword.get(extra, :career_id)
      any = Keyword.get(extra, :any, false)

      Repo.query(
        """
        INSERT INTO futures_student_plans (user_id, position, plan_key, career_id, career_is_any)
        VALUES ($1, $2, $3, $4, $5)
        """,
        [uid, position, key, career_id, any]
      )
    end

    assert {:ok, _} = insert.(0, "p1", career_id: "doctor")
    assert {:ok, _} = insert.(1, "p2", any: true)
    assert_check_violation(fn -> insert.(10, "p3", []) end)
    assert_check_violation(fn -> insert.(2, "p4", career_id: "doctor", any: true) end)

    # swapping two positions passes only because the unique is deferred
    assert {:ok, _} =
             Repo.transaction(fn ->
               Repo.query!(
                 "UPDATE futures_student_plans SET position = 1 WHERE user_id = $1 AND plan_key = 'p1'",
                 [uid]
               )

               Repo.query!(
                 "UPDATE futures_student_plans SET position = 0 WHERE user_id = $1 AND plan_key = 'p2'",
                 [uid]
               )
             end)

    assert Repo.query!(
             "SELECT plan_key FROM futures_student_plans WHERE user_id = $1 ORDER BY position",
             [uid]
           ).rows == [["p2"], ["p1"]]
  end

  test "every row goes with its user", %{uid: uid} do
    Repo.query!("INSERT INTO futures_student_profiles (user_id) VALUES ($1)", [uid])

    Repo.query!(
      "INSERT INTO futures_student_activity (user_id, action) VALUES ($1, 'career-quiz')",
      [uid]
    )

    Repo.query!(
      "INSERT INTO futures_student_bookmarks (user_id, item_type, item_id) VALUES ($1, 'exam', 'jee-main')",
      [uid]
    )

    Repo.query!(
      "INSERT INTO futures_student_plans (user_id, position, plan_key) VALUES ($1, 0, 'p1')",
      [uid]
    )

    Repo.query!(
      """
      INSERT INTO futures_student_career_quiz_results (user_id, answers, interest_profile, top_careers)
      VALUES ($1, '{}', '{}', '[]')
      """,
      [uid]
    )

    Repo.query!(~s(DELETE FROM "user" WHERE id = $1), [uid])

    for table <- ~w(futures_student_profiles futures_student_activity futures_student_bookmarks
                    futures_student_plans futures_student_career_quiz_results) do
      assert Repo.query!("SELECT count(*) FROM #{table} WHERE user_id = $1", [uid]).rows == [[0]]
    end
  end

  defp assert_check_violation(query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: :check_violation}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end
end
