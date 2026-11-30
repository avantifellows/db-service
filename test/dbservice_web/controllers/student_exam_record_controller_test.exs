defmodule DbserviceWeb.StudentExamRecordControllerTest do
  use DbserviceWeb.ConnCase

  import Dbservice.UsersFixtures

  alias Dbservice.LmsStudentDocuments
  alias Dbservice.StudentExamRecordHistory

  setup %{conn: conn} do
    {_user, student} = student_fixture()
    {:ok, exam} = Dbservice.Exams.create_exam(%{name: "JEE Main #{System.unique_integer()}"})

    {:ok, conn: put_req_header(conn, "accept", "application/json"), student: student, exam: exam}
  end

  describe "create" do
    test "stores and returns the password ciphertext, never plaintext", %{
      conn: conn,
      student: student,
      exam: exam
    } do
      ciphertext = "AQICAHhEeGFtcGxlLWttcy1jaXBoZXJ0ZXh0Lw+="

      conn =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: exam.id,
          application_number: "APP-#{System.unique_integer([:positive])}",
          application_password: nil,
          application_password_ciphertext: ciphertext
        })

      assert %{
               "application_password" => nil,
               "application_password_ciphertext" => ^ciphertext
             } = json_response(conn, 201)
    end

    test "stores the sittings applied for", %{conn: conn, student: student, exam: exam} do
      conn =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: exam.id,
          application_number: "APP-#{System.unique_integer([:positive])}",
          sessions_applied: [2, 1]
        })

      assert %{"sessions_applied" => [1, 2]} = json_response(conn, 201)
    end

    test "answers 422 when the application number is missing", %{
      conn: conn,
      student: student,
      exam: exam
    } do
      # The create doubles as an upsert keyed on the application number, so a
      # missing one used to raise out of the lookup instead of being validated.
      conn =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: exam.id,
          application_password: "pw"
        })

      assert %{"errors" => %{"application_number" => _}} = json_response(conn, 422)
    end

    test "updates the existing record for a repeated application number", %{
      conn: conn,
      student: student,
      exam: exam
    } do
      number = "APP-#{System.unique_integer([:positive])}"
      attrs = %{student_id: student.id, exam_id: exam.id, application_number: number}

      created = json_response(post(conn, ~p"/api/student-exam-record", attrs), 201)

      updated =
        json_response(
          post(conn, ~p"/api/student-exam-record", Map.put(attrs, :sessions_applied, [1])),
          200
        )

      assert created["id"] == updated["id"]
      assert updated["sessions_applied"] == [1]
    end
  end

  describe "history params and student_id protection" do
    test "threads history_source and history_actor_email on create, upsert, patch, and delete", %{
      conn: conn,
      student: student,
      exam: exam
    } do
      number = "APP-HIST-#{System.unique_integer([:positive])}"

      # 1. Create via POST
      created =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: exam.id,
          application_number: number,
          sessions_applied: [1, 2],
          history_source: "exams_tab",
          history_actor_email: "creator@avantifellows.org"
        })
        |> json_response(201)

      record_id = created["id"]

      # 2. Upsert-update via POST
      post(conn, ~p"/api/student-exam-record", %{
        student_id: student.id,
        exam_id: exam.id,
        application_number: number,
        exam_year: 2027,
        history_source: "bl_jee_form",
        history_actor_email: "mentor@avantifellows.org"
      })
      |> json_response(200)

      # 3. Update via PATCH
      patch(conn, ~p"/api/student-exam-record/#{record_id}", %{
        exam_phone: "9876543210",
        history_source: "exams_tab",
        history_actor_email: "editor@avantifellows.org"
      })
      |> json_response(200)

      # 4. Delete via DELETE (params passed in query string)
      delete_conn =
        delete(
          conn,
          ~p"/api/student-exam-record/#{record_id}?history_source=exams_tab&history_actor_email=deleter@avantifellows.org"
        )

      assert response(delete_conn, 204)

      history = StudentExamRecordHistory.list_for_record(record_id)
      assert Enum.map(history, & &1.action) == ["created", "updated", "updated", "deleted"]

      assert [
               %{source: "exams_tab", actor_email: "creator@avantifellows.org"},
               %{
                 source: "bl_jee_form",
                 actor_email: "mentor@avantifellows.org",
                 changes: %{"exam_year" => [nil, 2027]}
               },
               %{
                 source: "exams_tab",
                 actor_email: "editor@avantifellows.org",
                 changes: %{"exam_phone" => [nil, "9876543210"]}
               },
               %{source: "exams_tab", actor_email: "deleter@avantifellows.org"}
             ] = history
    end

    test "returns 422 when changing student_id while live acknowledgements exist", %{
      conn: conn,
      student: student,
      exam: exam
    } do
      {_user, other_student} = student_fixture(%{student_id: "other-ctrl-student"})

      created =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: exam.id,
          application_number: "APP-LOCK-#{System.unique_integer([:positive])}",
          sessions_applied: [1]
        })
        |> json_response(201)

      {:ok, _doc} =
        LmsStudentDocuments.create_lms_student_document(%{
          student_id: student.id,
          document_type: "exam_acknowledgement",
          pages: [
            %{
              "s3_key" => "students/1/exam_acknowledgement/p1.pdf",
              "page_number" => 1,
              "mime_type" => "application/pdf",
              "byte_size" => 10_000
            }
          ],
          uploaded_by: "teacher@avantifellows.org",
          student_exam_record_id: created["id"],
          exam_session: 1
        })

      resp =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          student_id: other_student.id
        })
        |> json_response(422)

      assert %{"errors" => %{"student_id" => [msg]}} = resp
      assert msg =~ "active exam acknowledgements"
    end

    test "redacts password ciphertext across real Exams-tab create and update payloads", %{
      conn: conn,
      student: student,
      exam: exam
    } do
      cipher1 = "AQICAHhGaXJzdEV4YW1zVGFiQ2lwaGVydGV4dDE="
      cipher2 = "AQICAHhTZWNvbmRFeGFtc1RhYkNpcGhlcnRleHQy"
      number = "APP-PW-#{System.unique_integer([:positive])}"

      # 1. Create the way af_lms does: application_password: nil + ciphertext.
      created =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: exam.id,
          application_number: number,
          application_password: nil,
          application_password_ciphertext: cipher1,
          history_source: "exams_tab",
          history_actor_email: "teacher@avantifellows.org"
        })
        |> json_response(201)

      record_id = created["id"]

      # 2. First update echoing the same ciphertext while editing exam_phone.
      patch(conn, ~p"/api/student-exam-record/#{record_id}", %{
        exam_phone: "9876543210",
        application_password: nil,
        application_password_ciphertext: cipher1,
        history_source: "exams_tab",
        history_actor_email: "teacher@avantifellows.org"
      })
      |> json_response(200)

      # 3. Second update rotating to a different ciphertext.
      patch(conn, ~p"/api/student-exam-record/#{record_id}", %{
        application_password: nil,
        application_password_ciphertext: cipher2,
        history_source: "exams_tab",
        history_actor_email: "teacher@avantifellows.org"
      })
      |> json_response(200)

      history = StudentExamRecordHistory.list_for_record(record_id)
      assert Enum.map(history, & &1.action) == ["created", "updated", "updated"]

      [created_entry, phone_entry, rotated_entry] = history

      assert created_entry.changes["application_password"] == "changed"
      assert phone_entry.changes == %{"exam_phone" => [nil, "9876543210"]}
      assert rotated_entry.changes == %{"application_password" => "changed"}

      serialized = Jason.encode!(Enum.map(history, & &1.changes))
      refute String.contains?(serialized, cipher1)
      refute String.contains?(serialized, cipher2)
      refute String.contains?(serialized, "application_password_ciphertext")
    end
  end
end
