defmodule Dbservice.Migrations.FixNvsCwsnStudentCategoriesTest do
  @moduledoc """
  Exercises the SQL from `20261214123345_fix_nvs_cwsn_student_categories.exs`
  against fixtures, since the migration itself has already run on the test database.
  """
  use Dbservice.DataCase, async: false

  alias Dbservice.Batches.Batch
  alias Dbservice.EnrollmentRecords.EnrollmentRecord
  alias Dbservice.Products.Product
  alias Dbservice.Programs.Program
  alias Dbservice.Repo
  alias Dbservice.Users.Student
  alias Dbservice.UsersFixtures

  Code.require_file("priv/repo/migrations/20261214123345_fix_nvs_cwsn_student_categories.exs")

  @migration Dbservice.Repo.Migrations.FixNvsCwsnStudentCategories
  @test_backup_table "bak_test_fix_nvs_cwsn_student_category"

  defp ensure_program!(id, name) do
    Repo.get(Program, id) ||
      begin_insert_program!(id, name)
  end

  defp begin_insert_program!(id, name) do
    product =
      Repo.get_by(Product, code: "TP-Async") ||
        Repo.insert!(%Product{name: "TP-Async", code: "TP-Async", mode: "online", model: "async"})

    Repo.insert!(%Program{id: id, name: name, product_id: product.id, is_current: true})
  end

  defp insert_batch!(program_id) do
    unique = System.unique_integer([:positive])

    Repo.insert!(%Batch{
      batch_id: "TEST_BATCH_#{program_id}_#{unique}",
      name: "Test Batch #{program_id} #{unique}",
      program_id: program_id
    })
  end

  defp insert_student_with_batch!(batch, student_attrs, opts \\ []) do
    is_current = Keyword.get(opts, :is_current, true)
    group_type = Keyword.get(opts, :group_type, "batch")

    {user, student} =
      UsersFixtures.student_fixture(
        Map.merge(
          %{
            physically_handicapped: true,
            category: "SC"
          },
          student_attrs
        )
      )

    Repo.insert!(%EnrollmentRecord{
      user_id: user.id,
      group_id: batch.id,
      group_type: group_type,
      academic_year: "2026-2027",
      start_date: ~D[2026-07-01],
      is_current: is_current
    })

    student
  end

  defp run_up do
    Repo.query!(@migration.drop_backup_sql(@test_backup_table))
    Repo.query!(@migration.create_backup_sql(@test_backup_table))
    Repo.query!(@migration.update_from_backup_sql(@test_backup_table))
  end

  defp run_down do
    Repo.query!(@migration.restore_from_backup_sql(@test_backup_table))
    Repo.query!(@migration.drop_backup_sql(@test_backup_table))
  end

  test "fixes NVS CWSN students, maps Gen-EWS to PWD-EWS, leaves others untouched, and down restores" do
    ensure_program!(64, "NVS")
    ensure_program!(1, "CoE")

    nvs_batch = insert_batch!(64)
    other_batch = insert_batch!(1)

    nvs_sc =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "SC"})

    nvs_ews =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "Gen-EWS"})

    nvs_already_pwd =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "PWD-OBC"})

    nvs_cwsn_false =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: false, category: "SC"})

    nvs_cwsn_nil =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: nil, category: "SC"})

    nvs_blank_cat =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: nil})

    nvs_non_standard =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: nil})

    Repo.query!("UPDATE student SET category = 'General' WHERE id = $1", [nvs_non_standard.id])

    nvs_ended =
      insert_student_with_batch!(
        nvs_batch,
        %{physically_handicapped: true, category: "ST"},
        is_current: false
      )

    non_nvs =
      insert_student_with_batch!(other_batch, %{physically_handicapped: true, category: "SC"})

    %Postgrex.Result{num_rows: updated_count} = run_up()
    assert updated_count == 2

    assert Repo.get!(Student, nvs_sc.id).category == "PWD-SC"
    assert Repo.get!(Student, nvs_ews.id).category == "PWD-EWS"

    assert Repo.get!(Student, nvs_already_pwd.id).category == "PWD-OBC"
    assert Repo.get!(Student, nvs_cwsn_false.id).category == "SC"
    assert Repo.get!(Student, nvs_cwsn_nil.id).category == "SC"
    assert Repo.get!(Student, nvs_blank_cat.id).category == nil
    assert Repo.get!(Student, nvs_non_standard.id).category == "General"
    assert Repo.get!(Student, nvs_ended.id).category == "ST"
    assert Repo.get!(Student, non_nvs.id).category == "SC"

    %{rows: backup_rows} =
      Repo.query!("SELECT id, category FROM #{@test_backup_table} ORDER BY id")

    assert backup_rows ==
             Enum.sort([{nvs_sc.id, "SC"}, {nvs_ews.id, "Gen-EWS"}]) |> Enum.map(&Tuple.to_list/1)

    run_down()

    assert Repo.get!(Student, nvs_sc.id).category == "SC"
    assert Repo.get!(Student, nvs_ews.id).category == "Gen-EWS"

    %{rows: [[exists]]} =
      Repo.query!("SELECT to_regclass($1) IS NOT NULL", [@test_backup_table])

    refute exists
  end

  test "does not overwrite a row modified between snapshot and update" do
    ensure_program!(64, "NVS")
    nvs_batch = insert_batch!(64)

    untouched =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "OBC"})

    edited_category =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "SC"})

    edited_cwsn =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "ST"})

    Repo.query!(@migration.drop_backup_sql(@test_backup_table))
    Repo.query!(@migration.create_backup_sql(@test_backup_table))

    Repo.query!("UPDATE student SET category = 'Gen' WHERE id = $1", [edited_category.id])

    Repo.query!("UPDATE student SET physically_handicapped = false WHERE id = $1", [
      edited_cwsn.id
    ])

    %Postgrex.Result{num_rows: updated_count} =
      Repo.query!(@migration.update_from_backup_sql(@test_backup_table))

    assert updated_count == 1
    assert Repo.get!(Student, untouched.id).category == "PWD-OBC"
    assert Repo.get!(Student, edited_category.id).category == "Gen"
    assert Repo.get!(Student, edited_cwsn.id).category == "ST"
    assert Repo.get!(Student, edited_cwsn.id).physically_handicapped == false

    Repo.query!(@migration.drop_backup_sql(@test_backup_table))
  end

  test "down restores untouched migrated rows and preserves rows edited afterwards" do
    ensure_program!(64, "NVS")
    nvs_batch = insert_batch!(64)

    untouched =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "Gen-EWS"})

    edited_after =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: true, category: "SC"})

    %Postgrex.Result{num_rows: 2} = run_up()
    assert Repo.get!(Student, untouched.id).category == "PWD-EWS"
    assert Repo.get!(Student, edited_after.id).category == "PWD-SC"

    Repo.query!("UPDATE student SET category = 'PWD-ST' WHERE id = $1", [edited_after.id])

    run_down()

    assert Repo.get!(Student, untouched.id).category == "Gen-EWS"
    assert Repo.get!(Student, edited_after.id).category == "PWD-ST"

    %{rows: [[exists]]} =
      Repo.query!("SELECT to_regclass($1) IS NOT NULL", [@test_backup_table])

    refute exists
  end

  test "succeeds cleanly when there are no rows to fix" do
    ensure_program!(64, "NVS")
    nvs_batch = insert_batch!(64)

    student =
      insert_student_with_batch!(nvs_batch, %{physically_handicapped: false, category: "Gen"})

    %Postgrex.Result{num_rows: updated_count} = run_up()
    assert updated_count == 0
    assert Repo.get!(Student, student.id).category == "Gen"

    run_down()
    assert Repo.get!(Student, student.id).category == "Gen"
  end

  test "backup table name follows bak_<version>_student_category convention" do
    assert @migration.backup_table() == "bak_20261214123345_student_category"
  end
end
