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

  test "defaults history to an empty array and stamps updated_at" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("hist@example.org", "viewer")

    assert Repo.query!(
             "SELECT history, updated_at IS NOT NULL, updated_by FROM #{@table} WHERE id = $1",
             [id]
           ).rows == [[[], true, nil]]
  end

  test "every update stamps updated_at and appends a timestamped history entry" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("grow@example.org", "viewer")

    %{rows: [[inserted_updated_at]]} =
      Repo.query!("SELECT updated_at FROM #{@table} WHERE id = $1", [id])

    # clock_timestamp() here, not now(): this whole test runs inside one sandboxed transaction, and now() is
    # fixed for a transaction's entire duration, so it can't prove an UPDATE actually set updated_at rather than
    # leaving the insert's default in place. In the app, plain now() is correct (each request is its own
    # transaction).
    assert {:ok, _} =
             Repo.query(
               """
               UPDATE #{@table}
                  SET role = 'admin', updated_by = 'actor@example.org', updated_at = clock_timestamp(),
                      history = history || jsonb_build_array(
                        jsonb_build_object('at', now(), 'action', 'grant', 'role', 'admin', 'by', 'actor@example.org')
                      )
                WHERE id = $1
               """,
               [id]
             )

    assert {:ok, _} =
             Repo.query(
               """
               UPDATE #{@table}
                  SET revoked_at = now(), revoked_by = 'actor@example.org', updated_by = 'actor@example.org',
                      updated_at = clock_timestamp(),
                      history = history || jsonb_build_array(
                        jsonb_build_object('at', now(), 'action', 'revoke', 'by', 'actor@example.org')
                      )
                WHERE id = $1
               """,
               [id]
             )

    assert %{rows: [[2, true, true, updated_at]]} =
             Repo.query!(
               """
               SELECT jsonb_array_length(history),
                      history -> 0 ->> 'at' IS NOT NULL,
                      history -> 1 ->> 'at' IS NOT NULL,
                      updated_at
                 FROM #{@table} WHERE id = $1
               """,
               [id]
             )

    assert NaiveDateTime.compare(updated_at, inserted_updated_at) == :gt
  end

  test "accepts a null updated_by, rejects a mixed-case one" do
    assert {:ok, %{rows: [[id]]}} = insert_permission("updby@example.org", "viewer")

    assert_check_violation(fn ->
      Repo.query("UPDATE #{@table} SET updated_by = 'Admin@Example.org' WHERE id = $1", [id])
    end)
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
      INSERT INTO #{@table} (email, role, created_by, revoked_by)
      VALUES ($1, $2, $3, $4)
      RETURNING id
      """,
      [email, role, created_by, revoked_by]
    )
  end

  defp assert_check_violation(query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: :check_violation}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end
end
