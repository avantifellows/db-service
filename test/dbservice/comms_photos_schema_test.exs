defmodule Dbservice.CommsPhotosSchemaTest do
  use Dbservice.DataCase, async: false

  test "allows one live portrait per student per variant" do
    scope = insert_scope()
    assert {:ok, %{rows: [[first_id]]}} = insert_portrait(scope, "colour")
    assert {:ok, _} = insert_portrait(scope, "bnw")

    assert_constraint(:unique_violation, fn -> insert_portrait(scope, "colour") end)

    Repo.query!(
      "UPDATE comms_photos SET deleted_at = (now() AT TIME ZONE 'UTC'), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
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
    centre_id = insert_centre!(scope.school_id)

    assert_constraint(:check_violation, fn ->
      insert_photo(%{scope | school_id: nil}, %{
        kind: "student_portrait",
        student_id: scope.student_id,
        variant: "cutout"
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
      "UPDATE comms_photos SET deleted_at = (now() AT TIME ZONE 'UTC'), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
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
      Repo.query(
        "UPDATE comms_photos SET deleted_at = (now() AT TIME ZONE 'UTC') WHERE id = $1",
        [id]
      )
    end)
  end

  test "tags a student once per photo" do
    scope = insert_scope()
    event_id = insert_event!(scope.school_id)
    {:ok, %{rows: [[photo_id]]}} = insert_photo(scope, %{kind: "event", event_id: event_id})

    assert {:ok, _} = tag(photo_id, scope.student_id)
    assert_constraint(:unique_violation, fn -> tag(photo_id, scope.student_id) end)
  end

  test "an event photo takes its event's school and centre, and moves with it" do
    scope = insert_scope()
    centre_id = insert_centre!(scope.school_id)
    event_id = insert_event!(scope.school_id)

    {:ok, %{rows: [[photo_id]]}} =
      insert_photo(%{scope | school_id: insert_school!()}, %{
        kind: "event",
        event_id: event_id,
        centre_id: centre_id
      })

    assert place(photo_id) == [scope.school_id, nil]

    Repo.query!("UPDATE comms_photo_events SET centre_id = $1 WHERE id = $2", [
      centre_id,
      event_id
    ])

    assert place(photo_id) == [scope.school_id, centre_id]
  end

  test "a centre must be in the photo's or event's school" do
    scope = insert_scope()
    elsewhere = insert_centre!(insert_school!())

    assert_constraint(:check_violation, fn ->
      insert_portrait(scope, "colour", %{centre_id: elsewhere})
    end)

    assert_constraint(:check_violation, fn ->
      Repo.query(
        "INSERT INTO comms_photo_events (name, school_id, centre_id, created_by_email) VALUES ('Diwali', $1, $2, 'ops@avantifellows.org')",
        [scope.school_id, elsewhere]
      )
    end)
  end

  test "a photo can still be deleted after its centre moves to another school" do
    scope = insert_scope()
    centre_id = insert_centre!(scope.school_id)
    {:ok, %{rows: [[photo_id]]}} = insert_portrait(scope, "colour", %{centre_id: centre_id})
    event_id = insert_event!(scope.school_id)

    Repo.query!("UPDATE comms_photo_events SET centre_id = $1 WHERE id = $2", [
      centre_id,
      event_id
    ])

    {:ok, _} = insert_photo(scope, %{kind: "event", event_id: event_id})

    Repo.query!("UPDATE centres SET school_id = $1 WHERE id = $2", [insert_school!(), centre_id])

    assert {:ok, _} =
             Repo.query(
               "UPDATE comms_photos SET deleted_at = (now() AT TIME ZONE 'UTC'), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
               [photo_id]
             )

    assert {:ok, _} = insert_photo(scope, %{kind: "event", event_id: event_id})
  end

  test "keeps updated_at current, and tagging or untagging touches the photo" do
    scope = insert_scope()

    {:ok, %{rows: [[photo_id]]}} =
      insert_photo(scope, %{kind: "event", event_id: insert_event!(scope.school_id)})

    backdate(photo_id)

    Repo.query!("UPDATE comms_photos SET description = 'Lamps' WHERE id = $1", [photo_id])
    assert recent?(photo_id)

    backdate(photo_id)
    assert {:ok, _} = tag(photo_id, scope.student_id)
    assert recent?(photo_id)

    backdate(photo_id)
    Repo.query!("DELETE FROM comms_photo_students WHERE photo_id = $1", [photo_id])
    assert recent?(photo_id)
  end

  test "an event can't be deleted while it has live photos" do
    scope = insert_scope()
    event_id = insert_event!(scope.school_id)
    {:ok, %{rows: [[photo_id]]}} = insert_photo(scope, %{kind: "event", event_id: event_id})

    delete_event =
      "UPDATE comms_photo_events SET deleted_at = (now() AT TIME ZONE 'UTC'), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1"

    assert_constraint(:check_violation, fn -> Repo.query(delete_event, [event_id]) end)

    Repo.query!(
      "UPDATE comms_photos SET deleted_at = (now() AT TIME ZONE 'UTC'), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
      [photo_id]
    )

    assert {:ok, _} = Repo.query(delete_event, [event_id])

    assert_constraint(:check_violation, fn ->
      insert_photo(scope, %{kind: "event", event_id: event_id})
    end)

    assert_constraint(:check_violation, fn ->
      Repo.query(
        "UPDATE comms_photos SET deleted_at = NULL, deleted_by_email = NULL WHERE id = $1",
        [photo_id]
      )
    end)
  end

  test "deleting a student with a portrait or a school with photos is refused; tags go with the student" do
    scope = insert_scope()

    {:ok, %{rows: [[photo_id]]}} =
      insert_photo(scope, %{kind: "event", event_id: insert_event!(scope.school_id)})

    tagged = insert_scope()
    {:ok, _} = tag(photo_id, tagged.student_id)

    student = Repo.get!(Dbservice.Users.Student, tagged.student_id)
    assert {:ok, _} = Dbservice.Users.delete_student(student)

    assert Repo.query!("SELECT count(*) FROM comms_photo_students WHERE photo_id = $1", [photo_id]).rows ==
             [[0]]

    {:ok, _} = insert_portrait(scope, "colour")
    student = Repo.get!(Dbservice.Users.Student, scope.student_id)

    assert {:error, %Ecto.Changeset{errors: [id: {msg, _}]}} =
             Dbservice.Users.delete_student(student)

    assert msg =~ "centre photos"

    school = Repo.get!(Dbservice.Schools.School, scope.school_id)
    assert {:error, %Ecto.Changeset{}} = Dbservice.Schools.delete_school(school)
  end

  test "photos the LMS deleted over a week ago are erased with the student or school; newer ones still refuse" do
    scope = insert_scope()
    {:ok, %{rows: [[portrait_id]]}} = insert_portrait(scope, "colour")
    event_id = insert_event!(scope.school_id)

    {:ok, %{rows: [[event_photo_id]]}} =
      insert_photo(scope, %{kind: "event", event_id: event_id})

    soft_delete = fn table, id, at ->
      Repo.query!(
        "UPDATE #{table} SET deleted_at = $2, deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
        [id, at]
      )
    end

    yesterday = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day)
    last_month = NaiveDateTime.add(NaiveDateTime.utc_now(), -31, :day)

    # Deleted yesterday: the CRM may not have read the tombstone yet, so it stays.
    soft_delete.("comms_photos", portrait_id, yesterday)
    student = Repo.get!(Dbservice.Users.Student, scope.student_id)

    assert {:error, %Ecto.Changeset{errors: [id: {msg, _}]}} =
             Dbservice.Users.delete_student(student)

    assert msg =~ "last 30 days"

    soft_delete.("comms_photos", portrait_id, last_month)
    soft_delete.("comms_photos", event_photo_id, last_month)
    soft_delete.("comms_photo_events", event_id, last_month)

    assert {:ok, _} = Dbservice.Users.delete_student(student)

    Repo.query!("UPDATE school SET code = 'ERASE1' WHERE id = $1", [scope.school_id])
    assert {:ok, _} = Dbservice.Schools.delete_school_by_code("ERASE1")

    assert Repo.query!(
             "SELECT (SELECT count(*) FROM comms_photos WHERE id = ANY($1)), (SELECT count(*) FROM comms_photo_events WHERE id = $2)",
             [[portrait_id, event_photo_id], event_id]
           ).rows == [[0, 0]]
  end

  test "a school with a recently deleted photo is refused, with the reason" do
    scope = insert_scope()
    {:ok, %{rows: [[photo_id]]}} = insert_portrait(scope, "bnw")

    Repo.query!(
      "UPDATE comms_photos SET deleted_at = (now() AT TIME ZONE 'UTC'), deleted_by_email = 'ops@avantifellows.org' WHERE id = $1",
      [photo_id]
    )

    Repo.query!("UPDATE school SET code = 'ERASE2' WHERE id = $1", [scope.school_id])
    assert {:error, msg} = Dbservice.Schools.delete_school_by_code("ERASE2")
    assert msg =~ "1 centre photo(s)"
    school = Repo.get!(Dbservice.Schools.School, scope.school_id)
    assert {:error, %Ecto.Changeset{}} = Dbservice.Schools.delete_school(school)
  end

  defp place(photo_id) do
    Repo.query!("SELECT school_id, centre_id FROM comms_photos WHERE id = $1", [photo_id]).rows
    |> hd()
  end

  defp backdate(photo_id) do
    Repo.query!("ALTER TABLE comms_photos DISABLE TRIGGER comms_photos_touch")
    Repo.query!("UPDATE comms_photos SET updated_at = '2000-01-01' WHERE id = $1", [photo_id])
    Repo.query!("ALTER TABLE comms_photos ENABLE TRIGGER comms_photos_touch")
  end

  defp recent?(photo_id) do
    [[updated_at]] =
      Repo.query!("SELECT updated_at FROM comms_photos WHERE id = $1", [photo_id]).rows

    updated_at.year > 2000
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

  defp insert_centre!(school_id) do
    [[id]] =
      Repo.query!(
        "INSERT INTO centres (name, school_id, inserted_at, updated_at) VALUES ('Centre', $1, now(), now()) RETURNING id",
        [school_id]
      ).rows

    id
  end

  defp assert_constraint(code, query) do
    assert {:error, {:error, %Postgrex.Error{postgres: %{code: ^code}}}} =
             Repo.transaction(fn -> Repo.rollback(query.()) end, mode: :savepoint)
  end
end
