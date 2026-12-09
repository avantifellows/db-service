defmodule DbserviceWeb.ChapterSubjectIdsTest do
  @moduledoc """
  GET /api/chapter accepts a comma-separated `subject_ids` filter next to the
  existing single `subject_id` (issue #879).
  """
  use DbserviceWeb.ConnCase

  import Dbservice.GradesFixtures
  import Dbservice.SubjectsFixtures

  alias Dbservice.ChapterCurriculums
  alias Dbservice.Chapters
  alias Dbservice.Curriculums

  defp uniq, do: System.unique_integer([:positive])

  defp curriculum_fixture do
    code = "CURR-#{uniq()}"
    {:ok, curriculum} = Curriculums.create_curriculum(%{"name" => code, "code" => code})
    curriculum
  end

  defp subject do
    subject_fixture(%{code: "SUB-#{uniq()}"})
  end

  defp chapter(grade, subject, curricula) do
    {:ok, chapter} =
      Chapters.create_chapter(%{
        "code" => "CH-#{uniq()}",
        "grade_id" => grade.id,
        "subject_id" => subject.id
      })

    for curriculum <- curricula do
      {:ok, _} =
        ChapterCurriculums.create_chapter_curriculum(%{
          chapter_id: chapter.id,
          curriculum_id: curriculum.id
        })
    end

    chapter
  end

  defp ids(conn), do: conn |> json_response(200) |> Enum.map(& &1["id"])

  setup do
    %{
      curriculum: curriculum_fixture(),
      other_curriculum: curriculum_fixture(),
      g11: grade_fixture(%{number: 11}),
      g12: grade_fixture(%{number: 12}),
      physics: subject(),
      chemistry: subject(),
      maths: subject()
    }
  end

  test "subject_ids returns chapters of all listed subjects across grades", %{conn: conn} = ctx do
    p11 = chapter(ctx.g11, ctx.physics, [ctx.curriculum])
    c12 = chapter(ctx.g12, ctx.chemistry, [ctx.curriculum])
    _maths = chapter(ctx.g11, ctx.maths, [ctx.curriculum])
    _other_curriculum = chapter(ctx.g11, ctx.physics, [ctx.other_curriculum])

    conn =
      get(
        conn,
        "/api/chapter?curriculum_id=#{ctx.curriculum.id}&subject_ids=#{ctx.physics.id},%20#{ctx.chemistry.id}"
      )

    body = json_response(conn, 200)
    assert Enum.map(body, & &1["id"]) == [p11.id, c12.id]
    assert Enum.map(body, & &1["grade_id"]) == [ctx.g11.id, ctx.g12.id]
    assert Enum.all?(body, &Map.has_key?(&1, "topic_count"))
  end

  test "subject_ids combines with grade_id", %{conn: conn} = ctx do
    p11 = chapter(ctx.g11, ctx.physics, [ctx.curriculum])
    _c12 = chapter(ctx.g12, ctx.chemistry, [ctx.curriculum])

    conn =
      get(
        conn,
        "/api/chapter?curriculum_id=#{ctx.curriculum.id}&grade_id=#{ctx.g11.id}&subject_ids=#{ctx.physics.id},#{ctx.chemistry.id}"
      )

    assert ids(conn) == [p11.id]
  end

  test "single subject_id call is unchanged", %{conn: conn} = ctx do
    p11 = chapter(ctx.g11, ctx.physics, [ctx.curriculum])
    _p12 = chapter(ctx.g12, ctx.physics, [ctx.curriculum])
    _c11 = chapter(ctx.g11, ctx.chemistry, [ctx.curriculum])

    conn =
      get(
        conn,
        "/api/chapter?curriculum_id=#{ctx.curriculum.id}&grade_id=#{ctx.g11.id}&subject_id=#{ctx.physics.id}"
      )

    assert [entry] = json_response(conn, 200)
    assert entry["id"] == p11.id
    assert entry["subject_id"] == ctx.physics.id
    assert [%{"curriculum_id" => curriculum_id}] = entry["curriculums"]
    assert curriculum_id == ctx.curriculum.id
  end

  test "a chapter linked to the same curriculum twice appears once", %{conn: conn} = ctx do
    # No unique index on (chapter_id, curriculum_id), so the pair can repeat;
    # a plain join would return this chapter twice.
    duplicated = chapter(ctx.g11, ctx.physics, [ctx.curriculum, ctx.curriculum])

    conn =
      get(
        conn,
        "/api/chapter?curriculum_id=#{ctx.curriculum.id}&subject_ids=#{ctx.physics.id},#{ctx.chemistry.id}"
      )

    assert ids(conn) == [duplicated.id]
  end

  test "sending both subject_id and subject_ids is a 400", %{conn: conn} = ctx do
    conn =
      get(
        conn,
        "/api/chapter?curriculum_id=#{ctx.curriculum.id}&subject_id=#{ctx.physics.id}&subject_ids=#{ctx.chemistry.id}"
      )

    assert %{"error" => "Send either subject_id or subject_ids, not both"} =
             json_response(conn, 400)
  end

  test "non-numeric or blank subject_ids entries are a 400", %{conn: conn} = ctx do
    for bad <- ["abc", "2,x", "2,,3", "", "2,", "1.5"] do
      resp =
        get(conn, "/api/chapter?curriculum_id=#{ctx.curriculum.id}&subject_ids=#{bad}")

      assert %{"error" => message} = json_response(resp, 400), "expected 400 for #{inspect(bad)}"
      assert message =~ "subject_ids"
    end
  end
end
