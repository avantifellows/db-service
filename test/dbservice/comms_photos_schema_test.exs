defmodule Dbservice.CommsPhotosSchemaTest do
  use Dbservice.DataCase, async: false

  test "allows one live portrait per student per variant" do
    scope = insert_scope()
    assert {:ok, %{rows: [[first_id]]}} = insert_portrait(scope, "colour")
    assert {:ok, _} = insert_portrait(scope, "bnw")

    assert_constraint(:unique_violation, fn -> insert_portrait(scope, "colour") end)

    Repo.query!(
      "UPDATE comms_photos SET deleted_at = now(), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
      [first_id]
    )

    assert {:ok, _} = insert_portrait(scope, "colour")
  end

  test "keeps each kind's fields consistent" do
    scope = insert_scope()

    assert_constraint(:check_violation, fn -> insert_photo(scope, %{kind: "selfie"}) end)

    assert_constraint(:check_violation, fn ->
      insert_photo(scope, %{kind: "student_portrait", student_id: scope.student_id})
    end)

    assert_constraint(:check_violation, fn ->
      insert_photo(scope, %{
        kind: "student_portrait",
        student_id: scope.student_id,
        variant: "sepia"
      })
    end)

    assert_constraint(:check_violation, fn ->
      insert_photo(scope, %{kind: "event", student_id: scope.student_id, variant: "colour"})
    end)

    assert_constraint(:check_violation, fn -> insert_photo(scope, %{kind: "event"}) end)
    assert_constraint(:check_violation, fn -> insert_photo(scope, %{kind: "visit"}) end)
  end

  test "a photo or event needs a school, a centre, or both" do
    scope = insert_scope()
    centre_id = insert_centre!()

    assert_constraint(:check_violation, fn ->
      insert_photo(%{scope | school_id: nil}, %{
        kind: "event",
        event_id: insert_event!(scope.school_id)
      })
    end)

    assert {:ok, _} =
             insert_photo(%{scope | school_id: nil}, %{
               kind: "student_portrait",
               student_id: scope.student_id,
               variant: "colour",
               centre_id: centre_id
             })

    assert {:ok, _} =
             insert_photo(scope, %{
               kind: "student_portrait",
               student_id: scope.student_id,
               variant: "bnw",
               centre_id: centre_id
             })

    assert_constraint(:check_violation, fn ->
      Repo.query(
        "INSERT INTO comms_photo_events (name, created_by_email) VALUES ('Diwali', 'ops@avantifellows.org')"
      )
    end)
  end

  test "a source id is never reused, even after the photo is deleted" do
    scope = insert_scope()
    seed = %{source: "seed-2026", source_ref: "drive-file-1"}

    assert {:ok, %{rows: [[id]]}} = insert_portrait(scope, "colour", seed)

    Repo.query!(
      "UPDATE comms_photos SET deleted_at = now(), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
      [id]
    )

    assert_constraint(:unique_violation, fn -> insert_portrait(scope, "colour", seed) end)

    assert_constraint(:check_violation, fn ->
      insert_portrait(scope, "bnw", %{source: "seed-2026"})
    end)
  end

  test "rejects a malformed md5 and a half-recorded delete" do
    scope = insert_scope()

    assert_constraint(:check_violation, fn -> insert_portrait(scope, "colour", %{md5: "ABC"}) end)

    assert {:ok, %{rows: [[id]]}} = insert_portrait(scope, "colour")

    assert_constraint(:check_violation, fn ->
      Repo.query("UPDATE comms_photos SET deleted_at = now() WHERE id = $1", [id])
    end)
  end

  test "tags a student once per photo" do
    scope = insert_scope()
    event_id = insert_event!(scope.school_id)
    {:ok, %{rows: [[photo_id]]}} = insert_photo(scope, %{kind: "event", event_id: event_id})

    assert {:ok, _} = tag(photo_id, scope.student_id)
    assert_constraint(:unique_violation, fn -> tag(photo_id, scope.student_id) end)
  end

  defp insert_portrait(scope, variant, extra \\ %{}) do
    insert_photo(
      scope,
      Map.merge(
        %{kind: "student_portrait", student_id: scope.student_id, variant: variant},
        extra
      )
    )
  end

  defp insert_photo(scope, fields) do
    key = "lms-documents/photos/#{System.unique_integer([:positive])}.jpg"

    Repo.query(
      """
      INSERT INTO comms_photos
        (kind, student_id, variant, school_id, centre_id, event_id, s3_key, md5, mime_type,
         byte_size, source, source_ref, uploaded_by_email)
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, 'image/jpeg', 1024, $9, $10, 'ops@avantifellows.org')
      RETURNING id
      """,
      [
        fields[:kind],
        fields[:student_id],
        fields[:variant],
        scope.school_id,
        fields[:centre_id],
        fields[:event_id],
        key,
        Map.get(fields, :md5, "0123456789abcdef0123456789abcdef"),
        Map.get(fields, :source, "upload"),
        fields[:source_ref]
      ]
    )
  end

  defp tag(photo_id, student_id) do
    Repo.query(
      """
      INSERT INTO comms_photo_students (photo_id, student_id, added_by_email)
      VALUES ($1, $2, 'comms@avantifellows.org')
      """,
      [photo_id, student_id]
    )
  end

  defp insert_event!(school_id) do
    Repo.query!(
      """
      INSERT INTO comms_photo_events (name, held_on, school_id, created_by_email)
      VALUES ('Diwali celebration', '2026-11-06', $1, 'comms@avantifellows.org')
      RETURNING id
      """,
      [school_id]
    ).rows
    |> hd()
    |> hd()
  end

  defp insert_school! do
    Repo.query!("INSERT INTO school (inserted_at, updated_at) VALUES (now(), now()) RETURNING id").rows
    |> hd()
    |> hd()
  end

  defp insert_scope do
    [[student_user_id]] =
      Repo.query!(
        "INSERT INTO \"user\" (inserted_at, updated_at) VALUES (now(), now()) RETURNING id"
      ).rows

    [[student_id]] =
      Repo.query!(
        "INSERT INTO student (user_id, inserted_at, updated_at) VALUES ($1, now(), now()) RETURNING id",
        [student_user_id]
      ).rows

    %{student_id: student_id, school_id: insert_school!()}
  end

  defp insert_centre! do
    [[id]] =
      Repo.query!(
        "INSERT INTO centres (name, inserted_at, updated_at) VALUES ('City centre', now(), now()) RETURNING id"
      ).rows

    id
  end

  defp assert_constraint(code, query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: ^code}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end
end
