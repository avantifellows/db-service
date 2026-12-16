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

  defp post_record(%{conn: conn, student: student, exam: exam}, attrs, status) do
    payload = Map.merge(%{student_id: student.id, exam_id: exam.id}, attrs)
    conn |> post(~p"/api/student-exam-record", payload) |> json_response(status)
  end

  describe "create" do
    test "stores and returns the password ciphertext, never plaintext", ctx do
      ciphertext = "AQICAHhEeGFtcGxlLWttcy1jaXBoZXJ0ZXh0Lw+="

      assert %{
               "application_password" => nil,
               "application_password_ciphertext" => ^ciphertext
             } =
               post_record(
                 ctx,
                 %{
                   application_number: "APP-#{System.unique_integer([:positive])}",
                   application_password: nil,
                   application_password_ciphertext: ciphertext
                 },
                 201
               )
    end

    test "stores the sittings applied for", ctx do
      assert %{"sessions_applied" => [1, 2]} =
               post_record(
                 ctx,
                 %{
                   application_number: "APP-#{System.unique_integer([:positive])}",
                   sessions_applied: [2, 1]
                 },
                 201
               )
    end

    test "answers 422 when the application number is missing", ctx do
      # The create doubles as an upsert keyed on the application number, so a
      # missing one used to raise out of the lookup instead of being validated.
      assert %{"errors" => %{"application_number" => _}} =
               post_record(ctx, %{application_password: "pw"}, 422)
    end

    test "updates the existing record for a repeated application number", ctx do
      number = "APP-#{System.unique_integer([:positive])}"
      created = post_record(ctx, %{application_number: number}, 201)
      updated = post_record(ctx, %{application_number: number, sessions_applied: [1]}, 200)

      assert created["id"] == updated["id"]
      assert updated["sessions_applied"] == [1]
    end
  end

  describe "create matching an existing application number" do
    test "matches it trimmed and case-insensitively, and stores it trimmed",
         %{conn: conn, student: student} = ctx do
      created = post_record(ctx, %{application_number: "CASE999"}, 201)

      updated =
        post_record(ctx, %{application_number: " case999 ", exam_roll_no: "R1"}, 200)

      assert updated["id"] == created["id"]
      assert updated["application_number"] == "case999"
      assert updated["exam_roll_no"] == "R1"

      assert [_only] =
               conn
               |> get(~p"/api/student-exam-record?#{[student_id: student.id]}")
               |> json_response(200)
    end

    test "updates the oldest when two records share the number",
         %{student: student, exam: exam} = ctx do
      attrs = %{student_id: student.id, exam_id: exam.id, application_number: "DUP-1"}
      {:ok, oldest} = Dbservice.StudentExamRecords.create_student_exam_record(attrs)
      {:ok, _newer} = Dbservice.StudentExamRecords.create_student_exam_record(attrs)

      updated = post_record(ctx, %{application_number: "DUP-1", sessions_applied: [2]}, 200)

      assert updated["id"] == oldest.id
      assert updated["sessions_applied"] == [2]
    end

    test "answers 422 for an application number longer than 255 characters", ctx do
      assert %{"errors" => %{"application_number" => ["should be at most 255 character(s)"]}} =
               post_record(ctx, %{application_number: String.duplicate("A", 256)}, 422)
    end
  end

  describe "history params and student_id protection" do
    test "threads history_source and history_actor_email on create, upsert, patch, and delete",
         %{conn: conn} = ctx do
      number = "APP-HIST-#{System.unique_integer([:positive])}"

      # 1. Create via POST
      created =
        post_record(
          ctx,
          %{
            application_number: number,
            sessions_applied: [1, 2],
            history_source: "exams_tab",
            history_actor_email: "creator@avantifellows.org"
          },
          201
        )

      record_id = created["id"]

      # 2. Upsert-update via POST
      post_record(
        ctx,
        %{
          application_number: number,
          exam_year: 2027,
          history_source: "bl_jee_form",
          history_actor_email: "mentor@avantifellows.org"
        },
        200
      )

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

    test "returns 422 when changing student_id while live acknowledgements exist",
         %{conn: conn, student: student} = ctx do
      {_user, other_student} = student_fixture(%{student_id: "other-ctrl-student"})

      created =
        post_record(
          ctx,
          %{
            application_number: "APP-LOCK-#{System.unique_integer([:positive])}",
            sessions_applied: [1]
          },
          201
        )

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

    test "redacts password ciphertext across real Exams-tab create and update payloads",
         %{conn: conn} = ctx do
      cipher1 = "AQICAHhGaXJzdEV4YW1zVGFiQ2lwaGVydGV4dDE="
      cipher2 = "AQICAHhTZWNvbmRFeGFtc1RhYkNpcGhlcnRleHQy"
      number = "APP-PW-#{System.unique_integer([:positive])}"

      # 1. Create the way af_lms does: application_password: nil + ciphertext.
      created =
        post_record(
          ctx,
          %{
            application_number: number,
            application_password: nil,
            application_password_ciphertext: cipher1,
            history_source: "exams_tab",
            history_actor_email: "teacher@avantifellows.org"
          },
          201
        )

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

  describe "application status" do
    @page %{
      "s3_key" => "students/1/exam_acknowledgement/p1.pdf",
      "page_number" => 1,
      "mime_type" => "application/pdf",
      "byte_size" => 10_000
    }

    defp upload_ack(student, record_id, session) do
      {:ok, doc} =
        LmsStudentDocuments.create_lms_student_document(%{
          student_id: student.id,
          document_type: "exam_acknowledgement",
          pages: [@page],
          uploaded_by: "teacher@avantifellows.org",
          student_exam_record_id: record_id,
          exam_session: session
        })

      doc
    end

    defp list_records(conn, query) do
      conn |> get(~p"/api/student-exam-record?#{query}") |> json_response(200)
    end

    test "renders the status fields, applied by default", %{conn: conn} = ctx do
      created =
        post_record(ctx, %{application_number: "APP-#{System.unique_integer([:positive])}"}, 201)

      assert %{
               "application_status" => "applied",
               "not_applied_reason" => nil,
               "session_not_applied" => nil
             } = created

      assert get(conn, ~p"/api/student-exam-record/#{created["id"]}") |> json_response(200) ==
               created
    end

    test "still answers 422 for an applied record without an application number",
         %{conn: conn, student: student} = ctx do
      # What the gsheets-to-db flow relies on for a row with a blank number.
      for payload <- [
            %{},
            %{application_number: ""},
            %{application_status: "applied"},
            %{application_status: "applied", application_number: "  "}
          ] do
        assert %{"errors" => %{"application_number" => ["can't be blank"]}} =
                 post_record(ctx, payload, 422)
      end

      assert list_records(conn, student_id: student.id) == []
    end

    test "creates a not-applied record without a number, then updates it in place",
         %{conn: conn, student: student, exam: exam} = ctx do
      attrs = %{
        exam_year: 2027,
        application_status: "not_applied",
        history_source: "nvs_exam_data",
        history_actor_email: "principal@avantifellows.org"
      }

      create_conn =
        post(
          conn,
          ~p"/api/student-exam-record",
          Map.merge(%{student_id: student.id, exam_id: exam.id}, attrs)
        )

      created = json_response(create_conn, 201)

      assert [location] = get_resp_header(create_conn, "location")
      assert location == "/api/student-exam-record/#{created["id"]}"

      assert %{
               "application_status" => "not_applied",
               "application_number" => nil,
               "not_applied_reason" => nil,
               "sessions_applied" => nil,
               "exam_year" => 2027
             } = created

      # Not applied saves on click; the reason follows as it is typed.
      updated = post_record(ctx, Map.put(attrs, :not_applied_reason, "  Fee not paid "), 200)

      assert updated["id"] == created["id"]
      assert updated["not_applied_reason"] == "Fee not paid"

      # However often it is saved, the student has the one row. A save that
      # leaves the reason out leaves the reason as it is, like any other field.
      for _ <- 1..3 do
        assert %{"not_applied_reason" => "Fee not paid"} = post_record(ctx, attrs, 200)
      end

      # A blank reason is how it is cleared.
      assert %{"not_applied_reason" => nil} =
               post_record(ctx, Map.put(attrs, :not_applied_reason, ""), 200)

      assert [%{"id" => id}] = list_records(conn, student_id: student.id, exam_id: exam.id)
      assert id == created["id"]

      history = StudentExamRecordHistory.list_for_record(created["id"])

      assert [
               %{
                 action: "created",
                 source: "nvs_exam_data",
                 actor_email: "principal@avantifellows.org",
                 changes: %{"application_status" => [nil, "not_applied"]}
               },
               %{action: "updated", changes: %{"not_applied_reason" => [nil, "Fee not paid"]}},
               %{action: "updated", changes: %{"not_applied_reason" => ["Fee not paid", nil]}}
             ] = history
    end

    test "answers 422 for a not-applied record that carries a number or sessions",
         %{conn: conn, student: student} = ctx do
      base = %{application_status: "not_applied"}

      assert %{"errors" => %{"application_number" => [msg]}} =
               post_record(ctx, Map.put(base, :application_number, "A1"), 422)

      assert msg == "must be blank when application_status is not_applied"

      assert %{"errors" => %{"sessions_applied" => [^msg]}} =
               post_record(ctx, Map.put(base, :sessions_applied, [1]), 422)

      assert list_records(conn, student_id: student.id) == []
    end

    test "answers 422 for a status that is not applied or not_applied", ctx do
      for status <- ["withdrawn", "", nil] do
        assert %{"errors" => %{"application_status" => [_]}} =
                 post_record(
                   ctx,
                   %{
                     application_number: "APP-#{System.unique_integer([:positive])}",
                     application_status: status
                   },
                   422
                 )
      end
    end

    test "a not-applied POST flips the applied record for that exam and year",
         %{conn: conn, student: student} = ctx do
      applied =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "APP-#{System.unique_integer([:positive])}"
          },
          201
        )

      flipped =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_status: "not_applied",
            not_applied_reason: "Withdrew"
          },
          200
        )

      assert flipped["id"] == applied["id"]

      assert %{
               "application_status" => "not_applied",
               "application_number" => nil,
               "not_applied_reason" => "Withdrew"
             } = flipped

      assert [_only] = list_records(conn, student_id: student.id)
    end

    test "an applied POST claims the not-applied record instead of adding a second",
         %{conn: conn, student: student} = ctx do
      not_applied =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_status: "not_applied",
            not_applied_reason: "Fee not paid"
          },
          201
        )

      # No status at all, as a writer that predates it sends.
      claimed =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "APP-CLAIM-1",
            sessions_applied: [1]
          },
          200
        )

      assert claimed["id"] == not_applied["id"]

      assert %{
               "application_status" => "applied",
               "application_number" => "APP-CLAIM-1",
               "not_applied_reason" => nil,
               "sessions_applied" => [1]
             } = claimed

      assert [_only] = list_records(conn, student_id: student.id)
    end

    test "an applied POST claiming a not-applied record drops the sittings it applies for",
         %{conn: conn, student: student} = ctx do
      # NVS marked the student not applied for both JEE Mains sittings.
      not_applied =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_status: "not_applied",
            session_not_applied: %{
              "1" => %{"reason" => "Missed"},
              "2" => %{"reason" => "Boards"}
            }
          },
          201
        )

      # The Blended Learning JEE form then records Session 1, saying nothing
      # about the sittings not applied for.
      claimed =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "BLJEE123",
            sessions_applied: [1]
          },
          200
        )

      assert claimed["id"] == not_applied["id"]

      assert %{
               "application_status" => "applied",
               "application_number" => "BLJEE123",
               "sessions_applied" => [1],
               "session_not_applied" => %{"2" => %{"reason" => "Boards"}}
             } = claimed

      # Applying for the other sitting too leaves nothing not applied for.
      assert %{"sessions_applied" => [1, 2], "session_not_applied" => nil} =
               patch(conn, ~p"/api/student-exam-record/#{claimed["id"]}", %{
                 sessions_applied: [1, 2],
                 session_not_applied: nil
               })
               |> json_response(200)

      assert [_only] = list_records(conn, student_id: student.id)
    end

    test "an applied POST claiming a not-applied record clears its only sitting", ctx do
      not_applied =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_status: "not_applied",
            session_not_applied: %{"1" => %{"reason" => "Missed"}}
          },
          201
        )

      claimed =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "BLJEE123",
            sessions_applied: [1]
          },
          200
        )

      assert claimed["id"] == not_applied["id"]

      assert %{
               "application_status" => "applied",
               "sessions_applied" => [1],
               "session_not_applied" => nil
             } = claimed
    end

    test "an applied POST that sends both sides of a sitting is still refused",
         %{conn: conn, student: student} = ctx do
      not_applied =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_status: "not_applied",
            session_not_applied: %{"1" => %{"reason" => "Missed"}}
          },
          201
        )

      msg = "must not include a session that is in sessions_applied (1)"

      assert %{"errors" => %{"session_not_applied" => [^msg]}} =
               post_record(
                 ctx,
                 %{
                   exam_year: 2027,
                   application_number: "BLJEE123",
                   sessions_applied: [1],
                   session_not_applied: %{"1" => %{"reason" => "Missed"}}
                 },
                 422
               )

      assert %{"errors" => %{"session_not_applied" => [^msg]}} =
               patch(conn, ~p"/api/student-exam-record/#{not_applied["id"]}", %{
                 application_status: "applied",
                 application_number: "BLJEE123",
                 sessions_applied: [1]
               })
               |> json_response(422)

      assert [%{"application_status" => "not_applied"}] =
               list_records(conn, student_id: student.id)
    end

    test "PATCH flips applied to not applied, clears the number and retires acknowledgements",
         %{conn: conn, student: student} = ctx do
      created =
        post_record(
          ctx,
          %{
            application_number: "APP-#{System.unique_integer([:positive])}",
            sessions_applied: [1, 2]
          },
          201
        )

      s1 = upload_ack(student, created["id"], 1)
      s2 = upload_ack(student, created["id"], 2)

      flipped =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          application_status: "not_applied",
          not_applied_reason: "Withdrew",
          history_source: "nvs_exam_data",
          history_actor_email: "principal@avantifellows.org"
        })
        |> json_response(200)

      assert %{
               "id" => id,
               "application_status" => "not_applied",
               "application_number" => nil,
               "sessions_applied" => nil,
               "not_applied_reason" => "Withdrew"
             } = flipped

      assert id == created["id"]

      assert LmsStudentDocuments.list_lms_student_documents(%{
               "student_exam_record_id" => created["id"]
             }) == []

      history = StudentExamRecordHistory.list_for_record(created["id"])

      assert Enum.map(history, & &1.action) == [
               "created",
               "document_added",
               "document_added",
               "updated",
               "document_retired",
               "document_retired"
             ]

      retired = Enum.filter(history, &(&1.action == "document_retired"))
      assert Enum.sort(Enum.map(retired, & &1.document_id)) == Enum.sort([s1.id, s2.id])

      for entry <- retired do
        assert entry.changes["reason"] == "marked_not_applied"
        assert entry.source == "nvs_exam_data"
        assert entry.actor_email == "principal@avantifellows.org"
      end
    end

    test "PATCH flips not applied to applied only with an application number",
         %{conn: conn} = ctx do
      created =
        post_record(
          ctx,
          %{
            application_status: "not_applied",
            not_applied_reason: "Fee not paid"
          },
          201
        )

      assert %{"errors" => %{"application_number" => ["can't be blank"]}} =
               patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
                 application_status: "applied"
               })
               |> json_response(422)

      # A number without the status does not flip it either.
      assert %{"errors" => %{"application_number" => [_]}} =
               patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
                 application_number: "APP-FLIP-1"
               })
               |> json_response(422)

      flipped =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          application_status: "applied",
          application_number: "APP-FLIP-1"
        })
        |> json_response(200)

      assert %{
               "application_status" => "applied",
               "application_number" => "APP-FLIP-1",
               "not_applied_reason" => nil
             } = flipped
    end

    test "flipping not_applied to applied clears stale password and roll no unless resent",
         %{conn: conn} = ctx do
      old_cipher = "AQICAHhzdGFsZS1jb250cm9sbGVy"
      new_cipher = "AQICAHhmcmVzaC1jb250cm9sbGVy"

      created =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "APP-CTRL-1",
            exam_roll_no: "CTRL-OLD-ROLL",
            application_password_ciphertext: old_cipher
          },
          201
        )

      _withdrawn =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          application_status: "not_applied"
        })
        |> json_response(200)

      reapplied =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          application_status: "applied",
          application_number: "APP-CTRL-2"
        })
        |> json_response(200)

      assert %{
               "application_status" => "applied",
               "application_number" => "APP-CTRL-2",
               "exam_roll_no" => nil,
               "application_password" => nil,
               "application_password_ciphertext" => nil
             } = reapplied

      # Re-populate, withdraw again, and claim via POST with fresh credentials.
      _populated =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          exam_roll_no: "CTRL-OLD-ROLL-2",
          application_password_ciphertext: old_cipher
        })
        |> json_response(200)

      _withdrawn2 =
        post_record(ctx, %{exam_year: 2027, application_status: "not_applied"}, 200)

      claimed =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "APP-CTRL-3",
            exam_roll_no: "CTRL-NEW-ROLL",
            application_password_ciphertext: new_cipher
          },
          200
        )

      assert claimed["id"] == created["id"]
      assert claimed["exam_roll_no"] == "CTRL-NEW-ROLL"
      assert claimed["application_password"] == nil
      assert claimed["application_password_ciphertext"] == new_cipher
    end

    test "PATCH answers 422 when a number is sent with not_applied, and changes nothing",
         %{conn: conn} = ctx do
      number = "APP-#{System.unique_integer([:positive])}"
      created = post_record(ctx, %{application_number: number}, 201)

      assert %{"errors" => %{"application_number" => [_]}} =
               patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
                 application_status: "not_applied",
                 application_number: number
               })
               |> json_response(422)

      assert %{"application_status" => "applied", "application_number" => ^number} =
               get(conn, ~p"/api/student-exam-record/#{created["id"]}") |> json_response(200)
    end

    test "keeps mixed JEE Mains session states on one record",
         %{conn: conn, student: student} = ctx do
      created =
        post_record(
          ctx,
          %{
            exam_year: 2027,
            application_number: "JEE-#{System.unique_integer([:positive])}",
            sessions_applied: [1],
            session_not_applied: %{"2" => %{"reason" => " Fee not paid "}}
          },
          201
        )

      assert %{
               "application_status" => "applied",
               "sessions_applied" => [1],
               "session_not_applied" => %{"2" => %{"reason" => "Fee not paid"}}
             } = created

      # Session 2 is applied for after all: both sides move in one request.
      updated =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          sessions_applied: [1, 2],
          session_not_applied: %{}
        })
        |> json_response(200)

      assert %{"sessions_applied" => [1, 2], "session_not_applied" => nil} = updated

      # Neither session applied for: the one row says so for each.
      none =
        patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
          application_status: "not_applied",
          session_not_applied: %{"1" => %{"reason" => "Unwell"}, "2" => %{}}
        })
        |> json_response(200)

      assert %{
               "application_status" => "not_applied",
               "application_number" => nil,
               "sessions_applied" => nil,
               "session_not_applied" => %{
                 "1" => %{"reason" => "Unwell"},
                 "2" => %{"reason" => nil}
               }
             } = none

      assert [_only] = list_records(conn, student_id: student.id)
    end

    test "answers 422 when a session is both applied for and not", %{conn: conn} = ctx do
      base = %{application_number: "JEE-#{System.unique_integer([:positive])}"}

      assert %{"errors" => %{"session_not_applied" => [msg]}} =
               post_record(
                 ctx,
                 Map.merge(base, %{
                   sessions_applied: [1, 2],
                   session_not_applied: %{"2" => %{"reason" => "Fee not paid"}}
                 }),
                 422
               )

      assert msg == "must not include a session that is in sessions_applied (2)"

      created = post_record(ctx, Map.put(base, :sessions_applied, [1, 2]), 201)

      # Against what the record already holds, too.
      assert %{"errors" => %{"session_not_applied" => [^msg]}} =
               patch(conn, ~p"/api/student-exam-record/#{created["id"]}", %{
                 session_not_applied: %{"2" => %{}}
               })
               |> json_response(422)
    end

    test "answers 422 for a malformed session_not_applied", ctx do
      for bad <- [
            %{"5" => %{}},
            %{"2" => "Fee not paid"},
            %{"2" => %{"reason" => 7}},
            %{"2" => %{"reason" => "x", "extra" => true}},
            "2",
            [2]
          ] do
        assert %{"errors" => %{"session_not_applied" => [_]}} =
                 post_record(
                   ctx,
                   %{
                     application_number: "APP-#{System.unique_integer([:positive])}",
                     session_not_applied: bad
                   },
                   422
                 )
      end
    end

    test "index filters by application_status", %{conn: conn, student: student} = ctx do
      {:ok, other_exam} = Dbservice.Exams.create_exam(%{name: "NEET #{System.unique_integer()}"})

      applied =
        post_record(ctx, %{application_number: "APP-#{System.unique_integer([:positive])}"}, 201)

      not_applied =
        post(conn, ~p"/api/student-exam-record", %{
          student_id: student.id,
          exam_id: other_exam.id,
          application_status: "not_applied"
        })
        |> json_response(201)

      ids = fn query -> conn |> list_records(query) |> Enum.map(& &1["id"]) end

      assert ids.(student_id: student.id) == [applied["id"], not_applied["id"]]
      assert ids.(student_id: student.id, application_status: "applied") == [applied["id"]]

      assert ids.(student_id: student.id, application_status: "not_applied") ==
               [not_applied["id"]]

      assert ids.(
               student_id: student.id,
               exam_id: other_exam.id,
               application_status: "applied"
             ) == []
    end
  end
end
