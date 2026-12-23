defmodule Dbservice.DataImport.ImportWorkerTest do
  use Dbservice.DataCase
  use Oban.Testing, repo: Dbservice.Repo

  alias Dbservice.DataImport.ImportWorker
  alias Dbservice.DataImport
  alias Dbservice.Users
  import Dbservice.DataImportFixtures
  import Dbservice.UsersFixtures

  setup do
    # Create required entities for the test
    auth_group = create_test_auth_group()
    school = create_test_school()
    grade = create_test_grade()
    batch = create_test_batch()

    # Clean up any existing test files
    on_exit(fn ->
      cleanup_test_csv("test_student_import.csv")
      cleanup_test_csv("invalid_student_import.csv")
      cleanup_test_csv("batch_metadata_import.csv")
    end)

    # Store IDs for use in CSV content
    %{
      auth_group_id: auth_group.id,
      school_id: school.id,
      grade_id: grade.id,
      batch_id: batch.id
    }
  end

  describe "perform/1" do
    test "processes a successful student import", %{
      auth_group_id: auth_group_id,
      school_id: school_id,
      grade_id: grade_id,
      batch_id: batch_id
    } do
      # Get the created entities to access their field values
      auth_group = Dbservice.AuthGroups.get_auth_group!(auth_group_id)
      school = Dbservice.Schools.get_school!(school_id)
      grade = Dbservice.Grades.get_grade(grade_id)
      batch = Dbservice.Batches.get_batch!(batch_id)

      # Create test CSV file with actual entity field values
      # Use: auth_group.name, school.code, grade.number, batch.batch_id
      csv_content =
        valid_student_csv_content(auth_group.name, school.code, grade.number, batch.batch_id)

      filename = create_test_csv("test_student_import.csv", csv_content)

      # Create import record
      import_record =
        import_fixture(%{
          filename: filename,
          type: "student",
          status: "pending"
        })

      # Create the Oban job
      job = %Oban.Job{args: %{"id" => import_record.id}}

      # Execute the worker
      assert :ok = perform_job(ImportWorker, job.args)

      # Verify import was processed
      updated_import = DataImport.get_import!(import_record.id)
      assert updated_import.status in ["completed", "processing"]
      assert updated_import.total_rows > 0

      # Validate that students were actually created by searching for them
      student1 = Users.get_student_by_student_id("STU001")
      student2 = Users.get_student_by_student_id("STU002")

      assert student1 != nil, "Student with ID STU001 should be created"
      assert student2 != nil, "Student with ID STU002 should be created"

      # Verify student details match CSV data
      assert student1.student_id == "STU001"
      assert student2.student_id == "STU002"

      # Verify associated user records exist and have correct data
      user1 = Users.get_user!(student1.user_id)
      user2 = Users.get_user!(student2.user_id)
      assert user1.first_name == "John"
      assert user1.last_name == "Doe"
      assert user1.email == "john.doe@email.com"

      assert user2.first_name == "Jane"
      assert user2.last_name == "Smith"
      assert user2.email == "jane.smith@email.com"
    end

    test "alumni_addition import keeps the alumni's history" do
      {_user, student} = student_fixture()

      alumni =
        Dbservice.Repo.insert!(%Dbservice.Alumnis.Alumni{
          student_id: student.id,
          ug_status: "Pursuing"
        })

      filename =
        create_test_csv(
          "alumni_journey_import.csv",
          "student_id,ug_status\n#{student.student_id},Completed\n"
        )

      on_exit(fn -> cleanup_test_csv("alumni_journey_import.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "alumni_addition", status: "pending"})

      assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})

      assert Dbservice.Alumnis.get_alumni(alumni.id).ug_status == "Completed"

      rows =
        Dbservice.Repo.all(
          from(j in Dbservice.Alumnis.AlumniJourney,
            where: j.alumni_id == ^alumni.id,
            order_by: j.id
          )
        )

      assert [
               %{source: "initial", data: %{"ug_status" => "Pursuing"}},
               %{source: "bulk_upload", actor_role: "import", changed_fields: ["ug_status"]}
             ] = rows
    end

    test "alumni_addition import finds the student by user_id and keeps the notes" do
      {user, student} = student_fixture()

      alumni =
        Dbservice.Repo.insert!(%Dbservice.Alumnis.Alumni{
          student_id: student.id,
          ug_status: "Completed"
        })

      filename =
        create_test_csv(
          "alumni_notes_import.csv",
          "user_id,student_id,ug_status,notes\n" <>
            "#{user.id},#{student.student_id},Completed, Called; no change \n"
        )

      on_exit(fn -> cleanup_test_csv("alumni_notes_import.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "alumni_addition", status: "pending"})

      assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})

      assert Dbservice.Alumnis.get_alumni(alumni.id).user_id == user.id

      assert [
               %{source: "initial"},
               %{source: "bulk_upload", notes: "Called; no change", changed_fields: []}
             ] =
               Dbservice.Repo.all(
                 from(j in Dbservice.Alumnis.AlumniJourney,
                   where: j.alumni_id == ^alumni.id,
                   order_by: j.id
                 )
               )
    end

    test "alumni_addition import does not repeat notes when the same sheet is uploaded again" do
      {user, student} = student_fixture()

      alumni =
        Dbservice.Repo.insert!(%Dbservice.Alumnis.Alumni{
          student_id: student.id,
          ug_status: "Completed"
        })

      csv = "user_id,ug_status,notes\n#{user.id},Completed,Called; no change\n"

      for name <- ["alumni_repeat_1.csv", "alumni_repeat_2.csv"] do
        filename = create_test_csv(name, csv)
        on_exit(fn -> cleanup_test_csv(name) end)

        import_record =
          import_fixture(%{filename: filename, type: "alumni_addition", status: "pending"})

        assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})
      end

      assert [%{source: "initial"}, %{source: "bulk_upload", notes: "Called; no change"}] =
               Dbservice.Repo.all(
                 from(j in Dbservice.Alumnis.AlumniJourney,
                   where: j.alumni_id == ^alumni.id,
                   order_by: j.id
                 )
               )
    end

    test "alumni_addition import fails a row whose student_id is not the user_id's student" do
      {user, _student} = student_fixture()
      {_other_user, other_student} = student_fixture()

      filename =
        create_test_csv(
          "alumni_mismatch_import.csv",
          "user_id,student_id,ug_status\n#{user.id},#{other_student.student_id},Completed\n"
        )

      on_exit(fn -> cleanup_test_csv("alumni_mismatch_import.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "alumni_addition", status: "pending"})

      perform_job(ImportWorker, %{"id" => import_record.id})

      assert Dbservice.Repo.aggregate(Dbservice.Alumnis.Alumni, :count) == 0
    end

    test "preserves existing batch metadata during batch import", %{batch_id: batch_id} do
      batch = Dbservice.Batches.get_batch!(batch_id)

      assert {:ok, _batch} =
               Dbservice.Batches.update_batch(batch, %{
                 metadata: %{
                   "grade" => 12,
                   "stream" => "engineering",
                   "is_parent_batch" => false
                 }
               })

      filename =
        create_test_csv(
          "batch_metadata_import.csv",
          "Batch ID,Name,Is Parent Batch\nTEST_BATCH_001,Updated Batch,TRUE\n"
        )

      import_record =
        import_fixture(%{
          filename: filename,
          type: "batch_addition",
          status: "pending"
        })

      assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})

      updated_batch = Dbservice.Batches.get_batch!(batch_id)
      assert updated_batch.name == "Updated Batch"

      assert updated_batch.metadata == %{
               "grade" => 12,
               "stream" => "engineering",
               "is_parent_batch" => true
             }
    end

    test "merges the Metadata column into existing batch metadata", %{batch_id: batch_id} do
      batch = Dbservice.Batches.get_batch!(batch_id)

      assert {:ok, _batch} =
               Dbservice.Batches.update_batch(batch, %{
                 metadata: %{"grade" => 11, "stream" => "engineering", "is_parent_batch" => true}
               })

      import_record =
        batch_metadata_import(
          ~s(Batch ID,Name,Metadata\nTEST_BATCH_001,Updated Batch,"{""grade"": 12, ""gurukul_config"": {""a"": 1}}"\n)
        )

      assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})

      assert Dbservice.Batches.get_batch!(batch_id).metadata == %{
               "grade" => 12,
               "stream" => "engineering",
               "is_parent_batch" => true,
               "gurukul_config" => %{"a" => 1}
             }
    end

    test "sets metadata on a new batch, with Is Parent Batch winning over the JSON" do
      import_record =
        batch_metadata_import(
          ~s(Batch ID,Name,Is Parent Batch,Metadata\nTEST_BATCH_META,New Batch,TRUE,"{""grade"": 12, ""is_parent_batch"": false}"\n)
        )

      assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})

      assert Dbservice.Batches.get_batch_by_batch_id_nil("TEST_BATCH_META").metadata == %{
               "grade" => 12,
               "is_parent_batch" => true
             }
    end

    test "fails the row when Metadata is not a JSON object", %{batch_id: batch_id} do
      before = Dbservice.Batches.get_batch!(batch_id)

      for bad <- ["{grade: 12}", "[1]"] do
        import_record =
          batch_metadata_import("Batch ID,Name,Metadata\nTEST_BATCH_001,Updated Batch,#{bad}\n")

        perform_job(ImportWorker, %{"id" => import_record.id})

        assert [error | _] = DataImport.get_import!(import_record.id).error_details
        assert inspect(error) =~ "Metadata must be a valid JSON object"
      end

      unchanged = Dbservice.Batches.get_batch!(batch_id)
      assert unchanged.name == before.name
      assert unchanged.metadata == before.metadata
    end

    test "handles import with invalid data gracefully" do
      # Create test CSV file with invalid data
      csv_content = invalid_student_csv_content()
      filename = create_test_csv("invalid_student_import.csv", csv_content)

      # Create import record
      import_record =
        import_fixture(%{
          filename: filename,
          type: "student",
          status: "pending"
        })

      # Create the Oban job
      job = %Oban.Job{args: %{"id" => import_record.id}}

      # Execute the worker
      _result = perform_job(ImportWorker, job.args)

      # Verify import handled errors
      updated_import = DataImport.get_import!(import_record.id)

      # Should complete but with errors recorded
      assert updated_import.error_count > 0
      assert not Enum.empty?(updated_import.error_details)

      # Verify error messages are readable
      first_error = List.first(updated_import.error_details)
      assert is_map(first_error)
      assert Map.has_key?(first_error, "row")
      assert Map.has_key?(first_error, "error")
    end

    test "fails gracefully with non-existent import" do
      job = %Oban.Job{args: %{"id" => 99_999}}

      assert_raise Ecto.NoResultsError, fn ->
        perform_job(ImportWorker, job.args)
      end
    end

    test "handles unsupported import type" do
      # Create a test CSV file first
      csv_content = "header1,header2\nvalue1,value2"
      filename = create_test_csv("test.csv", csv_content)

      import_record =
        import_fixture(%{
          type: "unsupported_type",
          filename: filename
        })

      job = %Oban.Job{args: %{"id" => import_record.id}}

      assert {:error, "Unsupported import type"} = perform_job(ImportWorker, job.args)
    end
  end

  describe "school_addition imports with profile details" do
    @profile_headers "school_code,school_name,af_school_category,State_code,state," <>
                       "district,district_code,school_email,principal_incharge_name," <>
                       "principal_incharge_contact,pmu_coordinator_name," <>
                       "pmu_coordinator_contact,school_support_status," <>
                       "school_residential_status,grades_offered,school_stream," <>
                       "estimated_strength_grade_11,estimated_strength_grade_12,school_notes"

    setup do
      on_exit(fn -> cleanup_test_csv("school_profile_import.csv") end)
      :ok
    end

    defp run_school_import(row) do
      filename =
        create_test_csv("school_profile_import.csv", @profile_headers <> "\n" <> row <> "\n")

      import_record =
        import_fixture(%{filename: filename, type: "school_addition", status: "pending"})

      assert :ok = perform_job(ImportWorker, %{"id" => import_record.id})

      DataImport.get_import!(import_record.id)
    end

    test "carries the field-visit details onto the school record" do
      row =
        "SCHPROF1,Profile Test School,Government,DL,Delhi,NORTH WEST DELHI,0701," <>
          "principal@profile.edu.in,Sunita Rao,9876543210,Imran Qureshi,9123456780," <>
          "supportive,Residential,\"6,7,8,9,10,11,12\",\"Science, commerce\"," <>
          "48,45,Two rooms offered after school"

      run_school_import(row)

      school = Dbservice.Schools.get_school_by_code("SCHPROF1")

      # The grades arrive as one quoted cell, "6,7,8,9,10" - what a spreadsheet
      # writes when the cell itself contains commas - and land as an array.
      assert school.grades_offered == [6, 7, 8, 9, 10, 11, 12]
      # Same for the streams, typed loosely and stored canonically.
      assert school.school_stream == ["Science", "Commerce"]

      assert school.school_email == "principal@profile.edu.in"
      assert school.principal_incharge_name == "Sunita Rao"
      assert school.principal_incharge_contact == "9876543210"
      assert school.pmu_coordinator_name == "Imran Qureshi"
      assert school.pmu_coordinator_contact == "9123456780"
      # Typed lowercase in the sheet, stored in its canonical spelling.
      assert school.school_support_status == "Supportive"
      assert school.school_residential_status == "Residential"
      assert school.estimated_strength_grade_11 == 48
      assert school.estimated_strength_grade_12 == 45
      assert school.school_notes == "Two rooms offered after school"
    end

    test "a blank profile column leaves that field unset" do
      row =
        "SCHPROF2,Sparse Profile School,Government,DL,Delhi,NORTH WEST DELHI,0701," <>
          ",,,,,,,,,,,"

      run_school_import(row)

      school = Dbservice.Schools.get_school_by_code("SCHPROF2")

      assert school.name == "Sparse Profile School"
      assert is_nil(school.school_email)
      assert is_nil(school.school_support_status)
      assert is_nil(school.grades_offered)
      assert is_nil(school.school_stream)
      assert is_nil(school.estimated_strength_grade_11)
      assert is_nil(school.school_notes)
    end
  end

  describe "CSV processing" do
    test "correctly counts total rows" do
      csv_content = """
      header1,header2,header3
      row1_col1,row1_col2,row1_col3
      row2_col1,row2_col2,row2_col3
      row3_col1,row3_col2,row3_col3
      """

      filename = create_test_csv("count_test.csv", csv_content)

      import_record =
        import_fixture(%{
          filename: filename,
          type: "student",
          start_row: 2
        })

      job = %Oban.Job{args: %{"id" => import_record.id}}

      # This will initialize and count rows
      perform_job(ImportWorker, job.args)

      updated_import = DataImport.get_import!(import_record.id)
      # Should count 3 data rows
      assert updated_import.total_rows == 3

      cleanup_test_csv("count_test.csv")
    end

    test "handles CSV with different start rows" do
      csv_content = """
      metadata_row
      header1,header2,header3
      row1_col1,row1_col2,row1_col3
      row2_col1,row2_col2,row2_col3
      """

      filename = create_test_csv("start_row_test.csv", csv_content)

      import_record =
        import_fixture(%{
          filename: filename,
          type: "student",
          # Skip metadata and header
          start_row: 3
        })

      job = %Oban.Job{args: %{"id" => import_record.id}}
      perform_job(ImportWorker, job.args)

      updated_import = DataImport.get_import!(import_record.id)
      # Should process from row 3 onwards
      assert updated_import.total_rows == 2

      cleanup_test_csv("start_row_test.csv")
    end
  end

  describe "student_update imports (issue #641)" do
    test "halts with a clear error when a row moves another student's apaar_id, and does not overwrite either student" do
      {_u1, target} = student_fixture(%{student_id: "UPD-TARGET", apaar_id: "111111111111"})
      {_u2, other} = student_fixture(%{student_id: "UPD-OTHER", apaar_id: "222222222222"})

      # The row identifies UPD-TARGET but tries to set UPD-OTHER's APAAR ID on it.
      csv_content =
        student_update_csv_content([{target.user_id, "UPD-TARGET", "222222222222", "Hacked"}])

      filename = create_test_csv("student_update_conflict.csv", csv_content)
      on_exit(fn -> cleanup_test_csv("student_update_conflict.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "student_update", status: "pending"})

      job = %Oban.Job{args: %{"id" => import_record.id}}
      perform_job(ImportWorker, job.args)

      updated_import = DataImport.get_import!(import_record.id)
      assert updated_import.error_count > 0

      first_error = List.first(updated_import.error_details)
      assert Map.has_key?(first_error, "row")
      assert first_error["error"] =~ "APAAR ID '222222222222' already exists for another student"

      # No duplicate created: the other student keeps its APAAR ID and the target row is untouched.
      assert Users.get_student!(other.id).apaar_id == "222222222222"
      assert Users.get_student_by_student_id("UPD-TARGET").apaar_id == "111111111111"
    end

    test "applies a clean update row with no identifier conflict" do
      {_u, target} = student_fixture(%{student_id: "UPD-CLEAN", apaar_id: "333333333333"})

      csv_content = student_update_csv_content([{target.user_id, "UPD-CLEAN", "", "Renamed"}])
      filename = create_test_csv("student_update_clean.csv", csv_content)
      on_exit(fn -> cleanup_test_csv("student_update_clean.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "student_update", status: "pending"})

      job = %Oban.Job{args: %{"id" => import_record.id}}
      assert :ok = perform_job(ImportWorker, job.args)

      updated_import = DataImport.get_import!(import_record.id)
      assert updated_import.status in ["completed", "processing"]
      assert Users.get_user!(target.user_id).first_name == "Renamed"
    end

    test "trims whitespace so a padded apaar_id cannot bypass the duplicate check" do
      {_u1, target} = student_fixture(%{student_id: "UPD-WS-TARGET", apaar_id: "111111111112"})
      {_u2, other} = student_fixture(%{student_id: "UPD-WS-OTHER", apaar_id: "222222222223"})

      # The row identifies UPD-WS-TARGET but tries to set UPD-WS-OTHER's APAAR ID
      # on it, padded with spaces — trimming must still catch the conflict.
      csv_content =
        student_update_csv_content([
          {target.user_id, "UPD-WS-TARGET", " 222222222223 ", "Hacked"}
        ])

      filename = create_test_csv("student_update_ws.csv", csv_content)
      on_exit(fn -> cleanup_test_csv("student_update_ws.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "student_update", status: "pending"})

      perform_job(ImportWorker, %{"id" => import_record.id})

      updated_import = DataImport.get_import!(import_record.id)
      assert updated_import.error_count > 0

      first_error = List.first(updated_import.error_details)
      assert first_error["error"] =~ "APAAR ID '222222222223' already exists for another student"

      # Neither student's APAAR ID changed.
      assert Users.get_student!(other.id).apaar_id == "222222222223"
      assert Users.get_student_by_student_id("UPD-WS-TARGET").apaar_id == "111111111112"
    end

    test "halts when a row moves another student's pen_number (issue #641 review)" do
      {_u1, target} = student_fixture(%{student_id: "UPD-PEN-TARGET", pen_number: "11111111112"})
      {_u2, other} = student_fixture(%{student_id: "UPD-PEN-OTHER", pen_number: "22222222223"})

      # PEN is now an importable student_update column; a row must not move another
      # student's PEN onto a different student.
      csv_content =
        "user_id,student_id,student_pen_number,user_first_name\n" <>
          "#{target.user_id},UPD-PEN-TARGET,22222222223,Hacked\n"

      filename = create_test_csv("student_update_pen.csv", csv_content)
      on_exit(fn -> cleanup_test_csv("student_update_pen.csv") end)

      import_record =
        import_fixture(%{filename: filename, type: "student_update", status: "pending"})

      perform_job(ImportWorker, %{"id" => import_record.id})

      updated_import = DataImport.get_import!(import_record.id)
      assert updated_import.error_count > 0

      first_error = List.first(updated_import.error_details)
      assert first_error["error"] =~ "PEN Number '22222222223' already exists for another student"

      # Neither student's PEN changed.
      assert Users.get_student!(other.id).pen_number == "22222222223"
      assert Users.get_student_by_student_id("UPD-PEN-TARGET").pen_number == "11111111112"
    end
  end

  # describe "error formatting" do
  #   test "formats changeset errors with row numbers" do
  #     # This test would require mocking the user creation to return a changeset error
  #     # For now, we'll test the concept by examining error_details structure

  #     csv_content = invalid_student_csv_content()
  #     filename = create_test_csv("error_format_test.csv", csv_content)

  #     import_record =
  #       import_fixture(%{
  #         filename: filename,
  #         type: "student"
  #       })

  #     job = %Oban.Job{args: %{"id" => import_record.id}}
  #     perform_job(ImportWorker, job.args)

  #     updated_import = DataImport.get_import!(import_record.id)

  #     if updated_import.error_count > 0 do
  #       error = List.first(updated_import.error_details)

  #       # Verify error has row number and readable message
  #       assert Map.has_key?(error, :row)
  #       assert Map.has_key?(error, :error)
  #       assert is_integer(error.row)
  #       assert String.contains?(error.error, "Row #{error.row}:")
  #     end

  #     cleanup_test_csv("error_format_test.csv")
  #   end
  # end

  # Helper functions to create test entities
  defp create_test_auth_group do
    {:ok, auth_group} =
      Dbservice.AuthGroups.create_auth_group(%{
        name: "TEST_AUTH_GROUP"
      })

    auth_group
  end

  defp create_test_school do
    {:ok, school} =
      Dbservice.Schools.create_school(%{
        code: "TEST_SCH_001",
        name: "Test School",
        udise_code: "TEST_UDISE_001",
        gender_type: "Co-Ed",
        af_school_category: "Test Category",
        region: "Test Region",
        state_code: "TS",
        state: "Test State",
        district_code: "TST",
        district: "Test District",
        block_code: "TB001",
        block_name: "Test Block",
        board: "CBSE"
      })

    school
  end

  defp create_test_grade do
    {:ok, grade} =
      Dbservice.Grades.create_grade(%{
        number: 9997
      })

    grade
  end

  defp create_test_batch do
    {:ok, batch} =
      Dbservice.Batches.create_batch(%{
        name: "Test Batch",
        batch_id: "TEST_BATCH_001",
        start_date: ~D[2023-06-15],
        af_medium: "online"
      })

    batch
  end

  defp batch_metadata_import(csv) do
    filename = create_test_csv("batch_metadata_import.csv", csv)
    import_fixture(%{filename: filename, type: "batch_addition", status: "pending"})
  end
end
