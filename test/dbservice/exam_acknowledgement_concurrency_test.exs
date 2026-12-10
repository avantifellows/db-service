defmodule Dbservice.ExamAcknowledgementConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Dbservice.UsersFixtures

  alias Dbservice.Exams.StudentExamRecord
  alias Dbservice.LmsStudentDocuments
  alias Dbservice.LmsStudentDocuments.LmsStudentDocument
  alias Dbservice.Repo
  alias Dbservice.StudentExamRecordHistory
  alias Dbservice.StudentExamRecords

  @page %{
    "s3_key" => "lms-documents/students/1/exam_acknowledgement/abc/page-1.pdf",
    "page_number" => 1,
    "mime_type" => "application/pdf",
    "byte_size" => 120_000
  }

  defp create_exam(name) do
    {:ok, exam} = Dbservice.Exams.create_exam(%{name: "#{name} #{System.unique_integer()}"})
    exam
  end

  defp ack_attrs(student, record, session) do
    %{
      student_id: student.id,
      document_type: "exam_acknowledgement",
      pages: [@page],
      uploaded_by: "teacher@avantifellows.org",
      student_exam_record_id: record.id,
      exam_session: session
    }
  end

  defp run_barrier_race(fun_a, fun_b) do
    parent = self()

    task_a =
      Task.async(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          send(parent, {:ready, self()})
          receive do: (:go -> fun_a.())
        end)
      end)

    task_b =
      Task.async(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          send(parent, {:ready, self()})
          receive do: (:go -> fun_b.())
        end)
      end)

    pids =
      for _ <- 1..2 do
        assert_receive {:ready, pid}
        pid
      end

    Enum.each(pids, &send(&1, :go))
    {Task.await(task_a), Task.await(task_b)}
  end

  defp cleanup_unboxed_records(user_id, student_id, exam_id) do
    Repo.transaction(fn ->
      Repo.query!(
        "ALTER TABLE student_exam_record_history DISABLE TRIGGER student_exam_record_history_immutable"
      )

      Repo.query!("DELETE FROM student_exam_record_history WHERE student_id = $1", [student_id])

      Repo.query!(
        "ALTER TABLE student_exam_record_history ENABLE TRIGGER student_exam_record_history_immutable"
      )

      Repo.query!("DELETE FROM lms_student_documents WHERE student_id = $1", [student_id])
      Repo.query!("DELETE FROM student_exam_record WHERE student_id = $1", [student_id])
      Repo.query!("DELETE FROM student WHERE id = $1", [student_id])
      Repo.query!(~s(DELETE FROM "user" WHERE id = $1), [user_id])
      Repo.query!("DELETE FROM exam WHERE id = $1", [exam_id])
    end)
  end

  test "racing an upload against unticking that session never leaves a live file in an unticked session" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for _ <- 1..5 do
        {user, student} =
          student_fixture(%{student_id: "conc-#{System.unique_integer([:positive])}"})

        ex = create_exam("JEE Conc")

        {:ok, jee} =
          StudentExamRecords.create_student_exam_record(%{
            student_id: student.id,
            exam_id: ex.id,
            application_number: "APP#{System.unique_integer([:positive])}",
            sessions_applied: [1, 2]
          })

        try do
          {untick_result, upload_result} =
            run_barrier_race(
              fn ->
                StudentExamRecords.update_student_exam_record(jee, %{sessions_applied: [1]})
              end,
              fn ->
                LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 2))
              end
            )

          assert {:ok, %StudentExamRecord{sessions_applied: [1]}} = untick_result

          # Invariant: no live acknowledgement may exist for the unticked session 2.
          live_s2 =
            LmsStudentDocument
            |> where(
              [d],
              d.student_exam_record_id == ^jee.id and d.exam_session == 2 and is_nil(d.deleted_at)
            )
            |> Repo.all()

          assert live_s2 == []

          case upload_result do
            {:ok, doc} ->
              # Upload acquired the row lock first, so the untick must have retired it.
              assert Repo.get!(LmsStudentDocument, doc.id).deleted_at != nil
              history = StudentExamRecordHistory.list_for_record(jee.id)

              assert Enum.any?(history, fn h ->
                       h.action == "document_retired" and h.document_id == doc.id and
                         h.changes["reason"] == "session_unticked"
                     end)

            {:error, %Ecto.Changeset{} = changeset} ->
              # Untick acquired the row lock first, so the upload was rejected.
              assert changeset.errors[:exam_session]
          end
        after
          cleanup_unboxed_records(user.id, student.id, ex.id)
        end
      end
    end)
  end

  test "racing an upload against a year change serializes cleanly and always retires prior-year files" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for _ <- 1..5 do
        {user, student} =
          student_fixture(%{student_id: "conc-yr-#{System.unique_integer([:positive])}"})

        ex = create_exam("JEE Conc Year")

        {:ok, jee} =
          StudentExamRecords.create_student_exam_record(%{
            student_id: student.id,
            exam_id: ex.id,
            application_number: "APP#{System.unique_integer([:positive])}",
            sessions_applied: [1, 2],
            exam_year: 2026
          })

        {:ok, existing_s2} =
          LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 2))

        try do
          {year_result, upload_result} =
            run_barrier_race(
              fn -> StudentExamRecords.update_student_exam_record(jee, %{exam_year: 2027}) end,
              fn ->
                LmsStudentDocuments.create_lms_student_document(ack_attrs(student, jee, 1))
              end
            )

          assert {:ok, %StudentExamRecord{exam_year: 2027}} = year_result
          assert {:ok, uploaded_s1} = upload_result

          # The pre-existing 2026 acknowledgement must always be retired.
          assert Repo.get!(LmsStudentDocument, existing_s2.id).deleted_at != nil

          stored_s1 = Repo.get!(LmsStudentDocument, uploaded_s1.id)
          history = StudentExamRecordHistory.list_for_record(jee.id)

          added_idx =
            Enum.find_index(
              history,
              &(&1.action == "document_added" and &1.document_id == uploaded_s1.id)
            )

          updated_idx =
            Enum.find_index(
              history,
              &(&1.action == "updated" and &1.changes["exam_year"] == [2026, 2027])
            )

          if added_idx < updated_idx do
            assert stored_s1.deleted_at != nil

            assert Enum.any?(history, fn h ->
                     h.action == "document_retired" and h.document_id == uploaded_s1.id and
                       h.changes["reason"] == "year_changed"
                   end)
          else
            assert stored_s1.deleted_at == nil
          end
        after
          cleanup_unboxed_records(user.id, student.id, ex.id)
        end
      end
    end)
  end

  test "A1 FOR UPDATE lock forces a concurrent year update to re-read an in-flight year change and retire acknowledgements" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      {user, student} =
        student_fixture(%{student_id: "conc-a1-#{System.unique_integer([:positive])}"})

      ex = create_exam("JEE Conc A1")

      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: ex.id,
          application_number: "APP#{System.unique_integer([:positive])}",
          sessions_applied: [1],
          exam_year: nil
        })

      {:ok, doc} =
        LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 1))

      try do
        parent = self()

        # Process A locks the row, sets exam_year = 2026 inside an uncommitted
        # transaction, signals the parent, sleeps 500ms, then commits.
        process_a =
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              Repo.transaction(fn ->
                Repo.query!(
                  "SELECT id FROM student_exam_record WHERE id = $1 FOR UPDATE",
                  [record.id]
                )

                Repo.query!(
                  "UPDATE student_exam_record SET exam_year = 2026 WHERE id = $1",
                  [record.id]
                )

                send(parent, :a_locked_and_updated)
                Process.sleep(500)
              end)
            end)
          end)

        assert_receive :a_locked_and_updated, 5_000

        # Process B runs while Process A holds the row lock with uncommitted
        # exam_year = 2026. Without FOR UPDATE in lock_record/1, B would read
        # exam_year = NULL before blocking at UPDATE and mistakenly keep doc.
        process_b =
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              StudentExamRecords.update_student_exam_record(record, %{exam_year: 2027})
            end)
          end)

        assert {:ok, _} = Task.await(process_a, 10_000)
        assert {:ok, %StudentExamRecord{exam_year: 2027}} = Task.await(process_b, 10_000)

        assert Repo.get!(LmsStudentDocument, doc.id).deleted_at != nil

        history = StudentExamRecordHistory.list_for_record(record.id)

        assert Enum.any?(history, fn h ->
                 h.action == "document_retired" and h.document_id == doc.id and
                   h.changes["reason"] == "year_changed"
               end)
      after
        cleanup_unboxed_records(user.id, student.id, ex.id)
      end
    end)
  end

  defp count_records(student, exam) do
    StudentExamRecord
    |> where([r], r.student_id == ^student.id and r.exam_id == ^exam.id)
    |> Repo.aggregate(:count)
  end

  test "racing two not-applied saves for a student with no record leaves one record" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for _ <- 1..10 do
        {user, student} =
          student_fixture(%{student_id: "conc-na-#{System.unique_integer([:positive])}"})

        ex = create_exam("NEET Conc NA")

        save = fn reason ->
          fn ->
            StudentExamRecords.upsert_student_exam_record(%{
              student_id: student.id,
              exam_id: ex.id,
              exam_year: 2027,
              application_status: "not_applied",
              not_applied_reason: reason
            })
          end
        end

        try do
          {result_a, result_b} = run_barrier_race(save.("first"), save.("second"))

          assert {:ok, {outcome_a, %StudentExamRecord{} = record_a}} = result_a
          assert {:ok, {outcome_b, %StudentExamRecord{} = record_b}} = result_b

          # Neither row lock nor unique index stands between two inserts, so
          # it is the per-student lock that makes the second save an update.
          assert Enum.sort([outcome_a, outcome_b]) == [:created, :updated]
          assert record_a.id == record_b.id
          assert count_records(student, ex) == 1

          assert ["created", "updated"] =
                   record_a.id
                   |> StudentExamRecordHistory.list_for_record()
                   |> Enum.map(& &1.action)
        after
          cleanup_unboxed_records(user.id, student.id, ex.id)
        end
      end
    end)
  end

  test "racing a not-applied save against an applied save for the same exam leaves one record" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for _ <- 1..10 do
        {user, student} =
          student_fixture(%{student_id: "conc-mix-#{System.unique_integer([:positive])}"})

        ex = create_exam("NEET Conc Mixed")
        number = "APP#{System.unique_integer([:positive])}"

        try do
          {not_applied_result, applied_result} =
            run_barrier_race(
              fn ->
                StudentExamRecords.upsert_student_exam_record(%{
                  student_id: student.id,
                  exam_id: ex.id,
                  application_status: "not_applied"
                })
              end,
              fn ->
                StudentExamRecords.upsert_student_exam_record(%{
                  student_id: student.id,
                  exam_id: ex.id,
                  application_number: number
                })
              end
            )

          assert {:ok, {not_applied_outcome, not_applied}} = not_applied_result
          assert {:ok, {applied_outcome, applied}} = applied_result
          assert Enum.sort([not_applied_outcome, applied_outcome]) == [:created, :updated]
          assert not_applied.id == applied.id
          assert count_records(student, ex) == 1

          # Whichever save came second decided what the record says.
          stored = Repo.get!(StudentExamRecord, applied.id)

          case applied_outcome do
            :updated ->
              assert %StudentExamRecord{
                       application_status: "applied",
                       application_number: ^number
                     } = stored

            :created ->
              assert %StudentExamRecord{
                       application_status: "not_applied",
                       application_number: nil
                     } = stored
          end
        after
          cleanup_unboxed_records(user.id, student.id, ex.id)
        end
      end
    end)
  end

  test "a PATCH waits for the student's upsert lock before it locks the record" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      {user, student} =
        student_fixture(%{student_id: "conc-lock-#{System.unique_integer([:positive])}"})

      ex = create_exam("JEE Conc Lock")

      {:ok, record} =
        StudentExamRecords.create_student_exam_record(%{
          student_id: student.id,
          exam_id: ex.id,
          application_number: "APP#{System.unique_integer([:positive])}"
        })

      parent = self()

      try do
        # Stands in for a POST that holds the lock mid-upsert.
        holder =
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              Repo.transaction(fn ->
                Repo.query!(
                  "SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))",
                  ["student_exam_record_upsert", to_string(student.id)]
                )

                send(parent, :locked)
                receive do: (:release -> :ok)
              end)
            end)
          end)

        assert_receive :locked, 5_000

        patch =
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              StudentExamRecords.update_student_exam_record(record, %{sessions_applied: [1]})
            end)
          end)

        assert Task.yield(patch, 500) == nil

        # The record itself is not locked while the PATCH queues on the
        # student, so the lock order is the upsert's: student, then record.
        assert {:ok, _} =
                 Repo.transaction(fn ->
                   StudentExamRecord
                   |> where([r], r.id == ^record.id)
                   |> lock("FOR UPDATE NOWAIT")
                   |> Repo.one!()
                 end)

        send(holder.pid, :release)
        assert {:ok, :ok} = Task.await(holder)
        assert {:ok, %StudentExamRecord{sessions_applied: [1]}} = Task.await(patch)
      after
        cleanup_unboxed_records(user.id, student.id, ex.id)
      end
    end)
  end

  test "racing a PATCH against a POST for the same record completes both without deadlock" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for _ <- 1..10 do
        {user, student} =
          student_fixture(%{student_id: "conc-pp-#{System.unique_integer([:positive])}"})

        ex = create_exam("JEE Conc PatchPost")
        number = "APP#{System.unique_integer([:positive])}"

        {:ok, record} =
          StudentExamRecords.create_student_exam_record(%{
            student_id: student.id,
            exam_id: ex.id,
            application_number: number,
            sessions_applied: [1, 2]
          })

        try do
          {:ok, _ack} =
            LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, 2))

          {patch_result, post_result} =
            run_barrier_race(
              fn ->
                StudentExamRecords.update_student_exam_record(record, %{sessions_applied: [1]})
              end,
              fn ->
                StudentExamRecords.upsert_student_exam_record(%{
                  student_id: student.id,
                  exam_id: ex.id,
                  application_number: " #{String.downcase(number)} ",
                  exam_roll_no: "ROLL-1"
                })
              end
            )

          assert {:ok, %StudentExamRecord{}} = patch_result
          assert {:ok, {:updated, %StudentExamRecord{id: id}}} = post_result
          assert id == record.id
          assert count_records(student, ex) == 1

          assert %StudentExamRecord{sessions_applied: [1], exam_roll_no: "ROLL-1"} =
                   Repo.get!(StudentExamRecord, record.id)

          assert [] =
                   LmsStudentDocument
                   |> where(
                     [d],
                     d.student_exam_record_id == ^record.id and d.exam_session == 2 and
                       is_nil(d.deleted_at)
                   )
                   |> Repo.all()
        after
          cleanup_unboxed_records(user.id, student.id, ex.id)
        end
      end
    end)
  end

  test "racing an upload against marking not applied never leaves a live file on a not-applied record" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for _ <- 1..5 do
        {user, student} =
          student_fixture(%{student_id: "conc-flip-#{System.unique_integer([:positive])}"})

        ex = create_exam("NEET Conc Flip")

        {:ok, record} =
          StudentExamRecords.create_student_exam_record(%{
            student_id: student.id,
            exam_id: ex.id,
            application_number: "APP#{System.unique_integer([:positive])}"
          })

        try do
          {flip_result, upload_result} =
            run_barrier_race(
              fn ->
                StudentExamRecords.upsert_student_exam_record(%{
                  student_id: student.id,
                  exam_id: ex.id,
                  application_status: "not_applied"
                })
              end,
              fn ->
                LmsStudentDocuments.create_lms_student_document(ack_attrs(student, record, nil))
              end
            )

          assert {:ok, {:updated, %StudentExamRecord{application_status: "not_applied"}}} =
                   flip_result

          live =
            LmsStudentDocument
            |> where([d], d.student_exam_record_id == ^record.id and is_nil(d.deleted_at))
            |> Repo.all()

          assert live == []

          case upload_result do
            {:ok, doc} ->
              # The upload locked the record first, so the flip retired it.
              assert Repo.get!(LmsStudentDocument, doc.id).deleted_at != nil
              history = StudentExamRecordHistory.list_for_record(record.id)

              assert Enum.any?(history, fn h ->
                       h.action == "document_retired" and h.document_id == doc.id and
                         h.changes["reason"] == "marked_not_applied"
                     end)

            {:error, %Ecto.Changeset{} = changeset} ->
              # The flip locked the record first, so the upload was refused.
              assert changeset.errors[:student_exam_record_id]
          end
        after
          cleanup_unboxed_records(user.id, student.id, ex.id)
        end
      end
    end)
  end
end
