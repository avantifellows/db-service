defmodule DbserviceWeb.LmsStudentIngestionControllerTest do
  use DbserviceWeb.ConnCase

  import Ecto.Query

  alias Dbservice.AuthGroups
  alias Dbservice.Batches.Batch
  alias Dbservice.EnrollmentRecords.EnrollmentRecord
  alias Dbservice.G10Boards
  alias Dbservice.Grades.Grade
  alias Dbservice.Groups.Group
  alias Dbservice.Groups.AuthGroup
  alias Dbservice.LmsStudentRegistrationMode
  alias Dbservice.Products.Product
  alias Dbservice.Repo
  alias Dbservice.Schools.School
  alias Dbservice.Users
  alias Dbservice.Users.User
  alias Dbservice.Users.Student

  setup do
    Repo.get_by(Dbservice.Statuses.Status, title: :enrolled) ||
      Repo.insert!(%Dbservice.Statuses.Status{title: :enrolled})

    :ok
  end

  describe "POST /api/lms/students/bulk-create-with-enrollments" do
    test "rejects a registration-mode mismatch before validating the bulk payload", %{conn: conn} do
      before_students = Repo.aggregate(Student, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1",
          "rows" => "not-a-list",
          "school" => %{"code" => "missing", "udise_code" => "invalid"}
        })
        |> json_response(409)

      assert response["error"]["code"] == "registration_mode_mismatch"
      assert is_binary(response["error"]["message"])
      assert Map.keys(response) == ["error"]
      assert Enum.sort(Map.keys(response["error"])) == ["code", "message"]
      refute Map.has_key?(response, "results")
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
    end

    test "rejects missing and non-string registration handshake values before any write", %{
      conn: conn
    } do
      before_users = Repo.aggregate(User, :count, :id)
      before_students = Repo.aggregate(Student, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      malformed_handshakes = [
        %{"registration_mode_version" => "1"},
        %{"registration_mode" => "approved"},
        %{"registration_mode" => "future", "registration_mode_version" => "1"},
        %{"registration_mode" => "approved", "registration_mode_version" => "2"},
        %{"registration_mode" => 123, "registration_mode_version" => "1"},
        %{"registration_mode" => "approved", "registration_mode_version" => 1}
      ]

      Enum.each(malformed_handshakes, fn handshake ->
        response =
          conn
          |> recycle()
          |> post(
            "/api/lms/students/bulk-create-with-enrollments",
            Map.merge(handshake, %{
              "rows" => "not-a-list",
              "school" => %{"code" => "missing", "udise_code" => "invalid"}
            })
          )
          |> json_response(409)

        assert response["error"]["code"] == "registration_mode_mismatch"
        assert is_binary(response["error"]["message"])
        assert Enum.sort(Map.keys(response["error"])) == ["code", "message"]
        refute Map.has_key?(response, "results")
      end)

      assert Repo.aggregate(User, :count, :id) == before_users
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
    end

    test "ships Phone Registration Mode as the default and keeps the override test-only", %{
      conn: conn
    } do
      assert LmsStudentRegistrationMode.production_active_mode() == "phone"
      assert LmsStudentRegistrationMode.active_mode() == "phone"

      default_response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", %{
          "registration_mode" => "phone",
          "registration_mode_version" => "1",
          "rows" => "not-a-list"
        })
        |> json_response(400)

      assert default_response["error"] == "rows must be a list"

      mismatch_response =
        conn
        |> recycle()
        |> post("/api/lms/students/bulk-create-with-enrollments", %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1",
          "rows" => "not-a-list"
        })
        |> json_response(409)

      assert mismatch_response["error"]["code"] == "registration_mode_mismatch"

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      assert LmsStudentRegistrationMode.active_mode() == "approved"

      response =
        conn
        |> recycle()
        |> post("/api/lms/students/bulk-create-with-enrollments", %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1",
          "rows" => "not-a-list"
        })
        |> json_response(400)

      assert response["error"] == "rows must be a list"
      assert LmsStudentRegistrationMode.production_active_mode() == "phone"
    end

    test "creates a phone-mode row with a phone-based Student identity", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      row =
        valid_row()
        |> Map.drop(["pen_number", "g10_roll_no", "annual_family_income"])
        |> Map.put("phone", " 9876543210 ")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [row]) |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 1,
               "created" => 1,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 0
             }

      assert [%{"status" => "created", "normalized" => normalized}] = response["results"]
      assert normalized["phone"] == "9876543210"
      assert normalized["student_id"] == "9876543210"
      assert normalized["g12_graduating_year"] == 2028

      student = Repo.get_by!(Student, student_id: "9876543210")
      assert student.g12_graduating_year == 2028
      assert Repo.get!(User, student.user_id).phone == "9876543210"

      enrollment_count =
        Repo.aggregate(
          from(e in EnrollmentRecord, where: e.user_id == ^student.user_id),
          :count,
          :id
        )

      group_user_count =
        Repo.aggregate(
          from(gu in Dbservice.Groups.GroupUser, where: gu.user_id == ^student.user_id),
          :count,
          :id
        )

      assert enrollment_count == 5

      status_row =
        Repo.one!(
          from(e in EnrollmentRecord,
            where: e.user_id == ^student.user_id and e.group_type == "status" and e.is_current
          )
        )

      assert status_row.group_id == Repo.get_by!(Dbservice.Statuses.Status, title: :enrolled).id
      assert status_row.start_date == ~D[2026-07-01]
      assert student.status == "enrolled"
      assert group_user_count == 4

      audit =
        Repo.one!(
          from(a in Dbservice.LmsStudentWriteAudit,
            where: a.row_number == 2,
            select: a
          )
        )

      assert audit.created_values["status_enrollment_id"] == status_row.id
      assert audit.created_values["phone"] == "9876543210"
      assert audit.created_values["student_id"] == "9876543210"
    end

    test "rolls back the phone-mode graph when its audit is invalid", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      before_users = Repo.aggregate(User, :count, :id)
      before_students = Repo.aggregate(Student, :count, :id)
      before_enrollments = Repo.aggregate(EnrollmentRecord, :count, :id)
      before_group_users = Repo.aggregate(Dbservice.Groups.GroupUser, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      request =
        payload(school, [phone_row("9876543210", %{})])
        |> Map.put("registration_mode", "phone")
        |> put_in(["actor", "email"], nil)

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", request)
        |> json_response(200)

      assert response["totals"]["rejected"] == 1
      assert Repo.aggregate(User, :count, :id) == before_users
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(EnrollmentRecord, :count, :id) == before_enrollments
      assert Repo.aggregate(Dbservice.Groups.GroupUser, :count, :id) == before_group_users
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
      refute Repo.get_by(Student, student_id: "9876543210")
    end

    test "classifies phone matches by School and EnableStudents scope", %{conn: conn} do
      school = insert_eligible_school!()

      other_school =
        insert_school!(%{
          code: "JNV999",
          name: "JNV Other",
          udise_code: "99999999999",
          district_code: "D999",
          district: "Jaipur",
          state_code: "RJ",
          state: "Rajasthan"
        })

      enable_students = insert_auth_group!("EnableStudents")
      other_auth_group = insert_auth_group!("OtherStudents")
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {same_school_user, same_school_student} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: "9876543210",
          grade_id: grade.id,
          stream: "engineering"
        })

      {other_school_user, other_school_student} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: "9876543211",
          grade_id: grade.id,
          stream: "engineering"
        })

      {different_group_user, _different_group_student} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: "9876543212",
          grade_id: grade.id,
          stream: "engineering"
        })

      Repo.update!(Ecto.Changeset.change(same_school_user, phone: "9876543210"))
      Repo.update!(Ecto.Changeset.change(other_school_user, phone: "9876543211"))
      Repo.update!(Ecto.Changeset.change(different_group_user, phone: "9876543212"))

      enroll_existing_student!(same_school_user, school, batch, grade, enable_students)
      enroll_existing_student!(other_school_user, other_school, batch, grade, enable_students)
      enroll_auth_group_only!(different_group_user, other_auth_group)

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            phone_row("9876543210", %{"row_number" => 2}),
            phone_row("9876543211", %{"row_number" => 3}),
            phone_row("9876543212", %{"row_number" => 4})
          ])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 3,
               "created" => 1,
               "duplicate_in_file" => 0,
               "already_exists" => 1,
               "rejected" => 1
             }

      assert Enum.map(response["results"], & &1["status"]) == [
               "already_exists",
               "rejected",
               "created"
             ]

      same_match = Enum.at(response["results"], 0)["existing_match"]
      other_match = Enum.at(response["results"], 1)["existing_match"]

      assert Map.keys(same_match) |> Enum.sort() ==
               ~w(district grade program school_code school_name state stream udise_code)

      assert same_match == %{
               "school_code" => school.code,
               "school_name" => school.name,
               "udise_code" => school.udise_code,
               "district" => school.district,
               "state" => school.state,
               "grade" => 11,
               "program" => "JNV NVS",
               "stream" => "engineering"
             }

      assert other_match["school_code"] == other_school.code
      refute Map.has_key?(other_match, "student_pk_id")
      refute Map.has_key?(other_match, "user_id")
      refute Map.has_key?(other_match, "student_id")
      refute Map.has_key?(other_match, "phone")
      refute Map.has_key?(other_match, "pen_number")
      refute Map.has_key?(other_match, "g10_roll_no")

      assert Repo.aggregate(
               from(s in Student, where: s.student_id == "9876543212"),
               :count,
               :id
             ) == 2

      assert Repo.get!(Student, same_school_student.id).student_id == "9876543210"
      assert Repo.get!(Student, other_school_student.id).student_id == "9876543211"
    end

    test "rejects every row sharing a normalized phone before any write", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      before_students = Repo.aggregate(Student, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            phone_row(" 9876543210 ", %{"row_number" => 2}),
            phone_row("9876543210", %{"row_number" => 3})
          ])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 2,
               "created" => 0,
               "duplicate_in_file" => 2,
               "already_exists" => 0,
               "rejected" => 0
             }

      assert Enum.map(response["results"], & &1["status"]) == [
               "duplicate_in_file",
               "duplicate_in_file"
             ]

      assert Enum.map(response["results"], & &1["duplicate_identifiers"]) == [
               ["Phone"],
               ["Phone"]
             ]

      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
    end

    test "finds historical EnableStudents ownership after program dropout", %{conn: conn} do
      school = insert_eligible_school!()
      enable_students = insert_auth_group!("EnableStudents")
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: "9876543210",
          grade_id: grade.id,
          stream: "engineering",
          status: "dropout"
        })

      Repo.update!(Ecto.Changeset.change(user, phone: "9876543210"))
      enroll_existing_student!(user, school, batch, grade, enable_students)

      from(e in EnrollmentRecord, where: e.user_id == ^user.id)
      |> Repo.update_all(set: [is_current: false, end_date: ~D[2026-08-01]])

      from(gu in Dbservice.Groups.GroupUser,
        join: g in Group,
        on: g.id == gu.group_id,
        where: gu.user_id == ^user.id and g.type == "batch" and g.child_id == ^batch.id
      )
      |> Repo.delete_all()

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [phone_row("9876543210", %{})])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["already_exists"] == 1
      assert hd(response["results"])["existing_match"]["school_code"] == school.code
      assert Repo.aggregate(Student, :count, :id) == 1
      assert Repo.get!(Student, student.id).status == "dropout"
    end

    test "enforces the phone-mode field and phone validation gates per row", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      restricted_row =
        phone_row("9876543201", %{"row_number" => 2})
        |> Map.put("pen_number", "")

      unknown_row =
        phone_row("9876543202", %{"row_number" => 3})
        |> Map.put("legacy_key", "ignored in approved mode only")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            restricted_row,
            unknown_row,
            phone_row("5123456789", %{"row_number" => 4}),
            phone_row("987-654-3205", %{"row_number" => 5}),
            phone_row(9_876_543_206, %{"row_number" => 6}),
            phone_row(" 9876543207 ", %{"row_number" => 7})
          ])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 6,
               "created" => 1,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 5
             }

      assert Enum.map(response["results"], & &1["status"]) == [
               "rejected",
               "rejected",
               "rejected",
               "rejected",
               "rejected",
               "created"
             ]

      assert Enum.at(response["results"], 0)["row_errors"] == [
               "Restricted fields are not allowed in phone mode: pen_number"
             ]

      assert Enum.at(response["results"], 1)["row_errors"] == [
               "Unknown fields are not allowed in phone mode: legacy_key"
             ]

      created_values =
        Repo.one!(
          from(a in Dbservice.LmsStudentWriteAudit,
            where: a.row_number == 7,
            select: a.created_values
          )
        )

      refute Map.has_key?(created_values, "pen_number")
      refute Map.has_key?(created_values, "g10_roll_no")
      assert created_values["annual_family_income"] == nil
      assert created_values["phone"] == "9876543207"
    end

    test "keeps Approved-mode silent-ignore behavior for unknown row keys", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [Map.put(valid_row(), "legacy_key", "ignored")])
        )
        |> json_response(200)

      assert response["totals"]["created"] == 1
      assert Repo.get_by!(Student, student_id: "202812345678")
      refute Map.has_key?(hd(response["results"])["normalized"], "legacy_key")
    end

    test "rejects a derived Student ID that does not match the canonical phone", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            phone_row("9876543210", %{"student_id" => "9876543211"})
          ])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["rejected"] == 1

      assert response["results"] |> hd() |> Map.get("row_errors") == [
               "Student ID must match the normalized phone number"
             ]

      assert Repo.aggregate(Student, :count, :id) == 0
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "passes enrollment dates through and derives graduating years for both grades", %{
      conn: conn
    } do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      grade_11 = insert_grade!(11)
      grade_12 = insert_grade!(12)
      batch_11 = insert_nvs_batch!(11, "engineering")

      batch_12 =
        insert_nvs_batch!(12, "engineering")
        |> Ecto.Changeset.change(batch_id: "EnableStudents_TP_2028_engg_A002")
        |> Repo.update!()

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      first_response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [phone_row("9876543210", %{"grade" => 11})])
          |> Map.merge(%{
            "registration_mode" => "phone",
            "academic_year" => "2025-2026",
            "start_date" => "2026-03-31"
          })
        )
        |> json_response(200)

      assert first_response["totals"]["created"] == 1
      first_student = Repo.get_by!(Student, student_id: "9876543210")
      assert first_student.g12_graduating_year == 2027

      first_enrollments =
        Repo.all(
          from(e in EnrollmentRecord,
            where:
              e.user_id == ^first_student.user_id and e.group_type in ["school", "batch", "grade"],
            select: {e.group_type, e.group_id, e.academic_year, e.start_date}
          )
        )

      assert {"school", school.id, "2025-2026", ~D[2026-03-31]} in first_enrollments
      assert {"batch", batch_11.id, "2025-2026", ~D[2026-03-31]} in first_enrollments
      assert {"grade", grade_11.id, "2025-2026", ~D[2026-03-31]} in first_enrollments

      second_response =
        conn
        |> recycle()
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [phone_row("9876543211", %{"grade" => 12})])
          |> Map.merge(%{
            "registration_mode" => "phone",
            "academic_year" => "2026-2027",
            "start_date" => "2026-04-01"
          })
        )
        |> json_response(200)

      assert second_response["totals"]["created"] == 1
      second_student = Repo.get_by!(Student, student_id: "9876543211")
      assert second_student.g12_graduating_year == 2027

      assert Repo.one!(
               from(e in EnrollmentRecord,
                 where:
                   e.user_id == ^second_student.user_id and e.group_type == "batch" and
                     e.group_id == ^batch_12.id,
                 select: {e.academic_year, e.start_date}
               )
             ) == {"2026-2027", ~D[2026-04-01]}

      assert Repo.one!(
               from(e in EnrollmentRecord,
                 where:
                   e.user_id == ^second_student.user_id and e.group_type == "grade" and
                     e.group_id == ^grade_12.id,
                 select: {e.academic_year, e.start_date}
               )
             ) == {"2026-2027", ~D[2026-04-01]}
    end

    test "rejects a row with a non-string phone while processing neighboring rows", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      before_students = Repo.aggregate(Student, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      rows = [
        valid_row(%{
          "row_number" => 2,
          "pen_number" => "12345678901",
          "g10_roll_no" => "12345678",
          "phone" => 9_876_543_210
        }),
        valid_row(%{
          "row_number" => 3,
          "pen_number" => "12345678902",
          "g10_roll_no" => "87654321",
          "phone" => "9876543211"
        }),
        valid_row(%{
          "row_number" => 4,
          "pen_number" => "12345678903",
          "g10_roll_no" => "23456789",
          "phone" => "9876543212"
        })
      ]

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, rows))
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 3,
               "created" => 2,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 1
             }

      assert Enum.map(response["results"], & &1["status"]) == [
               "rejected",
               "created",
               "created"
             ]

      assert [error] = Enum.at(response["results"], 0)["row_errors"]
      assert is_binary(error)
      assert error != ""

      assert Repo.aggregate(Student, :count, :id) == before_students + 2
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits + 2
      refute Repo.get_by(Student, pen_number: "12345678901")
    end

    test "rejects an enrollment rollback without leaving partial records", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      before_users = Repo.aggregate(User, :count, :id)
      before_students = Repo.aggregate(Student, :count, :id)
      before_enrollments = Repo.aggregate(EnrollmentRecord, :count, :id)
      before_group_users = Repo.aggregate(Dbservice.Groups.GroupUser, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      request =
        school
        |> payload([valid_row(%{"pen_number" => "12345678904"})])
        |> Map.put("start_date", "not-a-date")

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", request)
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 1,
               "created" => 0,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 1
             }

      assert [
               %{
                 "status" => "rejected",
                 "row_errors" => ["Student could not be created. Please contact the admin"]
               }
             ] = response["results"]

      assert Repo.aggregate(User, :count, :id) == before_users
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(EnrollmentRecord, :count, :id) == before_enrollments
      assert Repo.aggregate(Dbservice.Groups.GroupUser, :count, :id) == before_group_users
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
      refute Repo.get_by(Student, pen_number: "12345678904")
    end

    test "accepts a legacy actor without a linked user id", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      request =
        school
        |> payload([valid_pen_row("12345678901", %{})])
        |> put_in(["actor", "user_id"], nil)

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", request)
        |> json_response(200)

      assert response["totals"]["created"] == 1
      assert Repo.one(from a in Dbservice.LmsStudentWriteAudit, select: a.actor_user_id) == nil
    end

    test "creates a PEN-only student for a current NVS program without Centre eligibility", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{
              "pen_number" => "12345678901",
              "apaar_id" => nil,
              "g10_board" => nil,
              "g10_roll_no" => nil,
              "stream" => "NDA"
            })
          ])
        )

      assert %{
               "totals" => %{"created" => 1},
               "results" => [
                 %{
                   "status" => "created",
                   "generated_student_id" => nil,
                   "normalized" => %{"pen_number" => "12345678901"}
                 }
               ]
             } = json_response(conn, 200)

      student = Repo.get_by!(Student, pen_number: "12345678901")
      assert student.student_id == nil
      assert student.apaar_id == nil
      assert student.stream == "nda"
    end

    test "missing actor metadata rolls back student creation", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      request =
        school
        |> payload([valid_pen_row("12345678909", %{"stream" => "nda"})])
        |> put_in(["actor", "email"], nil)

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", request)
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 1,
               "created" => 0,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 1
             }

      refute Repo.get_by(Student, pen_number: "12345678909")
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "requires a valid PEN or Grade 10 Roll Number and does not use APAAR as identity", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      rows = [
        valid_row(%{
          "row_number" => 2,
          "pen_number" => "01234567890",
          "apaar_id" => nil,
          "g10_roll_no" => nil,
          "stream" => "nda"
        }),
        valid_row(%{
          "row_number" => 3,
          "pen_number" => "12345",
          "apaar_id" => nil,
          "g10_roll_no" => nil,
          "stream" => "nda"
        }),
        valid_row(%{
          "row_number" => 4,
          "pen_number" => 12_345_678_901,
          "apaar_id" => nil,
          "g10_roll_no" => "87654321",
          "stream" => "nda"
        }),
        valid_row(%{
          "row_number" => 5,
          "pen_number" => nil,
          "apaar_id" => "123456789012",
          "g10_roll_no" => nil,
          "stream" => "nda"
        }),
        valid_pen_row("12345678909", %{
          "row_number" => 6,
          "g10_board" => "State Board"
        }),
        valid_row(%{
          "row_number" => 7,
          "pen_number" => nil,
          "g10_board" => nil,
          "g10_roll_no" => "12345678",
          "stream" => "nda"
        })
      ]

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, rows))
        |> json_response(200)

      assert response["totals"] == %{
               "total" => 6,
               "created" => 1,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 5
             }

      assert Enum.map(response["results"], & &1["row_errors"]) == [
               [],
               ["PEN Number must be exactly 11 digits"],
               ["PEN Number must be exactly 11 digits"],
               ["PEN Number or Grade 10 Roll no is required"],
               ["Grade 10 Board must be one of the listed boards"],
               ["Grade 10 Board must be one of the listed boards"]
             ]

      assert Repo.get_by!(Student, pen_number: "01234567890")
    end

    test "rejects leading-zero phone and CBSE roll numbers", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"phone" => "0876543210"}),
            valid_row(%{
              "row_number" => 3,
              "pen_number" => "12345678902",
              "g10_roll_no" => "02345678"
            })
          ])
        )
        |> json_response(200)

      assert response["totals"]["rejected"] == 2

      assert Enum.map(response["results"], & &1["row_errors"]) == [
               ["Parents Phone Number must be exactly 10 digits and cannot start with zero"],
               ["CBSE Grade 10 Roll no must be exactly 8 digits and cannot start with zero"]
             ]
    end

    test "normalizes canonical board rolls and derives Student ID from the academic year", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      rows = [
        valid_row(%{
          "row_number" => 2,
          "pen_number" => nil,
          "apaar_id" => nil,
          "g10_board" => "CBSE",
          "g10_roll_no" => "11234567",
          "stream" => "nda"
        }),
        valid_row(%{
          "row_number" => 3,
          "pen_number" => nil,
          "apaar_id" => nil,
          "g10_board" => "Others",
          "g10_roll_no" => "00-ab 12/34",
          "stream" => "nda"
        }),
        valid_row(%{
          "row_number" => 4,
          "pen_number" => nil,
          "apaar_id" => nil,
          "g10_board" => "State Board",
          "g10_roll_no" => "12345678",
          "stream" => "nda"
        })
      ]

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, rows))
        |> json_response(200)

      assert response["totals"] |> Map.take(["created", "rejected"]) == %{
               "created" => 2,
               "rejected" => 1
             }

      assert Enum.map(response["results"], &{&1["status"], &1["generated_student_id"]}) == [
               {"created", "202811234567"},
               {"created", "2028AB1234"},
               {"rejected", "202812345678"}
             ]

      cbse = Repo.get_by!(Student, student_id: "202811234567")
      assert {cbse.g10_board, cbse.g10_roll_no} == {"CBSE", "11234567"}

      other = Repo.get_by!(Student, student_id: "2028AB1234")
      assert {other.g10_board, other.g10_roll_no} == {nil, "AB1234"}

      assert Enum.at(response["results"], 2)["row_errors"] == [
               "Grade 10 Board must be one of the listed boards"
             ]
    end

    test "rejects an invalid academic year without creating a student", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      params =
        school
        |> payload([valid_pen_row("12345678901", %{})])
        |> Map.put("academic_year", "2026-2028")

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", params)
        |> json_response(200)

      assert [%{"status" => "rejected", "row_errors" => ["Academic year must be YYYY-YYYY"]}] =
               response["results"]

      refute Repo.get_by(Student, pen_number: "12345678901")
    end

    test "normalizes supported profile values and rejects invalid NVS combinations", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      rows = [
        valid_pen_row("12345678901", %{
          "row_number" => 2,
          "gender" => "Others",
          "date_of_birth" => "02/01/2010",
          "category" => "PWD-OBC",
          "physically_handicapped" => true
        }),
        valid_pen_row("12345678902", %{
          "row_number" => 3,
          "gender" => "Other",
          "date_of_birth" => "03-02-2011"
        }),
        valid_pen_row("12345678903", %{
          "row_number" => 4,
          "category" => "PWD-Gen",
          "physically_handicapped" => false
        }),
        valid_pen_row("12345678904", %{
          "row_number" => 5,
          "category" => "Gen",
          "physically_handicapped" => true
        }),
        valid_pen_row("12345678905", %{"row_number" => 6, "gender" => "Unknown"}),
        valid_pen_row("12345678906", %{
          "row_number" => 7,
          "date_of_birth" => "31/02/2010"
        }),
        valid_pen_row("12345678907", %{
          "row_number" => 8,
          "date_of_birth" => "1999-12-31"
        }),
        valid_pen_row("12345678908", %{
          "row_number" => 9,
          "date_of_birth" => "2016-01-01"
        })
      ]

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, rows))
        |> json_response(200)

      assert response["totals"] |> Map.take(["created", "rejected"]) == %{
               "created" => 2,
               "rejected" => 6
             }

      first = Repo.get_by!(Student, pen_number: "12345678901") |> Repo.preload(:user)
      assert {first.category, first.physically_handicapped} == {"PWD-OBC", true}
      assert {first.user.gender, first.user.date_of_birth} == {"Other", ~D[2010-01-02]}

      second = Repo.get_by!(Student, pen_number: "12345678902") |> Repo.preload(:user)
      assert {second.user.gender, second.user.date_of_birth} == {"Other", ~D[2011-02-03]}
      assert Enum.all?(Enum.drop(response["results"], 2), &(&1["status"] == "rejected"))
    end

    test "returns and audits all identifiers for a created student", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      batch = insert_nvs_batch!(11, "nda")

      row =
        valid_pen_row("12345678901", %{
          "g10_board" => "CBSE",
          "g10_roll_no" => "11234567"
        })

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, [row]))
        |> json_response(200)

      assert [result] = response["results"]
      assert result["status"] == "created"
      assert result["student_id"] == "202811234567"
      assert result["pen_number"] == "12345678901"
      assert result["apaar_id"] == nil
      assert is_integer(result["student_pk_id"])
      assert is_integer(result["user_id"])
      assert result["batch_pk_id"] == batch.id
      assert is_integer(result["audit_id"])

      assert result["normalized"]
             |> Map.take([
               "g10_board",
               "gender",
               "date_of_birth",
               "category",
               "physically_handicapped",
               "stream",
               "g12_graduating_year"
             ]) == %{
               "g10_board" => "CBSE",
               "gender" => "Female",
               "date_of_birth" => "2010-01-02",
               "category" => "Gen",
               "physically_handicapped" => false,
               "stream" => "nda",
               "g12_graduating_year" => 2028
             }

      audit = Repo.get!(Dbservice.LmsStudentWriteAudit, result["audit_id"])

      assert audit.affected_identifiers == %{
               "student_pk_id" => result["student_pk_id"],
               "user_id" => result["user_id"],
               "student_id" => "202811234567",
               "pen_number" => "12345678901",
               "apaar_id" => nil,
               "g10_roll_no" => "11234567"
             }

      assert audit.created_values["batch_pk_id"] == batch.id
      assert audit.created_values["school_id"] == school.id
      assert audit.created_values["grade_id"] == Repo.get_by!(Grade, number: 11).id
      assert audit.created_values["gender"] == "Female"
      assert audit.created_values["category"] == "Gen"
      assert audit.created_values["stream"] == "nda"
      assert audit.row_counts["created"] == 1
      assert audit.row_counts["total"] == 1
    end

    test "rolls back the whole row and returns a safe error when enrollment fails", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      Repo.update_all(from(g in Group, where: g.type == "auth_group"),
        set: [type: "auth_group_disabled"]
      )

      before_users = Repo.aggregate(User, :count, :id)
      before_students = Repo.aggregate(Student, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_pen_row("12345678901", %{})])
        )
        |> json_response(200)

      assert [
               %{
                 "status" => "rejected",
                 "row_errors" => ["Student could not be created. Please contact the admin"]
               }
             ] =
               response["results"]

      assert Repo.aggregate(User, :count, :id) == before_users
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
    end

    test "classifies duplicate, existing, and conflicting PEN identifiers safely", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      {_user, existing_pen} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: nil,
          pen_number: "12345678901",
          apaar_id: "998877665544",
          g10_roll_no: "HIST1234"
        })

      Dbservice.UsersFixtures.student_fixture(%{student_id: "202812345678"})

      Dbservice.UsersFixtures.student_fixture(%{
        student_id: "OTHER-ID",
        pen_number: "12345678902"
      })

      rows = [
        valid_pen_row("12345678901", %{"row_number" => 2}),
        valid_pen_row("12345678902", %{
          "row_number" => 3,
          "g10_board" => "CBSE",
          "g10_roll_no" => "12345678"
        }),
        valid_pen_row("12345678903", %{"row_number" => 4}),
        valid_pen_row("12345678903", %{"row_number" => 5})
      ]

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, rows))
        |> json_response(200)

      assert Enum.map(response["results"], & &1["status"]) == [
               "already_exists",
               "rejected",
               "duplicate_in_file",
               "duplicate_in_file"
             ]

      existing_pen_id = existing_pen.id
      existing_user_id = existing_pen.user_id

      assert %{
               "student_pk_id" => ^existing_pen_id,
               "user_id" => ^existing_user_id,
               "student_id" => nil,
               "pen_number" => "12345678901",
               "apaar_id" => "998877665544",
               "g10_roll_no" => "HIST1234",
               "matched_identifier" => "PEN Number"
             } = Enum.at(response["results"], 0)["existing_match"]

      assert Enum.at(response["results"], 1)["row_errors"] == [
               "The PEN Number and the Student ID generated from Grade and Grade 10 Roll no match different existing records. Correct the PEN Number, Grade, or Grade 10 Roll no."
             ]

      assert Enum.at(response["results"], 2)["duplicate_identifiers"] == ["PEN Number"]
      assert Enum.at(response["results"], 3)["duplicate_identifiers"] == ["PEN Number"]
    end

    test "rejects a new PEN when the generated Student ID belongs to another PEN", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      Dbservice.UsersFixtures.student_fixture(%{
        student_id: "202812345678",
        pen_number: "12345678909"
      })

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_pen_row("12345678908", %{
              "g10_board" => "CBSE",
              "g10_roll_no" => "12345678"
            })
          ])
        )
        |> json_response(200)

      assert [
               %{
                 "status" => "rejected",
                 "row_errors" => [
                   "The Grade 10 Roll no already exists for a student with a different PEN Number. Correct or remove the Grade 10 Roll no to proceed using the PEN Number."
                 ]
               }
             ] = response["results"]
    end

    test "rejects an existing PEN when Grade and roll generate another Student ID", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")

      Dbservice.UsersFixtures.student_fixture(%{
        student_id: "202811111111",
        pen_number: "12345678909"
      })

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_pen_row("12345678909", %{
              "g10_board" => "CBSE",
              "g10_roll_no" => "12345678"
            })
          ])
        )
        |> json_response(200)

      assert [
               %{
                 "status" => "rejected",
                 "row_errors" => [
                   "The PEN Number already exists with a different Student ID. Correct or remove the PEN Number to proceed using the Grade 10 Roll no."
                 ]
               }
             ] = response["results"]
    end

    test "concurrent retries create one complete row and return already_exists for the loser", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      ensure_nvs_program!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "nda")
      params = payload(school, [valid_pen_row("12345678901", %{})])
      parent = self()

      tasks =
        Enum.map(1..2, fn _ ->
          Task.async(fn ->
            :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
            send(parent, {:ready, self()})
            receive do: (:go -> :ok)

            conn
            |> post("/api/lms/students/bulk-create-with-enrollments", params)
            |> json_response(200)
          end)
        end)

      pids =
        Enum.map(tasks, fn _ ->
          assert_receive {:ready, pid}
          pid
        end)

      Enum.each(pids, &send(&1, :go))
      responses = Enum.map(tasks, &Task.await(&1, 5_000))

      assert responses
             |> Enum.map(&get_in(&1, ["results", Access.at(0), "status"]))
             |> Enum.sort() ==
               ["already_exists", "created"]

      student = Repo.get_by!(Student, pen_number: "12345678901")
      assert Repo.aggregate(from(s in Student, where: s.pen_number == "12345678901"), :count) == 1
      assert Repo.aggregate(from(u in User, where: u.id == ^student.user_id), :count) == 1

      assert Repo.aggregate(
               from(a in Dbservice.LmsStudentWriteAudit, where: a.upload_id == "upload-1"),
               :count
             ) == 1
    end

    test "creates one NVS student with derived identity, enrollments, and audit", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      conn =
        post(conn, "/api/lms/students/bulk-create-with-enrollments", %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1",
          "actor" => %{
            "user_id" => 501,
            "email" => "pm@example.org",
            "login_type" => "google",
            "role" => "program_manager"
          },
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "upload" => %{"id" => "upload-1", "filename" => "students.xlsx"},
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "rows" => [
            %{
              "row_number" => 2,
              "grade" => 11,
              "student_name" => "Asha Kumar",
              "date_of_birth" => "2010-01-02",
              "gender" => "Female",
              "category" => "Gen",
              "physically_handicapped" => false,
              "pen_number" => "12345678901",
              "g10_board" => "CBSE",
              "g10_roll_no" => "12345678",
              "board_stream" => "PCM",
              "stream" => "Engineering",
              "father_name" => "Ravi Kumar",
              "phone" => "9876543210",
              "annual_family_income" => "Less than Rs. 1,00,000"
            }
          ]
        })

      response = json_response(conn, 200)

      assert response["totals"] == %{
               "total" => 1,
               "created" => 1,
               "duplicate_in_file" => 0,
               "already_exists" => 0,
               "rejected" => 0
             }

      assert [
               %{
                 "row_number" => 2,
                 "status" => "created",
                 "generated_student_id" => "202812345678",
                 "normalized" => %{
                   "student_name" => "Asha Kumar",
                   "g10_roll_no" => "12345678",
                   "student_id" => "202812345678"
                 }
               }
             ] = response["results"]

      student = Repo.get_by!(Student, student_id: "202812345678")
      assert student.pen_number == "12345678901"
      assert student.g10_board == "CBSE"
      assert student.g10_roll_no == "12345678"
      assert student.grade_id == grade.id
      assert student.stream == "engineering"
      assert student.status == "enrolled"

      show_response =
        conn
        |> recycle()
        |> get("/api/student/#{student.id}")
        |> json_response(200)

      assert show_response["g10_board"] == "CBSE"
      assert show_response["g10_roll_no"] == "12345678"

      enrollment_groups =
        from(e in Dbservice.EnrollmentRecords.EnrollmentRecord,
          where: e.user_id == ^student.user_id and e.is_current == true,
          select: {e.group_type, e.group_id}
        )
        |> Repo.all()
        |> MapSet.new()

      assert MapSet.member?(enrollment_groups, {"school", school.id})
      assert MapSet.member?(enrollment_groups, {"batch", batch.id})
      assert MapSet.member?(enrollment_groups, {"grade", grade.id})

      assert Repo.aggregate(Dbservice.Groups.GroupUser, :count, :id) == 4

      audit =
        Ecto.Adapters.SQL.query!(
          Repo,
          "SELECT action, actor_email, school_code, program_id, upload_id, row_number, row_counts, affected_identifiers, created_values FROM lms_student_write_audits"
        ).rows

      assert [
               [
                 "student_bulk_create",
                 "pm@example.org",
                 school_code,
                 64,
                 "upload-1",
                 2,
                 row_counts,
                 affected_identifiers,
                 created_values
               ]
             ] = audit

      assert school_code == school.code
      assert row_counts["created"] == 1
      assert affected_identifiers["pen_number"] == "12345678901"
      assert created_values["student_id"] == "202812345678"
    end

    test "rejects a program that is not a current NVS program", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!(%{program_ids: []})
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      Repo.get!(Dbservice.Programs.Program, 64)
      |> Ecto.Changeset.change(is_current: false)
      |> Repo.update!()

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_row()])
        )

      assert [%{"row_errors" => ["Program must be a current NVS program"]}] =
               json_response(conn, 200)["results"]
    end

    test "marks repeated identifiers in the same upload as duplicate_in_file", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")
      before_students = Repo.aggregate(Student, :count, :id)

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"row_number" => 2, "student_name" => "First Student"}),
            valid_row(%{"row_number" => 3, "student_name" => "Second Student"})
          ])
        )

      response = json_response(conn, 200)

      assert response["totals"]["created"] == 0
      assert response["totals"]["duplicate_in_file"] == 2

      assert Enum.map(response["results"], & &1["status"]) == [
               "duplicate_in_file",
               "duplicate_in_file"
             ]

      assert Enum.map(response["results"], & &1["duplicate_identifiers"]) == [
               ["PEN Number", "Grade 10 Roll no", "Generated Student ID"],
               ["PEN Number", "Grade 10 Roll no", "Generated Student ID"]
             ]

      assert Repo.aggregate(Student, :count, :id) == before_students
    end

    test "rejects every row sharing only a PEN Number", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")
      before_students = Repo.aggregate(Student, :count, :id)

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"g10_roll_no" => "12345678"}),
            valid_row(%{"g10_roll_no" => "87654321"})
          ])
        )
        |> json_response(200)

      assert Enum.map(response["results"], & &1["duplicate_identifiers"]) == [
               ["PEN Number"],
               ["PEN Number"]
             ]

      assert Repo.aggregate(Student, :count, :id) == before_students
    end

    test "rejects every row sharing only a Grade 10 Roll no", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_grade!(12)
      insert_nvs_batch!(11, "engineering")
      insert_nvs_batch!(12, "engineering")
      before_students = Repo.aggregate(Student, :count, :id)

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"grade" => 11, "pen_number" => "12345678901"}),
            valid_row(%{"grade" => 12, "pen_number" => "12345678902"})
          ])
        )
        |> json_response(200)

      assert Enum.map(response["results"], & &1["duplicate_identifiers"]) == [
               ["Grade 10 Roll no"],
               ["Grade 10 Roll no"]
             ]

      assert Repo.aggregate(Student, :count, :id) == before_students
    end

    test "returns already_exists for existing identifiers without updating records", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()

      existing_school =
        insert_school!(%{
          code: "JNV999",
          name: "JNV Other",
          udise_code: "99999999999",
          district_code: "D999",
          district: "Jaipur",
          state_code: "RJ",
          state: "Rajasthan"
        })

      insert_auth_group!("EnableStudents")
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, existing_student} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: "202812345678",
          pen_number: "12345678901",
          g10_board: "OLD BOARD",
          g10_roll_no: "12345678",
          grade_id: grade.id,
          stream: "engineering"
        })

      for {group_id, group_type} <- [{existing_school.id, "school"}, {batch.id, "batch"}] do
        Repo.insert!(%EnrollmentRecord{
          user_id: user.id,
          group_id: group_id,
          group_type: group_type,
          academic_year: "2027-2028",
          start_date: ~D[2027-04-01]
        })
      end

      before_users = Repo.aggregate(User, :count, :id)

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_row(%{"student_name" => "Changed Name"})])
        )

      response = json_response(conn, 200)

      assert response["totals"]["already_exists"] == 1

      assert [
               %{
                 "status" => "already_exists",
                 "existing_match" => %{
                   "student_pk_id" => id,
                   "matched_identifier" => "Student ID + PEN Number",
                   "student_name" => "some first name some last name",
                   "school_name" => "JNV Other",
                   "school_code" => "JNV999",
                   "udise_code" => "99999999999",
                   "district" => "Jaipur",
                   "state" => "Rajasthan",
                   "grade" => 11,
                   "program" => "JNV NVS",
                   "stream" => "engineering"
                 }
               }
             ] =
               response["results"]

      assert id == existing_student.id
      assert Repo.aggregate(User, :count, :id) == before_users
      assert Repo.get!(Student, existing_student.id).g10_board == "OLD BOARD"
    end

    test "rejects rows when batch lookup is not exactly one match", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      before_students = Repo.aggregate(Student, :count, :id)

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_row(%{"stream" => "missing-stream"})])
        )

      response = json_response(conn, 200)

      assert response["totals"]["rejected"] == 1

      assert [%{"status" => "rejected", "row_errors" => ["No matching batch found"]}] =
               response["results"]

      assert Repo.aggregate(Student, :count, :id) == before_students
    end

    test "rejects a matching batch without a batch group", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      batch = insert_nvs_batch!(11, "nda")
      Repo.delete_all(from(g in Group, where: g.type == "batch" and g.child_id == ^batch.id))

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_pen_row("12345678901", %{})])
        )
        |> json_response(200)

      assert [%{"status" => "rejected", "row_errors" => ["Batch group not found"]}] =
               response["results"]

      refute Repo.get_by(Student, pen_number: "12345678901")
    end

    test "rejects invalid category rows and audits final upload totals", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"row_number" => 2, "student_name" => "Valid Student"}),
            valid_row(%{
              "row_number" => 3,
              "student_name" => "Invalid Student",
              "pen_number" => "12345678902",
              "g10_roll_no" => "87654321",
              "category" => "General"
            })
          ])
        )

      response = json_response(conn, 200)

      assert response["totals"]["created"] == 1
      assert response["totals"]["rejected"] == 1
      assert Enum.map(response["results"], & &1["status"]) == ["created", "rejected"]

      [[row_counts]] =
        Ecto.Adapters.SQL.query!(
          Repo,
          "SELECT row_counts FROM lms_student_write_audits WHERE action = 'student_bulk_create'"
        ).rows

      assert row_counts["created"] == 1
      assert row_counts["rejected"] == 1
      assert row_counts["total"] == 2
    end

    test "rejects non-CBSE Grade 10 rolls that are not 4 to 10 characters", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{
              "g10_board" => "Others",
              "g10_roll_no" => "ABC"
            })
          ])
        )

      response = json_response(conn, 200)

      assert response["totals"]["rejected"] == 1

      assert [%{"row_errors" => ["Grade 10 Roll no must be 4 to 10 characters"]}] =
               response["results"]
    end

    test "trims accidental whitespace around CBSE and Others boards", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"g10_board" => " CBSE "}),
            valid_row(%{
              "pen_number" => "12345678902",
              "g10_board" => " Others ",
              "g10_roll_no" => "00-ab 12/34"
            })
          ])
        )
        |> json_response(200)

      assert response["totals"]["created"] == 2
      assert Repo.get_by!(Student, pen_number: "12345678901").g10_board == "CBSE"
      assert Repo.get_by!(Student, pen_number: "12345678902").g10_board == nil
    end

    test "normalizes a blank Grade 10 board to null in storage, response, and audit", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_row(%{"g10_board" => "", "g10_roll_no" => ""})])
        )
        |> json_response(200)

      assert response["totals"]["created"] == 1
      assert get_in(hd(response["results"]), ["normalized", "g10_board"]) == nil

      student = Repo.get_by!(Student, pen_number: "12345678901")
      assert student.g10_board == nil

      [[created_values]] =
        Ecto.Adapters.SQL.query!(
          Repo,
          "SELECT created_values FROM lms_student_write_audits WHERE action = 'student_bulk_create'"
        ).rows

      assert created_values["g10_board"] == nil
    end

    test "rejects a supplied Others roll that normalizes to empty", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{"g10_board" => "Others", "g10_roll_no" => "00-00"})
          ])
        )
        |> json_response(200)

      assert [%{"row_errors" => ["Grade 10 Roll no must be 4 to 10 characters"]}] =
               response["results"]

      refute Repo.get_by(Student, pen_number: "12345678901")
    end

    test "rejects whitespace-only PEN when no Grade 10 roll is present", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{
              "pen_number" => "   ",
              "g10_roll_no" => ""
            })
          ])
        )

      response = json_response(conn, 200)

      assert response["totals"]["rejected"] == 1

      assert [%{"row_errors" => ["PEN Number or Grade 10 Roll no is required"]}] =
               response["results"]
    end

    test "rejects rows when multiple batches match grade and stream", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      {:ok, _second_batch} =
        Dbservice.Batches.create_batch_from_import(%{
          "name" => "Duplicate NVS 11 engineering",
          "batch_id" => "EnableStudents_TP_2028_engg_DUP",
          "program_id" => 64,
          "metadata" => %{"grade" => 11, "stream" => "engineering"}
        })

      before_students = Repo.aggregate(Student, :count, :id)

      conn =
        post(
          conn,
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_row()])
        )

      response = json_response(conn, 200)

      assert response["totals"]["rejected"] == 1

      assert [%{"status" => "rejected", "row_errors" => ["Multiple matching batches found"]}] =
               response["results"]

      assert Repo.aggregate(Student, :count, :id) == before_students
    end
  end

  describe "student identifier schema constraints" do
    test "allows duplicate Student IDs while keeping APAAR ID unique" do
      assert {:ok, _student} = create_student(%{"student_id" => nil, "apaar_id" => nil})
      assert {:ok, _student} = create_student(%{"student_id" => nil, "apaar_id" => nil})
      assert {:ok, _student} = create_student(%{"student_id" => " ", "apaar_id" => " "})
      assert {:ok, _student} = create_student(%{"student_id" => " ", "apaar_id" => " "})

      assert {:ok, _student} =
               create_student(%{"student_id" => "SID-1", "apaar_id" => "111111111111"})

      assert {:ok, _student} =
               create_student(%{"student_id" => "SID-1", "apaar_id" => "222222222222"})

      assert {:error, changeset} =
               create_student(%{"student_id" => "SID-2", "apaar_id" => "111111111111"})

      assert {"has already been taken", _} = changeset.errors[:apaar_id]
    end
  end

  defp use_test_registration_mode!(mode) do
    :ok = LmsStudentRegistrationMode.put_test_active_mode(mode)
    on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
  end

  describe "uniform sizes on LMS student ingestion" do
    test "stores both sizes from a phone-mode row instead of rejecting them as unknown", %{
      conn: conn
    } do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      row =
        phone_row("9876543210", %{"tshirt_size" => "XL", "track_pant_size" => "L"})

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [row]) |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 1
      assert response["totals"]["rejected"] == 0

      student = Repo.get_by!(Student, student_id: "9876543210")
      assert student.tshirt_size == "XL"
      assert student.track_pant_size == "L"
    end

    test "leaves both sizes nil when the row omits them", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [phone_row("9876543211", %{})])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 1

      student = Repo.get_by!(Student, student_id: "9876543211")
      assert is_nil(student.tshirt_size)
      assert is_nil(student.track_pant_size)
    end

    test "rejects an unsupported size with a named error and writes no student", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      before_students = Repo.aggregate(Student, :count, :id)

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            phone_row("9876543212", %{"row_number" => 2, "tshirt_size" => "XXXXL"}),
            phone_row("9876543213", %{"row_number" => 3, "track_pant_size" => "medium"})
          ])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 0
      assert response["totals"]["rejected"] == 2

      assert Enum.at(response["results"], 0)["row_errors"] == [
               "T-shirt Size must be one of XXS, XS, S, M, L, XL, XXL, XXXL"
             ]

      assert Enum.at(response["results"], 1)["row_errors"] == [
               "Track Pant Size must be one of XXS, XS, S, M, L, XL, XXL, XXXL"
             ]

      assert Repo.aggregate(Student, :count, :id) == before_students
    end

    test "stores both sizes from an approved-mode row", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [valid_row(%{"tshirt_size" => "M", "track_pant_size" => "XXXL"})])
        )
        |> json_response(200)

      assert response["totals"]["created"] == 1

      student = Repo.get_by!(Student, pen_number: "12345678901")
      assert student.tshirt_size == "M"
      assert student.track_pant_size == "XXXL"
    end

    test "accepts listed g10_board codes and Others in phone mode and rejects aliases, full names, unknown, and inactive boards",
         %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      rows = [
        phone_row("9876541001", %{"row_number" => 2, "g10_board" => "CBSE"}),
        phone_row("9876541002", %{"row_number" => 3, "g10_board" => " PSEB "}),
        phone_row("9876541003", %{"row_number" => 4, "g10_board" => "BSE Odisha"}),
        phone_row("9876541004", %{"row_number" => 5, "g10_board" => "Punjab Open School"}),
        phone_row("9876541005", %{"row_number" => 6, "g10_board" => "Others"}),
        phone_row("9876541006", %{"row_number" => 7, "g10_board" => "ICSE"}),
        phone_row("9876541007", %{
          "row_number" => 8,
          "g10_board" => "Central Board of Secondary Education"
        }),
        phone_row("9876541008", %{"row_number" => 9, "g10_board" => "Made Up Board"})
      ]

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, rows) |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 5
      assert response["totals"]["rejected"] == 3

      assert Repo.get_by!(Student, student_id: "9876541001").g10_board == "CBSE"
      assert Repo.get_by!(Student, student_id: "9876541002").g10_board == "PSEB"
      assert Repo.get_by!(Student, student_id: "9876541003").g10_board == "BSE Odisha"
      assert Repo.get_by!(Student, student_id: "9876541004").g10_board == "Punjab Open School"
      assert Repo.get_by!(Student, student_id: "9876541005").g10_board == nil

      for idx <- [5, 6, 7] do
        assert Enum.at(response["results"], idx)["row_errors"] == [
                 "Grade 10 Board must be one of the listed boards"
               ]
      end

      # Inactive board is rejected
      pseb = G10Boards.get_g10_board_by_code("PSEB")
      {:ok, _} = G10Boards.update_g10_board(pseb, %{is_active: false})

      inactive_response =
        conn
        |> recycle()
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [phone_row("9876541009", %{"g10_board" => "PSEB"})])
          |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert inactive_response["totals"]["rejected"] == 1

      assert hd(inactive_response["results"])["row_errors"] == [
               "Grade 10 Board must be one of the listed boards"
             ]
    end

    test "accepts listed g10_board codes with non-CBSE roll rules in approved mode", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      rows = [
        valid_row(%{
          "row_number" => 2,
          "pen_number" => nil,
          "g10_board" => "PSEB",
          "g10_roll_no" => "00-ab 12/34"
        }),
        valid_row(%{
          "row_number" => 3,
          "pen_number" => nil,
          "g10_board" => "BSE Odisha",
          "g10_roll_no" => "OD123456"
        }),
        valid_row(%{
          "row_number" => 4,
          "pen_number" => nil,
          "g10_board" => "Punjab Open School",
          "g10_roll_no" => "POS9988"
        }),
        valid_row(%{
          "row_number" => 5,
          "pen_number" => nil,
          "g10_board" => "ICSE",
          "g10_roll_no" => "IC12345"
        })
      ]

      response =
        conn
        |> post("/api/lms/students/bulk-create-with-enrollments", payload(school, rows))
        |> json_response(200)

      assert response["totals"]["created"] == 3
      assert response["totals"]["rejected"] == 1

      pseb_student = Repo.get_by!(Student, student_id: "2028AB1234")
      assert {pseb_student.g10_board, pseb_student.g10_roll_no} == {"PSEB", "AB1234"}

      odisha_student = Repo.get_by!(Student, student_id: "2028OD123456")
      assert {odisha_student.g10_board, odisha_student.g10_roll_no} == {"BSE Odisha", "OD123456"}

      pos_student = Repo.get_by!(Student, student_id: "2028POS9988")
      assert {pos_student.g10_board, pos_student.g10_roll_no} == {"Punjab Open School", "POS9988"}

      assert Enum.at(response["results"], 3)["row_errors"] == [
               "Grade 10 Board must be one of the listed boards"
             ]
    end

    test "validates, canonicalizes, and audits Grade 10 Maths and Science percentages in phone and approved modes",
         %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      phone_rows = [
        phone_row("9876542001", %{
          "row_number" => 2,
          "percentage_in_grade_10_math" => 0,
          "percentage_in_grade_10_science" => 100
        }),
        phone_row("9876542002", %{
          "row_number" => 3,
          "percentage_in_grade_10_math" => "85",
          "percentage_in_grade_10_science" => "085"
        }),
        phone_row("9876542003", %{
          "row_number" => 4,
          "percentage_in_grade_10_math" => "",
          "percentage_in_grade_10_science" => nil
        }),
        phone_row("9876542004", %{
          "row_number" => 5,
          "percentage_in_grade_10_math" => "100.5"
        }),
        phone_row("9876542005", %{
          "row_number" => 6,
          "percentage_in_grade_10_science" => "85.0"
        }),
        phone_row("9876542006", %{
          "row_number" => 7,
          "percentage_in_grade_10_math" => "-1"
        }),
        phone_row("9876542007", %{
          "row_number" => 8,
          "percentage_in_grade_10_science" => "101"
        }),
        phone_row("9876542008", %{
          "row_number" => 9,
          "percentage_in_grade_10_math" => "abc"
        })
      ]

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, phone_rows) |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 3
      assert response["totals"]["rejected"] == 5

      s1 = Repo.get_by!(Student, student_id: "9876542001")
      assert {s1.percentage_in_grade_10_math, s1.percentage_in_grade_10_science} == {"0", "100"}

      s2 = Repo.get_by!(Student, student_id: "9876542002")
      assert {s2.percentage_in_grade_10_math, s2.percentage_in_grade_10_science} == {"85", "85"}

      s3 = Repo.get_by!(Student, student_id: "9876542003")
      assert {s3.percentage_in_grade_10_math, s3.percentage_in_grade_10_science} == {nil, nil}

      audit =
        Repo.one!(
          from(a in Dbservice.LmsStudentWriteAudit,
            where: a.row_number == 3,
            select: a
          )
        )

      assert audit.created_values["percentage_in_grade_10_math"] == "85"
      assert audit.created_values["percentage_in_grade_10_science"] == "85"

      assert Enum.at(response["results"], 3)["row_errors"] == [
               "Grade 10 % in Maths must be a whole number from 0 to 100"
             ]

      assert Enum.at(response["results"], 4)["row_errors"] == [
               "Grade 10 % in Science must be a whole number from 0 to 100"
             ]

      assert Enum.at(response["results"], 5)["row_errors"] == [
               "Grade 10 % in Maths must be a whole number from 0 to 100"
             ]

      assert Enum.at(response["results"], 6)["row_errors"] == [
               "Grade 10 % in Science must be a whole number from 0 to 100"
             ]

      assert Enum.at(response["results"], 7)["row_errors"] == [
               "Grade 10 % in Maths must be a whole number from 0 to 100"
             ]

      # Approved mode accepts valid/blank and rejects invalid
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")

      approved_response =
        conn
        |> recycle()
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, [
            valid_row(%{
              "row_number" => 2,
              "pen_number" => "12345678901",
              "g10_roll_no" => "11112222",
              "percentage_in_grade_10_math" => "085",
              "percentage_in_grade_10_science" => 95
            }),
            valid_row(%{
              "row_number" => 3,
              "pen_number" => "12345678902",
              "g10_roll_no" => "11112223",
              "percentage_in_grade_10_math" => "101"
            }),
            valid_row(%{
              "row_number" => 4,
              "pen_number" => "12345678903",
              "g10_roll_no" => "11112224",
              "percentage_in_grade_10_science" => "abc"
            })
          ])
        )
        |> json_response(200)

      assert approved_response["totals"]["created"] == 1
      assert approved_response["totals"]["rejected"] == 2

      approved_student = Repo.get_by!(Student, pen_number: "12345678901")

      assert {approved_student.percentage_in_grade_10_math,
              approved_student.percentage_in_grade_10_science} == {"85", "95"}

      assert Enum.at(approved_response["results"], 1)["row_errors"] == [
               "Grade 10 % in Maths must be a whole number from 0 to 100"
             ]

      assert Enum.at(approved_response["results"], 2)["row_errors"] == [
               "Grade 10 % in Science must be a whole number from 0 to 100"
             ]
    end

    test "allows annual_family_income in phone mode while keeping pen_number and g10_roll_no restricted",
         %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      rows = [
        phone_row("9876543001", %{
          "row_number" => 2,
          "annual_family_income" => "Less than Rs. 1,00,000"
        }),
        phone_row("9876543002", %{
          "row_number" => 3,
          "pen_number" => "12345678901"
        }),
        phone_row("9876543003", %{
          "row_number" => 4,
          "g10_roll_no" => "12345678"
        })
      ]

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, rows) |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 1
      assert response["totals"]["rejected"] == 2

      student = Repo.get_by!(Student, student_id: "9876543001")
      assert student.annual_family_income == "Less than Rs. 1,00,000"

      audit =
        Repo.one!(
          from(a in Dbservice.LmsStudentWriteAudit,
            where: a.row_number == 2,
            select: a
          )
        )

      assert audit.created_values["annual_family_income"] == "Less than Rs. 1,00,000"

      assert Enum.at(response["results"], 1)["row_errors"] == [
               "Restricted fields are not allowed in phone mode: pen_number"
             ]

      assert Enum.at(response["results"], 2)["row_errors"] == [
               "Restricted fields are not allowed in phone mode: g10_roll_no"
             ]
    end

    test "keeps production-LMS-shaped phone-mode create requests working unchanged", %{conn: conn} do
      school = insert_eligible_school!()
      insert_auth_group!("EnableStudents")
      insert_grade!(11)
      insert_nvs_batch!(11, "engineering")

      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")

      rows = [
        phone_row("9876544001", %{"row_number" => 2, "g10_board" => "CBSE"}),
        phone_row("9876544002", %{"row_number" => 3, "g10_board" => "Others"})
      ]

      response =
        conn
        |> post(
          "/api/lms/students/bulk-create-with-enrollments",
          payload(school, rows) |> Map.put("registration_mode", "phone")
        )
        |> json_response(200)

      assert response["totals"]["created"] == 2
      assert Repo.get_by!(Student, student_id: "9876544001").g10_board == "CBSE"
      assert Repo.get_by!(Student, student_id: "9876544002").g10_board == nil
    end
  end

  defp payload(school, rows) do
    %{
      "registration_mode" => "approved",
      "registration_mode_version" => "1",
      "actor" => %{
        "user_id" => 501,
        "email" => "pm@example.org",
        "login_type" => "google",
        "role" => "program_manager"
      },
      "school" => %{"code" => school.code, "udise_code" => school.udise_code},
      "program_id" => 64,
      "upload" => %{"id" => "upload-1", "filename" => "students.xlsx"},
      "academic_year" => "2026-2027",
      "start_date" => "2026-07-01",
      "rows" => rows
    }
  end

  defp valid_row(attrs \\ %{}) do
    Map.merge(
      %{
        "row_number" => 2,
        "grade" => 11,
        "student_name" => "Asha Kumar",
        "date_of_birth" => "2010-01-02",
        "gender" => "Female",
        "category" => "Gen",
        "physically_handicapped" => false,
        "pen_number" => "12345678901",
        "g10_board" => "CBSE",
        "g10_roll_no" => "12345678",
        "board_stream" => "PCM",
        "stream" => "engineering",
        "father_name" => "Ravi Kumar",
        "phone" => "9876543210",
        "annual_family_income" => "Less than Rs. 1,00,000"
      },
      attrs
    )
  end

  defp phone_row(phone, attrs) do
    valid_row()
    |> Map.drop(["pen_number", "g10_roll_no", "annual_family_income"])
    |> Map.merge(%{"phone" => phone})
    |> Map.merge(attrs)
  end

  defp valid_pen_row(pen_number, attrs) do
    valid_row(
      Map.merge(
        %{
          "pen_number" => pen_number,
          "apaar_id" => nil,
          "g10_board" => nil,
          "g10_roll_no" => nil,
          "stream" => "nda"
        },
        attrs
      )
    )
  end

  defp insert_school!(attrs) do
    school =
      %{
        code: "JNV001",
        name: "JNV Test",
        udise_code: "12345678901",
        af_school_category: "JNV",
        district_code: "D001",
        district: "Hyderabad",
        state_code: "TS",
        state: "Telangana",
        program_ids: [64]
      }
      |> Map.merge(attrs)
      |> then(&struct!(School, &1))
      |> Repo.insert!()

    Repo.insert!(%Group{type: "school", child_id: school.id})
    school
  end

  defp insert_eligible_school!(attrs \\ %{}) do
    school = insert_school!(attrs)
    ensure_nvs_program!()
    school
  end

  defp insert_auth_group!(name) do
    auth_group =
      Repo.get_by(AuthGroup, name: name) ||
        elem(AuthGroups.create_auth_group_from_import(%{"name" => name}), 1)

    ensure_group!("auth_group", auth_group.id)
    auth_group
  end

  defp insert_grade!(number) do
    grade = Repo.get_by(Grade, number: number) || Repo.insert!(%Grade{number: number})
    ensure_group!("grade", grade.id)
    grade
  end

  defp insert_nvs_batch!(grade, stream) do
    ensure_nvs_program!()

    case existing_nvs_batches(grade, stream) do
      [batch] ->
        ensure_group!("batch", batch.id)
        batch

      [] ->
        {:ok, batch} =
          Dbservice.Batches.create_batch_from_import(%{
            "name" => "NVS #{grade} #{stream}",
            "batch_id" => "EnableStudents_TP_2028_engg_A001",
            "program_id" => 64,
            "metadata" => %{"grade" => grade, "stream" => stream}
          })

        batch
    end
  end

  defp ensure_nvs_program! do
    Repo.get(Dbservice.Programs.Program, 64) ||
      Repo.insert!(%Dbservice.Programs.Program{
        id: 64,
        name: "JNV NVS",
        product_id: ensure_nvs_product!().id,
        target_outreach: 100,
        donor: "NVS",
        state: "India",
        model: "Lakshya",
        is_current: true
      })
  end

  defp ensure_nvs_product! do
    Repo.get_by(Product, code: "TP-Async") ||
      Dbservice.ProductsFixtures.product_fixture(%{code: "TP-Async"})
  end

  defp existing_nvs_batches(grade, stream) do
    from(b in Batch,
      where:
        b.program_id == 64 and
          fragment("?->>'grade' = ?", b.metadata, ^to_string(grade)) and
          fragment("?->>'stream' = ?", b.metadata, ^stream)
    )
    |> Repo.all()
  end

  defp enroll_existing_student!(user, school, batch, grade, auth_group) do
    auth_group_group = Repo.get_by!(Group, type: "auth_group", child_id: auth_group.id)
    school_group = Repo.get_by!(Group, type: "school", child_id: school.id)
    batch_group = Repo.get_by!(Group, type: "batch", child_id: batch.id)
    grade_group = Repo.get_by!(Group, type: "grade", child_id: grade.id)

    for {group, group_type, academic_year} <- [
          {auth_group_group, "auth_group", nil},
          {school_group, "school", "2026-2027"},
          {batch_group, "batch", "2026-2027"},
          {grade_group, "grade", "2026-2027"}
        ] do
      Repo.insert!(%Dbservice.Groups.GroupUser{user_id: user.id, group_id: group.id})

      Repo.insert!(%EnrollmentRecord{
        user_id: user.id,
        group_id: group.child_id,
        group_type: group_type,
        academic_year: academic_year,
        start_date: ~D[2026-07-01]
      })
    end
  end

  defp enroll_auth_group_only!(user, auth_group) do
    group = Repo.get_by!(Group, type: "auth_group", child_id: auth_group.id)
    Repo.insert!(%Dbservice.Groups.GroupUser{user_id: user.id, group_id: group.id})
  end

  defp ensure_group!(type, child_id) do
    Repo.get_by(Group, type: type, child_id: child_id) ||
      Repo.insert!(%Group{type: type, child_id: child_id})
  end

  defp create_student(attrs) do
    user = Dbservice.UsersFixtures.user_fixture()
    Users.create_student(Map.put(attrs, "user_id", user.id))
  end
end
