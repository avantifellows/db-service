defmodule Dbservice.StudentExamRecordsTest do
  use Dbservice.DataCase

  alias Dbservice.StudentExamRecords
  alias Dbservice.Exams.StudentExamRecord

  import Dbservice.UsersFixtures

  setup do
    record_attrs()
  end

  defp record_attrs do
    {_user, student} = student_fixture()
    {:ok, exam} = Dbservice.Exams.create_exam(%{name: "JEE Main #{System.unique_integer()}"})

    %{
      attrs: %{
        student_id: student.id,
        exam_id: exam.id,
        application_number: "APP#{System.unique_integer([:positive])}"
      }
    }
  end

  defp not_applied_attrs(attrs, extra \\ %{}) do
    attrs
    |> Map.delete(:application_number)
    |> Map.put(:application_status, "not_applied")
    |> Map.merge(extra)
  end

  describe "student exam details" do
    test "create_student_exam_record/1 stores the exam contact details", %{attrs: attrs} do
      assert {:ok,
              %StudentExamRecord{
                exam_email: "student@example.com",
                exam_phone: "9876543210",
                exam_roll_no: "JE26010234",
                exam_year: 2026
              }} =
               StudentExamRecords.create_student_exam_record(
                 Map.merge(attrs, %{
                   exam_email: "  student@example.com  ",
                   exam_phone: "9876543210",
                   exam_roll_no: " JE26010234 ",
                   exam_year: 2026
                 })
               )
    end

    test "create_student_exam_record/1 blanks the string fields to nil", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{exam_email: nil, exam_phone: nil, exam_roll_no: nil}} =
               StudentExamRecords.create_student_exam_record(
                 Map.merge(attrs, %{exam_email: "   ", exam_phone: "", exam_roll_no: " "})
               )
    end

    test "create_student_exam_record/1 rejects an unreachable email", %{attrs: attrs} do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :exam_email, "student.example.com")
               )

      assert {"must be a valid email address", _} = changeset.errors[:exam_email]
    end

    test "create_student_exam_record/1 rejects a phone that is not plain digits", %{attrs: attrs} do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :exam_phone, "+91 98765 43210")
               )

      assert {"must contain only digits", _} = changeset.errors[:exam_phone]
    end

    test "create_student_exam_record/1 rejects a roll number longer than the column", %{
      attrs: attrs
    } do
      # Devanagari: 40 graphemes but 80 codepoints, which varchar(50) counts.
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :exam_roll_no, String.duplicate("नी", 40))
               )

      assert {"should be at most %{count} character(s)", _} = changeset.errors[:exam_roll_no]
    end

    test "create_student_exam_record/1 trims the application number", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{application_number: "APP 42"}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :application_number, "  APP 42\t")
               )
    end

    test "create_student_exam_record/1 rejects an application number longer than the column",
         %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :application_number, String.duplicate("あ", 255))
               )

      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :application_number, String.duplicate("A", 256))
               )

      assert {"should be at most %{count} character(s)", _} =
               changeset.errors[:application_number]
    end

    test "create_student_exam_record/1 rejects an exam year outside the plausible range", %{
      attrs: attrs
    } do
      for year <- [202, 1989, Date.utc_today().year + 2] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(Map.put(attrs, :exam_year, year))

        assert changeset.errors[:exam_year]
      end
    end

    test "update_student_exam_record/2 clears the exam details", %{attrs: attrs} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            exam_email: "student@example.com",
            exam_phone: "9876543210",
            exam_roll_no: "JE26010234",
            exam_year: 2026
          })
        )

      assert {:ok,
              %StudentExamRecord{
                exam_email: nil,
                exam_phone: nil,
                exam_roll_no: nil,
                exam_year: nil
              }} =
               StudentExamRecords.update_student_exam_record(record, %{
                 exam_email: nil,
                 exam_phone: nil,
                 exam_roll_no: nil,
                 exam_year: nil
               })
    end
  end

  describe "sessions applied" do
    test "create_student_exam_record/1 stores the sittings applied for", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{sessions_applied: [1, 2]}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :sessions_applied, [1, 2])
               )
    end

    test "create_student_exam_record/1 stores the sittings as a sorted set", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{sessions_applied: [1, 2]}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :sessions_applied, [2, 1, 2])
               )
    end

    test "create_student_exam_record/1 stores no sitting as nil", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{sessions_applied: nil}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :sessions_applied, [])
               )
    end

    test "create_student_exam_record/1 rejects a session number no exam runs", %{attrs: attrs} do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :sessions_applied, [1, 7])
               )

      assert {"must be session numbers between 1 and 4", _} = changeset.errors[:sessions_applied]
    end

    test "update_student_exam_record/2 clears the sittings", %{attrs: attrs} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(Map.put(attrs, :sessions_applied, [1]))

      assert {:ok, %StudentExamRecord{sessions_applied: nil}} =
               StudentExamRecords.update_student_exam_record(record, %{sessions_applied: []})
    end
  end

  describe "application password ciphertext" do
    @ciphertext "AQICAHhEeGFtcGxlLWttcy1jaXBoZXJ0ZXh0Lw+="

    test "create_student_exam_record/1 stores the ciphertext without plaintext", %{attrs: attrs} do
      assert {:ok,
              %StudentExamRecord{
                application_password_ciphertext: @ciphertext,
                application_password: nil
              }} =
               StudentExamRecords.create_student_exam_record(
                 attrs
                 |> Map.put(:application_password, "plain")
                 |> Map.put(:application_password_ciphertext, @ciphertext)
               )
    end

    test "update_student_exam_record/2 retires the plaintext once ciphertext is written", %{
      attrs: attrs
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.put(attrs, :application_password, "legacy")
        )

      assert record.application_password == "legacy"

      assert {:ok,
              %StudentExamRecord{
                application_password: nil,
                application_password_ciphertext: @ciphertext
              }} =
               StudentExamRecords.update_student_exam_record(record, %{
                 "application_password_ciphertext" => @ciphertext
               })
    end

    test "update_student_exam_record/2 clears both when the ciphertext is cleared", %{
      attrs: attrs
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.put(attrs, :application_password, "legacy")
        )

      assert {:ok,
              %StudentExamRecord{application_password: nil, application_password_ciphertext: nil}} =
               StudentExamRecords.update_student_exam_record(record, %{
                 application_password_ciphertext: nil
               })
    end

    test "update_student_exam_record/2 leaves the plaintext to a writer that does not send ciphertext",
         %{attrs: attrs} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.put(attrs, :application_password, "legacy")
        )

      assert {:ok, %StudentExamRecord{application_password: "legacy"}} =
               StudentExamRecords.update_student_exam_record(record, %{sessions_applied: [1]})
    end

    test "update_student_exam_record/2 drops stale ciphertext when a new plaintext arrives", %{
      attrs: attrs
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.put(attrs, :application_password_ciphertext, @ciphertext)
        )

      assert {:ok,
              %StudentExamRecord{
                application_password: "new-from-legacy-writer",
                application_password_ciphertext: nil
              }} =
               StudentExamRecords.update_student_exam_record(record, %{
                 "application_password" => "new-from-legacy-writer"
               })
    end

    test "update_student_exam_record/2 keeps the ciphertext when a legacy writer echoes a blank plaintext",
         %{attrs: attrs} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.put(attrs, :application_password_ciphertext, @ciphertext)
        )

      for blank <- [nil, "", "   "] do
        assert {:ok, %StudentExamRecord{application_password_ciphertext: @ciphertext}} =
                 StudentExamRecords.update_student_exam_record(record, %{
                   application_password: blank,
                   sessions_applied: [1]
                 })
      end
    end

    test "create_student_exam_record/1 rejects ciphertext that is not base64", %{attrs: attrs} do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :application_password_ciphertext, "plain password!")
               )

      assert {"must be base64-encoded ciphertext", _} =
               changeset.errors[:application_password_ciphertext]
    end

    test "create_student_exam_record/1 rejects ciphertext longer than KMS can produce", %{
      attrs: attrs
    } do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :application_password_ciphertext, String.duplicate("A", 8196))
               )

      assert changeset.errors[:application_password_ciphertext]
    end
  end

  describe "application status" do
    test "a new row is applied unless it says otherwise", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{application_status: "applied"} = record} =
               StudentExamRecords.create_student_exam_record(attrs)

      # The column default covers a writer that never heard of the status.
      assert %{rows: [["applied", nil, nil]]} =
               Repo.query!(
                 "SELECT application_status, not_applied_reason, session_not_applied FROM student_exam_record WHERE id = $1",
                 [record.id]
               )
    end

    test "an applied row still needs an application number", %{attrs: attrs} do
      without_number = Map.delete(attrs, :application_number)

      for extra <- [
            %{},
            %{application_status: "applied"},
            %{application_number: ""},
            %{application_number: "   "},
            %{application_number: nil}
          ] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(Map.merge(without_number, extra))

        assert {"can't be blank", _} = changeset.errors[:application_number]
      end
    end

    test "a not-applied row needs no application number", %{attrs: attrs} do
      for blank <- [:omit, nil, "", "   "] do
        attrs =
          attrs
          |> not_applied_attrs()
          |> then(&if(blank == :omit, do: &1, else: Map.put(&1, :application_number, blank)))

        assert {:ok, %StudentExamRecord{application_status: "not_applied"} = record} =
                 StudentExamRecords.create_student_exam_record(attrs)

        assert record.application_number == nil
      end
    end

    test "a not-applied row refuses an application number sent with it", %{attrs: attrs} do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :application_status, "not_applied")
               )

      assert {"must be blank when application_status is not_applied", _} =
               changeset.errors[:application_number]
    end

    test "a not-applied row refuses sessions sent with it, but takes an empty list", %{
      attrs: attrs
    } do
      not_applied = not_applied_attrs(attrs)

      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(not_applied, :sessions_applied, [1])
               )

      assert {"must be blank when application_status is not_applied", _} =
               changeset.errors[:sessions_applied]

      assert {:ok, %StudentExamRecord{sessions_applied: nil}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(not_applied, :sessions_applied, [])
               )
    end

    test "sessions applied for mean the row is applied", %{attrs: attrs} do
      # The other half of the same rule: sessions cannot arrive on, or stay
      # on, a row that says the student did not apply.
      {:ok, not_applied} =
        StudentExamRecords.create_student_exam_record(not_applied_attrs(attrs))

      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(not_applied, %{sessions_applied: [1]})

      assert changeset.errors[:sessions_applied]

      assert {:ok, %StudentExamRecord{application_status: "applied", sessions_applied: [1]}} =
               StudentExamRecords.update_student_exam_record(not_applied, %{
                 application_status: "applied",
                 application_number: "APP-NOW-APPLIED",
                 sessions_applied: [1]
               })
    end

    test "rejects a status that is not one of the two", %{attrs: attrs} do
      for bad <- ["maybe", "Applied", "NOT_APPLIED", " applied", 1, true] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :application_status, bad)
                 )

        assert changeset.errors[:application_status], "expected #{inspect(bad)} to be rejected"
      end
    end

    test "rejects a null or blank status instead of reading it as the default", %{attrs: attrs} do
      for blank <- [nil, "", "   "] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :application_status, blank)
                 )

        assert {"can't be blank", _} = changeset.errors[:application_status]
      end

      {:ok, not_applied} =
        StudentExamRecords.create_student_exam_record(not_applied_attrs(attrs))

      # On an update too: a blank must not flip the row to the column default.
      for blank <- [nil, "", "   "] do
        assert {:error, changeset} =
                 StudentExamRecords.update_student_exam_record(not_applied, %{
                   "application_status" => blank,
                   "application_number" => "APP-SNEAK"
                 })

        assert {"can't be blank", _} = changeset.errors[:application_status]
      end

      assert Repo.get!(StudentExamRecord, not_applied.id).application_status == "not_applied"
    end

    test "the database refuses a status the changeset would", %{attrs: attrs} do
      assert_raise Postgrex.Error, ~r/student_exam_record_application_status_check/, fn ->
        Repo.query!(
          """
          INSERT INTO student_exam_record
            (student_id, exam_id, application_status, inserted_at, updated_at)
          VALUES ($1, $2, 'maybe', now(), now())
          """,
          [attrs.student_id, attrs.exam_id]
        )
      end
    end

    test "trims the reason and stores a blank one as nil", %{attrs: attrs} do
      not_applied = not_applied_attrs(attrs)

      assert {:ok, %StudentExamRecord{not_applied_reason: "Fee not paid"}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(not_applied, :not_applied_reason, "  Fee not paid \n")
               )

      for blank <- [nil, "", "   "] do
        assert {:ok, %StudentExamRecord{not_applied_reason: nil}} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(not_applied, :not_applied_reason, blank)
                 )
      end
    end

    test "caps the reason at 1000 characters", %{attrs: attrs} do
      not_applied = not_applied_attrs(attrs)

      assert {:ok, %StudentExamRecord{}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(not_applied, :not_applied_reason, String.duplicate("a", 1000))
               )

      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(not_applied, :not_applied_reason, String.duplicate("a", 1001))
               )

      assert {"should be at most %{count} character(s)", _} =
               changeset.errors[:not_applied_reason]
    end

    test "an applied row holds no reason", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{application_status: "applied", not_applied_reason: nil}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :not_applied_reason, "left over from the form")
               )
    end

    test "update_student_exam_record/2 flips applied to not applied and clears the application",
         %{attrs: attrs} do
      ciphertext = "AQICAHhEeGFtcGxlLWttcy1jaXBoZXJ0ZXh0Lw+="

      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            sessions_applied: [1, 2],
            exam_year: 2026,
            exam_roll_no: "JE26010234",
            application_password_ciphertext: ciphertext
          })
        )

      assert {:ok, %StudentExamRecord{} = flipped} =
               StudentExamRecords.update_student_exam_record(record, %{
                 application_status: "not_applied",
                 not_applied_reason: "Changed their mind"
               })

      assert flipped.id == record.id
      assert flipped.application_status == "not_applied"
      assert flipped.not_applied_reason == "Changed their mind"
      assert flipped.application_number == nil
      assert flipped.sessions_applied == nil

      # Only what contradicts "not applied" is cleared. The rest of the row,
      # the password above all, cannot be rebuilt from history, so a mistaken
      # click must not cost it.
      assert flipped.exam_year == 2026
      assert flipped.exam_roll_no == "JE26010234"
      assert flipped.application_password_ciphertext == ciphertext
    end

    test "update_student_exam_record/2 flips not applied to applied only with a number", %{
      attrs: attrs
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          not_applied_attrs(attrs, %{not_applied_reason: "Fee not paid"})
        )

      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(record, %{
                 application_status: "applied"
               })

      assert {"can't be blank", _} = changeset.errors[:application_number]

      assert {:ok, %StudentExamRecord{} = flipped} =
               StudentExamRecords.update_student_exam_record(record, %{
                 application_status: "applied",
                 application_number: "APP-FLIPPED"
               })

      assert flipped.id == record.id
      assert flipped.application_status == "applied"
      assert flipped.application_number == "APP-FLIPPED"
      assert flipped.not_applied_reason == nil
    end

    test "update_student_exam_record/2 clears stale password and roll no when flipping not_applied to applied",
         %{attrs: attrs} do
      ciphertext = "AQICAHhEeGFtcGxlLWttcy1jaXBoZXJ0ZXh0Lw=="

      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            exam_roll_no: "OLD-ROLL",
            application_password_ciphertext: ciphertext
          })
        )

      {:ok, not_applied} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_status: "not_applied",
          not_applied_reason: "Withdrew"
        })

      assert not_applied.exam_roll_no == "OLD-ROLL"
      assert not_applied.application_password_ciphertext == ciphertext

      assert {:ok, %StudentExamRecord{} = reapplied} =
               StudentExamRecords.update_student_exam_record(not_applied, %{
                 application_status: "applied",
                 application_number: "APP-NEW-1"
               })

      assert reapplied.application_status == "applied"
      assert reapplied.application_number == "APP-NEW-1"
      assert reapplied.exam_roll_no == nil
      assert reapplied.application_password == nil
      assert reapplied.application_password_ciphertext == nil

      [_created, _withdrawn, reapplied_entry] =
        Dbservice.StudentExamRecordHistory.list_for_record(record.id)

      assert reapplied_entry.action == "updated"
      assert reapplied_entry.changes["exam_roll_no"] == ["OLD-ROLL", nil]
      assert reapplied_entry.changes["application_password"] == "changed"
      refute Map.has_key?(reapplied_entry.changes, "application_password_ciphertext")
      refute String.contains?(Jason.encode!(reapplied_entry.changes), ciphertext)

      # Legacy plaintext password is also cleared on not_applied -> applied without leaking.
      {:ok, legacy} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            application_number: "APP-LEGACY-#{System.unique_integer([:positive])}",
            application_password: "old-plain-secret",
            exam_roll_no: "OLD-LEGACY-ROLL"
          })
        )

      {:ok, legacy_not_applied} =
        StudentExamRecords.update_student_exam_record(legacy, %{
          application_status: "not_applied"
        })

      assert {:ok, %StudentExamRecord{} = legacy_reapplied} =
               StudentExamRecords.update_student_exam_record(legacy_not_applied, %{
                 "application_status" => "applied",
                 "application_number" => "APP-LEGACY-NEW"
               })

      assert legacy_reapplied.application_password == nil
      assert legacy_reapplied.application_password_ciphertext == nil
      assert legacy_reapplied.exam_roll_no == nil

      [_c, _w, legacy_entry] =
        Dbservice.StudentExamRecordHistory.list_for_record(legacy.id)

      assert legacy_entry.changes["exam_roll_no"] == ["OLD-LEGACY-ROLL", nil]
      assert legacy_entry.changes["application_password"] == "changed"
      refute String.contains?(Jason.encode!(legacy_entry.changes), "old-plain-secret")
    end

    test "update_student_exam_record/2 preserves newly sent password and roll no when flipping not_applied to applied",
         %{attrs: attrs} do
      old_cipher = "AQICAHhvbGQtY2lwaGVydGV4dA=="
      new_cipher = "AQICAHhuZXctY2lwaGVydGV4dA=="

      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            exam_roll_no: "OLD-ROLL",
            application_password_ciphertext: old_cipher
          })
        )

      {:ok, not_applied} =
        StudentExamRecords.update_student_exam_record(record, %{
          application_status: "not_applied"
        })

      assert {:ok, %StudentExamRecord{} = reapplied} =
               StudentExamRecords.update_student_exam_record(not_applied, %{
                 application_status: "applied",
                 application_number: "APP-NEW-2",
                 exam_roll_no: "NEW-ROLL",
                 application_password_ciphertext: new_cipher
               })

      assert reapplied.application_status == "applied"
      assert reapplied.application_number == "APP-NEW-2"
      assert reapplied.exam_roll_no == "NEW-ROLL"
      assert reapplied.application_password == nil
      assert reapplied.application_password_ciphertext == new_cipher
    end

    test "update_student_exam_record/2 keeps password and roll no on applied -> applied application_number fix",
         %{attrs: attrs} do
      ciphertext = "AQICAHhrZWVwLW1lLXVuc2NhdGhlZA=="

      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            exam_roll_no: "KEEP-ROLL",
            application_password_ciphertext: ciphertext
          })
        )

      assert {:ok, %StudentExamRecord{} = fixed} =
               StudentExamRecords.update_student_exam_record(record, %{
                 application_number: "APP-TYPO-FIX"
               })

      assert fixed.application_number == "APP-TYPO-FIX"
      assert fixed.exam_roll_no == "KEEP-ROLL"
      assert fixed.application_password_ciphertext == ciphertext

      assert {:ok, %StudentExamRecord{} = fixed_with_status} =
               StudentExamRecords.update_student_exam_record(fixed, %{
                 application_status: "applied",
                 application_number: "APP-TYPO-FIX-2"
               })

      assert fixed_with_status.application_number == "APP-TYPO-FIX-2"
      assert fixed_with_status.exam_roll_no == "KEEP-ROLL"
      assert fixed_with_status.application_password_ciphertext == ciphertext
    end

    test "database CHECK constraint rejects not_applied rows carrying application_number or sessions_applied",
         %{attrs: attrs} do
      assert_raise Postgrex.Error, ~r/student_exam_record_not_applied_fields_check/, fn ->
        Repo.query!(
          """
          INSERT INTO student_exam_record
            (student_id, exam_id, application_status, application_number, inserted_at, updated_at)
          VALUES ($1, $2, 'not_applied', 'SHOULD-FAIL', now(), now())
          """,
          [attrs.student_id, attrs.exam_id]
        )
      end

      assert_raise Postgrex.Error, ~r/student_exam_record_not_applied_fields_check/, fn ->
        Repo.query!(
          """
          INSERT INTO student_exam_record
            (student_id, exam_id, application_status, sessions_applied, inserted_at, updated_at)
          VALUES ($1, $2, 'not_applied', ARRAY[1], now(), now())
          """,
          [attrs.student_id, attrs.exam_id]
        )
      end

      %{rows: [[id]]} =
        Repo.query!(
          """
          INSERT INTO student_exam_record
            (student_id, exam_id, application_status, application_number, sessions_applied, inserted_at, updated_at)
          VALUES ($1, $2, 'not_applied', NULL, NULL, now(), now())
          RETURNING id
          """,
          [attrs.student_id, attrs.exam_id]
        )

      assert_raise Postgrex.Error, ~r/student_exam_record_not_applied_fields_check/, fn ->
        Repo.query!(
          "UPDATE student_exam_record SET application_number = 'LATER' WHERE id = $1",
          [id]
        )
      end

      assert_raise Postgrex.Error, ~r/student_exam_record_not_applied_fields_check/, fn ->
        Repo.query!(
          "UPDATE student_exam_record SET sessions_applied = ARRAY[2] WHERE id = $1",
          [id]
        )
      end
    end

    test "update_student_exam_record/2 leaves the status alone when it is not sent", %{
      attrs: attrs
    } do
      {:ok, not_applied} =
        StudentExamRecords.create_student_exam_record(
          not_applied_attrs(attrs, %{not_applied_reason: "Fee not paid"})
        )

      # A number alone does not turn the row into an application.
      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(not_applied, %{
                 application_number: "APP-NO-STATUS"
               })

      assert changeset.errors[:application_number]

      assert {:ok,
              %StudentExamRecord{
                application_status: "not_applied",
                not_applied_reason: "No longer interested",
                exam_year: 2026
              }} =
               StudentExamRecords.update_student_exam_record(not_applied, %{
                 not_applied_reason: "No longer interested",
                 exam_year: 2026
               })

      {:ok, applied} = StudentExamRecords.create_student_exam_record(attrs)

      assert {:ok, %StudentExamRecord{application_status: "applied", not_applied_reason: nil}} =
               StudentExamRecords.update_student_exam_record(applied, %{
                 not_applied_reason: "ignored on an applied row"
               })
    end
  end

  describe "sessions not applied for" do
    test "one row holds a session applied for beside one that is not", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{} = record} =
               StudentExamRecords.create_student_exam_record(
                 Map.merge(attrs, %{
                   sessions_applied: [1],
                   session_not_applied: %{"2" => %{"reason" => "  Fee not paid  "}}
                 })
               )

      assert record.application_status == "applied"
      assert record.sessions_applied == [1]
      assert record.session_not_applied == %{"2" => %{"reason" => "Fee not paid"}}

      # And reads back from jsonb in the same shape.
      assert Repo.get!(StudentExamRecord, record.id).session_not_applied ==
               %{"2" => %{"reason" => "Fee not paid"}}
    end

    test "a session without a reason is stored with a nil reason", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{session_not_applied: stored}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :session_not_applied, %{
                   "1" => %{},
                   "2" => %{"reason" => nil},
                   "3" => %{"reason" => "   "},
                   "4" => %{"reason" => ""}
                 })
               )

      assert stored == %{
               "1" => %{"reason" => nil},
               "2" => %{"reason" => nil},
               "3" => %{"reason" => nil},
               "4" => %{"reason" => nil}
             }
    end

    test "every session not applied for sits on a not-applied row", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{application_status: "not_applied"} = record} =
               StudentExamRecords.create_student_exam_record(
                 not_applied_attrs(attrs, %{
                   session_not_applied: %{
                     "1" => %{"reason" => "Fee not paid"},
                     "2" => %{"reason" => nil}
                   }
                 })
               )

      assert record.sessions_applied == nil
      assert map_size(record.session_not_applied) == 2
    end

    test "stores no session as nil", %{attrs: attrs} do
      for empty <- [%{}, nil] do
        assert {:ok, %StudentExamRecord{session_not_applied: nil}} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :session_not_applied, empty)
                 )
      end
    end

    test "rejects a key that is not a session number", %{attrs: attrs} do
      for key <- ["0", "5", "01", " 1", "one", "", 2, :"2"] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :session_not_applied, %{key => %{"reason" => nil}})
                 )

        assert {"keys must be session numbers between 1 and 4", _} =
                 changeset.errors[:session_not_applied],
               "expected key #{inspect(key)} to be rejected"
      end
    end

    test "rejects a session that is not an object with only a reason", %{attrs: attrs} do
      for entry <- [
            "Fee not paid",
            nil,
            true,
            ["Fee not paid"],
            %{"reason" => 5},
            %{"reason" => ["Fee not paid"]},
            %{"reason" => %{"text" => "Fee not paid"}},
            %{"reason" => "Fee not paid", "by" => "principal"},
            %{"note" => "Fee not paid"},
            %{reason: "Fee not paid"}
          ] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :session_not_applied, %{"2" => entry})
                 )

        assert {~s(each session must be an object with only an optional "reason" string), _} =
                 changeset.errors[:session_not_applied],
               "expected entry #{inspect(entry)} to be rejected"
      end
    end

    test "rejects a value that is not an object", %{attrs: attrs} do
      for value <- ["2", 2, [2], [%{"2" => %{}}]] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :session_not_applied, value)
                 )

        assert {"is invalid", _} = changeset.errors[:session_not_applied]
      end
    end

    test "rejects a struct instead of raising on it", %{attrs: attrs} do
      # The :map type casts a struct; an internal caller can hand one in.
      for value <- [~D[2027-01-01], %URI{path: "2"}] do
        assert {:error, changeset} =
                 StudentExamRecords.create_student_exam_record(
                   Map.put(attrs, :session_not_applied, value)
                 )

        assert {"is invalid", _} = changeset.errors[:session_not_applied]
      end
    end

    test "caps a session's reason at 1000 characters", %{attrs: attrs} do
      assert {:ok, %StudentExamRecord{}} =
               StudentExamRecords.create_student_exam_record(
                 Map.put(attrs, :session_not_applied, %{
                   "2" => %{"reason" => String.duplicate("a", 1000)}
                 })
               )

      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 attrs
                 |> Map.put(:application_number, "APP#{System.unique_integer([:positive])}")
                 |> Map.put(:session_not_applied, %{
                   "2" => %{"reason" => String.duplicate("a", 1001)}
                 })
               )

      assert {"reasons should be at most 1000 character(s)", _} =
               changeset.errors[:session_not_applied]
    end

    test "rejects a session that is both applied for and not", %{attrs: attrs} do
      assert {:error, changeset} =
               StudentExamRecords.create_student_exam_record(
                 Map.merge(attrs, %{
                   sessions_applied: [1, 2],
                   session_not_applied: %{"2" => %{"reason" => "Fee not paid"}}
                 })
               )

      assert {"must not include a session that is in sessions_applied (2)", _} =
               changeset.errors[:session_not_applied]
    end

    test "holds an update of one side against the other side as stored", %{attrs: attrs} do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            sessions_applied: [1],
            session_not_applied: %{"2" => %{"reason" => "Fee not paid"}}
          })
        )

      # Session 1 is stored as applied for.
      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(record, %{
                 session_not_applied: %{"1" => %{}, "2" => %{}}
               })

      assert changeset.errors[:session_not_applied]

      # Session 2 is stored as not applied for.
      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(record, %{sessions_applied: [1, 2]})

      assert changeset.errors[:session_not_applied]

      # Moving Session 2 across takes both sides in one request.
      assert {:ok, %StudentExamRecord{sessions_applied: [1, 2], session_not_applied: nil}} =
               StudentExamRecords.update_student_exam_record(record, %{
                 sessions_applied: [1, 2],
                 session_not_applied: %{}
               })
    end

    test "update_student_exam_record/2 moves a session from applied to not applied", %{
      attrs: attrs
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(Map.put(attrs, :sessions_applied, [1, 2]))

      assert {:ok, %StudentExamRecord{} = updated} =
               StudentExamRecords.update_student_exam_record(record, %{
                 sessions_applied: [1],
                 session_not_applied: %{"2" => %{"reason" => "Clashes with boards"}}
               })

      assert updated.application_status == "applied"
      assert updated.application_number == record.application_number
      assert updated.sessions_applied == [1]
      assert updated.session_not_applied == %{"2" => %{"reason" => "Clashes with boards"}}
    end

    test "flipping the row to not applied keeps what was said about each session", %{
      attrs: attrs
    } do
      {:ok, record} =
        StudentExamRecords.create_student_exam_record(
          Map.merge(attrs, %{
            sessions_applied: [1],
            session_not_applied: %{"2" => %{"reason" => "Fee not paid"}}
          })
        )

      assert {:ok, %StudentExamRecord{} = flipped} =
               StudentExamRecords.update_student_exam_record(record, %{
                 application_status: "not_applied",
                 session_not_applied: %{
                   "1" => %{"reason" => "Withdrew"},
                   "2" => %{"reason" => "Fee not paid"}
                 }
               })

      assert flipped.sessions_applied == nil
      assert flipped.application_number == nil

      assert flipped.session_not_applied == %{
               "1" => %{"reason" => "Withdrew"},
               "2" => %{"reason" => "Fee not paid"}
             }
    end
  end

  describe "upsert_student_exam_record/2" do
    defp rows_for(attrs) do
      StudentExamRecord
      |> where([r], r.student_id == ^attrs.student_id and r.exam_id == ^attrs.exam_id)
      |> order_by([r], asc: r.id)
      |> Repo.all()
    end

    test "creates an applied row, then updates it by application number", %{attrs: attrs} do
      assert {:ok, {:created, created}} = StudentExamRecords.upsert_student_exam_record(attrs)

      assert {:ok, {:updated, updated}} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.put(attrs, :sessions_applied, [1])
               )

      assert updated.id == created.id
      assert updated.sessions_applied == [1]
      assert [_only] = rows_for(attrs)
    end

    test "refuses an applied row without a number, even when the exam already has a row", %{
      attrs: attrs
    } do
      {:ok, {:created, existing}} = StudentExamRecords.upsert_student_exam_record(attrs)

      for status <- [%{}, %{application_status: "applied"}] do
        assert {:error, changeset} =
                 attrs
                 |> Map.delete(:application_number)
                 |> Map.merge(status)
                 |> Map.put(:exam_roll_no, "SHOULD-NOT-LAND")
                 |> StudentExamRecords.upsert_student_exam_record()

        assert {"can't be blank", _} = changeset.errors[:application_number]
      end

      assert [%StudentExamRecord{id: id, exam_roll_no: nil}] = rows_for(attrs)
      assert id == existing.id
    end

    test "creates a not-applied row without a number and writes its history", %{attrs: attrs} do
      assert {:ok, {:created, record}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{exam_year: 2027, not_applied_reason: "Fee not paid"}),
                 source: "nvs_exam_data",
                 actor_email: "principal@avantifellows.org"
               )

      assert record.application_status == "not_applied"
      assert record.application_number == nil
      assert record.not_applied_reason == "Fee not paid"

      assert [entry] = Dbservice.StudentExamRecordHistory.list_for_record(record.id)
      assert entry.action == "created"
      assert entry.source == "nvs_exam_data"
      assert entry.actor_email == "principal@avantifellows.org"
      assert entry.changes["application_status"] == [nil, "not_applied"]
      assert entry.changes["not_applied_reason"] == [nil, "Fee not paid"]
    end

    test "a repeated not-applied save updates the one row and logs the change", %{attrs: attrs} do
      first = not_applied_attrs(attrs, %{exam_year: 2027})

      assert {:ok, {:created, created}} = StudentExamRecords.upsert_student_exam_record(first)

      assert {:ok, {:updated, same}} = StudentExamRecords.upsert_student_exam_record(first)

      assert {:ok, {:updated, updated}} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.put(first, :not_applied_reason, "Fee not paid")
               )

      assert same.id == created.id
      assert updated.id == created.id
      assert updated.not_applied_reason == "Fee not paid"
      assert [_only] = rows_for(attrs)

      # The identical save in the middle changed nothing, so it logged nothing.
      assert [%{action: "created"}, %{action: "updated", changes: changes}] =
               Dbservice.StudentExamRecordHistory.list_for_record(created.id)

      assert changes == %{"not_applied_reason" => [nil, "Fee not paid"]}
    end

    test "matches a not-applied row on its year, and a missing year on a missing year", %{
      attrs: attrs
    } do
      assert {:ok, {:created, no_year}} =
               StudentExamRecords.upsert_student_exam_record(not_applied_attrs(attrs))

      assert {:ok, {:created, y2026}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{exam_year: 2026})
               )

      assert {:ok, {:created, y2027}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{exam_year: 2027})
               )

      assert Enum.uniq([no_year.id, y2026.id, y2027.id]) == [no_year.id, y2026.id, y2027.id]

      assert {:ok, {:updated, %StudentExamRecord{id: id, not_applied_reason: "none"}}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{not_applied_reason: "none"})
               )

      assert id == no_year.id

      assert {:ok, {:updated, %StudentExamRecord{id: id, not_applied_reason: "2026"}}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{exam_year: "2026", not_applied_reason: "2026"})
               )

      assert id == y2026.id
      assert length(rows_for(attrs)) == 3
    end

    test "a not-applied save does not touch another student's or another exam's row", %{
      attrs: attrs
    } do
      %{attrs: other} = record_attrs()

      {:ok, {:created, other_student_row}} =
        StudentExamRecords.upsert_student_exam_record(%{other | exam_id: attrs.exam_id})

      {:ok, {:created, other_exam_row}} =
        StudentExamRecords.upsert_student_exam_record(%{other | student_id: attrs.student_id})

      assert {:ok, {:created, record}} =
               StudentExamRecords.upsert_student_exam_record(not_applied_attrs(attrs))

      assert record.id not in [other_student_row.id, other_exam_row.id]
      assert Repo.get!(StudentExamRecord, other_student_row.id).application_status == "applied"
      assert Repo.get!(StudentExamRecord, other_exam_row.id).application_status == "applied"
    end

    test "a not-applied save flips the applied row for that exam and year", %{attrs: attrs} do
      {:ok, {:created, applied}} =
        StudentExamRecords.upsert_student_exam_record(
          Map.merge(attrs, %{exam_year: 2027, sessions_applied: [1, 2]})
        )

      assert {:ok, {:updated, flipped}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{exam_year: 2027, not_applied_reason: "Withdrew"})
               )

      assert flipped.id == applied.id
      assert flipped.application_status == "not_applied"
      assert flipped.application_number == nil
      assert flipped.sessions_applied == nil
      assert flipped.not_applied_reason == "Withdrew"
      assert [_only] = rows_for(attrs)
    end

    test "an applied save claims the not-applied row for that exam and year", %{attrs: attrs} do
      {:ok, {:created, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{exam_year: 2027, not_applied_reason: "Fee not paid"})
        )

      assert {:ok, {:updated, claimed}} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.merge(attrs, %{application_status: "applied", exam_year: 2027})
               )

      assert claimed.id == not_applied.id
      assert claimed.application_status == "applied"
      assert claimed.application_number == attrs.application_number
      assert claimed.not_applied_reason == nil
      assert [_only] = rows_for(attrs)

      assert [_created, %{action: "updated", changes: changes}] =
               Dbservice.StudentExamRecordHistory.list_for_record(claimed.id)

      assert changes == %{
               "application_status" => ["not_applied", "applied"],
               "application_number" => [nil, attrs.application_number],
               "not_applied_reason" => ["Fee not paid", nil]
             }
    end

    test "a save that names no status is applied, also on a not-applied row", %{attrs: attrs} do
      {:ok, {:created, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(not_applied_attrs(attrs))

      # A writer that predates the status, with string keys as a request has.
      legacy = %{
        "student_id" => attrs.student_id,
        "exam_id" => attrs.exam_id,
        "application_number" => attrs.application_number
      }

      assert {:ok, {:updated, claimed}} = StudentExamRecords.upsert_student_exam_record(legacy)

      assert claimed.id == not_applied.id
      assert claimed.application_status == "applied"
      assert claimed.application_number == attrs.application_number
      assert [_only] = rows_for(attrs)
    end

    test "an applied save does not claim a not-applied row of another year", %{attrs: attrs} do
      {:ok, {:created, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{exam_year: 2026})
        )

      assert {:ok, {:created, applied}} =
               StudentExamRecords.upsert_student_exam_record(Map.put(attrs, :exam_year, 2027))

      assert applied.id != not_applied.id
      assert Repo.get!(StudentExamRecord, not_applied.id).application_status == "not_applied"
    end

    test "an applied save with a new number leaves an applied row with another number alone", %{
      attrs: attrs
    } do
      # Two applications for one exam is what a second number has always meant.
      {:ok, {:created, first}} = StudentExamRecords.upsert_student_exam_record(attrs)

      assert {:ok, {:created, second}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 attrs
                 | application_number: "APP-SECOND-#{System.unique_integer([:positive])}"
               })

      assert second.id != first.id
      assert Repo.get!(StudentExamRecord, first.id).application_number == attrs.application_number
    end

    test "prefers the not-applied row when the exam and year have more than one row", %{
      attrs: attrs
    } do
      # Reachable only through PATCH, which does not look for an existing row.
      {:ok, applied} = StudentExamRecords.create_student_exam_record(attrs)

      {:ok, not_applied} =
        StudentExamRecords.create_student_exam_record(not_applied_attrs(attrs))

      assert applied.id < not_applied.id

      assert {:ok, {:updated, %StudentExamRecord{id: id}}} =
               StudentExamRecords.upsert_student_exam_record(
                 not_applied_attrs(attrs, %{not_applied_reason: "Fee not paid"})
               )

      assert id == not_applied.id
      assert Repo.get!(StudentExamRecord, applied.id).application_status == "applied"
      assert length(rows_for(attrs)) == 2
    end

    test "answers a changeset for a request it cannot look up", %{attrs: attrs} do
      for bad <- [
            %{student_id: nil},
            %{student_id: "not-a-number"},
            %{exam_id: nil},
            %{exam_id: "not-a-number"},
            %{exam_year: "next year"}
          ] do
        assert {:error, %Ecto.Changeset{valid?: false}} =
                 StudentExamRecords.upsert_student_exam_record(
                   Map.merge(not_applied_attrs(attrs), bad)
                 )
      end

      assert rows_for(attrs) == []
    end

    test "updates the oldest of several rows sharing an application number", %{attrs: attrs} do
      # PATCH never looks for an existing number, and nothing in the database
      # stops two rows sharing one.
      {:ok, oldest} = StudentExamRecords.create_student_exam_record(attrs)
      {:ok, newer} = StudentExamRecords.create_student_exam_record(attrs)
      assert oldest.id < newer.id

      assert {:ok, {:updated, %StudentExamRecord{id: id, sessions_applied: [1]}}} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.put(attrs, :sessions_applied, [1])
               )

      assert id == oldest.id
      assert Repo.get!(StudentExamRecord, newer.id).sessions_applied == nil
      assert length(rows_for(attrs)) == 2
    end

    test "finds the row by its number trimmed and case-insensitively", %{attrs: attrs} do
      {:ok, {:created, created}} =
        StudentExamRecords.upsert_student_exam_record(%{attrs | application_number: "CASE999"})

      assert {:ok, {:updated, updated}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 attrs
                 | application_number: " case999 "
               })

      assert updated.id == created.id
      assert updated.application_number == "case999"
      assert [_only] = rows_for(attrs)
    end

    test "finds a legacy row whose stored number still carries whitespace", %{attrs: attrs} do
      {:ok, {:created, created}} = StudentExamRecords.upsert_student_exam_record(attrs)

      Repo.update_all(where(StudentExamRecord, id: ^created.id),
        set: [application_number: "  LEGACY77  "]
      )

      assert {:ok, {:updated, %StudentExamRecord{id: id, application_number: "legacy77"}}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 attrs
                 | application_number: "legacy77"
               })

      assert id == created.id
      assert [_only] = rows_for(attrs)
    end

    test "an applied save claiming a not-applied row drops the sittings it applies for", %{
      attrs: attrs
    } do
      {:ok, {:created, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{
            exam_year: 2027,
            session_not_applied: %{"1" => %{"reason" => "Missed"}, "2" => %{"reason" => "Boards"}}
          })
        )

      assert {:ok, {:updated, claimed}} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.merge(attrs, %{exam_year: 2027, sessions_applied: [1]})
               )

      assert claimed.id == not_applied.id
      assert claimed.application_status == "applied"
      assert claimed.sessions_applied == [1]
      assert claimed.session_not_applied == %{"2" => %{"reason" => "Boards"}}
      assert [_only] = rows_for(attrs)

      assert [_created, %{action: "updated", changes: changes}] =
               Dbservice.StudentExamRecordHistory.list_for_record(claimed.id)

      assert changes["session_not_applied"] == [
               %{"1" => %{"reason" => "Missed"}, "2" => %{"reason" => "Boards"}},
               %{"2" => %{"reason" => "Boards"}}
             ]
    end

    test "an applied save claiming a not-applied row clears the last sitting it held", %{
      attrs: attrs
    } do
      # String keys, as a request has.
      {:ok, {:created, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{session_not_applied: %{"1" => %{"reason" => "Missed"}}})
        )

      legacy = %{
        "student_id" => attrs.student_id,
        "exam_id" => attrs.exam_id,
        "application_number" => attrs.application_number,
        "sessions_applied" => [1]
      }

      assert {:ok, {:updated, claimed}} = StudentExamRecords.upsert_student_exam_record(legacy)

      assert claimed.id == not_applied.id
      assert claimed.application_status == "applied"
      assert claimed.sessions_applied == [1]
      assert claimed.session_not_applied == nil
    end

    test "a save that sends both sides still refuses a sitting on both", %{attrs: attrs} do
      {:ok, {:created, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{session_not_applied: %{"1" => %{"reason" => "Missed"}}})
        )

      assert {:error, changeset} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.merge(attrs, %{
                   sessions_applied: [1],
                   session_not_applied: %{"1" => %{"reason" => "Missed"}}
                 })
               )

      assert {"must not include a session that is in sessions_applied (1)", _} =
               changeset.errors[:session_not_applied]

      # A PATCH says only what it changes, so it is held against the row.
      assert {:error, changeset} =
               StudentExamRecords.update_student_exam_record(not_applied, %{
                 application_status: "applied",
                 application_number: attrs.application_number,
                 sessions_applied: [1]
               })

      assert changeset.errors[:session_not_applied]

      assert [%StudentExamRecord{application_status: "not_applied"}] = rows_for(attrs)
    end

    test "refuses a not-applied save that carries a number, and changes nothing", %{attrs: attrs} do
      {:ok, {:created, applied}} = StudentExamRecords.upsert_student_exam_record(attrs)

      assert {:error, changeset} =
               StudentExamRecords.upsert_student_exam_record(
                 Map.put(attrs, :application_status, "not_applied")
               )

      assert changeset.errors[:application_number]

      assert [%StudentExamRecord{id: id, application_status: "applied"}] = rows_for(attrs)
      assert id == applied.id
    end

    test "claiming a not-applied row clears stale password and roll no unless provided", %{
      attrs: attrs
    } do
      old_cipher = "AQICAHhzdGFsZS11cHNlcnQtY2lwaGVy"
      new_cipher = "AQICAHhmcmVzaC11cHNlcnQtY2lwaGVy"

      {:ok, {:created, applied}} =
        StudentExamRecords.upsert_student_exam_record(
          Map.merge(attrs, %{
            exam_year: 2027,
            exam_roll_no: "STALE-ROLL",
            application_password_ciphertext: old_cipher
          })
        )

      {:ok, {:updated, not_applied}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{exam_year: 2027, not_applied_reason: "Withdrew"})
        )

      assert not_applied.id == applied.id
      assert not_applied.exam_roll_no == "STALE-ROLL"
      assert not_applied.application_password_ciphertext == old_cipher

      # Re-applying via POST upsert without password or roll no clears both.
      assert {:ok, {:updated, claimed}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 "student_id" => attrs.student_id,
                 "exam_id" => attrs.exam_id,
                 "exam_year" => 2027,
                 "application_number" => "APP-CLAIMED-1"
               })

      assert claimed.id == applied.id
      assert claimed.application_status == "applied"
      assert claimed.application_number == "APP-CLAIMED-1"
      assert claimed.exam_roll_no == nil
      assert claimed.application_password == nil
      assert claimed.application_password_ciphertext == nil

      [_created, _withdrawn, claimed_entry] =
        Dbservice.StudentExamRecordHistory.list_for_record(claimed.id)

      assert claimed_entry.changes["exam_roll_no"] == ["STALE-ROLL", nil]
      assert claimed_entry.changes["application_password"] == "changed"
      refute Map.has_key?(claimed_entry.changes, "application_password_ciphertext")
      refute String.contains?(Jason.encode!(claimed_entry.changes), old_cipher)

      # Re-applying with newly sent password and roll no preserves the new values.
      {:ok, {:updated, _}} =
        StudentExamRecords.upsert_student_exam_record(
          Map.merge(attrs, %{
            exam_year: 2027,
            application_number: "APP-CLAIMED-1",
            exam_roll_no: "OLDER-ROLL",
            application_password: "legacy-plain-password"
          })
        )

      {:ok, {:updated, withdrawn_again}} =
        StudentExamRecords.upsert_student_exam_record(
          not_applied_attrs(attrs, %{exam_year: 2027})
        )

      assert withdrawn_again.application_password == "legacy-plain-password"

      assert {:ok, {:updated, reclaimed}} =
               StudentExamRecords.upsert_student_exam_record(%{
                 "student_id" => attrs.student_id,
                 "exam_id" => attrs.exam_id,
                 "exam_year" => 2027,
                 "application_number" => "APP-CLAIMED-2",
                 "exam_roll_no" => "FRESH-ROLL",
                 "application_password_ciphertext" => new_cipher
               })

      assert reclaimed.id == applied.id
      assert reclaimed.exam_roll_no == "FRESH-ROLL"
      assert reclaimed.application_password == nil
      assert reclaimed.application_password_ciphertext == new_cipher
    end
  end
end
