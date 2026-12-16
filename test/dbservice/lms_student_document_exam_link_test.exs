defmodule Dbservice.LmsStudentDocumentExamLinkTest do
  use Dbservice.DataCase

  import Dbservice.UsersFixtures

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.LmsStudentDocuments
  alias Dbservice.LmsStudentDocuments.LmsStudentDocument
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecords

  @ack "exam_acknowledgement"

  @page %{
    "s3_key" => "lms-documents/students/1/exam_acknowledgement/abc/page-1.pdf",
    "page_number" => 1,
    "mime_type" => "application/pdf",
    "byte_size" => 120_000
  }

  defp exam(name) do
    {:ok, exam} = Dbservice.Exams.create_exam(%{name: "#{name} #{System.unique_integer()}"})
    exam
  end

  defp registration(student, exam, sessions) do
    {:ok, record} =
      StudentExamRecords.create_student_exam_record(%{
        student_id: student.id,
        exam_id: exam.id,
        application_number: "APP#{System.unique_integer([:positive])}",
        sessions_applied: sessions
      })

    record
  end

  defp ack_attrs(student, record, session) do
    %{
      student_id: student.id,
      document_type: @ack,
      pages: [@page],
      uploaded_by: "teacher@avantifellows.org",
      student_exam_record_id: record.id,
      exam_session: session
    }
  end

  defp active_ids(record) do
    LmsStudentDocuments.list_lms_student_documents(%{"student_exam_record_id" => record.id})
    |> Enum.map(& &1.id)
    |> Enum.sort()
  end

  setup do
    {_user, student} = student_fixture()
    jee = registration(student, exam("JEE Mains"), [1, 2])
    neet = registration(student, exam("NEET"), nil)
    %{student: student, jee: jee, neet: neet}
  end

  describe "creating an exam acknowledgement" do
    test "stores one per applied session", %{student: student, jee: jee} do
      assert {:ok, %LmsStudentDocument{exam_session: 1} = s1} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 1))

      assert {:ok, %LmsStudentDocument{exam_session: 2} = s2} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 2))

      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "stores one with no session for an exam without sessions", %{
      student: student,
      neet: neet
    } do
      assert {:ok, %LmsStudentDocument{exam_session: nil, student_exam_record_id: id}} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, neet, nil))

      assert id == neet.id
    end

    test "replaces the current one for the same session", %{student: student, jee: jee} do
      {:ok, first} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 1))
      {:ok, other} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 2))
      {:ok, second} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 1))

      assert active_ids(jee) == Enum.sort([other.id, second.id])
      assert Repo.get!(LmsStudentDocument, first.id).deleted_at
    end

    test "keeps the current one when the replacement is refused", %{student: student, jee: jee} do
      {:ok, first} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 1))

      assert {:error, _changeset} =
               LmsStudentDocuments.create_lms_student_document(%{
                 ack_attrs(student, jee, 1)
                 | pages: []
               })

      assert active_ids(jee) == [first.id]
    end

    test "requires the registration", %{student: student, jee: jee} do
      attrs = Map.delete(ack_attrs(student, jee, 1), :student_exam_record_id)
      assert {:error, changeset} = LmsStudentDocuments.create_lms_student_document(attrs)
      assert changeset.errors[:student_exam_record_id]
    end

    test "refuses a registration that does not exist", %{student: student, jee: jee} do
      attrs = %{ack_attrs(student, jee, 1) | student_exam_record_id: jee.id + 1_000_000}
      assert {:error, changeset} = LmsStudentDocuments.create_lms_student_document(attrs)
      assert {"does not exist", _} = changeset.errors[:student_exam_record_id]
    end

    test "refuses another student's registration", %{jee: jee} do
      {_user, other} = student_fixture(%{student_id: "other student id"})

      assert {:error, changeset} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(other, jee, 1))

      assert {"belongs to another student", _} = changeset.errors[:student_exam_record_id]
    end

    test "refuses a registration marked not applied", %{student: student} do
      {:ok, not_applied} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: exam("CUET").id,
          application_status: "not_applied"
        })

      assert {:error, changeset} =
               LmsStudentDocuments.create_lms_student_document(
                 ack_attrs(student, not_applied, nil)
               )

      assert {"is marked not applied, so it cannot take an exam acknowledgement", _} =
               changeset.errors[:student_exam_record_id]

      assert active_ids(not_applied) == []
    end

    test "refuses a session that is recorded as not applied", %{student: student} do
      {:ok, mixed} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: exam("JEE Mains").id,
          application_number: "APP#{System.unique_integer([:positive])}",
          sessions_applied: [1],
          session_not_applied: %{"2" => %{"reason" => "Fee not paid"}}
        })

      assert {:ok, _} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, mixed, 1))

      assert {:error, changeset} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, mixed, 2))

      assert changeset.errors[:exam_session]
    end

    test "refuses a session the student did not apply for", %{student: student} do
      jee_s1 = registration(student, exam("JEE Mains"), [1])

      assert {:error, changeset} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee_s1, 2))

      assert changeset.errors[:exam_session]
    end

    test "refuses a missing session when the student applied for sessions", %{
      student: student,
      jee: jee
    } do
      assert {:error, changeset} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, nil))

      assert changeset.errors[:exam_session]
    end

    test "refuses a session on an exam without sessions", %{student: student, neet: neet} do
      assert {:error, changeset} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, neet, 1))

      assert changeset.errors[:exam_session]
    end

    test "refuses a registration on any other document type", %{student: student, jee: jee} do
      attrs = %{ack_attrs(student, jee, 1) | document_type: "income_certificate"}
      assert {:error, changeset} = LmsStudentDocuments.create_lms_student_document(attrs)
      assert changeset.errors[:student_exam_record_id]
    end

    test "leaves other document types untouched", %{student: student} do
      assert {:ok, %LmsStudentDocument{student_exam_record_id: nil, exam_session: nil}} =
               LmsStudentDocuments.create_lms_student_document(%{
                 student_id: student.id,
                 document_type: "income_certificate",
                 pages: [@page],
                 uploaded_by: "teacher@avantifellows.org"
               })
    end

    test "the database holds one current document per session", %{student: student, jee: jee} do
      changeset = LmsStudentDocument.changeset(%LmsStudentDocument{}, ack_attrs(student, jee, 1))
      assert {:ok, _} = Repo.insert(changeset)
      assert {:error, failed} = Repo.insert(changeset)
      assert failed.errors[:student_exam_record_id]
    end
  end

  describe "changing the registration" do
    setup %{student: student, jee: jee} do
      {:ok, s1} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 1))
      {:ok, s2} = LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 2))
      %{s1: s1, s2: s2}
    end

    test "dropping a session retires that session's acknowledgement", %{jee: jee, s1: s1} do
      {:ok, _} = StudentExamRecords.update_student_exam_record(jee, %{sessions_applied: [1]})
      assert active_ids(jee) == [s1.id]
    end

    test "clearing the sessions retires every session's acknowledgement", %{jee: jee} do
      {:ok, _} = StudentExamRecords.update_student_exam_record(jee, %{sessions_applied: []})
      assert active_ids(jee) == []
    end

    test "an update that leaves the sessions alone keeps them", %{jee: jee, s1: s1, s2: s2} do
      {:ok, _} =
        StudentExamRecords.update_student_exam_record(jee, %{exam_phone: "9876543210"})

      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "setting exam_year from nil to a year keeps acknowledgements", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      assert jee.exam_year == nil

      {:ok, updated} =
        StudentExamRecords.update_student_exam_record(jee, %{exam_year: 2027})

      assert updated.exam_year == 2027
      assert active_ids(updated) == Enum.sort([s1.id, s2.id])
    end

    test "changing exam_year from a set year to another year retires all acknowledgements", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      {:ok, with_year} = StudentExamRecords.update_student_exam_record(jee, %{exam_year: 2026})
      assert active_ids(with_year) == Enum.sort([s1.id, s2.id])

      {:ok, changed} =
        StudentExamRecords.update_student_exam_record(with_year, %{exam_year: 2027})

      assert changed.exam_year == 2027
      assert active_ids(changed) == []
    end

    test "clearing a set exam_year to nil retires all acknowledgements", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      {:ok, with_year} = StudentExamRecords.update_student_exam_record(jee, %{exam_year: 2026})
      assert active_ids(with_year) == Enum.sort([s1.id, s2.id])

      {:ok, cleared} =
        StudentExamRecords.update_student_exam_record(with_year, %{exam_year: nil})

      assert cleared.exam_year == nil
      assert active_ids(cleared) == []
    end

    test "whitespace-only or case-only application_number changes keep acknowledgements", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      {:ok, lower} =
        StudentExamRecords.update_student_exam_record(jee, %{
          application_number: String.downcase(jee.application_number)
        })

      assert active_ids(lower) == Enum.sort([s1.id, s2.id])

      {:ok, padded} =
        StudentExamRecords.update_student_exam_record(lower, %{
          application_number: "  #{String.upcase(jee.application_number)}  "
        })

      assert active_ids(padded) == Enum.sort([s1.id, s2.id])
    end

    test "a real application_number change retires all acknowledgements", %{jee: jee} do
      {:ok, _} =
        StudentExamRecords.update_student_exam_record(jee, %{application_number: "NEW123"})

      assert active_ids(jee) == []
    end

    test "refuses changing student_id while live acknowledgements exist", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      {_user, other_student} = student_fixture(%{student_id: "other student for transfer"})

      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(jee, %{
                 student_id: other_student.id
               })

      assert {"cannot be changed while the registration has active exam acknowledgements", _} =
               changeset.errors[:student_id]

      assert Repo.get!(StudentExamRecord, jee.id).student_id == jee.student_id
      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "allows changing student_id when there are no live acknowledgements", %{
      student: student,
      jee: jee,
      s1: s1,
      s2: s2
    } do
      {_user, other_student} = student_fixture(%{student_id: "target student for transfer"})
      empty_reg = registration(student, exam("CUET"), [1])

      assert {:ok, moved_empty} =
               StudentExamRecords.update_student_exam_record(empty_reg, %{
                 student_id: other_student.id
               })

      assert moved_empty.student_id == other_student.id

      # Also allowed once previously linked acknowledgements have been soft-deleted.
      {:ok, _} = LmsStudentDocuments.soft_delete_lms_student_document(s1)
      {:ok, _} = LmsStudentDocuments.soft_delete_lms_student_document(s2)

      assert {:ok, moved_jee} =
               StudentExamRecords.update_student_exam_record(jee, %{
                 student_id: other_student.id
               })

      assert moved_jee.student_id == other_student.id
    end

    test "sending the unchanged student_id with live acknowledgements is allowed", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      assert {:ok, _} =
               StudentExamRecords.update_student_exam_record(jee, %{
                 student_id: jee.student_id,
                 exam_phone: "9876543210"
               })

      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "re-reads the locked row before building the changeset so a stale snapshot cannot retire a new upload",
         %{student: student, jee: jee} do
      {:ok, year_2026} = StudentExamRecords.update_student_exam_record(jee, %{exam_year: 2026})
      # Process A holds this stale snapshot (exam_year: 2026) while Process B
      # advances the record to 2027 and uploads a 2027 acknowledgement.
      stale_snapshot = year_2026

      {:ok, year_2027} =
        StudentExamRecords.update_student_exam_record(year_2026, %{exam_year: 2027})

      {:ok, fresh_doc} =
        LmsStudentDocuments.create_lms_student_document(ack_attrs(student, year_2027, 1))

      # Applying the same exam_year: 2027 update using the stale 2026 snapshot
      # must re-read fresh (already 2027) and keep fresh_doc alive.
      assert {:ok, _} =
               StudentExamRecords.update_student_exam_record(stale_snapshot, %{exam_year: 2027})

      assert active_ids(year_2027) == [fresh_doc.id]
    end

    test "an upsert by the old application number leaves a renamed registration alone",
         %{student: student, jee: jee} do
      original_number = jee.application_number

      {:ok, renamed} =
        StudentExamRecords.update_student_exam_record(jee, %{application_number: "RENAMED-999"})

      {:ok, renamed_doc} =
        LmsStudentDocuments.create_lms_student_document(ack_attrs(student, renamed, 1))

      assert {:ok, {:created, created}} =
               StudentExamRecords.upsert_student_exam_record(
                 %{
                   student_id: student.id,
                   exam_id: jee.exam_id,
                   application_number: original_number,
                   exam_year: 2027
                 },
                 source: "bl_jee_form",
                 actor_email: "mentor@avantifellows.org"
               )

      assert created.id != jee.id
      assert created.application_number == original_number
      assert created.exam_year == 2027

      # The renamed row and its acknowledgement are untouched.
      assert Repo.get!(StudentExamRecord, jee.id).application_number == "RENAMED-999"
      assert active_ids(renamed) == [renamed_doc.id]
    end

    test "an upsert leaves alone a registration that moved to another student", %{
      student: student
    } do
      {_user, other_student} = student_fixture(%{student_id: "upsert-moved-student"})
      reg = registration(student, exam("CUET"), [1])

      {:ok, _moved} =
        StudentExamRecords.update_student_exam_record(reg, %{student_id: other_student.id})

      assert {:ok, {:created, created}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 student_id: student.id,
                 exam_id: reg.exam_id,
                 application_number: reg.application_number
               })

      assert created.id != reg.id
      assert created.student_id == student.id
      assert Repo.get!(StudentExamRecord, reg.id).student_id == other_student.id
    end

    test "an upsert by the same application number updates the registration and keeps its acknowledgements",
         %{student: student, jee: jee, s1: s1, s2: s2} do
      assert {:ok, {:updated, updated}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 student_id: student.id,
                 exam_id: jee.exam_id,
                 application_number: jee.application_number,
                 exam_year: 2027
               })

      assert updated.id == jee.id
      assert updated.exam_year == 2027
      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "marking it not applied retires every acknowledgement and says why", %{
      jee: jee,
      s1: s1,
      s2: s2
    } do
      assert {:ok, %StudentExamRecord{application_status: "not_applied"} = updated} =
               StudentExamRecords.update_student_exam_record(
                 jee,
                 %{application_status: "not_applied", not_applied_reason: "Withdrew"},
                 source: "nvs_exam_data",
                 actor_email: "principal@avantifellows.org"
               )

      assert updated.application_number == nil
      assert updated.sessions_applied == nil
      assert active_ids(jee) == []

      for doc <- [s1, s2] do
        stored = Repo.get!(LmsStudentDocument, doc.id)
        # Soft-deleted, so the file stays recoverable, and still linked.
        assert stored.deleted_at
        assert stored.student_exam_record_id == jee.id
      end

      retired =
        jee.id
        |> Dbservice.StudentExamRecordHistory.list_for_record()
        |> Enum.filter(&(&1.action == "document_retired"))

      assert Enum.sort(Enum.map(retired, & &1.document_id)) == Enum.sort([s1.id, s2.id])

      for entry <- retired do
        assert entry.changes["reason"] == "marked_not_applied"
        assert entry.source == "nvs_exam_data"
        assert entry.actor_email == "principal@avantifellows.org"
      end
    end

    test "a not-applied upsert retires the acknowledgements of the row it flips", %{
      student: student,
      jee: jee
    } do
      assert {:ok, {:updated, %StudentExamRecord{id: id, application_status: "not_applied"}}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 student_id: student.id,
                 exam_id: jee.exam_id,
                 application_status: "not_applied"
               })

      assert id == jee.id
      assert active_ids(jee) == []

      reasons =
        jee.id
        |> Dbservice.StudentExamRecordHistory.list_for_record()
        |> Enum.filter(&(&1.action == "document_retired"))
        |> Enum.map(& &1.changes["reason"])

      assert reasons == ["marked_not_applied", "marked_not_applied"]
    end

    test "a refused flip to not applied keeps the acknowledgements", %{jee: jee, s1: s1, s2: s2} do
      # A number sent together with "not_applied" contradicts itself.
      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(jee, %{
                 application_status: "not_applied",
                 application_number: jee.application_number
               })

      assert changeset.errors[:application_number]
      assert Repo.get!(StudentExamRecord, jee.id).application_status == "applied"
      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "after a flip back to applied, an acknowledgement can be linked again", %{
      student: student,
      jee: jee
    } do
      {:ok, not_applied} =
        StudentExamRecords.update_student_exam_record(jee, %{application_status: "not_applied"})

      assert {:error, _} =
               LmsStudentDocuments.create_lms_student_document(
                 ack_attrs(student, not_applied, nil)
               )

      {:ok, applied} =
        StudentExamRecords.update_student_exam_record(not_applied, %{
          application_status: "applied",
          application_number: "APP-BACK-1",
          sessions_applied: [2]
        })

      assert {:ok, doc} =
               LmsStudentDocuments.create_lms_student_document(ack_attrs(student, applied, 2))

      # The acknowledgements retired by the flip stay retired.
      assert active_ids(applied) == [doc.id]
    end

    test "moving it to another exam retires every acknowledgement", %{jee: jee} do
      {:ok, _} =
        StudentExamRecords.update_student_exam_record(jee, %{exam_id: exam("CUET").id})

      assert active_ids(jee) == []
    end

    test "a refused update keeps the acknowledgements", %{jee: jee, s1: s1, s2: s2} do
      assert {:error, _} =
               StudentExamRecords.update_student_exam_record(jee, %{
                 sessions_applied: [1],
                 exam_phone: "not digits"
               })

      assert active_ids(jee) == Enum.sort([s1.id, s2.id])
    end

    test "deleting it soft-deletes its acknowledgements", %{jee: jee, s1: s1, s2: s2} do
      {:ok, _} = StudentExamRecords.delete_student_exam_record(jee)

      for doc <- [s1, s2] do
        stored = Repo.get!(LmsStudentDocument, doc.id)
        assert stored.deleted_at
        assert stored.student_exam_record_id == nil
      end
    end

    test "database CHECK rejects a live exam acknowledgement with no registration", %{
      student: student,
      s1: s1
    } do
      # Updating a live acknowledgement to clear student_exam_record_id is rejected.
      assert_raise Postgrex.Error,
                   ~r/lms_student_documents_exam_acknowledgement_record_check/,
                   fn ->
                     Repo.update_all(
                       from(d in LmsStudentDocument, where: d.id == ^s1.id),
                       set: [student_exam_record_id: nil]
                     )
                   end

      # Inserting a live acknowledgement directly with NULL student_exam_record_id is rejected.
      assert_raise Postgrex.Error,
                   ~r/lms_student_documents_exam_acknowledgement_record_check/,
                   fn ->
                     Repo.query!(
                       """
                       INSERT INTO lms_student_documents
                         (student_id, document_type, pages, metadata, uploaded_by, student_exam_record_id)
                       VALUES ($1, 'exam_acknowledgement', '[]'::jsonb, '{}'::jsonb, 'a@b.com', NULL)
                       """,
                       [student.id]
                     )
                   end
    end

    test "a soft-deleted acknowledgement that lost its registration stays soft-deletable", %{
      jee: jee,
      s1: s1
    } do
      {:ok, _} = StudentExamRecords.delete_student_exam_record(jee)

      unlinked = Repo.get!(LmsStudentDocument, s1.id)
      assert unlinked.student_exam_record_id == nil
      assert unlinked.deleted_at != nil
      assert {:ok, deleted} = LmsStudentDocuments.soft_delete_lms_student_document(unlinked)
      assert deleted.deleted_at
    end
  end
end
