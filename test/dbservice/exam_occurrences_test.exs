defmodule Dbservice.ExamOccurrencesTest do
  use Dbservice.DataCase

  alias Dbservice.Exams
  alias Dbservice.Exams.ExamOccurrence

  @unique_index "exam_occurrence_exam_id_year_session_unique_index"

  defp exam(name \\ "JEE Mains") do
    {:ok, exam} = Exams.create_exam(%{name: "#{name} #{System.unique_integer()}"})
    exam
  end

  setup do
    %{exam: exam()}
  end

  describe "registration window" do
    test "stores the opening and closing dates as dates", %{exam: exam} do
      assert {:ok, %ExamOccurrence{} = occurrence} =
               Exams.create_exam_occurrence(%{
                 exam_id: exam.id,
                 year: 2027,
                 exam_session: 1,
                 registration_start_date: "2026-11-01",
                 registration_end_date: "2026-11-28"
               })

      assert occurrence.registration_start_date == ~D[2026-11-01]
      assert occurrence.registration_end_date == ~D[2026-11-28]

      reloaded = Exams.get_exam_occurrence!(occurrence.id)
      assert reloaded.registration_start_date == ~D[2026-11-01]
      assert reloaded.registration_end_date == ~D[2026-11-28]
    end

    test "takes Date structs as well as ISO strings", %{exam: exam} do
      assert {:ok, %ExamOccurrence{registration_end_date: ~D[2026-11-28]}} =
               Exams.create_exam_occurrence(%{
                 exam_id: exam.id,
                 year: 2027,
                 registration_start_date: ~D[2026-11-01],
                 registration_end_date: ~D[2026-11-28]
               })
    end

    test "either date, or both, may be missing while the dates are not announced", %{exam: exam} do
      for {session, dates} <- [
            {1, %{}},
            {2, %{registration_start_date: "2026-11-01"}},
            {3, %{registration_end_date: "2026-11-28"}},
            {4, %{registration_start_date: nil, registration_end_date: ""}}
          ] do
        assert {:ok, %ExamOccurrence{}} =
                 Exams.create_exam_occurrence(
                   Map.merge(%{exam_id: exam.id, year: 2027, exam_session: session}, dates)
                 )
      end
    end

    test "registration may open and close on the same day", %{exam: exam} do
      assert {:ok, %ExamOccurrence{}} =
               Exams.create_exam_occurrence(%{
                 exam_id: exam.id,
                 year: 2027,
                 registration_start_date: "2026-11-28",
                 registration_end_date: "2026-11-28"
               })
    end

    test "rejects a closing date before the opening date", %{exam: exam} do
      assert {:error, changeset} =
               Exams.create_exam_occurrence(%{
                 exam_id: exam.id,
                 year: 2027,
                 registration_start_date: "2026-11-28",
                 registration_end_date: "2026-11-27"
               })

      assert {"cannot be earlier than registration_start_date", _} =
               changeset.errors[:registration_end_date]
    end

    test "rejects a value that is not a calendar date", %{exam: exam} do
      for bad <- ["28-11-2026", "2026-02-30", "28 Nov 2026", "soon", 20_261_128] do
        assert {:error, changeset} =
                 Exams.create_exam_occurrence(%{
                   exam_id: exam.id,
                   year: 2027,
                   registration_start_date: bad,
                   registration_end_date: bad
                 })

        assert {"is invalid", _} = changeset.errors[:registration_start_date]
        assert {"is invalid", _} = changeset.errors[:registration_end_date]
      end
    end

    test "holds an update of one date against the other as stored", %{exam: exam} do
      {:ok, occurrence} =
        Exams.create_exam_occurrence(%{
          exam_id: exam.id,
          year: 2027,
          registration_start_date: "2026-11-01",
          registration_end_date: "2026-11-28"
        })

      assert {:error, changeset} =
               Exams.update_exam_occurrence(occurrence, %{registration_start_date: "2026-12-01"})

      assert changeset.errors[:registration_end_date]

      assert {:error, changeset} =
               Exams.update_exam_occurrence(occurrence, %{registration_end_date: "2026-10-31"})

      assert changeset.errors[:registration_end_date]

      assert {:ok, %ExamOccurrence{registration_end_date: ~D[2026-12-15]}} =
               Exams.update_exam_occurrence(occurrence, %{registration_end_date: "2026-12-15"})
    end

    test "clears the dates", %{exam: exam} do
      {:ok, occurrence} =
        Exams.create_exam_occurrence(%{
          exam_id: exam.id,
          year: 2027,
          registration_start_date: "2026-11-01",
          registration_end_date: "2026-11-28"
        })

      assert {:ok, %ExamOccurrence{registration_start_date: nil, registration_end_date: nil}} =
               Exams.update_exam_occurrence(occurrence, %{
                 registration_start_date: nil,
                 registration_end_date: ""
               })
    end

    test "both columns are dates in the database" do
      assert %{rows: rows} =
               Repo.query!("""
               SELECT column_name, data_type, is_nullable
               FROM information_schema.columns
               WHERE table_name = 'exam_occurrence'
                 AND column_name IN ('registration_start_date', 'registration_end_date')
               ORDER BY column_name
               """)

      assert rows == [
               ["registration_end_date", "date", "YES"],
               ["registration_start_date", "date", "YES"]
             ]
    end
  end

  describe "one occurrence per exam, year and session" do
    test "rejects a second occurrence for the same exam, year and session", %{exam: exam} do
      attrs = %{exam_id: exam.id, year: 2027, exam_session: 1}
      assert {:ok, _} = Exams.create_exam_occurrence(attrs)

      assert {:error, changeset} = Exams.create_exam_occurrence(attrs)

      assert {"already has an occurrence for this year and session", opts} =
               changeset.errors[:exam_id]

      assert opts[:constraint] == :unique
      assert opts[:constraint_name] == @unique_index
    end

    test "rejects a second occurrence without a session for the same exam and year", %{
      exam: exam
    } do
      attrs = %{exam_id: exam.id, year: 2027}
      assert {:ok, %ExamOccurrence{exam_session: nil}} = Exams.create_exam_occurrence(attrs)
      assert {:error, changeset} = Exams.create_exam_occurrence(attrs)
      assert changeset.errors[:exam_id]
    end

    test "counts a missing session as session 0", %{exam: exam} do
      assert {:ok, _} = Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027})

      assert {:error, changeset} =
               Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027, exam_session: 0})

      assert changeset.errors[:exam_id]
    end

    test "allows another session, another year, and another exam", %{exam: exam} do
      assert {:ok, _} =
               Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027, exam_session: 1})

      assert {:ok, _} =
               Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027, exam_session: 2})

      assert {:ok, _} = Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027})

      assert {:ok, _} =
               Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2028, exam_session: 1})

      assert {:ok, _} =
               Exams.create_exam_occurrence(%{
                 exam_id: exam("NEET").id,
                 year: 2027,
                 exam_session: 1
               })
    end

    test "rejects an update that would collide with another occurrence", %{exam: exam} do
      {:ok, _first} =
        Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027, exam_session: 1})

      {:ok, second} =
        Exams.create_exam_occurrence(%{exam_id: exam.id, year: 2027, exam_session: 2})

      assert {:error, changeset} = Exams.update_exam_occurrence(second, %{exam_session: 1})
      assert changeset.errors[:exam_id]

      # Its own key is not a collision.
      assert {:ok, %ExamOccurrence{registration_end_date: ~D[2026-11-28]}} =
               Exams.update_exam_occurrence(second, %{
                 exam_session: 2,
                 registration_end_date: "2026-11-28"
               })
    end

    test "the database holds the rule for a writer that skips the changeset", %{exam: exam} do
      insert = fn session ->
        Repo.query(
          """
          INSERT INTO exam_occurrence (exam_id, year, exam_session, inserted_at, updated_at)
          VALUES ($1, 2027, $2, now(), now())
          """,
          [exam.id, session]
        )
      end

      assert {:ok, _} = insert.(nil)

      assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation, constraint: name}}} =
               Repo.transaction(fn -> Repo.rollback(insert.(nil)) end, mode: :savepoint)
               |> elem(1)

      assert name == @unique_index
    end
  end

  test "still requires the exam and the year", %{exam: exam} do
    assert {:error, changeset} = Exams.create_exam_occurrence(%{exam_session: 1})
    assert changeset.errors[:exam_id]
    assert changeset.errors[:year]

    assert {:error, changeset} =
             Exams.create_exam_occurrence(%{exam_id: exam.id + 1_000_000, year: 2027})

    assert changeset.errors[:exam_id]
  end
end
