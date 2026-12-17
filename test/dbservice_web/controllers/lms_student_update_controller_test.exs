defmodule DbserviceWeb.LmsStudentUpdateControllerTest do
  use DbserviceWeb.ConnCase

  import Ecto.Query

  alias Dbservice.EnrollmentRecords.EnrollmentRecord
  alias Dbservice.G10Boards.G10Board
  alias Dbservice.Grades.Grade
  alias Dbservice.Groups.Group
  alias Dbservice.LmsStudentRegistrationMode
  alias Dbservice.Repo
  alias Dbservice.Schools.School
  alias Dbservice.Statuses.Status
  alias Dbservice.Users
  alias Dbservice.Users.Student

  setup do
    Repo.get_by(Dbservice.Statuses.Status, title: :enrolled) ||
      Repo.insert!(%Dbservice.Statuses.Status{title: :enrolled})

    :ok
  end

  describe "PATCH /api/dropout" do
    test "marks the student dropout and writes LMS audit metadata", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{pen_number: "12345678901"})

      Ecto.Adapters.SQL.query!(Repo, "DELETE FROM centres")
      dropout_status = ensure_dropout_status!()

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      response = json_response(conn, 200)
      assert response["status"] == "dropout"
      assert Repo.get!(Student, student.id).status == "dropout"
      assert current_enrollment(student.user_id, "status").group_id == dropout_status.id

      assert [
               [
                 "student_program_dropout",
                 501,
                 "pm@example.org",
                 "google",
                 "program_manager",
                 school_code,
                 school_udise_code,
                 64,
                 affected_identifiers,
                 changed_values
               ]
             ] =
               Ecto.Adapters.SQL.query!(
                 Repo,
                 "SELECT action, actor_user_id, actor_email, actor_login_type, actor_role, school_code, school_udise_code, program_id, affected_identifiers, changed_values FROM lms_student_write_audits"
               ).rows

      assert school_code == school.code
      assert school_udise_code == school.udise_code
      assert affected_identifiers["student_pk_id"] == student.id
      assert affected_identifiers["user_id"] == user.id
      assert affected_identifiers["student_id"] == student.student_id
      assert affected_identifiers["pen_number"] == "12345678901"
      assert affected_identifiers["apaar_id"] == student.apaar_id
      assert changed_values["status"] == %{"old" => student.status, "new" => "dropout"}
      assert changed_values["batch_id"] == %{"old" => batch.id, "new" => nil}
      assert changed_values["batch_enrollment_is_current"] == %{"old" => true, "new" => false}

      assert changed_values["batch_enrollment_end_date"] == %{
               "old" => nil,
               "new" => "2026-07-01"
             }

      assert changed_values["dropout_date"] == %{"old" => nil, "new" => "2026-07-01"}
      assert changed_values["academic_year"] == %{"old" => nil, "new" => "2026-2027"}
    end

    test "finds a PEN-only student for dropout", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: nil,
          pen_number: "12345678901"
        })

      ensure_dropout_status!()

      conn =
        patch(conn, "/api/dropout", %{
          "pen_number" => student.pen_number,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 200)["status"] == "dropout"
    end

    test "rejects dropout identifiers that belong to different students", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_first_user, first_student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "202812345678",
          pen_number: "12345678901",
          apaar_id: "123456789012"
        })

      {_second_user, second_student} =
        Dbservice.UsersFixtures.student_fixture(%{
          student_id: "202812345679",
          pen_number: "12345678902",
          apaar_id: "123456789013",
          grade_id: grade.id
        })

      insert_enrollment!(second_student.user_id, school.id, "school")
      insert_enrollment!(second_student.user_id, grade.id, "grade")
      insert_enrollment!(second_student.user_id, batch.id, "batch")

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => first_student.student_id,
          "pen_number" => second_student.pen_number,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] == "Conflicting student identifiers"
      assert Repo.get!(Student, first_student.id).status == first_student.status
      assert Repo.get!(Student, second_student.id).status == second_student.status
    end

    test "drops only the selected program when another program remains active", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      nvs_batch = insert_nvs_batch!(11, "engineering")
      coe_batch = insert_program_batch!(1, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, nvs_batch)
      insert_enrollment!(user.id, coe_batch.id, "batch")
      ensure_group_user!(user.id, "batch", coe_batch.id)

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 200)["status"] == student.status
      assert Repo.get!(Student, student.id).status == student.status
      assert current_program_enrollment(user.id, 1).group_id == coe_batch.id
      assert current_enrollment(user.id, "grade").group_id == grade.id
      assert current_enrollment(user.id, "school").group_id == school.id
      refute current_program_enrollment_or_nil(user.id, 64)
      refute has_group_user?(user.id, "batch", nvs_batch.id)
      assert has_group_user?(user.id, "batch", coe_batch.id)
      assert has_group_user?(user.id, "grade", grade.id)
      assert has_group_user?(user.id, "school", school.id)

      ended_enrollment = Repo.get_by!(EnrollmentRecord, user_id: user.id, group_id: nvs_batch.id)
      refute ended_enrollment.is_current
      assert ended_enrollment.end_date == ~D[2026-07-01]

      [[action, program_id, changed_values]] =
        Ecto.Adapters.SQL.query!(
          Repo,
          "SELECT action, program_id, changed_values FROM lms_student_write_audits"
        ).rows

      assert action == "student_program_dropout"
      assert program_id == 64
      assert changed_values["status"] == %{"old" => student.status, "new" => student.status}
    end

    test "rejects audited dropout for the wrong school without changing status", %{conn: conn} do
      school = insert_school!()
      other_school = insert_school!(%{code: "JNV002", udise_code: "22345678901"})
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => other_school.code, "udise_code" => other_school.udise_code},
          "program_id" => 64
        })

      response = json_response(conn, 400)
      assert response["errors"] == "Student is not enrolled in this school"
      assert Repo.get!(Student, student.id).status == student.status
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "drops a selected non-NVS program without changing NVS enrollment", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      nvs_batch = insert_nvs_batch!(11, "engineering")
      other_batch = insert_program_batch!(1, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, nvs_batch)
      insert_enrollment!(user.id, other_batch.id, "batch")
      ensure_group_user!(user.id, "batch", other_batch.id)

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 1
        })

      assert json_response(conn, 200)["status"] == student.status
      refute current_program_enrollment_or_nil(user.id, 1)
      assert current_program_enrollment(user.id, 64).group_id == nvs_batch.id
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 1
    end

    test "rejects dropout for an inactive NVS program without changing enrollments", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      program = Repo.get!(Dbservice.Programs.Program, 64)
      Repo.update!(Ecto.Changeset.change(program, is_current: false))

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] == "Program must be a current NVS program"
      assert current_program_enrollment(user.id, 64).group_id == batch.id
      assert has_group_user?(user.id, "batch", batch.id)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects malformed dropout audit metadata without changing status", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => school.code,
          "program_id" => 64
        })

      response = json_response(conn, 400)
      assert response["errors"] == "Invalid LMS audit metadata"
      assert Repo.get!(Student, student.id).status == student.status
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "does not allow a program-scoped dropout without actor and school metadata", %{
      conn: conn
    } do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] == "Invalid LMS audit metadata"
      assert current_program_enrollment(user.id, 64).group_id == batch.id
      assert Repo.get!(Student, student.id).status == student.status
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "audit persistence failure rolls back the NVS dropout with a safe error", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => Map.put(actor(), "user_id", "invalid"),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] == "Failed to write dropout audit"
      assert Repo.get!(Student, student.id).status == student.status
      assert current_program_enrollment(user.id, 64).group_id == batch.id
      assert has_group_user?(user.id, "batch", batch.id)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "missing actor metadata rolls back the NVS dropout", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => Map.put(actor(), "email", nil),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] == "Failed to write dropout audit"
      assert Repo.get!(Student, student.id).status == student.status
      assert current_program_enrollment(user.id, 64).group_id == batch.id
      assert has_group_user?(user.id, "batch", batch.id)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "missing batch membership rolls back the NVS enrollment change", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      from(gu in Dbservice.Groups.GroupUser,
        join: g in Group,
        on: g.id == gu.group_id,
        where: gu.user_id == ^user.id and g.type == "batch" and g.child_id == ^batch.id
      )
      |> Repo.delete_all()

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] == "Failed to end program enrollment"
      assert current_program_enrollment(user.id, 64).group_id == batch.id
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects a student without a current batch in the selected NVS program", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      nvs_batch = insert_nvs_batch!(11, "engineering")
      other_batch = insert_program_batch!(1, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, other_batch)

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] ==
               "Student is not currently enrolled in this program"

      assert Repo.get!(Student, student.id).status == student.status
      assert current_program_enrollment(user.id, 1).group_id == other_batch.id
      assert has_group_user?(user.id, "batch", other_batch.id)
      refute current_program_enrollment_or_nil(user.id, 64)
      refute has_group_user?(user.id, "batch", nvs_batch.id)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects multiple current batches in the selected program without changing enrollments",
         %{
           conn: conn
         } do
      school = insert_school!()
      grade = insert_grade!(11)
      first_batch = insert_nvs_batch!(11, "engineering")
      second_batch = insert_nvs_batch!(11, "medical")
      {user, student} = insert_enrolled_student!(school, grade, first_batch)
      insert_enrollment!(user.id, second_batch.id, "batch")

      conn =
        patch(conn, "/api/dropout", %{
          "student_id" => student.student_id,
          "start_date" => "2026-07-01",
          "academic_year" => "2026-2027",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })

      assert json_response(conn, 400)["errors"] ==
               "Student has multiple current batches in this program"

      assert Repo.get!(Student, student.id).status == student.status
      assert current_program_enrollment_count(user.id, 64) == 2
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "undoes the exact NVS dropout while leaving another program active", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      nvs_batch = insert_nvs_batch!(11, "engineering")
      coe_batch = insert_program_batch!(1, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, nvs_batch)
      insert_enrollment!(user.id, coe_batch.id, "batch")
      ensure_group_user!(user.id, "batch", coe_batch.id)

      insert_enrollment!(user.id, Repo.get_by!(Status, title: :enrolled).id, "status")
      before_dropout = age_enrollments(user.id)

      patch(conn, "/api/dropout", %{
        "student_id" => student.student_id,
        "start_date" => "2026-07-01",
        "academic_year" => "2026-2027",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      })
      |> json_response(200)

      assert_enrollment_timestamps(before_dropout, [
        current_program_id(before_dropout, nvs_batch.id)
      ])

      before_undo = age_enrollments(user.id)

      response =
        patch(conn, "/api/lms/students/undo-program-dropout", %{
          "student_id" => student.student_id,
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })
        |> json_response(200)

      assert_enrollment_timestamps(before_undo, [current_program_id(before_undo, nvs_batch.id)])
      assert response["status"] == student.status
      assert current_program_enrollment(user.id, 64).group_id == nvs_batch.id
      assert current_program_enrollment(user.id, 1).group_id == coe_batch.id
      assert has_group_user?(user.id, "batch", nvs_batch.id)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 2
    end

    test "undo restores globally ended enrollment records for a final-program dropout", %{
      conn: conn
    } do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      before_dropout = age_enrollments(user.id)

      patch(conn, "/api/dropout", %{
        "student_id" => student.student_id,
        "start_date" => "2026-07-01",
        "academic_year" => "2026-2027",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      })
      |> json_response(200)

      assert_enrollment_timestamps(before_dropout, Map.keys(before_dropout))
      before_undo = age_enrollments(user.id)

      patch(conn, "/api/lms/students/undo-program-dropout", %{
        "student_id" => student.student_id,
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      })
      |> json_response(200)

      assert_enrollment_timestamps(before_undo, Map.keys(before_undo))
      assert Repo.get!(Student, student.id).status == student.status
      assert current_program_enrollment(user.id, 64).group_id == batch.id
      assert current_enrollment(user.id, "school").group_id == school.id
      assert current_enrollment(user.id, "grade").group_id == grade.id

      restored_status = current_enrollment(user.id, "status")
      assert restored_status.group_id == Repo.get_by!(Status, title: :enrolled).id
      assert restored_status.start_date == Date.utc_today()
    end

    test "full dropout and repeated undo keep status periods as history", %{conn: conn} do
      for previous_status <- [:enrolled, :registered] do
        school = insert_school!()
        grade = insert_grade!(11)
        batch = insert_nvs_batch!(11, "engineering")

        {user, student} =
          insert_enrolled_student!(school, grade, batch, %{
            student_id: "STATUS-#{previous_status}",
            apaar_id: nil,
            g10_roll_no: nil,
            status: Atom.to_string(previous_status)
          })

        status =
          Repo.get_by(Status, title: previous_status) ||
            Repo.insert!(%Status{title: previous_status})

        original = insert_enrollment!(user.id, status.id, "status")
        ensure_dropout_status!()

        params = %{
          "student_id" => student.student_id,
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        }

        for cycle <- 1..2 do
          active_status = current_enrollment(user.id, "status")

          dropout =
            Map.merge(params, %{
              "start_date" => Date.to_iso8601(Date.utc_today()),
              "academic_year" => "2026-2027"
            })

          patch(conn, "/api/dropout", dropout) |> json_response(200)
          ended = Repo.get!(EnrollmentRecord, active_status.id)
          refute ended.is_current
          assert ended.end_date == Date.utc_today()
          dropout_status = current_enrollment(user.id, "status")
          assert Repo.get!(Status, dropout_status.group_id).title == :dropout
          assert Repo.get!(Student, student.id).status == "dropout"

          patch(conn, "/api/lms/students/undo-program-dropout", params) |> json_response(200)
          restored = current_enrollment(user.id, "status")
          assert restored.id != active_status.id
          assert restored.id != dropout_status.id
          assert restored.group_id == status.id
          assert restored.start_date == Date.utc_today()
          assert Repo.get!(Student, student.id).status == Atom.to_string(previous_status)
          assert Repo.get!(EnrollmentRecord, ended.id) == ended
          refute Repo.get!(EnrollmentRecord, dropout_status.id).is_current

          assert Repo.aggregate(
                   from(e in EnrollmentRecord,
                     where: e.user_id == ^user.id and e.group_type == "status"
                   ),
                   :count
                 ) == 1 + cycle * 2

          audit =
            Repo.one!(from(a in Dbservice.LmsStudentWriteAudit, order_by: [desc: a.id], limit: 1))

          assert audit.created_values["status_enrollment_id"] == restored.id

          assert audit.changed_values["retained_status_enrollment_ids"]["old"] == [
                   active_status.id
                 ]

          assert restored.inserted_at == audit.inserted_at
          assert restored.updated_at == audit.inserted_at

          before_repeat =
            Repo.all(from(e in EnrollmentRecord, where: e.user_id == ^user.id, order_by: e.id))

          patch(conn, "/api/lms/students/undo-program-dropout", params) |> json_response(400)

          assert Repo.all(
                   from(e in EnrollmentRecord, where: e.user_id == ^user.id, order_by: e.id)
                 ) == before_repeat
        end

        refute Repo.get!(EnrollmentRecord, original.id).is_current
      end
    end

    test "undo rolls back memberships when another current status exists", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      params = %{
        "student_id" => student.student_id,
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      }

      patch(
        conn,
        "/api/dropout",
        Map.merge(params, %{"start_date" => "2026-07-01", "academic_year" => "2026-2027"})
      )
      |> json_response(200)

      insert_enrollment!(user.id, Repo.get_by!(Status, title: :enrolled).id, "status")
      before = Repo.all(from(e in EnrollmentRecord, where: e.user_id == ^user.id, order_by: e.id))
      audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count)
      patch(conn, "/api/lms/students/undo-program-dropout", params) |> json_response(400)

      assert Repo.all(from(e in EnrollmentRecord, where: e.user_id == ^user.id, order_by: e.id)) ==
               before

      assert Repo.get!(Student, student.id).status == "dropout"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count) == audits
    end

    test "blocks a second undo and an undo when another NVS batch is active", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(11, "medical")
      coe_batch = insert_program_batch!(1, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, old_batch)
      insert_enrollment!(user.id, coe_batch.id, "batch")
      ensure_group_user!(user.id, "batch", coe_batch.id)

      patch(conn, "/api/dropout", %{
        "student_id" => student.student_id,
        "start_date" => "2026-07-01",
        "academic_year" => "2026-2027",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      })
      |> json_response(200)

      insert_enrollment!(user.id, new_batch.id, "batch")

      blocked =
        patch(conn, "/api/lms/students/undo-program-dropout", %{
          "student_id" => student.student_id,
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })
        |> json_response(400)

      assert blocked["errors"] == "Student already has an active NVS batch"
      Repo.delete!(current_program_enrollment(user.id, 64))

      patch(conn, "/api/lms/students/undo-program-dropout", %{
        "student_id" => student.student_id,
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      })
      |> json_response(200)

      second =
        patch(conn, "/api/lms/students/undo-program-dropout", %{
          "student_id" => student.student_id,
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })
        |> json_response(400)

      assert second["errors"] == "This dropout cannot be undone"
    end

    test "blocks undo when the previous NVS batch is closed", %{conn: conn} do
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)
      ensure_dropout_status!()

      patch(conn, "/api/dropout", %{
        "student_id" => student.student_id,
        "start_date" => "2026-07-01",
        "academic_year" => "2026-2027",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64
      })
      |> json_response(200)

      batch
      |> Ecto.Changeset.change(end_date: Date.add(Date.utc_today(), -1))
      |> Repo.update!()

      response =
        patch(conn, "/api/lms/students/undo-program-dropout", %{
          "student_id" => student.student_id,
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64
        })
        |> json_response(400)

      assert response["errors"] == "The previous NVS batch is closed"
    end
  end

  describe "PATCH /api/lms/students/:student_id/update-with-enrollments" do
    test "allows annual family income for a phone-mode cohort edit and records audit", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil,
          annual_family_income: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "annual_family_income" => "Less than Rs. 1,00,000"
        })

      response = json_response(conn, 200)
      assert response["changed_fields"] == ["annual_family_income"]
      assert Repo.get!(Student, student.id).annual_family_income == "Less than Rs. 1,00,000"
      assert Users.get_user!(user.id).phone == "9456591269"
      assert Repo.get!(Student, student.id).student_id == "9456591269"

      assert only_audit_changed_values()["annual_family_income"] == %{
               "old" => nil,
               "new" => "Less than Rs. 1,00,000"
             }
    end

    test "rejects still-locked fields in phone mode before writes or audit", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil,
          pen_number: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      for {field, value} <- [
            {"pen_number", nil},
            {"g10_roll_no", "  "}
          ] do
        conn =
          lms_update(recycle(conn), student.id, %{
            "registration_mode" => "phone",
            "actor" => actor(),
            "school" => %{"code" => school.code, "udise_code" => school.udise_code},
            "program_id" => 64,
            "academic_year" => "2026-2027",
            "start_date" => "2026-07-01",
            field => value
          })

        response = json_response(conn, 422)
        assert response["error"]["code"] == "locked_fields"
        assert response["error"]["fields"] == [field]
      end

      assert Users.get_user!(user.id).phone == "9456591269"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Repo.get!(Student, student.id).pen_number == nil
      assert Repo.get!(Student, student.id).g10_roll_no == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "keeps annual family income editable for a non-cohort phone-mode edit", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "annual_family_income" => "250000"
        })

      assert json_response(conn, 200)["changed_fields"] == ["annual_family_income"]
      assert Repo.get!(Student, student.id).annual_family_income == "250000"
      assert Users.get_user!(user.id).phone == user.phone
    end

    test "rejects monthly family income for a phone-mode cohort edit under a centre program", %{
      conn: conn
    } do
      use_test_registration_mode!("phone")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      coe_batch = insert_program_batch!(1, 11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil,
          monthly_family_income: nil
        })

      insert_enrollment!(user.id, coe_batch.id, "batch")
      ensure_group_user!(user.id, "batch", coe_batch.id)
      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 1,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "monthly_family_income" => "Rs. 10,000-20,000"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "locked_fields"
      assert response["error"]["fields"] == ["monthly_family_income"]
      assert is_nil(Repo.get!(Student, student.id).monthly_family_income)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "fills a null cohort PEN once in approved mode and preserves phone identity", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil,
          pen_number: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "pen_number" => "01234567890"
        })

      assert json_response(conn, 200)["changed_fields"] == ["pen_number"]
      assert Repo.get!(Student, student.id).pen_number == "01234567890"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Users.get_user!(user.id).phone == "9456591269"

      assert only_audit_changed_values()["pen_number"] == %{
               "old" => nil,
               "new" => "01234567890"
             }
    end

    test "fills a null cohort Grade 10 Roll using the stored board when omitted", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_board: "CENTRAL BOARD OF SECONDARY EDUCATION",
          g10_roll_no: nil,
          pen_number: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_roll_no" => "87654321"
        })

      assert json_response(conn, 200)["changed_fields"] == ["g10_roll_no"]
      assert Repo.get!(Student, student.id).g10_roll_no == "87654321"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Users.get_user!(user.id).phone == "9456591269"

      assert only_audit_changed_values()["g10_roll_no"] == %{
               "old" => nil,
               "new" => "87654321"
             }
    end

    test "locks a filled cohort PEN on identical and different approved-mode resubmission", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil,
          pen_number: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "pen_number" => "01234567890"
        })

      assert json_response(conn, 200)["changed_fields"] == ["pen_number"]

      for value <- ["01234567890", "01234567891"] do
        conn =
          lms_update(recycle(conn), student.id, %{
            "actor" => actor(),
            "school" => %{"code" => school.code, "udise_code" => school.udise_code},
            "program_id" => 64,
            "academic_year" => "2026-2027",
            "start_date" => "2026-07-01",
            "pen_number" => value
          })

        assert json_response(conn, 422)["error"]["code"] == "locked_fields"
        assert json_response(conn, 422)["error"]["fields"] == ["pen_number"]
      end

      assert Repo.get!(Student, student.id).pen_number == "01234567890"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 1
    end

    test "locks a filled cohort Grade 10 Roll on identical and different resubmission", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          pen_number: nil,
          g10_roll_no: "87654321"
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_roll_no" => "87654321"
        })

      assert json_response(conn, 422)["error"]["fields"] == ["g10_roll_no"]

      conn =
        lms_update(recycle(conn), student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_roll_no" => "12345678"
        })

      assert json_response(conn, 422)["error"]["fields"] == ["g10_roll_no"]
      assert Repo.get!(Student, student.id).g10_roll_no == "87654321"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "cross-checks a cohort Grade 10 Roll against a submitted CBSE board", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil,
          pen_number: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "CBSE",
          "g10_roll_no" => "ABC12345"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_g10_roll_for_board"
      assert response["error"]["fields"] == ["g10_roll_no"]
      assert Repo.get!(Student, student.id).g10_roll_no == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "treats blank backfill identifiers as absent without clearing stored values", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          pen_number: "01234567890",
          g10_roll_no: "87654321"
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "pen_number" => "  ",
          "g10_roll_no" => nil,
          "annual_family_income" => "300000"
        })

      assert json_response(conn, 200)["changed_fields"] == ["annual_family_income"]
      updated_student = Repo.get!(Student, student.id)
      assert updated_student.pen_number == "01234567890"
      assert updated_student.g10_roll_no == "87654321"
      assert updated_student.student_id == "9456591269"
      assert Users.get_user!(user.id).phone == "9456591269"
    end

    test "requires one backfill identifier before allowing cohort income edits", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          pen_number: nil,
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "annual_family_income" => "250000"
        })

      assert json_response(conn, 422)["error"]["code"] == "backfill_identifier_required"
      assert Repo.get!(Student, student.id).annual_family_income == student.annual_family_income
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0

      conn =
        lms_update(recycle(conn), student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "pen_number" => "01234567890"
        })

      assert json_response(conn, 200)["changed_fields"] == ["pen_number"]

      conn =
        lms_update(recycle(conn), student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "annual_family_income" => "250000"
        })

      assert json_response(conn, 200)["changed_fields"] == ["annual_family_income"]
      assert Repo.get!(Student, student.id).annual_family_income == "250000"
    end

    test "rolls back an approved-mode PEN backfill when the audit fails", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          pen_number: nil,
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => Map.put(actor(), "user_id", "invalid"),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "pen_number" => "01234567890"
        })

      assert json_response(conn, 422)["error"]["code"] == "audit_update_failed"
      assert Repo.get!(Student, student.id).pen_number == nil
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Users.get_user!(user.id).phone == "9456591269"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "preserves a phone-cohort Student ID on a phone-mode grade edit", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      response = json_response(conn, 200)

      assert response["changed_fields"] == ["batch_id", "g12_graduating_year", "grade"]
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Users.get_user!(user.id).phone == "9456591269"
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_enrollment(user.id, "batch").group_id == new_batch.id
      refute Map.has_key?(only_audit_changed_values(), "student_id")

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "grade",
               group_id: grade11.id
             ).is_current

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "preserves a phone-cohort Student ID on an approved-mode grade edit", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade"
             ]

      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Users.get_user!(user.id).phone == "9456591269"
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_enrollment(user.id, "batch").group_id == new_batch.id
      refute Map.has_key?(only_audit_changed_values(), "student_id")

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "grade",
               group_id: grade11.id
             ).is_current

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "preserves a phone-cohort Student ID on a phone-mode stream edit", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(11, "nda")

      {user, student} =
        insert_enrolled_student!(school, grade, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => " NDA "
        })

      assert json_response(conn, 200)["changed_fields"] == ["batch_id", "stream"]
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Repo.get!(Student, student.id).stream == "nda"
      assert Users.get_user!(user.id).phone == "9456591269"
      assert current_enrollment(user.id, "batch").group_id == new_batch.id
      refute Map.has_key?(only_audit_changed_values(), "student_id")

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "corrects a phone-cohort phone and Student ID together in phone mode", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => " 9876543210 "
        })

      assert json_response(conn, 200)["changed_fields"] == ["phone", "student_id"]
      assert Users.get_user!(user.id).phone == "9876543210"
      assert Repo.get!(Student, student.id).student_id == "9876543210"
      assert current_enrollment(user.id, "school").group_id == school.id
      assert current_enrollment(user.id, "batch").group_id == batch.id
      assert current_enrollment(user.id, "auth_group").group_id == enable_students.id
      assert has_group_user?(user.id, "school", school.id)
      assert has_group_user?(user.id, "batch", batch.id)
      assert has_group_user?(user.id, "auth_group", enable_students.id)

      assert only_audit_changed_values() == %{
               "phone" => %{"old" => "9456591269", "new" => "9876543210"},
               "student_id" => %{"old" => "9456591269", "new" => "9876543210"}
             }
    end

    test "keeps the phone-based Student ID during a combined phone and grade correction", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => "9876543216",
          "grade" => 12
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade",
               "phone",
               "student_id"
             ]

      updated_user = Users.get_user!(user.id)
      updated_student = Repo.get!(Student, student.id)
      assert updated_user.phone == "9876543216"
      assert updated_student.grade_id == grade12.id
      assert updated_student.g12_graduating_year == 2027
      assert updated_student.student_id == "9876543216"
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_enrollment(user.id, "batch").group_id == new_batch.id
      assert current_enrollment(user.id, "school").group_id == school.id
      assert current_enrollment(user.id, "auth_group").group_id == enable_students.id
      assert has_group_user?(user.id, "auth_group", enable_students.id)
      refute has_group_user?(user.id, "batch", old_batch.id)

      changed_values = only_audit_changed_values()
      assert changed_values["phone"] == %{"old" => "9456591269", "new" => "9876543216"}

      assert changed_values["student_id"] == %{
               "old" => "9456591269",
               "new" => "9876543216"
             }
    end

    test "rejects a phone correction that belongs to another EnableStudents Student", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      other_school = insert_school!(%{code: "JNV002", udise_code: "22345678901"})
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      {other_user, other_student} =
        insert_enrolled_student!(other_school, grade, batch, %{
          student_id: "9876543211",
          apaar_id: "123456789013",
          g10_roll_no: nil
        })

      Repo.update!(Ecto.Changeset.change(other_user, phone: "9876543211"))
      enable_students = insert_auth_group!("EnableStudents")

      for enrolled_user <- [user, other_user] do
        ensure_group_user!(enrolled_user.id, "auth_group", enable_students.id)
        insert_enrollment!(enrolled_user.id, enable_students.id, "auth_group")
      end

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => "9876543211"
        })

      response = json_response(conn, 409)
      assert response["error"]["code"] == "phone_student_id_conflict"
      assert response["error"]["fields"] == ["phone"]
      assert is_binary(response["error"]["message"])

      assert response["error"]["existing_match"] == %{
               "school_code" => other_school.code,
               "school_name" => other_school.name,
               "udise_code" => other_school.udise_code,
               "district" => other_school.district,
               "state" => other_school.state,
               "grade" => 11,
               "program" => "JNV NVS",
               "stream" => "engineering"
             }

      refute Map.has_key?(response["error"]["existing_match"], "student_pk_id")
      refute Map.has_key?(response["error"]["existing_match"], "user_id")
      refute Map.has_key?(response["error"]["existing_match"], "student_id")
      refute Map.has_key?(response["error"]["existing_match"], "phone")

      assert Users.get_user!(user.id).phone == "9456591269"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Users.get_user!(other_user.id).phone == "9876543211"
      assert Repo.get!(Student, other_student.id).student_id == "9876543211"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects a cohort phone correction outside the 6-9 rule without writes", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => " 5123456789 "
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_phone"
      assert response["error"]["fields"] == ["phone"]
      assert Users.get_user!(user.id).phone == "9456591269"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "corrects a phone-cohort phone and Student ID in approved mode", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => " 9876543213 "
        })

      assert json_response(conn, 200)["changed_fields"] == ["phone", "student_id"]
      assert Users.get_user!(user.id).phone == "9876543213"
      assert Repo.get!(Student, student.id).student_id == "9876543213"

      assert only_audit_changed_values() == %{
               "phone" => %{"old" => "9456591269", "new" => "9876543213"},
               "student_id" => %{"old" => "9456591269", "new" => "9876543213"}
             }
    end

    test "allows a correction when the new phone belongs only to another auth group", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      other_school = insert_school!(%{code: "JNV002", udise_code: "22345678901"})
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      {other_user, other_student} =
        insert_enrolled_student!(other_school, grade, batch, %{
          student_id: "9876543214",
          apaar_id: "123456789013",
          g10_roll_no: nil
        })

      Repo.update!(Ecto.Changeset.change(other_user, phone: "9876543214"))
      enable_students = insert_auth_group!("EnableStudents")
      other_auth_group = insert_auth_group!("OtherStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")
      ensure_group_user!(other_user.id, "auth_group", other_auth_group.id)
      insert_enrollment!(other_user.id, other_auth_group.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => "9876543214"
        })

      assert json_response(conn, 200)["changed_fields"] == ["phone", "student_id"]
      assert Users.get_user!(user.id).phone == "9876543214"
      assert Repo.get!(Student, student.id).student_id == "9876543214"
      assert Users.get_user!(other_user.id).phone == "9876543214"
      assert Repo.get!(Student, other_student.id).student_id == "9876543214"
    end

    test "rolls back both phone identities when the correction audit fails", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => Map.put(actor(), "user_id", "invalid"),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => "9876543215"
        })

      assert json_response(conn, 422)["error"]["code"] == "audit_update_failed"
      assert Users.get_user!(user.id).phone == "9456591269"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "keeps legacy Student ID re-derivation without current EnableStudents membership", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade",
               "student_id"
             ]

      assert Repo.get!(Student, student.id).student_id == nil
      assert Users.get_user!(user.id).phone == "9456591269"
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_enrollment(user.id, "batch").group_id == new_batch.id

      assert only_audit_changed_values()["student_id"] == %{
               "old" => "9456591269",
               "new" => nil
             }

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "grade",
               group_id: grade11.id
             ).is_current

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "keeps generic program edits free of an NVS Program 64 guard", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_program_batch!(7, 11, "engineering")
      new_batch = insert_program_batch!(7, 12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 7,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade",
               "student_id"
             ]

      assert Repo.get!(Student, student.id).student_id == nil
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_program_enrollment(user.id, 7).group_id == new_batch.id

      assert only_audit_changed_values()["student_id"] == %{
               "old" => "9456591269",
               "new" => nil
             }

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "does not classify a student without current enrollment at the resolved School", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "9456591269",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      from(e in EnrollmentRecord,
        where: e.user_id == ^user.id and e.group_type == "school" and e.group_id == ^school.id
      )
      |> Repo.update_all(set: [is_current: false])

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      assert json_response(conn, 403)["error"]["code"] == "school_mismatch"
      assert Repo.get!(Student, student.id).student_id == "9456591269"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "keeps legacy Student ID re-derivation when Student ID differs from user phone", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "different-student-id",
          g10_roll_no: nil
        })

      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade",
               "student_id"
             ]

      assert Repo.get!(Student, student.id).student_id == nil
      assert Users.get_user!(user.id).phone == "9456591269"
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_enrollment(user.id, "batch").group_id == new_batch.id

      assert only_audit_changed_values()["student_id"] == %{
               "old" => "different-student-id",
               "new" => nil
             }

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "keeps legacy Student ID re-derivation when the phone fails phone-mode validation", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("approved")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade11, old_batch, %{
          student_id: "1234567890",
          g10_roll_no: nil
        })

      user = Repo.update!(Ecto.Changeset.change(user, phone: "1234567890"))
      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade",
               "student_id"
             ]

      assert Repo.get!(Student, student.id).student_id == nil
      assert Users.get_user!(user.id).phone == "1234567890"
      assert current_enrollment(user.id, "grade").group_id == grade12.id
      assert current_enrollment(user.id, "batch").group_id == new_batch.id

      assert only_audit_changed_values()["student_id"] == %{
               "old" => "1234567890",
               "new" => nil
             }

      refute Repo.get_by(EnrollmentRecord,
               user_id: user.id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "rejects a registration-mode mismatch before looking up the student", %{conn: conn} do
      before_students = Repo.aggregate(Student, :count, :id)
      before_audits = Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id)

      response =
        conn
        |> patch("/api/lms/students/999999/update-with-enrollments", %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1",
          "school" => %{"code" => "missing", "udise_code" => "invalid"}
        })
        |> json_response(409)

      assert response["error"]["code"] == "registration_mode_mismatch"
      assert is_binary(response["error"]["message"])
      assert Map.keys(response) == ["error"]
      assert Enum.sort(Map.keys(response["error"])) == ["code", "message"]
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
    end

    test "rejects missing and non-string registration handshake values before any write", %{
      conn: conn
    } do
      before_users = Repo.aggregate(Dbservice.Users.User, :count, :id)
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
          |> patch(
            "/api/lms/students/999999/update-with-enrollments",
            Map.merge(handshake, %{
              "school" => %{"code" => "missing", "udise_code" => "invalid"}
            })
          )
          |> json_response(409)

        assert response["error"]["code"] == "registration_mode_mismatch"
        assert is_binary(response["error"]["message"])
        assert Enum.sort(Map.keys(response["error"])) == ["code", "message"]
        refute Map.has_key?(response, "results")
      end)

      assert Repo.aggregate(Dbservice.Users.User, :count, :id) == before_users
      assert Repo.aggregate(Student, :count, :id) == before_students
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == before_audits
    end

    test "uses the shipped phone mode when the test override is unset", %{conn: conn} do
      response =
        conn
        |> patch("/api/lms/students/999999/update-with-enrollments", %{
          "registration_mode" => "phone",
          "registration_mode_version" => "1"
        })
        |> json_response(404)

      assert response["error"]["code"] == "not_found"

      mismatch_response =
        conn
        |> recycle()
        |> patch("/api/lms/students/999999/update-with-enrollments", %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1"
        })
        |> json_response(409)

      assert mismatch_response["error"]["code"] == "registration_mode_mismatch"
    end

    test "updates an NVS student without a Centre or school program_ids", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{pen_number: "12345678901"})

      Ecto.Adapters.SQL.query!(Repo, "DELETE FROM centres")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Updated Name"
        })

      assert json_response(conn, 200)["status"] == "updated"
      assert Users.get_user!(user.id).first_name == "Updated Name"
    end

    test "updates a student regardless of which program they are enrolled in", %{conn: conn} do
      use_test_registration_mode!("approved")

      # The update guard is program-agnostic: it only checks that the student is
      # currently enrolled in the supplied program at the supplied school. Any
      # program id works — program eligibility policy belongs in the LMS layer,
      # not here. Uses an arbitrary program id to make that independence explicit.
      arbitrary_program_id = 7
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_program_batch!(arbitrary_program_id, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => arbitrary_program_id,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Updated Name"
        })

      assert json_response(conn, 200)["status"] == "updated"
      assert Users.get_user!(user.id).first_name == "Updated Name"
    end

    test "rejects a school outside the student's current enrollment", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      other_school = insert_school!(%{code: "JNV002", udise_code: "22345678901"})
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{
            "code" => other_school.code,
            "udise_code" => other_school.udise_code
          },
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply"
        })

      assert json_response(conn, 403)["error"]["code"] == "school_mismatch"
      assert Users.get_user!(user.id).first_name == user.first_name
    end

    test "updates safe profile fields and audits old and new values", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{pen_number: "12345678901"})

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Updated Name",
          "last_name" => "",
          "gender" => "Others",
          "category" => "OBC"
        })

      response = json_response(conn, 200)
      assert response["status"] == "updated"
      assert response["student_pk_id"] == student.id
      assert response["changed_fields"] == ["category", "first_name", "gender", "last_name"]

      updated_user = Users.get_user!(user.id)
      updated_student = Repo.get!(Student, student.id)
      assert updated_user.first_name == "Updated Name"
      assert updated_user.last_name == nil
      assert updated_user.gender == "Other"
      assert updated_student.category == "OBC"
      assert updated_student.student_id == "202812345678"

      assert [
               [
                 "student_update",
                 "pm@example.org",
                 school_code,
                 64,
                 affected_identifiers,
                 changed_values
               ]
             ] =
               Ecto.Adapters.SQL.query!(
                 Repo,
                 "SELECT action, actor_email, school_code, program_id, affected_identifiers, changed_values FROM lms_student_write_audits"
               ).rows

      assert school_code == school.code
      assert affected_identifiers["student_pk_id"] == student.id
      assert affected_identifiers["user_id"] == user.id
      assert affected_identifiers["student_id"] == student.student_id
      assert affected_identifiers["pen_number"] == "12345678901"
      assert affected_identifiers["apaar_id"] == student.apaar_id
      assert changed_values["first_name"] == %{"old" => user.first_name, "new" => "Updated Name"}
      assert changed_values["last_name"] == %{"old" => user.last_name, "new" => nil}
      assert changed_values["gender"] == %{"old" => user.gender, "new" => "Other"}
      assert changed_values["category"] == %{"old" => "Gen", "new" => "OBC"}
    end

    test "profile-only edits do not rederive identity or enrollments", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{student_id: "LEGACY-ID"})

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "phone" => "9999999999"
        })

      assert json_response(conn, 200)["changed_fields"] == ["phone"]
      assert Repo.get!(Student, student.id).student_id == "LEGACY-ID"
      assert current_enrollment(student.user_id, "grade").group_id == grade.id
      assert current_program_enrollment(student.user_id, 64).group_id == batch.id
      assert Users.get_user!(user.id).phone == "9999999999"
    end

    test "rejects a student without a current NVS enrollment", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      from(e in EnrollmentRecord,
        where: e.user_id == ^user.id and e.group_type == "batch",
        update: [set: [is_current: false]]
      )
      |> Repo.update_all([])

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply"
        })

      assert json_response(conn, 403)["error"]["code"] == "program_mismatch"
      assert Users.get_user!(user.id).first_name != "Should Not Apply"
    end

    test "allows a profile-only edit even with multiple current batches", %{conn: conn} do
      use_test_registration_mode!("approved")

      # "One batch per program per student" is a business invariant owned by the
      # LMS, not the schema — so the update service must not block a harmless
      # profile-only edit just because the student has more than one current
      # batch in the program. (A grade/stream reassignment is a separate case,
      # covered below.)
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      extra_batch = insert_nvs_batch!(11, "medical")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      insert_enrollment!(user.id, extra_batch.id, "batch")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Applied"
        })

      assert json_response(conn, 200)["status"] == "updated"
      assert Users.get_user!(user.id).first_name == "Applied"
    end

    test "rejects a grade/stream reassignment when multiple current batches are ambiguous",
         %{conn: conn} do
      use_test_registration_mode!("approved")

      # The single-batch requirement still applies where it is actually needed:
      # resolving which current batch to move the student off during a
      # grade/stream change.
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      extra_batch = insert_nvs_batch!(11, "medical")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      insert_enrollment!(user.id, extra_batch.id, "batch")

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => "medical"
        })

      assert json_response(conn, 409)["error"]["code"] == "multiple_current_batches"
      assert Users.get_user!(user.id).first_name == user.first_name
    end

    test "returns 422 for invalid editable enum values", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "gender" => "Unknown"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_user_fields"

      conn =
        lms_update(recycle(conn), student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "category" => "General"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_category_pair"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects invalid stream values without clearing the stored stream", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => "Unknown"
        })

      assert json_response(conn, 422)["error"]["code"] == "invalid_stream"
      assert Repo.get!(Student, student.id).stream == "engineering"
      assert current_program_enrollment(student.user_id, 64).group_id == batch.id
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects null canonical enum inputs", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      metadata = %{
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      for field <- ~w(g10_board gender stream) do
        conn =
          lms_update(
            recycle(conn),
            student.id,
            Map.put(metadata, field, nil)
          )

        assert json_response(conn, 422)["error"]["code"] == "invalid_#{field}"
      end

      assert Repo.get!(Student, student.id).stream == "engineering"
      assert Repo.get!(Student, student.id).g10_board == "CENTRAL BOARD OF SECONDARY EDUCATION"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects a category that does not match the resulting CWSN status", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{physically_handicapped: false})

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "category" => "PWD-OBC"
        })

      assert json_response(conn, 422)["error"]["code"] == "invalid_category_pair"
      assert Repo.get!(Student, student.id).category == "Gen"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects invalid phone and DOB values", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      metadata = %{
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      conn =
        lms_update(
          conn,
          student.id,
          Map.put(metadata, "phone", "0123456789")
        )

      assert json_response(conn, 422)["error"]["code"] == "invalid_phone"

      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.put(metadata, "date_of_birth", "2016-01-01")
        )

      assert json_response(conn, 422)["error"]["code"] == "invalid_date_of_birth"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "normalizes day-first DOB edits", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "date_of_birth" => "31/12/2010"
        })

      assert json_response(conn, 200)["changed_fields"] == ["date_of_birth"]
      assert Users.get_user!(user.id).date_of_birth == ~D[2010-12-31]
    end

    test "rejects every locked identity field even when PEN is currently null", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply",
          "student_id" => "SHOULD-NOT-CHANGE",
          "pen_number" => "12345678901",
          "g10_roll_no" => "87654321",
          "apaar_id" => "987654321098"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "locked_fields"

      assert response["error"]["fields"] == [
               "apaar_id",
               "g10_roll_no",
               "pen_number",
               "student_id"
             ]

      assert Users.get_user!(user.id).first_name == user.first_name
      assert Repo.get!(Student, student.id).student_id == "202812345678"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects fields outside the PRD editable contract", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          # The household details joined the contract in AF LMS #431;
          # `school_medium` was deliberately left out of it.
          "school_medium" => "Not In Contract"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "unsupported_fields"
      assert response["error"]["fields"] == ["school_medium"]
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "sets and clears uniform sizes and audits both", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      metadata = %{
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      conn =
        lms_update(
          conn,
          student.id,
          Map.merge(metadata, %{"tshirt_size" => "L", "track_pant_size" => "M"})
        )

      assert json_response(conn, 200)["changed_fields"] == ["track_pant_size", "tshirt_size"]
      assert %{tshirt_size: "L", track_pant_size: "M"} = Repo.get!(Student, student.id)

      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.merge(metadata, %{"tshirt_size" => "", "track_pant_size" => " m "})
        )

      assert json_response(conn, 200)["changed_fields"] == ["tshirt_size"]
      assert %{tshirt_size: nil, track_pant_size: "M"} = Repo.get!(Student, student.id)

      audits = Repo.all(from(a in Dbservice.LmsStudentWriteAudit, order_by: a.id))

      assert Enum.map(audits, & &1.changed_values) == [
               %{
                 "tshirt_size" => %{"old" => nil, "new" => "L"},
                 "track_pant_size" => %{"old" => nil, "new" => "M"}
               },
               %{"tshirt_size" => %{"old" => "L", "new" => nil}}
             ]
    end

    test "rejects an unknown uniform size without writing", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "tshirt_size" => "Huge"
        })

      assert json_response(conn, 422)["error"]["code"] == "invalid_student_fields"
      assert Repo.get!(Student, student.id).tshirt_size == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects G10 board edits when the locked G10 roll is invalid for the new board", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          g10_board: "RAJASTHAN BOARD OF SECONDARY EDUCATION",
          g10_roll_no: "ABC123"
        })

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "CBSE"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_g10_roll_for_board"
      assert Repo.get!(Student, student.id).g10_board == "RAJASTHAN BOARD OF SECONDARY EDUCATION"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "stores canonical Others board as null", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "Others"
        })

      assert json_response(conn, 200)["changed_fields"] == ["g10_board"]
      assert Repo.get!(Student, student.id).g10_board == nil

      assert only_audit_changed_values()["g10_board"] == %{
               "old" => "CENTRAL BOARD OF SECONDARY EDUCATION",
               "new" => nil
             }
    end

    test "trims G10 board before validating an edit", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => " CBSE "
        })

      assert json_response(conn, 200)["changed_fields"] == ["g10_board"]
      assert Repo.get!(Student, student.id).g10_board == "CBSE"
    end

    test "rejects Others board when the locked roll is not already canonical", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          g10_board: "CBSE",
          g10_roll_no: "01234567"
        })

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "Others"
        })

      assert json_response(conn, 422)["error"]["code"] == "invalid_g10_roll_for_board"
      assert Repo.get!(Student, student.id).g10_board == "CBSE"
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "stores canonical CBSE, CWSN category, and Other gender values", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{physically_handicapped: false})

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "CBSE",
          "physically_handicapped" => true,
          "category" => "PWD-OBC",
          "gender" => "Other"
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "category",
               "g10_board",
               "gender",
               "physically_handicapped"
             ]

      updated_student = Repo.get!(Student, student.id)
      assert updated_student.g10_board == "CBSE"
      assert updated_student.physically_handicapped
      assert updated_student.category == "PWD-OBC"
      assert Users.get_user!(user.id).gender == "Other"
    end

    test "rejects a board outside the canonical edit values", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "ICSE"
        })

      assert json_response(conn, 422)["error"]["code"] == "invalid_g10_board"
      assert Repo.get!(Student, student.id).g10_board == "CENTRAL BOARD OF SECONDARY EDUCATION"
    end

    test "grade edits atomically update derived identity, grade enrollment, and batch", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade11 = insert_grade!(11)
      grade12 = insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(12, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade11, old_batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "grade" => 12
        })

      response = json_response(conn, 200)

      assert response["changed_fields"] == [
               "batch_id",
               "g12_graduating_year",
               "grade",
               "student_id"
             ]

      updated_student = Repo.get!(Student, student.id)
      assert updated_student.grade_id == grade12.id
      assert updated_student.g12_graduating_year == 2027
      assert updated_student.student_id == "202712345678"

      assert current_enrollment(student.user_id, "grade").group_id == grade12.id
      assert current_enrollment(student.user_id, "batch").group_id == new_batch.id

      refute Repo.get_by(EnrollmentRecord,
               user_id: student.user_id,
               group_type: "grade",
               group_id: grade11.id
             ).is_current

      refute Repo.get_by(EnrollmentRecord,
               user_id: student.user_id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current

      changed_values = only_audit_changed_values()
      assert changed_values["grade"] == %{"old" => 11, "new" => 12}
      assert changed_values["student_id"] == %{"old" => "202812345678", "new" => "202712345678"}
      assert changed_values["batch_id"] == %{"old" => old_batch.id, "new" => new_batch.id}
    end

    test "NDA stream edits atomically update stream and derived batch", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(11, "nda")
      {_user, student} = insert_enrolled_student!(school, grade, old_batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => " NDA "
        })

      response = json_response(conn, 200)
      assert response["changed_fields"] == ["batch_id", "stream"]
      assert Repo.get!(Student, student.id).stream == "nda"
      assert Repo.get!(Student, student.id).student_id == student.student_id
      assert current_enrollment(student.user_id, "grade").group_id == grade.id
      assert current_enrollment(student.user_id, "batch").group_id == new_batch.id

      refute Repo.get_by(EnrollmentRecord,
               user_id: student.user_id,
               group_type: "batch",
               group_id: old_batch.id
             ).is_current
    end

    test "stream edits leave another program's current batch untouched", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(11, "medical")
      coe_batch = insert_program_batch!(1, 11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, old_batch)
      insert_enrollment!(user.id, coe_batch.id, "batch")
      ensure_group_user!(user.id, "batch", coe_batch.id)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => "medical"
        })

      assert json_response(conn, 200)["changed_fields"] == ["batch_id", "stream"]
      assert current_program_enrollment(user.id, 64).group_id == new_batch.id
      assert current_program_enrollment(user.id, 1).group_id == coe_batch.id
      refute has_group_user?(user.id, "batch", old_batch.id)
      assert has_group_user?(user.id, "batch", new_batch.id)
      assert has_group_user?(user.id, "batch", coe_batch.id)
    end

    test "grade edits derive graduating year from academic year", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade11 = insert_grade!(11)
      insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      insert_nvs_batch!(12, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade11, old_batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2027-2028",
          "start_date" => "2027-07-01",
          "grade" => 12
        })

      assert json_response(conn, 200)["status"] == "updated"
      updated_student = Repo.get!(Student, student.id)
      assert updated_student.g12_graduating_year == 2028
      assert updated_student.student_id == "202812345678"
    end

    test "stream-only edit preserves legacy Student ID when G10 roll is absent", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      new_batch = insert_nvs_batch!(11, "medical")

      {_user, student} =
        insert_enrolled_student!(school, grade, old_batch, %{
          student_id: "LEGACY-ID",
          g10_roll_no: nil
        })

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => "medical"
        })

      response = json_response(conn, 200)
      assert response["changed_fields"] == ["batch_id", "stream"]
      assert Repo.get!(Student, student.id).student_id == "LEGACY-ID"
      assert current_enrollment(student.user_id, "batch").group_id == new_batch.id
    end

    test "blank last name does not create a false changed field when already nil", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)
      {:ok, _user} = Users.update_user(user, %{last_name: nil})

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "last_name" => ""
        })

      response = json_response(conn, 200)
      assert response["changed_fields"] == []
      # Nothing changed, so there is nothing to audit.
      assert is_nil(response["audit_id"])
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "duplicate generated Student ID on grade edit leaves profile and enrollments unchanged",
         %{
           conn: conn
         } do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade11 = insert_grade!(11)
      insert_grade!(12)
      old_batch = insert_nvs_batch!(11, "engineering")
      insert_nvs_batch!(12, "engineering")
      {user, student} = insert_enrolled_student!(school, grade11, old_batch)
      Dbservice.UsersFixtures.student_fixture(%{student_id: "202712345678"})

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply",
          "grade" => 12
        })

      response = json_response(conn, 409)
      assert response["error"]["code"] == "duplicate_student_id"
      assert Users.get_user!(user.id).first_name == user.first_name
      assert Repo.get!(Student, student.id).student_id == "202812345678"
      assert current_enrollment(student.user_id, "grade").group_id == grade11.id
      assert current_enrollment(student.user_id, "batch").group_id == old_batch.id
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "audit validation failure rolls back profile and NVS enrollment changes", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      insert_nvs_batch!(11, "medical")
      {user, student} = insert_enrolled_student!(school, grade, old_batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => Map.put(actor(), "user_id", "invalid"),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply",
          "stream" => "medical"
        })

      assert json_response(conn, 422)["error"]["code"] == "audit_update_failed"
      assert Users.get_user!(user.id).first_name == user.first_name
      assert Repo.get!(Student, student.id).stream == "engineering"
      assert current_program_enrollment(user.id, 64).group_id == old_batch.id
      assert has_group_user?(user.id, "batch", old_batch.id)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "missing actor metadata rolls back the update", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      {user, student} = insert_enrolled_student!(school, grade, batch)

      conn =
        lms_update(conn, student.id, %{
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply"
        })

      assert json_response(conn, 422)["error"]["code"] == "audit_update_failed"
      assert Users.get_user!(user.id).first_name == user.first_name
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects stream edits when batch lookup is not exactly one match", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      {_user, student} = insert_enrolled_student!(school, grade, old_batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => "clat"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "batch_not_found"
      assert Repo.get!(Student, student.id).stream == "engineering"
      assert current_enrollment(student.user_id, "batch").group_id == old_batch.id

      insert_nvs_batch!(11, "medical")
      insert_nvs_batch!(11, "medical")

      conn =
        lms_update(recycle(conn), student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "stream" => "medical"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "multiple_batches"
      assert Repo.get!(Student, student.id).stream == "engineering"
      assert current_enrollment(student.user_id, "batch").group_id == old_batch.id
    end

    test "rejects a target batch without a batch group and rolls back profile changes", %{
      conn: conn
    } do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      old_batch = insert_nvs_batch!(11, "engineering")
      target_batch = insert_nvs_batch!(11, "nda")
      Repo.delete!(Repo.get_by!(Group, type: "batch", child_id: target_batch.id))
      {user, student} = insert_enrolled_student!(school, grade, old_batch)

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "first_name" => "Should Not Apply",
          "stream" => "nda"
        })

      assert json_response(conn, 422)["error"]["code"] == "batch_group_not_found"
      assert Users.get_user!(user.id).first_name == user.first_name
      assert Repo.get!(Student, student.id).stream == "engineering"
      assert current_program_enrollment(user.id, 64).group_id == old_batch.id
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end
  end

  # Age timestamps so a missing update cannot pass when dropout/undo run in one second.
  defp age_enrollments(user_id) do
    from(e in EnrollmentRecord, where: e.user_id == ^user_id)
    |> Repo.update_all(
      set: [updated_at: ~N[2020-01-02 00:00:00], inserted_at: ~N[2020-01-01 00:00:00]]
    )

    from(e in EnrollmentRecord, where: e.user_id == ^user_id)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp current_program_id(enrollments, batch_id) do
    Enum.find_value(enrollments, fn {id, e} ->
      if e.group_type == "batch" and e.group_id == batch_id, do: id
    end)
  end

  defp assert_enrollment_timestamps(before, changed_ids) do
    operation_time =
      Repo.one!(from(a in Dbservice.LmsStudentWriteAudit, order_by: [desc: a.id], limit: 1)).inserted_at

    for {id, previous} <- before do
      current = Repo.get!(EnrollmentRecord, id)
      assert current.inserted_at == previous.inserted_at

      if id in changed_ids do
        assert current.updated_at == operation_time
        assert NaiveDateTime.compare(current.updated_at, previous.updated_at) == :gt
      else
        assert current == previous
      end
    end
  end

  defp use_test_registration_mode!(mode) do
    :ok = LmsStudentRegistrationMode.put_test_active_mode(mode)
    on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)
  end

  describe "contact and family details (AF LMS #431)" do
    # A physical-centre program: these details are not collected for JNV NVS.
    @centre_program_id 1

    setup do
      use_test_registration_mode!("approved")
      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_program_batch!(@centre_program_id, 11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          mother_name: "Old Mother",
          guardian_phone: "9000000000"
        })

      %{school: school, user: user, student: student}
    end

    defp details_params(school, extra, program_id \\ 1) do
      Map.merge(
        %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => program_id,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01"
        },
        extra
      )
    end

    test "stores the contact and household details the card shows", %{
      conn: conn,
      school: school,
      user: user,
      student: student
    } do
      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{
            "email" => "ravi@example.com",
            "whatsapp_phone" => "9876543210",
            "address" => "12 Main Road",
            "city" => "Jaipur",
            "district" => "Jaipur",
            "state" => "Rajasthan",
            "pincode" => "302001",
            "father_phone" => "9876543211",
            "father_profession" => "Farmer",
            "father_education_level" => "Grades 6-10",
            "mother_name" => "Sunita Devi",
            "mother_phone" => "9876543212",
            "mother_profession" => "Homemaker",
            "mother_education_level" => "Grades 1-5",
            "guardian_name" => "Ramesh",
            "guardian_relation" => "Uncle",
            "guardian_phone" => "9876543213",
            "guardian_profession" => "Shopkeeper",
            "guardian_education_level" => "Grades 11-12",
            "monthly_family_income" => "Rs. 10,000-20,000"
          })
        )

      assert json_response(conn, 200)["status"] == "updated"

      updated_user = Users.get_user!(user.id)
      assert updated_user.email == "ravi@example.com"
      assert updated_user.whatsapp_phone == "9876543210"
      assert updated_user.address == "12 Main Road"
      assert updated_user.pincode == "302001"

      updated_student = Repo.get!(Student, student.id)
      assert updated_student.mother_name == "Sunita Devi"
      assert updated_student.guardian_relation == "Uncle"
      assert updated_student.monthly_family_income == "Rs. 10,000-20,000"
      assert updated_student.father_education_level == "Grades 6-10"

      changed = only_audit_changed_values()
      assert changed["mother_name"] == %{"old" => "Old Mother", "new" => "Sunita Devi"}
    end

    test "clears a detail sent blank", %{
      conn: conn,
      school: school,
      student: student
    } do
      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{"guardian_phone" => "   ", "mother_name" => ""})
        )

      assert json_response(conn, 200)["status"] == "updated"

      updated_student = Repo.get!(Student, student.id)
      assert is_nil(updated_student.guardian_phone)
      assert is_nil(updated_student.mother_name)
    end

    test "rejects a phone that is not ten digits, before any write", %{
      conn: conn,
      school: school,
      student: student
    } do
      stored = Repo.get!(Student, student.id).father_phone

      conn =
        lms_update(conn, student.id, details_params(school, %{"father_phone" => "98765"}))

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_phone"
      assert response["error"]["fields"] == ["father_phone"]

      assert response["error"]["message"] ==
               "Father Phone must be exactly 10 digits and cannot start with zero"

      assert Repo.get!(Student, student.id).father_phone == stored
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "refuses the details for a JNV NVS edit, in either service", %{conn: conn} do
      use_test_registration_mode!("approved")
      school = insert_school!(%{code: "JNV777", udise_code: "99999999999"})
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "202812345679",
          apaar_id: "123456789013",
          mother_name: nil
        })

      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{"mother_name" => "Sunita Devi", "city" => "Jaipur"}, 64)
        )

      response = json_response(conn, 422)
      assert response["error"]["code"] == "unsupported_for_nvs"
      assert response["error"]["fields"] == ["city", "mother_name"]
      assert is_nil(Repo.get!(Student, student.id).mother_name)
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "writes no audit row when the edit changes nothing", %{
      conn: conn,
      school: school,
      student: student
    } do
      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{"mother_name" => Repo.get!(Student, student.id).mother_name})
        )

      response = json_response(conn, 200)
      assert response["status"] == "updated"
      assert response["changed_fields"] == []
      assert is_nil(response["audit_id"])
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects a value too long for its column with a 422, not a crash", %{
      conn: conn,
      school: school,
      user: user,
      student: student
    } do
      stored = Users.get_user!(user.id).city

      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{"city" => String.duplicate("a", 300)})
        )

      response = json_response(conn, 422)
      assert response["error"]["code"] == "field_too_long"
      assert response["error"]["fields"] == ["city"]
      assert Users.get_user!(user.id).city == stored
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "accepts a value that exactly fills its column", %{
      conn: conn,
      school: school,
      student: student
    } do
      name = String.duplicate("a", 255)

      conn = lms_update(conn, student.id, details_params(school, %{"mother_name" => name}))

      assert json_response(conn, 200)["status"] == "updated"
      assert Repo.get!(Student, student.id).mother_name == name
    end

    test "clears a blank longer than its column instead of refusing it", %{
      conn: conn,
      school: school,
      user: user,
      student: student
    } do
      {:ok, _user} = Users.update_user(Users.get_user!(user.id), %{city: "Jaipur"})

      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{"city" => String.duplicate(" ", 256)})
        )

      assert json_response(conn, 200)["changed_fields"] == ["city"]
      assert is_nil(Users.get_user!(user.id).city)
    end

    test "saves a value that fits once trimmed, though padding takes it past the column", %{
      conn: conn,
      school: school,
      student: student
    } do
      name = String.duplicate("a", 255)

      conn =
        lms_update(
          conn,
          student.id,
          details_params(school, %{"mother_name" => "  " <> name <> "  "})
        )

      assert json_response(conn, 200)["status"] == "updated"
      assert Repo.get!(Student, student.id).mother_name == name
    end

    test "rejects an email that could not reach a mailbox", %{
      conn: conn,
      school: school,
      user: user,
      student: student
    } do
      stored = Users.get_user!(user.id).email

      conn = lms_update(conn, student.id, details_params(school, %{"email" => "ravi@"}))

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_email"
      assert Users.get_user!(user.id).email == stored
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects an email with a non-breaking space inside it", %{
      conn: conn,
      school: school,
      user: user,
      student: student
    } do
      stored = Users.get_user!(user.id).email

      conn =
        lms_update(conn, student.id, details_params(school, %{"email" => "ra vi@x.org"}))

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_email"
      assert response["error"]["fields"] == ["email"]
      assert Users.get_user!(user.id).email == stored
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects a contact phone or pincode that starts with zero", %{
      conn: conn,
      school: school,
      student: student
    } do
      for {field, value, code} <- [
            {"mother_phone", "0123456789", "invalid_phone"},
            {"pincode", "012345", "invalid_pincode"}
          ] do
        conn = lms_update(recycle(conn), student.id, details_params(school, %{field => value}))

        response = json_response(conn, 422)
        assert response["error"]["code"] == code
        assert response["error"]["fields"] == [field]
      end

      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end

    test "rejects a pincode that is not six digits, before any write", %{
      conn: conn,
      school: school,
      user: user,
      student: student
    } do
      stored = Users.get_user!(user.id).pincode

      conn = lms_update(conn, student.id, details_params(school, %{"pincode" => "30200"}))

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_pincode"
      assert Users.get_user!(user.id).pincode == stored
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0
    end
  end

  describe "PATCH /api/lms/students/:student_id/update-with-enrollments (NVS #645 fields)" do
    test "accepts active g10_boards codes and Others, and rejects aliases, full names, unknown, and inactive boards",
         %{conn: conn} do
      for mode <- ["phone", "approved"] do
        :ok = LmsStudentRegistrationMode.put_test_active_mode(mode)
        on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

        school = insert_school!(%{code: "JNV_#{mode}", udise_code: "12345678901"})
        grade = insert_grade!(11)
        batch = insert_nvs_batch!(11, "engineering")

        {_user, student} =
          insert_enrolled_student!(school, grade, batch, %{
            student_id: "20281234#{if mode == "phone", do: "5671", else: "5672"}",
            apaar_id: nil,
            g10_board: nil,
            g10_roll_no: "12345678"
          })

        base_params = %{
          "registration_mode" => mode,
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01"
        }

        for {submitted, stored} <- [
              {"CBSE", "CBSE"},
              {" PSEB ", "PSEB"},
              {"BSE Odisha", "BSE Odisha"},
              {"Punjab Open School", "Punjab Open School"},
              {"Others", nil}
            ] do
          conn =
            lms_update(recycle(conn), student.id, Map.put(base_params, "g10_board", submitted))

          assert json_response(conn, 200)["status"] == "updated"
          assert Repo.get!(Student, student.id).g10_board == stored
        end

        for bad_board <- [
              "ICSE",
              "Central Board of Secondary Education",
              "Made Up Board",
              "",
              nil
            ] do
          conn =
            lms_update(recycle(conn), student.id, Map.put(base_params, "g10_board", bad_board))

          response = json_response(conn, 422)
          assert response["error"]["code"] == "invalid_g10_board"
          assert response["error"]["message"] == "Grade 10 Board must be one of the listed boards"
          assert response["error"]["fields"] == ["g10_board"]
        end

        from(b in G10Board, where: b.code == "PSEB")
        |> Repo.update_all(set: [is_active: false])

        conn = lms_update(recycle(conn), student.id, Map.put(base_params, "g10_board", "PSEB"))
        response = json_response(conn, 422)
        assert response["error"]["code"] == "invalid_g10_board"
        assert response["error"]["message"] == "Grade 10 Board must be one of the listed boards"
        assert response["error"]["fields"] == ["g10_board"]

        from(b in G10Board, where: b.code == "PSEB")
        |> Repo.update_all(set: [is_active: true])
      end
    end

    test "applies non-CBSE roll number rule to listed non-CBSE boards on update", %{conn: conn} do
      use_test_registration_mode!("approved")

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          g10_board: "CBSE",
          g10_roll_no: "01234567"
        })

      conn =
        lms_update(conn, student.id, %{
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "g10_board" => "PSEB"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_g10_roll_for_board"
      assert response["error"]["fields"] == ["g10_board"]
    end

    test "validates, canonicalizes, stores, and audits Grade 10 Maths and Science percentages", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          percentage_in_grade_10_math: nil,
          percentage_in_grade_10_science: nil
        })

      base_params = %{
        "registration_mode" => "phone",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      conn =
        lms_update(
          conn,
          student.id,
          Map.merge(base_params, %{
            "percentage_in_grade_10_math" => "085",
            "percentage_in_grade_10_science" => 100
          })
        )

      response = json_response(conn, 200)

      assert response["changed_fields"] == [
               "percentage_in_grade_10_math",
               "percentage_in_grade_10_science"
             ]

      updated = Repo.get!(Student, student.id)
      assert updated.percentage_in_grade_10_math == "85"
      assert updated.percentage_in_grade_10_science == "100"

      changed_values = only_audit_changed_values()
      assert changed_values["percentage_in_grade_10_math"] == %{"old" => nil, "new" => "85"}
      assert changed_values["percentage_in_grade_10_science"] == %{"old" => nil, "new" => "100"}

      # Sending canonical equivalent produces no new audit row
      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.put(base_params, "percentage_in_grade_10_math", 85)
        )

      response = json_response(conn, 200)
      assert response["changed_fields"] == []
      assert response["audit_id"] == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 1

      # Boundary 0 and plain string "85"
      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.merge(base_params, %{
            "percentage_in_grade_10_math" => 0,
            "percentage_in_grade_10_science" => "85"
          })
        )

      assert json_response(conn, 200)["status"] == "updated"
      updated = Repo.get!(Student, student.id)
      assert updated.percentage_in_grade_10_math == "0"
      assert updated.percentage_in_grade_10_science == "85"

      # Reject invalid values for both fields, including blank and nil
      for {field, subject} <- [
            {"percentage_in_grade_10_math", "Maths"},
            {"percentage_in_grade_10_science", "Science"}
          ],
          bad <- ["100.5", "85.0", "-1", "101", "abc", "", nil, "8 5", "+85", -1, 101] do
        conn = lms_update(recycle(conn), student.id, Map.put(base_params, field, bad))
        response = json_response(conn, 422)

        assert response["error"]["message"] ==
                 "Grade 10 % in #{subject} must be a whole number from 0 to 100"

        assert response["error"]["fields"] == [field]
      end
    end

    test "accepts Grade 10 % for JNV NVS (program 64) and refuses it as unsupported for non-NVS programs",
         %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      nvs_batch = insert_nvs_batch!(11, "engineering")
      centre_batch = insert_program_batch!(7, 11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, nvs_batch, %{
          percentage_in_grade_10_math: nil,
          percentage_in_grade_10_science: nil
        })

      insert_active_centre!(school, 7)
      insert_enrollment!(user.id, centre_batch.id, "batch")
      ensure_group_user!(user.id, "batch", centre_batch.id)

      # Non-NVS program refuses both fields with the same unsupported_fields error as main
      conn =
        lms_update(conn, student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 7,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "percentage_in_grade_10_math" => "88",
          "percentage_in_grade_10_science" => "91"
        })

      response = json_response(conn, 422)
      assert response["error"]["code"] == "unsupported_fields"
      assert response["error"]["message"] == "Unsupported fields cannot be updated"

      assert response["error"]["fields"] == [
               "percentage_in_grade_10_math",
               "percentage_in_grade_10_science"
             ]

      assert Repo.get!(Student, student.id).percentage_in_grade_10_math == nil
      assert Repo.get!(Student, student.id).percentage_in_grade_10_science == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0

      # JNV NVS program accepts both fields
      conn =
        lms_update(recycle(conn), student.id, %{
          "registration_mode" => "phone",
          "actor" => actor(),
          "school" => %{"code" => school.code, "udise_code" => school.udise_code},
          "program_id" => 64,
          "academic_year" => "2026-2027",
          "start_date" => "2026-07-01",
          "percentage_in_grade_10_math" => "88",
          "percentage_in_grade_10_science" => "91"
        })

      assert json_response(conn, 200)["changed_fields"] == [
               "percentage_in_grade_10_math",
               "percentage_in_grade_10_science"
             ]

      updated = Repo.get!(Student, student.id)
      assert updated.percentage_in_grade_10_math == "88"
      assert updated.percentage_in_grade_10_science == "91"
    end

    test "handles CWSN answered for the first time when stored physically_handicapped is NULL", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")
      insert_active_centre!(school, batch.program_id)

      enroll_cwsn_student = fn student_id, category ->
        {user, student} =
          Dbservice.UsersFixtures.student_fixture(%{
            student_id: student_id,
            status: "enrolled",
            apaar_id: nil,
            g10_board: nil,
            g10_roll_no: nil,
            physically_handicapped: nil,
            category: category,
            stream: "engineering",
            grade_id: grade.id,
            g12_graduating_year: 2028
          })

        insert_enrollment!(user.id, school.id, "school")
        insert_enrollment!(user.id, grade.id, "grade")
        insert_enrollment!(user.id, batch.id, "batch")
        ensure_group_user!(user.id, "school", school.id)
        ensure_group_user!(user.id, "grade", grade.id)
        ensure_group_user!(user.id, "batch", batch.id)
        student
      end

      base_params = %{
        "registration_mode" => "phone",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      # 1. category SC + {false, "SC"} -> saved
      s1 = enroll_cwsn_student.("202800000001", "SC")

      conn =
        lms_update(
          conn,
          s1.id,
          Map.merge(base_params, %{"physically_handicapped" => false, "category" => "SC"})
        )

      assert json_response(conn, 200)["status"] == "updated"
      s1 = Repo.get!(Student, s1.id)
      assert s1.physically_handicapped == false
      assert s1.category == "SC"

      # 2. category SC + {true, "PWD-SC"} -> saved
      s2 = enroll_cwsn_student.("202800000002", "SC")

      conn =
        lms_update(
          recycle(conn),
          s2.id,
          Map.merge(base_params, %{"physically_handicapped" => true, "category" => "PWD-SC"})
        )

      assert json_response(conn, 200)["status"] == "updated"
      s2 = Repo.get!(Student, s2.id)
      assert s2.physically_handicapped == true
      assert s2.category == "PWD-SC"

      # 3a. stored category PWD-SC + {true, "PWD-SC"} -> saved
      s3 = enroll_cwsn_student.("202800000003", "PWD-SC")

      conn =
        lms_update(
          recycle(conn),
          s3.id,
          Map.merge(base_params, %{"physically_handicapped" => true, "category" => "PWD-SC"})
        )

      assert json_response(conn, 200)["status"] == "updated"
      s3 = Repo.get!(Student, s3.id)
      assert s3.physically_handicapped == true
      assert s3.category == "PWD-SC"

      # 3b. stored category PWD-SC + {false, "SC"} -> saved
      s4 = enroll_cwsn_student.("202800000004", "PWD-SC")

      conn =
        lms_update(
          recycle(conn),
          s4.id,
          Map.merge(base_params, %{"physically_handicapped" => false, "category" => "SC"})
        )

      assert json_response(conn, 200)["status"] == "updated"
      s4 = Repo.get!(Student, s4.id)
      assert s4.physically_handicapped == false
      assert s4.category == "SC"

      # 4. mismatched pair (true + SC) -> 422 invalid_category_pair
      s5 = enroll_cwsn_student.("202800000005", "SC")

      conn =
        lms_update(
          recycle(conn),
          s5.id,
          Map.merge(base_params, %{"physically_handicapped" => true, "category" => "SC"})
        )

      response = json_response(conn, 422)
      assert response["error"]["code"] == "invalid_category_pair"
      assert Repo.get!(Student, s5.id).physically_handicapped == nil

      # 5. unrelated field only (g10_board) -> saved, CWSN stays NULL
      conn =
        lms_update(
          recycle(conn),
          s5.id,
          Map.put(base_params, "g10_board", "CBSE")
        )

      assert json_response(conn, 200)["status"] == "updated"
      s5 = Repo.get!(Student, s5.id)
      assert s5.g10_board == "CBSE"
      assert s5.physically_handicapped == nil
    end

    test "keeps production-LMS-shaped phone-mode update requests working unchanged", %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          g10_board: nil,
          g10_roll_no: nil
        })

      base_params = %{
        "registration_mode" => "phone",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      conn =
        lms_update(
          conn,
          student.id,
          Map.merge(base_params, %{"first_name" => "Meera", "g10_board" => "CBSE"})
        )

      assert json_response(conn, 200)["changed_fields"] == ["first_name", "g10_board"]
      assert Repo.get!(Student, student.id).g10_board == "CBSE"

      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.put(base_params, "g10_board", "Others")
        )

      assert json_response(conn, 200)["changed_fields"] == ["g10_board"]
      assert Repo.get!(Student, student.id).g10_board == nil
    end

    test "keeps production-LMS-shaped phone-mode update requests working for a phone-registered cohort student",
         %{conn: conn} do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          student_id: "9456591269",
          g10_board: "CBSE",
          g10_roll_no: nil,
          pen_number: nil,
          percentage_in_grade_10_math: nil,
          percentage_in_grade_10_science: nil
        })

      {:ok, user} = Users.update_user(user, %{phone: "9456591269", first_name: "Asha"})
      enable_students = insert_auth_group!("EnableStudents")
      ensure_group_user!(user.id, "auth_group", enable_students.id)
      insert_enrollment!(user.id, enable_students.id, "auth_group")

      base_params = %{
        "registration_mode" => "phone",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      # Production-shaped payload: change g10_board CBSE -> Others plus one ordinary profile field
      conn =
        lms_update(
          conn,
          student.id,
          Map.merge(base_params, %{"first_name" => "Meera", "g10_board" => "Others"})
        )

      response = json_response(conn, 200)
      assert response["status"] == "updated"
      assert response["student_pk_id"] == student.id
      assert response["changed_fields"] == ["first_name", "g10_board"]
      assert is_integer(response["audit_id"])

      updated_user = Users.get_user!(user.id)
      updated_student = Repo.get!(Student, student.id)
      assert updated_user.first_name == "Meera"
      assert updated_user.phone == "9456591269"
      assert updated_student.student_id == "9456591269"
      assert updated_student.g10_board == nil
      assert updated_student.percentage_in_grade_10_math == nil
      assert updated_student.percentage_in_grade_10_science == nil

      audit = Repo.get!(Dbservice.LmsStudentWriteAudit, response["audit_id"])
      assert audit.action == "student_update"
      assert audit.school_code == school.code
      assert audit.school_udise_code == school.udise_code
      assert audit.program_id == 64

      assert audit.affected_identifiers == %{
               "student_pk_id" => student.id,
               "user_id" => user.id,
               "student_id" => "9456591269",
               "pen_number" => nil,
               "apaar_id" => student.apaar_id,
               "g10_roll_no" => nil
             }

      assert audit.changed_values == %{
               "first_name" => %{"old" => "Asha", "new" => "Meera"},
               "g10_board" => %{"old" => "CBSE", "new" => nil}
             }

      # Switch back Others (nil) -> CBSE with another ordinary profile field
      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.merge(base_params, %{"father_name" => "Suresh", "g10_board" => "CBSE"})
        )

      second_response = json_response(conn, 200)
      assert second_response["status"] == "updated"
      assert second_response["student_pk_id"] == student.id
      assert second_response["changed_fields"] == ["father_name", "g10_board"]
      assert is_integer(second_response["audit_id"])

      updated_student = Repo.get!(Student, student.id)
      assert updated_student.father_name == "Suresh"
      assert updated_student.g10_board == "CBSE"
      assert updated_student.student_id == "9456591269"

      second_audit = Repo.get!(Dbservice.LmsStudentWriteAudit, second_response["audit_id"])

      assert second_audit.changed_values == %{
               "father_name" => %{"old" => student.father_name, "new" => "Suresh"},
               "g10_board" => %{"old" => nil, "new" => "CBSE"}
             }
    end

    test "enforces 255-character cap and whitespace-as-blank on annual_family_income", %{
      conn: conn
    } do
      :ok = LmsStudentRegistrationMode.put_test_active_mode("phone")
      on_exit(fn -> LmsStudentRegistrationMode.put_test_active_mode(nil) end)

      school = insert_school!()
      grade = insert_grade!(11)
      batch = insert_nvs_batch!(11, "engineering")

      {_user, student} =
        insert_enrolled_student!(school, grade, batch, %{
          annual_family_income: nil
        })

      base_params = %{
        "registration_mode" => "phone",
        "actor" => actor(),
        "school" => %{"code" => school.code, "udise_code" => school.udise_code},
        "program_id" => 64,
        "academic_year" => "2026-2027",
        "start_date" => "2026-07-01"
      }

      # Whitespace-only when stored value is NULL is a no-op with no audit row
      conn =
        lms_update(
          conn,
          student.id,
          Map.put(base_params, "annual_family_income", "   ")
        )

      response = json_response(conn, 200)
      assert response["changed_fields"] == []
      assert response["audit_id"] == nil
      assert Repo.get!(Student, student.id).annual_family_income == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0

      # 256 characters refused with 422 field_too_long
      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.put(base_params, "annual_family_income", String.duplicate("a", 256))
        )

      response = json_response(conn, 422)
      assert response["error"]["code"] == "field_too_long"

      assert response["error"]["message"] ==
               "Annual Family Income must be 255 characters or fewer"

      assert response["error"]["fields"] == ["annual_family_income"]
      assert Repo.get!(Student, student.id).annual_family_income == nil
      assert Repo.aggregate(Dbservice.LmsStudentWriteAudit, :count, :id) == 0

      # 255 characters accepted
      max_value = String.duplicate("a", 255)

      conn =
        lms_update(
          recycle(conn),
          student.id,
          Map.put(base_params, "annual_family_income", max_value)
        )

      assert json_response(conn, 200)["changed_fields"] == ["annual_family_income"]
      assert Repo.get!(Student, student.id).annual_family_income == max_value
    end
  end

  defp lms_update(conn, student_id, params) do
    patch(
      conn,
      "/api/lms/students/#{student_id}/update-with-enrollments",
      Map.merge(
        %{
          "registration_mode" => "approved",
          "registration_mode_version" => "1"
        },
        params
      )
    )
  end

  defp actor do
    %{
      "user_id" => 501,
      "email" => "pm@example.org",
      "login_type" => "google",
      "role" => "program_manager"
    }
  end

  defp insert_enrolled_student!(school, grade, batch, attrs \\ %{}) do
    insert_active_centre!(school, batch.program_id)

    {user, student} =
      %{
        student_id: "202812345678",
        status: "enrolled",
        apaar_id: "123456789012",
        g10_board: "CENTRAL BOARD OF SECONDARY EDUCATION",
        g10_roll_no: "12345678",
        category: "Gen",
        stream: "engineering",
        grade_id: grade.id,
        g12_graduating_year: 2028
      }
      |> Map.merge(attrs)
      |> Dbservice.UsersFixtures.student_fixture()

    insert_enrollment!(user.id, school.id, "school")
    insert_enrollment!(user.id, grade.id, "grade")
    insert_enrollment!(user.id, batch.id, "batch")
    ensure_group_user!(user.id, "school", school.id)
    ensure_group_user!(user.id, "grade", grade.id)
    ensure_group_user!(user.id, "batch", batch.id)
    {user, student}
  end

  defp insert_auth_group!(name) do
    auth_group = Repo.insert!(%Dbservice.Groups.AuthGroup{name: name})
    ensure_group!("auth_group", auth_group.id)
    auth_group
  end

  defp insert_active_centre!(school, program_id) do
    Ecto.Adapters.SQL.query!(
      Repo,
      "INSERT INTO centres (name, school_id, program_id, is_active) VALUES ($1, $2, $3, true)",
      ["#{school.name} Centre", school.id, program_id]
    )
  end

  defp insert_school!(attrs \\ %{}) do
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
        program_ids: []
      }
      |> Map.merge(attrs)
      |> then(&struct(School, &1))
      |> Repo.insert!()

    Repo.insert!(%Group{type: "school", child_id: school.id})
    school
  end

  defp insert_grade!(number) do
    grade = Repo.get_by(Grade, number: number) || Repo.insert!(%Grade{number: number})
    ensure_group!("grade", grade.id)
    grade
  end

  defp insert_nvs_batch!(grade, stream) do
    product = Dbservice.ProductsFixtures.product_fixture(%{code: "TP-Async"})

    Repo.get(Dbservice.Programs.Program, 64) ||
      Repo.insert!(%Dbservice.Programs.Program{
        id: 64,
        name: "JNV NVS",
        product_id: product.id,
        target_outreach: 100,
        donor: "NVS",
        state: "India",
        model: "Lakshya",
        is_current: true
      })

    {:ok, batch} =
      Dbservice.Batches.create_batch_from_import(%{
        "name" => "NVS #{grade} #{stream}",
        "batch_id" => "EnableStudents_TP_#{if grade == 11, do: 2028, else: 2027}_#{stream}",
        "program_id" => 64,
        "metadata" => %{"grade" => grade, "stream" => stream}
      })

    ensure_group!("batch", batch.id)
    batch
  end

  defp insert_program_batch!(program_id, grade, stream) do
    product = Dbservice.ProductsFixtures.product_fixture(%{code: "PROGRAM-#{program_id}"})

    Repo.get(Dbservice.Programs.Program, program_id) ||
      Repo.insert!(%Dbservice.Programs.Program{
        id: program_id,
        name: "Program #{program_id}",
        product_id: product.id,
        target_outreach: 100,
        donor: "Test",
        state: "India",
        model: "Test",
        is_current: true
      })

    {:ok, batch} =
      Dbservice.Batches.create_batch_from_import(%{
        "name" => "Program #{program_id} #{grade} #{stream}",
        "batch_id" => "PROGRAM_#{program_id}_#{grade}_#{stream}",
        "program_id" => program_id,
        "metadata" => %{"grade" => grade, "stream" => stream}
      })

    ensure_group!("batch", batch.id)
    batch
  end

  defp insert_enrollment!(user_id, group_id, group_type) do
    Repo.insert!(%EnrollmentRecord{
      user_id: user_id,
      group_id: group_id,
      group_type: group_type,
      academic_year: "2026-2027",
      start_date: ~D[2026-06-01],
      is_current: true
    })
  end

  defp ensure_group_user!(user_id, type, child_id) do
    group = ensure_group!(type, child_id)
    Repo.insert!(%Dbservice.Groups.GroupUser{user_id: user_id, group_id: group.id})
  end

  defp ensure_group!(type, child_id) do
    Repo.get_by(Group, type: type, child_id: child_id) ||
      Repo.insert!(%Group{type: type, child_id: child_id})
  end

  defp ensure_dropout_status! do
    status =
      Repo.get_by(Status, title: :dropout) ||
        Repo.insert!(%Status{title: :dropout})

    ensure_group!("status", status.id)
    status
  end

  defp current_enrollment(user_id, group_type) do
    Repo.one!(
      from(e in EnrollmentRecord,
        where: e.user_id == ^user_id and e.group_type == ^group_type and e.is_current == true
      )
    )
  end

  defp current_program_enrollment(user_id, program_id) do
    Repo.one!(
      from(e in EnrollmentRecord,
        join: b in Dbservice.Batches.Batch,
        on: b.id == e.group_id,
        where:
          e.user_id == ^user_id and e.group_type == "batch" and e.is_current == true and
            b.program_id == ^program_id
      )
    )
  end

  defp current_program_enrollment_or_nil(user_id, program_id) do
    Repo.one(
      from(e in EnrollmentRecord,
        join: b in Dbservice.Batches.Batch,
        on: b.id == e.group_id,
        where:
          e.user_id == ^user_id and e.group_type == "batch" and e.is_current == true and
            b.program_id == ^program_id
      )
    )
  end

  defp current_program_enrollment_count(user_id, program_id) do
    Repo.aggregate(
      from(e in EnrollmentRecord,
        join: b in Dbservice.Batches.Batch,
        on: b.id == e.group_id,
        where:
          e.user_id == ^user_id and e.group_type == "batch" and e.is_current == true and
            b.program_id == ^program_id
      ),
      :count,
      :id
    )
  end

  defp has_group_user?(user_id, type, child_id) do
    Repo.exists?(
      from(gu in Dbservice.Groups.GroupUser,
        join: g in Group,
        on: g.id == gu.group_id,
        where: gu.user_id == ^user_id and g.type == ^type and g.child_id == ^child_id
      )
    )
  end

  defp only_audit_changed_values do
    [[changed_values]] =
      Ecto.Adapters.SQL.query!(Repo, "SELECT changed_values FROM lms_student_write_audits").rows

    changed_values
  end
end
