defmodule Dbservice.CareerCatalystPermissionsSchemaTest do
  use Dbservice.DataCase, async: false

  @table "career_catalyst_permissions"

  test "grants access and stamps when it happened" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("admin@example.org", "admin")

    assert Repo.query!(
             "SELECT email, role, inserted_at IS NOT NULL, revoked_at FROM #{@table} WHERE id = $1",
             [id]
           ).rows == [["admin@example.org", "admin", true, nil]]
  end

  test "rejects an unknown role" do
    assert_check_violation(fn -> insert_permission("x@example.org", "superadmin") end)
  end

  test "rejects a blank, mixed-case or padded email" do
    for email <- ["   ", "Mixed@Example.org", " padded@example.org "] do
      assert_check_violation(fn -> insert_permission(email, "viewer") end)
    end
  end

  test "rejects a second row for the same email" do
    assert {:ok, _} = insert_permission("dup@example.org", "viewer")

    assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
             insert_permission("dup@example.org", "admin")
  end

  test "accepts a null created_by/revoked_by, rejects a mixed-case one" do
    assert {:ok, _} = insert_permission("noattr@example.org", "viewer")

    assert_check_violation(fn ->
      insert_permission("x2@example.org", "viewer", created_by: "Admin@Example.org")
    end)

    assert_check_violation(fn ->
      insert_permission("x3@example.org", "viewer", revoked_by: "Admin@Example.org")
    end)
  end

  test "defaults history to an empty array and stamps updated_at, for a bare insert" do
    # Deliberately bypasses insert_permission/3 (which now writes a grant entry, matching the app's real INSERT) to
    # prove the column DEFAULTs themselves, for any write that doesn't set these columns explicitly.
    assert {:ok, %{rows: [[id]]}} =
             Repo.query("INSERT INTO #{@table} (email, role) VALUES ($1, $2) RETURNING id", [
               "bare@example.org",
               "viewer"
             ])

    assert Repo.query!(
             "SELECT history, updated_at IS NOT NULL, updated_by FROM #{@table} WHERE id = $1",
             [id]
           ).rows == [[[], true, nil]]
  end

  test "rejects history that isn't a JSON array" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("badhist@example.org", "viewer")

    for bad_history <- ["'{}'::jsonb", "'null'::jsonb"] do
      assert_check_violation(fn ->
        Repo.query("UPDATE #{@table} SET history = #{bad_history} WHERE id = $1", [id])
      end)
    end
  end

  test "a first grant via the documented upsert records one grant entry" do
    assert {:ok, %{rows: [[_id, history]]}} =
             grant("new@example.org", "viewer", "admin@example.org")

    assert [%{"action" => "grant", "role" => "viewer", "by" => "admin@example.org", "at" => at}] =
             history

    assert is_binary(at)
  end

  test "granting the same role again is a no-op, not a second history entry" do
    assert {:ok, %{rows: [[id, _history]]}} =
             grant("dup2@example.org", "viewer", "admin@example.org")

    assert {:ok, %{num_rows: 0}} = grant("dup2@example.org", "viewer", "admin@example.org")

    assert Repo.query!("SELECT jsonb_array_length(history) FROM #{@table} WHERE id = $1", [id]).rows ==
             [[1]]
  end

  test "revoking then re-granting with a different role records both roles, in order" do
    assert {:ok, %{rows: [[id, _]]}} = grant("grow2@example.org", "viewer", "admin@example.org")
    assert {:ok, _} = revoke("grow2@example.org", "admin@example.org")
    assert {:ok, _} = grant("grow2@example.org", "admin", "admin@example.org")

    assert %{rows: [[history]]} = Repo.query!("SELECT history FROM #{@table} WHERE id = $1", [id])

    assert [
             %{"action" => "grant", "role" => "viewer", "by" => "admin@example.org"},
             %{"action" => "revoke", "role" => "viewer", "by" => "admin@example.org"},
             %{"action" => "grant", "role" => "admin", "by" => "admin@example.org"}
           ] = history
  end

  test "a revoke that changes the row bumps updated_at" do
    assert {:ok, %{rows: [[id, _]]}} = grant("bump@example.org", "viewer", "admin@example.org")

    %{rows: [[after_grant]]} = Repo.query!("SELECT updated_at FROM #{@table} WHERE id = $1", [id])

    # clock_timestamp() here, not now()/timezone('UTC', now()): this whole test runs inside one sandboxed
    # transaction, and now() is fixed for a transaction's entire duration, so it can't prove the revoke actually
    # moved updated_at forward from the grant. In the app, the documented timezone('UTC', now()) is correct (each
    # request is its own transaction).
    assert {:ok, _} = revoke_with_clock_timestamp("bump@example.org", "admin@example.org")

    %{rows: [[after_revoke]]} =
      Repo.query!("SELECT updated_at FROM #{@table} WHERE id = $1", [id])

    assert NaiveDateTime.compare(after_revoke, after_grant) == :gt
  end

  test "accepts a null, rejects a blank, mixed-case or padded updated_by" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("updby@example.org", "viewer")
    assert {:ok, _} = Repo.query("UPDATE #{@table} SET updated_by = NULL WHERE id = $1", [id])

    for updated_by <- ["   ", "Admin@Example.org", " admin@example.org "] do
      assert_check_violation(fn ->
        Repo.query("UPDATE #{@table} SET updated_by = $2 WHERE id = $1", [id, updated_by])
      end)
    end
  end

  test "re-granting access after a revoke is an update, not a fresh insert" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("revoked@example.org", "viewer")

    assert {:ok, _} =
             Repo.query(
               "UPDATE #{@table} SET revoked_at = now(), revoked_by = 'admin@example.org' WHERE id = $1",
               [id]
             )

    # Still can't insert a second row for the same email once revoked — the
    # unique index covers revoked rows on purpose (see the migration comment).
    assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
             insert_permission("revoked@example.org", "viewer")

    assert {:ok, _} =
             Repo.query(
               "UPDATE #{@table} SET role = 'admin', revoked_at = NULL WHERE id = $1",
               [id]
             )

    assert Repo.query!("SELECT role, revoked_at FROM #{@table} WHERE id = $1", [id]).rows ==
             [["admin", nil]]
  end

  defp insert_permission(email, role, opts \\ []) do
    created_by = Keyword.get(opts, :created_by)
    revoked_by = Keyword.get(opts, :revoked_by)

    Repo.query(
      """
      INSERT INTO #{@table} (email, role, created_by, revoked_by, updated_by, history)
      VALUES ($1, $2, $3, $4, $3, jsonb_build_array(jsonb_build_object(
        'at', now(), 'action', 'grant', 'role', $2::text, 'by', $3::text
      )))
      RETURNING id
      """,
      [email, role, created_by, revoked_by]
    )
  end

  # The documented grant/revoke statements from the migration (`timezone('UTC', now())` form), used to prove the
  # actual history/updated_at behavior the app relies on — not just that insert_permission/3 can set these columns.

  defp grant(email, role, actor) do
    Repo.query(
      """
      INSERT INTO #{@table} AS p (email, role, created_by, updated_by, history)
      VALUES ($1, $2, $3, $3, jsonb_build_array(jsonb_build_object(
        'at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
        'action', 'grant', 'role', $2::text, 'by', $3::text
      )))
      ON CONFLICT (email) DO UPDATE
         SET role = EXCLUDED.role, revoked_at = NULL, revoked_by = NULL,
             updated_by = EXCLUDED.updated_by, updated_at = timezone('UTC', now()),
             history = p.history || EXCLUDED.history
       WHERE p.revoked_at IS NOT NULL OR p.role IS DISTINCT FROM EXCLUDED.role
      RETURNING id, history
      """,
      [email, role, actor]
    )
  end

  defp revoke(email, actor) do
    Repo.query(
      """
      UPDATE #{@table}
         SET revoked_at = timezone('UTC', now()), revoked_by = $2,
             updated_by = $2, updated_at = timezone('UTC', now()),
             history = history || jsonb_build_array(jsonb_build_object(
               'at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
               'action', 'revoke', 'role', role, 'by', $2::text
             ))
       WHERE email = $1 AND revoked_at IS NULL
      RETURNING id
      """,
      [email, actor]
    )
  end

  defp revoke_with_clock_timestamp(email, actor) do
    Repo.query(
      """
      UPDATE #{@table}
         SET revoked_at = clock_timestamp(), revoked_by = $2,
             updated_by = $2, updated_at = clock_timestamp(),
             history = history || jsonb_build_array(jsonb_build_object(
               'at', now(), 'action', 'revoke', 'role', role, 'by', $2::text
             ))
       WHERE email = $1 AND revoked_at IS NULL
      """,
      [email, actor]
    )
  end

  defp assert_check_violation(query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: :check_violation}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end
end
