defmodule DbserviceWeb.ResourceUpdateTransactionTest do
  @moduledoc """
  PATCH /api/resource/:id updates the resource and its associations in one
  transaction. A curriculum_grades payload that fails validation used to delete
  the resource_curriculum rows, drop the error and answer 200 (issue #715).
  """
  use DbserviceWeb.ConnCase

  import Dbservice.GradesFixtures

  alias Dbservice.Repo
  alias Dbservice.ResourceCurriculums
  alias Dbservice.Resources
  alias Dbservice.Resources.Resource

  defp curriculum_fixture do
    code = "CUR-#{System.unique_integer([:positive])}"
    {:ok, curriculum} = Dbservice.Curriculums.create_curriculum(%{"name" => code, "code" => code})
    curriculum
  end

  defp resource_with_curriculum(type) do
    curriculum = curriculum_fixture()
    grade = grade_fixture(%{number: 11})

    {:ok, resource} =
      Resources.create_resource(%{
        "type" => type,
        "type_params" => %{},
        "name" => [%{"lang_code" => "en", "resource" => "Original name"}]
      })

    :ok =
      Resources.create_resource_curriculums_for_resource(resource, %{
        "curriculum_grades" => [%{"curriculum_id" => curriculum.id, "grade_id" => grade.id}],
        "difficulty_level" => "medium"
      })

    {resource, curriculum, grade}
  end

  defp curriculum_rows(resource_id) do
    resource_id
    |> ResourceCurriculums.list_resource_curriculums_by_resource_id()
    |> Enum.map(&{&1.curriculum_id, &1.grade_id, &1.difficulty_level})
  end

  describe "PATCH /api/resource/:id with invalid curriculum_grades" do
    test "a problem with a null grade returns 422 and keeps its curriculum rows and fields",
         %{conn: conn} do
      {problem, curriculum, grade} = resource_with_curriculum("problem")

      conn =
        patch(conn, ~p"/api/resource/#{problem.id}", %{
          "name" => [%{"lang_code" => "en", "resource" => "Changed name"}],
          "curriculum_grades" => [%{"curriculum_id" => nil, "grade_id" => nil}]
        })

      assert %{"errors" => %{"message" => "grade_id is required for problem resources"}} =
               json_response(conn, 422)

      assert curriculum_rows(problem.id) == [{curriculum.id, grade.id, "medium"}]

      assert Repo.get!(Resource, problem.id).name == [
               %{"lang_code" => "en", "resource" => "Original name"}
             ]
    end

    test "a non-problem with a null curriculum returns 422 and keeps its curriculum rows",
         %{conn: conn} do
      {video, curriculum, grade} = resource_with_curriculum("video")

      conn =
        patch(conn, ~p"/api/resource/#{video.id}", %{
          "curriculum_grades" => [%{"curriculum_id" => nil, "grade_id" => nil}]
        })

      assert %{"errors" => %{"curriculum_id" => _}} = json_response(conn, 422)
      assert curriculum_rows(video.id) == [{curriculum.id, grade.id, "medium"}]
    end
  end

  describe "PATCH /api/resource/:id with valid curriculum_grades" do
    test "replaces the curriculum rows and updates the resource", %{conn: conn} do
      {problem, _curriculum, _grade} = resource_with_curriculum("problem")
      new_curriculum = curriculum_fixture()
      new_grade = grade_fixture(%{number: 12})

      conn =
        patch(conn, ~p"/api/resource/#{problem.id}", %{
          "name" => [%{"lang_code" => "en", "resource" => "Changed name"}],
          "curriculum_grades" => [
            %{"curriculum_id" => new_curriculum.id, "grade_id" => new_grade.id}
          ]
        })

      assert json_response(conn, 200)["id"] == problem.id
      assert curriculum_rows(problem.id) == [{new_curriculum.id, new_grade.id, "medium"}]

      assert Repo.get!(Resource, problem.id).name == [
               %{"lang_code" => "en", "resource" => "Changed name"}
             ]
    end
  end
end
