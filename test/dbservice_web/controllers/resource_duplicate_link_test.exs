defmodule DbserviceWeb.ResourceDuplicateLinkTest do
  @moduledoc """
  Video, document, quiz and quiz_template resources are one row per link, so a
  POST for a link that already exists updates that row (issue #894). Adding the
  same link under a second curriculum must keep the generated code and link the
  row to the new curriculum, chapter and topic without duplicating old links.
  """
  use DbserviceWeb.ConnCase

  import Ecto.Query
  import Dbservice.GradesFixtures
  import Dbservice.SubjectsFixtures

  alias Dbservice.Chapters
  alias Dbservice.Curriculums
  alias Dbservice.Repo
  alias Dbservice.Resources.Resource
  alias Dbservice.Resources.ResourceChapter
  alias Dbservice.Resources.ResourceCurriculum
  alias Dbservice.Resources.ResourceTopic
  alias Dbservice.Topics

  setup do
    n = System.unique_integer([:positive])
    {:ok, curriculum_1} = Curriculums.create_curriculum(%{"name" => "C1", "code" => "C1-#{n}"})
    {:ok, curriculum_2} = Curriculums.create_curriculum(%{"name" => "C2", "code" => "C2-#{n}"})
    grade = grade_fixture(%{number: 11})
    subject = subject_fixture(%{code: "SUB-#{n}"})

    {:ok, chapter} =
      Chapters.create_chapter(%{
        "code" => "CH-#{n}",
        "grade_id" => grade.id,
        "subject_id" => subject.id
      })

    {:ok, topic} = Topics.create_topic(%{"code" => "TOP-#{n}", "chapter_id" => chapter.id})

    %{
      curriculum_1: curriculum_1,
      curriculum_2: curriculum_2,
      grade: grade,
      subject: subject,
      chapter: chapter,
      topic: topic
    }
  end

  defp body(ctx, type, subtype, type_params, curriculum) do
    %{
      "name" => [%{"lang_code" => "en", "resource" => "Mole Concept"}],
      "code" => "",
      "type" => type,
      "subtype" => subtype,
      "type_params" => type_params,
      "chapter_id" => ctx.chapter.id,
      "topic_id" => ctx.topic.id,
      "subject_id" => ctx.subject.id,
      "curriculum_grades" => [%{"curriculum_id" => curriculum.id, "grade_id" => ctx.grade.id}]
    }
  end

  defp count(schema, resource_id) do
    Repo.aggregate(from(r in schema, where: r.resource_id == ^resource_id), :count)
  end

  defp curriculum_ids(resource_id) do
    from(rc in ResourceCurriculum,
      where: rc.resource_id == ^resource_id,
      select: rc.curriculum_id,
      order_by: rc.curriculum_id
    )
    |> Repo.all()
  end

  defp listed_under?(conn, curriculum, resource_id) do
    conn
    |> get(~p"/api/resources/curriculum?curriculum_id=#{curriculum.id}")
    |> json_response(200)
    |> Enum.any?(&(&1["id"] == resource_id))
  end

  defp assert_reused_under_second_curriculum(conn, ctx, type, subtype, type_params) do
    created =
      conn
      |> post(~p"/api/resource", body(ctx, type, subtype, type_params, ctx.curriculum_1))
      |> json_response(201)

    id = created["id"]
    code = Repo.get!(Resource, id).code
    assert is_binary(code) and code != ""

    reused =
      conn
      |> post(~p"/api/resource", body(ctx, type, subtype, type_params, ctx.curriculum_2))
      |> json_response(200)

    assert reused["id"] == id
    assert Repo.get!(Resource, id).code == code
    assert curriculum_ids(id) == Enum.sort([ctx.curriculum_1.id, ctx.curriculum_2.id])
    assert count(ResourceChapter, id) == 1
    assert count(ResourceTopic, id) == 1

    assert listed_under?(conn, ctx.curriculum_1, id)
    assert listed_under?(conn, ctx.curriculum_2, id)

    # Posting the same link under the same curriculum again adds nothing.
    conn
    |> post(~p"/api/resource", body(ctx, type, subtype, type_params, ctx.curriculum_2))
    |> json_response(200)

    assert count(ResourceCurriculum, id) == 2
    assert count(ResourceChapter, id) == 1
    assert count(ResourceTopic, id) == 1
    assert Repo.get!(Resource, id).code == code

    id
  end

  describe "POST /api/resource for a link that already exists" do
    test "video keeps its code and is linked to the second curriculum", %{conn: conn} = ctx do
      id =
        assert_reused_under_second_curriculum(conn, ctx, "video", "Video Lectures", %{
          "src_link" => "https://youtube.com/playlist?list=issue-894"
        })

      assert Repo.get!(Resource, id).code == "V-#{id}"
    end

    test "document keeps its code and is linked to the second curriculum", %{conn: conn} = ctx do
      id =
        assert_reused_under_second_curriculum(conn, ctx, "document", "Module", %{
          "src_link" => "https://drive.google.com/issue-894-document"
        })

      assert Repo.get!(Resource, id).code == "M-#{id}"
    end

    test "quiz keeps its code and is linked to the second curriculum", %{conn: conn} = ctx do
      assert_reused_under_second_curriculum(conn, ctx, "quiz", "Assessment", %{
        "src_link" => "https://quiz.example.org/issue-894-quiz"
      })
    end

    test "quiz_template keeps its code and is linked to the second curriculum",
         %{conn: conn} = ctx do
      assert_reused_under_second_curriculum(conn, ctx, "quiz_template", nil, %{
        "src_link" => "https://quiz.example.org/issue-894-template"
      })
    end

    test "a non-blank incoming code still replaces the stored one", %{conn: conn} = ctx do
      type_params = %{"src_link" => "https://youtube.com/watch?v=issue-894-code"}

      id =
        conn
        |> post(
          ~p"/api/resource",
          body(ctx, "video", "Video Lectures", type_params, ctx.curriculum_1)
        )
        |> json_response(201)
        |> Map.fetch!("id")

      conn
      |> post(
        ~p"/api/resource",
        ctx
        |> body("video", "Video Lectures", type_params, ctx.curriculum_2)
        |> Map.put("code", "V-CUSTOM-894")
      )
      |> json_response(200)

      assert Repo.get!(Resource, id).code == "V-CUSTOM-894"
    end
  end
end
