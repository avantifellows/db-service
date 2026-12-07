defmodule Dbservice.CareerCatalystPermissionChangesSchemaTest do
  use Dbservice.DataCase, async: false

  @table "career_catalyst_permission_changes"

  test "records a grant with its role" do
    assert {:ok, %{rows: [[id]]}} =
             insert_change("a@example.org", "grant", "admin", "pritam@example.org")

    assert Repo.query!("SELECT email, action, role, actor FROM #{@table} WHERE id = $1", [id]).rows ==
             [["a@example.org", "grant", "admin", "pritam@example.org"]]
  end

  test "records a revoke with no role" do
    assert {:ok, %{rows: [[id]]}} =
             insert_change("a@example.org", "revoke", nil, "pritam@example.org")

    assert Repo.query!("SELECT action, role FROM #{@table} WHERE id = $1", [id]).rows == [
             ["revoke", nil]
           ]
  end

  test "rejects a grant with no role" do
    assert_constraint(:check_violation, fn ->
      insert_change("b@example.org", "grant", nil, "pritam@example.org")
    end)
  end

  test "rejects a grant with an unknown role" do
    assert_constraint(:check_violation, fn ->
      insert_change("b@example.org", "grant", "superadmin", "pritam@example.org")
    end)
  end

  test "rejects a revoke that carries a role" do
    assert_constraint(:check_violation, fn ->
      insert_change("c@example.org", "revoke", "admin", "pritam@example.org")
    end)
  end

  test "rejects an action other than grant or revoke" do
    assert_constraint(:check_violation, fn ->
      insert_change("d@example.org", "oops", nil, "pritam@example.org")
    end)
  end

  test "rejects a blank, mixed-case or padded email or actor" do
    for email <- ["   ", "Mixed@Example.org", " padded@example.org "] do
      assert_constraint(:check_violation, fn ->
        insert_change(email, "revoke", nil, "pritam@example.org")
      end)
    end

    for actor <- ["   ", "Mixed@Example.org", " padded@example.org "] do
      assert_constraint(:check_violation, fn ->
        insert_change("e@example.org", "revoke", nil, actor)
      end)
    end
  end

  test "rejects every UPDATE and DELETE of a row" do
    {:ok, %{rows: [[id]]}} =
      insert_change("f@example.org", "grant", "viewer", "pritam@example.org")

    for statement <- [
          "UPDATE #{@table} SET actor = actor WHERE id = $1",
          "UPDATE #{@table} SET role = 'admin' WHERE id = $1",
          "DELETE FROM #{@table} WHERE id = $1"
        ] do
      assert_constraint(:check_violation, fn -> Repo.query(statement, [id]) end)
    end

    assert Repo.query!("SELECT action, role, actor FROM #{@table} WHERE id = $1", [id]).rows ==
             [["grant", "viewer", "pritam@example.org"]]
  end

  defp insert_change(email, action, role, actor) do
    Repo.query(
      """
      INSERT INTO #{@table} (email, action, role, actor)
      VALUES ($1, $2, $3, $4)
      RETURNING id
      """,
      [email, action, role, actor]
    )
  end

  defp assert_constraint(code, query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: ^code}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end
end
