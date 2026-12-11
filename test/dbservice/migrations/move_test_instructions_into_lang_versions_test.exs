defmodule Dbservice.Migrations.MoveTestInstructionsIntoLangVersionsTest do
  @moduledoc """
  Issue #698: test instructions move from the flat `type_params.instructions`
  key into `type_params.instruction_lang_versions`. Runs the migration's own
  SQL against fixtures, since the migration itself has already run on the test
  database.
  """
  use Dbservice.DataCase

  alias Dbservice.Repo
  alias Dbservice.Resources
  alias Dbservice.Resources.Resource

  Code.require_file(
    "priv/repo/migrations/20261207120635_move_test_instructions_into_lang_versions.exs"
  )

  @migration Dbservice.Repo.Migrations.MoveTestInstructionsIntoLangVersions

  defp run_migration, do: Repo.query!(@migration.migrate_sql())

  defp resource_fixture(type_params, type \\ "test") do
    {:ok, resource} =
      Resources.create_resource(%{"type" => type, "type_params" => type_params})

    resource
  end

  defp type_params(resource), do: Repo.get!(Resource, resource.id).type_params

  test "flat instructions become the en entry and the flat key is removed" do
    test_resource =
      resource_fixture(%{"instructions" => "<p>Read carefully</p>", "duration" => 180})

    run_migration()

    assert type_params(test_resource) == %{
             "duration" => 180,
             "instruction_lang_versions" => [
               %{"lang_code" => "en", "instructions" => "<p>Read carefully</p>"}
             ]
           }
  end

  test "an existing en entry wins and only the stale flat key is dropped" do
    native = [
      %{"lang_code" => "en", "instructions" => "new english"},
      %{"lang_code" => "hi", "instructions" => "hindi"}
    ]

    test_resource =
      resource_fixture(%{"instructions" => "old english", "instruction_lang_versions" => native})

    run_migration()

    assert type_params(test_resource) == %{"instruction_lang_versions" => native}
  end

  test "an array without en gets the flat value prepended as en" do
    test_resource =
      resource_fixture(%{
        "instructions" => "english",
        "instruction_lang_versions" => [%{"lang_code" => "hi", "instructions" => "hindi"}]
      })

    run_migration()

    assert type_params(test_resource) == %{
             "instruction_lang_versions" => [
               %{"lang_code" => "en", "instructions" => "english"},
               %{"lang_code" => "hi", "instructions" => "hindi"}
             ]
           }
  end

  test "null or empty flat instructions are dropped without making an en entry" do
    null_one = resource_fixture(%{"instructions" => nil, "duration" => 60})
    empty_one = resource_fixture(%{"instructions" => "", "duration" => 60})

    run_migration()

    assert type_params(null_one) == %{"duration" => 60}
    assert type_params(empty_one) == %{"duration" => 60}
  end

  test "a non-array instruction_lang_versions leaves the row alone" do
    params = %{"instructions" => "english", "instruction_lang_versions" => "garbage"}
    test_resource = resource_fixture(params)

    run_migration()

    assert type_params(test_resource) == params
  end

  test "tests without flat instructions and non-test resources are untouched" do
    native = %{"instruction_lang_versions" => [%{"lang_code" => "en", "instructions" => "x"}]}
    untouched_test = resource_fixture(native)
    problem = resource_fixture(%{"instructions" => "not a test"}, "problem")

    run_migration()

    assert type_params(untouched_test) == native
    assert type_params(problem) == %{"instructions" => "not a test"}
  end

  test "re-running it changes nothing" do
    test_resource = resource_fixture(%{"instructions" => "english"})

    run_migration()
    %Postgrex.Result{num_rows: second_run} = run_migration()

    assert second_run == 0

    assert type_params(test_resource) == %{
             "instruction_lang_versions" => [%{"lang_code" => "en", "instructions" => "english"}]
           }
  end

  test "down refuses to run" do
    assert_raise Ecto.MigrationError, ~r/irreversible/, fn -> @migration.down() end
  end
end
