defmodule Dbservice.StudentExamRecordHistoryTest do
  use Dbservice.DataCase

  import Dbservice.UsersFixtures

  alias Dbservice.Exams.StudentExamRecordHistoryEntry
  alias Dbservice.LmsStudentDocuments
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecordHistory
  alias Dbservice.StudentExamRecords

  @page %{
    "s3_key" => "lms-documents/students/1/exam_acknowledgement/abc/page-1.pdf",
    "page_number" => 1,
    "mime_type" => "application/pdf",
    "byte_size" => 120_000
  }

  @ciphertext "AQICAHhEeGFtcGxlLWttcy1jaXBoZXJ0ZXh0Lw+="

  defp create_exam(name) do
    {:ok, exam} = Dbservice.Exams.create_exam(%{name: "#{name} #{System.unique_integer()}"})
    exam
  end

  defp ack_attrs(student, record, session, extra \\ %{}) do
    Map.merge(
      %{
        student_id: student.id,
        document_type: "exam_acknowledgement",
        pages: [@page],
        uploaded_by: "uploader@avantifellows.org",
        student_exam_record_id: record.id,
        exam_session: session
      },
      extra
    )
  end

  setup do
    {_user, student} = student_fixture()
    jee = create_exam("JEE Main")
    %{student: student, jee: jee}
  end

  describe "record lifecycle history" do
    test "writes a created row with initial field values and optional metadata", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          %{
            student_id: student.id,
            exam_id: jee.id,
            application_number: "APP100",
            sessions_applied: [1, 2],
            exam_year: 2026
          },
          source: "exams_tab",
          actor_email: "teacher@avantifellows.org"
        )

      assert [entry] = StudentExamRecordHistory.list_for_record(record.id)
      assert entry.student_exam_record_id == record.id
      assert entry.student_id == student.id
      assert entry.action == "created"
      assert entry.source == "exams_tab"
      assert entry.actor_email == "teacher@avantifellows.org"
      assert entry.document_id == nil
      assert entry.inserted_at != nil

      assert entry.changes == %{
               "student_id" => [nil, student.id],
               "exam_id" => [nil, jee.id],
               "application_number" => [nil, "APP100"],
               "application_status" => [nil, "applied"],
               "sessions_applied" => [nil, [1, 2]],
               "exam_year" => [nil, 2026]
             }
    end

    test "records the status, reason and per-session map of a not-applied row", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          %{
            student_id: student.id,
            exam_id: jee.id,
            exam_year: 2027,
            application_status: "not_applied",
            not_applied_reason: "Not interested",
            session_not_applied: %{"1" => %{"reason" => "Fee not paid"}, "2" => %{}}
          },
          source: "nvs_exam_data",
          actor_email: "principal@avantifellows.org"
        )

      assert [entry] = StudentExamRecordHistory.list_for_record(record.id)
      assert entry.action == "created"
      assert entry.source == "nvs_exam_data"
      assert entry.actor_email == "principal@avantifellows.org"

      # The map is stored as it is on the row; nothing is flattened or dropped.
      assert entry.changes == %{
               "student_id" => [nil, student.id],
               "exam_id" => [nil, jee.id],
               "exam_year" => [nil, 2027],
               "application_status" => [nil, "not_applied"],
               "not_applied_reason" => [nil, "Not interested"],
               "session_not_applied" => [
                 nil,
                 %{"1" => %{"reason" => "Fee not paid"}, "2" => %{"reason" => nil}}
               ]
             }
    end

    test "logs a flip to not-applied and back, with everything it clears", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "APP150",
          sessions_applied: [1]
        })

      {:ok, record} =
        StudentExamRecords.update_student_exam_record(
          record,
          %{application_status: "not_applied", not_applied_reason: "Missed the deadline"},
          source: "nvs_exam_data",
          actor_email: "principal@avantifellows.org"
        )

      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_status: "applied",
          application_number: "APP151",
          sessions_applied: [1],
          session_not_applied: %{"2" => %{"reason" => "Will not sit Session 2"}}
        })

      assert [_created, to_not_applied, to_applied] =
               StudentExamRecordHistory.list_for_record(record.id)

      assert to_not_applied.action == "updated"
      assert to_not_applied.source == "nvs_exam_data"
      assert to_not_applied.actor_email == "principal@avantifellows.org"

      assert to_not_applied.changes == %{
               "application_status" => ["applied", "not_applied"],
               "application_number" => ["APP150", nil],
               "sessions_applied" => [[1], nil],
               "not_applied_reason" => [nil, "Missed the deadline"]
             }

      assert to_applied.changes == %{
               "application_status" => ["not_applied", "applied"],
               "application_number" => [nil, "APP151"],
               "sessions_applied" => [nil, [1]],
               "not_applied_reason" => ["Missed the deadline", nil],
               "session_not_applied" => [nil, %{"2" => %{"reason" => "Will not sit Session 2"}}]
             }
    end

    test "logs a per-session change as old and new maps, and nothing for a re-save", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "APP160",
          sessions_applied: [1],
          session_not_applied: %{"2" => %{"reason" => "Fee not paid"}}
        })

      # The same answer in a different spelling is not a change.
      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          session_not_applied: %{"2" => %{"reason" => "  Fee not paid  "}}
        })

      assert [_created] = StudentExamRecordHistory.list_for_record(record.id)

      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          session_not_applied: %{"2" => %{"reason" => nil}}
        })

      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{session_not_applied: %{}})

      assert [_created, reworded, cleared] = StudentExamRecordHistory.list_for_record(record.id)

      assert reworded.changes == %{
               "session_not_applied" => [
                 %{"2" => %{"reason" => "Fee not paid"}},
                 %{"2" => %{"reason" => nil}}
               ]
             }

      assert cleared.changes == %{
               "session_not_applied" => [%{"2" => %{"reason" => nil}}, nil]
             }
    end

    test "records the status and per-session map of a deleted row", %{student: student, jee: jee} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_status: "not_applied",
          session_not_applied: %{"1" => %{"reason" => "Unwell"}}
        })

      {:ok, _} = StudentExamRecords.delete_student_exam_record(record)

      assert [_created, deleted] = StudentExamRecordHistory.list_for_record(record.id)
      assert deleted.action == "deleted"
      assert deleted.changes["application_status"] == ["not_applied", nil]
      assert deleted.changes["session_not_applied"] == [%{"1" => %{"reason" => "Unwell"}}, nil]
      refute Map.has_key?(deleted.changes, "application_number")
    end

    test "stores nil for source and actor_email when omitted", %{student: student, jee: jee} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "APP101"
        })

      assert [entry] = StudentExamRecordHistory.list_for_record(record.id)
      assert entry.source == nil
      assert entry.actor_email == nil
    end

    test "truncates over-long history_actor_email and history_source to 255 characters", %{
      student: student,
      jee: jee
    } do
      long_email = String.duplicate("a", 290) <> "@af.org"
      long_source = "  " <> String.duplicate("s", 300) <> "  "

      assert {:ok, record} =
               StudentExamRecords.create_student_exam_record(%{
                 student_id: student.id,
                 exam_id: jee.id,
                 application_number: "APP102",
                 history_actor_email: "  " <> long_email <> "  ",
                 history_source: long_source
               })

      assert [entry] = StudentExamRecordHistory.list_for_record(record.id)
      assert String.length(entry.actor_email) == 255
      assert entry.actor_email == String.slice(long_email, 0, 255)
      assert String.length(entry.source) == 255
      assert entry.source == String.duplicate("s", 255)

      # Blank whitespace-only metadata normalizes to nil.
      assert {:ok, _} =
               StudentExamRecords.update_student_exam_record(record, %{
                 exam_year: 2027,
                 history_actor_email: "   ",
                 history_source: "  "
               })

      assert [_, updated_entry] = StudentExamRecordHistory.list_for_record(record.id)
      assert updated_entry.actor_email == nil
      assert updated_entry.source == nil
    end

    test "logs only changed fields on update and writes no row for a no-op update", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "APP200",
          sessions_applied: [1, 2],
          exam_phone: "9876543210"
        })

      # No-op update with identical values (including unordered duplicate sessions).
      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_number: "APP200",
          sessions_applied: [2, 1, 2],
          exam_phone: "9876543210"
        })

      assert [%StudentExamRecordHistoryEntry{action: "created"}] =
               StudentExamRecordHistory.list_for_record(record.id)

      # Real update changing only exam_email and exam_year.
      {:ok, _updated} =
        StudentExamRecords.update_student_exam_record(
          record,
          %{
            application_number: "APP200",
            exam_email: "student@example.com",
            exam_year: 2027
          },
          source: "bl_jee_form",
          actor_email: "mentor@avantifellows.org"
        )

      assert [
               %{action: "created"},
               %{
                 action: "updated",
                 source: "bl_jee_form",
                 actor_email: "mentor@avantifellows.org",
                 document_id: nil,
                 changes: %{
                   "exam_email" => [nil, "student@example.com"],
                   "exam_year" => [nil, 2027]
                 }
               }
             ] = StudentExamRecordHistory.list_for_record(record.id)
    end

    test "deleted row and earlier history survive record deletion", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "APP300",
          sessions_applied: [1]
        })

      {:ok, doc} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1))

      {:ok, _} =
        StudentExamRecords.delete_student_exam_record(record,
          source: "exams_tab",
          actor_email: "admin@avantifellows.org"
        )

      assert Repo.get(Dbservice.Exams.StudentExamRecord, record.id) == nil

      history = StudentExamRecordHistory.list_for_record(record.id)

      assert Enum.map(history, & &1.action) == [
               "created",
               "document_added",
               "document_retired",
               "deleted"
             ]

      retired = Enum.at(history, 2)
      assert retired.document_id == doc.id
      assert retired.source == "exams_tab"
      assert retired.actor_email == "admin@avantifellows.org"

      assert retired.changes == %{
               "document_id" => doc.id,
               "exam_session" => 1,
               "reason" => "registration_deleted"
             }

      deleted = Enum.at(history, 3)
      assert deleted.student_exam_record_id == record.id
      assert deleted.student_id == student.id
      assert deleted.source == "exams_tab"
      assert deleted.actor_email == "admin@avantifellows.org"
      assert deleted.changes["application_number"] == ["APP300", nil]
    end
  end

  describe "document history" do
    setup %{student: student, jee: jee} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "APP400",
          sessions_applied: [1, 2],
          exam_year: 2026
        })

      %{record: record}
    end

    test "logs document_added and document_replaced with actor fallback to uploaded_by", %{
      student: student,
      record: record
    } do
      # Without history_actor_email, falls back to uploaded_by.
      {:ok, first} =
        LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1),
          source: "exams_tab"
        )

      # Replacing with explicit history_actor_email uses the explicit email.
      {:ok, second} =
        LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1),
          source: "bl_jee_form",
          actor_email: "override@avantifellows.org"
        )

      history = StudentExamRecordHistory.list_for_record(record.id)
      assert Enum.map(history, & &1.action) == ["created", "document_added", "document_replaced"]

      added = Enum.at(history, 1)
      assert added.document_id == first.id
      assert added.source == "exams_tab"
      assert added.actor_email == "uploader@avantifellows.org"
      assert added.changes == %{"document_id" => first.id, "exam_session" => 1}

      replaced = Enum.at(history, 2)
      assert replaced.document_id == second.id
      assert replaced.source == "bl_jee_form"
      assert replaced.actor_email == "override@avantifellows.org"

      assert replaced.changes == %{
               "document_id" => second.id,
               "replaced_document_id" => first.id,
               "exam_session" => 1
             }
    end

    test "logs document_removed on acknowledgement soft-delete and ignores other document types",
         %{student: student, record: record} do
      {:ok, ack} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1))

      {:ok, _} =
        LmsStudentDocuments.soft_delete_lms_student_document(ack,
          source: "exams_tab",
          actor_email: "remover@avantifellows.org"
        )

      # Non-exam document create + delete writes zero history rows.
      count_before = Repo.aggregate(StudentExamRecordHistoryEntry, :count)

      {:ok, other_doc} =
        LmsStudentDocuments.create_lms_student_document(%{
          student_id: student.id,
          document_type: "income_certificate",
          pages: [@page],
          uploaded_by: "teacher@avantifellows.org"
        })

      {:ok, _} = LmsStudentDocuments.soft_delete_lms_student_document(other_doc)
      assert Repo.aggregate(StudentExamRecordHistoryEntry, :count) == count_before

      history = StudentExamRecordHistory.list_for_record(record.id)
      assert Enum.map(history, & &1.action) == ["created", "document_added", "document_removed"]

      removed = List.last(history)
      assert removed.document_id == ack.id
      assert removed.source == "exams_tab"
      assert removed.actor_email == "remover@avantifellows.org"
      assert removed.changes == %{"document_id" => ack.id, "exam_session" => 1}
    end

    test "logs document_retired with exact reasons for session_unticked, exam_changed, year_changed, and application_number_changed",
         %{student: student, record: record} do
      # 1. session_unticked
      {:ok, s1} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1))
      {:ok, s2} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 2))

      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{sessions_applied: [1]})

      retired_s2 =
        StudentExamRecordHistory.list_for_record(record.id)
        |> Enum.filter(&(&1.action == "document_retired"))

      assert [
               %{
                 document_id: id,
                 changes: %{
                   "document_id" => id,
                   "exam_session" => 2,
                   "reason" => "session_unticked"
                 }
               }
             ] = retired_s2

      assert id == s2.id

      # 2. year_changed (retires s1)
      {:ok, record} = StudentExamRecords.update_student_exam_record(record, %{exam_year: 2027})

      assert Enum.any?(StudentExamRecordHistory.list_for_record(record.id), fn h ->
               h.action == "document_retired" and h.document_id == s1.id and
                 h.changes["reason"] == "year_changed"
             end)

      # 3. application_number_changed
      {:ok, d3} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1))

      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{application_number: "NEWAPP999"})

      assert Enum.any?(StudentExamRecordHistory.list_for_record(record.id), fn h ->
               h.action == "document_retired" and h.document_id == d3.id and
                 h.changes["reason"] == "application_number_changed"
             end)

      # 4. exam_changed
      {:ok, d4} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1))
      other_exam = create_exam("CUET")

      {:ok, _record} =
        StudentExamRecords.update_student_exam_record(record, %{exam_id: other_exam.id})

      assert Enum.any?(StudentExamRecordHistory.list_for_record(record.id), fn h ->
               h.action == "document_retired" and h.document_id == d4.id and
                 h.changes["reason"] == "exam_changed"
             end)
    end
  end

  describe "password redaction" do
    test "never stores plaintext or ciphertext password values in any history row", %{
      student: student,
      jee: jee
    } do
      secret_plain_1 = "SuperSecretPlaintext1!"
      secret_plain_2 = "AnotherPlainSecret2!"
      secret_cipher_1 = @ciphertext
      secret_cipher_2 = "AQICAHhTZWNvbmRDaXBoZXJ0ZXh0MTIzNA=="

      # 1. Create with plaintext password.
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "PASS1",
          application_password: secret_plain_1
        })

      # 2. Update from plaintext to ciphertext.
      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_password_ciphertext: secret_cipher_1
        })

      # 3. Rotate ciphertext.
      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_password_ciphertext: secret_cipher_2
        })

      # 4. Overwrite with new legacy plaintext.
      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_password: secret_plain_2
        })

      # 5. Clear password via ciphertext: nil.
      {:ok, record} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_password_ciphertext: nil
        })

      # 6. Delete record.
      {:ok, _} = StudentExamRecords.delete_student_exam_record(record)

      history = StudentExamRecordHistory.list_for_record(record.id)
      assert length(history) == 6

      # First 5 entries each changed the password and must record only "changed".
      for entry <- Enum.take(history, 5) do
        assert entry.changes["application_password"] == "changed"
        refute Map.has_key?(entry.changes, "application_password_ciphertext")
      end

      # Inspect the full JSON representation of every history row to be certain
      # no password secret ever leaked anywhere.
      serialized = Jason.encode!(Enum.map(history, & &1.changes))

      for secret <- [secret_plain_1, secret_plain_2, secret_cipher_1, secret_cipher_2] do
        refute String.contains?(serialized, secret)
      end

      refute String.contains?(serialized, "application_password_ciphertext")
    end
  end

  describe "database immutability and constraints" do
    test "UPDATE and DELETE on student_exam_record_history raise", %{
      student: student,
      jee: jee
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "IMMUT1"
        })

      [entry] = StudentExamRecordHistory.list_for_record(record.id)

      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        Repo.query!(
          "UPDATE student_exam_record_history SET source = 'tampered' WHERE id = $1",
          [entry.id]
        )
      end

      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        Repo.query!("DELETE FROM student_exam_record_history WHERE id = $1", [entry.id])
      end
    end

    test "action CHECK constraint rejects unknown actions", %{student: student, jee: jee} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: jee.id,
          application_number: "CHK1"
        })

      assert_raise Postgrex.Error, ~r/student_exam_record_history_action_check/, fn ->
        Repo.query!(
          """
          INSERT INTO student_exam_record_history
            (student_exam_record_id, student_id, action, changes)
          VALUES ($1, $2, 'invalid_action', '{}'::jsonb)
          """,
          [record.id, student.id]
        )
      end
    end
  end
end
