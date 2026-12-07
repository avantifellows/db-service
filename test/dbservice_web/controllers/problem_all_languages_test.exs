defmodule DbserviceWeb.ProblemAllLanguagesTest do
  @moduledoc """
  Covers the lang_code-free (all-languages) variants of the problem GET
  endpoints. Each returns every problem once with all languages in
  `lang_versions`, so the frontend can filter client-side (see #612 review).
  """
  use DbserviceWeb.ConnCase

  alias Dbservice.Curriculums
  alias Dbservice.Languages
  alias Dbservice.Paragraphs
  alias Dbservice.ProblemLanguages
  alias Dbservice.ResourceCurriculums
  alias Dbservice.ResourceTopics
  alias Dbservice.Resources
  alias Dbservice.Topics

  defp language_fixture(code, name) do
    {:ok, language} = Languages.create_language(%{"name" => name, "code" => code})
    language
  end

  defp problem_fixture do
    {:ok, resource} = Resources.create_resource(%{"type" => "problem", "type_params" => %{}})
    resource
  end

  defp test_fixture(problem_ids) do
    type_params = %{
      "subjects" => [
        %{
          "sections" => [
            %{"compulsory" => %{"problems" => Enum.map(problem_ids, &%{"id" => &1})}}
          ]
        }
      ]
    }

    {:ok, resource} = Resources.create_resource(%{"type" => "test", "type_params" => type_params})
    resource
  end

  defp problem_language_fixture(resource, language, meta_data, opts \\ []) do
    {:ok, problem_lang} =
      ProblemLanguages.create_problem_language(%{
        res_id: resource.id,
        lang_id: language.id,
        meta_data: meta_data,
        paragraph_id: Keyword.get(opts, :paragraph_id)
      })

    problem_lang
  end

  defp comprehension_problem_fixture do
    {:ok, resource} =
      Resources.create_resource(%{
        "type" => "problem",
        "subtype" => "comprehension",
        "type_params" => %{}
      })

    resource
  end

  defp paragraph_fixture(body) do
    {:ok, paragraph} = Paragraphs.create_paragraph(%{"body" => body})
    paragraph
  end

  defp curriculum_fixture do
    {:ok, curriculum} = Curriculums.create_curriculum(%{"name" => "Curriculum", "code" => "CURR"})
    curriculum
  end

  defp topic_fixture do
    {:ok, topic} = Topics.create_topic(%{"code" => "TOP-#{System.unique_integer([:positive])}"})
    topic
  end

  defp resource_curriculum_fixture(resource, curriculum) do
    {:ok, rc} =
      ResourceCurriculums.create_resource_curriculum(%{
        resource_id: resource.id,
        curriculum_id: curriculum.id,
        difficulty_level: "medium"
      })

    rc
  end

  defp resource_topic_fixture(resource, topic) do
    {:ok, rt} =
      ResourceTopics.create_resource_topic(%{resource_id: resource.id, topic_id: topic.id})

    rt
  end

  # The CMS reads only the leading YYYY-MM-DD of inserted_at, so assert on that
  # prefix rather than the exact encoding (issue #836).
  defp assert_created_date(entry, problem) do
    assert is_binary(entry["inserted_at"])

    assert String.starts_with?(
             entry["inserted_at"],
             problem.inserted_at |> NaiveDateTime.to_date() |> Date.to_iso8601()
           )
  end

  describe "GET /api/resource/problem/:problem_id/:curriculum_id" do
    test "returns the problem with all languages and no single-language fields", %{conn: conn} do
      en = language_fixture("aae", "AA EN")
      hi = language_fixture("aah", "AA HI")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      en_meta = %{"text" => "What is 2+2?"}
      hi_meta = %{"text" => "2+2 क्या है?"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      conn = get(conn, ~p"/api/resource/problem/#{problem.id}/#{curriculum.id}")
      body = json_response(conn, 200)

      assert body["id"] == problem.id
      # There are no single-language fields (issue #679)...
      refute Map.has_key?(body, "meta_data")
      refute Map.has_key?(body, "lang_code")
      # ...every language is carried in lang_versions.
      assert body["lang_versions"] == [
               %{"lang_code" => "aae", "meta_data" => en_meta},
               %{"lang_code" => "aah", "meta_data" => hi_meta}
             ]
    end

    test "includes the paragraph for a comprehension problem (issue #664)", %{conn: conn} do
      en = language_fixture("afe", "AF EN")
      hi = language_fixture("afh", "AF HI")
      curriculum = curriculum_fixture()
      problem = comprehension_problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      paragraph = paragraph_fixture("A gas that follows Boyle's law...")
      problem_language_fixture(problem, en, %{"text" => "EN"}, paragraph_id: paragraph.id)
      problem_language_fixture(problem, hi, %{"text" => "HI"}, paragraph_id: paragraph.id)

      conn = get(conn, ~p"/api/resource/problem/#{problem.id}/#{curriculum.id}")
      body = json_response(conn, 200)

      assert body["paragraph"] == %{
               "id" => paragraph.id,
               "body" => "A gas that follows Boyle's law..."
             }
    end

    test "the old /:lang_code/:curriculum_id route is gone (issue #679)", %{conn: conn} do
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      conn = get(conn, "/api/resource/problem/#{problem.id}/en/#{curriculum.id}")
      assert conn.status == 404
    end

    test "404 when the curriculum is not linked to the problem", %{conn: conn} do
      problem = problem_fixture()
      other_curriculum = curriculum_fixture()

      conn = get(conn, ~p"/api/resource/problem/#{problem.id}/#{other_curriculum.id}")
      assert json_response(conn, 404)
    end
  end

  describe "GET /api/resource/problem/:problem_id (curriculum_id optional, issue #651)" do
    test "returns the problem with all languages when curriculum_id is omitted", %{conn: conn} do
      en = language_fixture("dae", "DA EN")
      hi = language_fixture("dah", "DA HI")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      en_meta = %{"text" => "no curr id EN"}
      hi_meta = %{"text" => "no curr id HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      # No curriculum_id path segment.
      conn = get(conn, ~p"/api/resource/problem/#{problem.id}")
      body = json_response(conn, 200)

      assert body["id"] == problem.id
      assert body["meta_data"] == nil
      assert body["lang_code"] == nil
      # Top-level curriculum fields resolve from the single resource_curriculum row.
      assert body["curriculum_id"] == curriculum.id
      assert body["difficulty_level"] == "medium"

      assert body["lang_versions"] == [
               %{"lang_code" => "dae", "meta_data" => en_meta},
               %{"lang_code" => "dah", "meta_data" => hi_meta}
             ]
    end

    test "includes the paragraph for a comprehension problem without curriculum_id",
         %{conn: conn} do
      en = language_fixture("dbe", "DB EN")
      curriculum = curriculum_fixture()
      problem = comprehension_problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      paragraph = paragraph_fixture("Passage without curriculum_id")
      problem_language_fixture(problem, en, %{"text" => "EN"}, paragraph_id: paragraph.id)

      conn = get(conn, ~p"/api/resource/problem/#{problem.id}")
      body = json_response(conn, 200)

      assert body["paragraph"] == %{
               "id" => paragraph.id,
               "body" => "Passage without curriculum_id"
             }
    end

    test "404 when the problem has no curriculum mapping", %{conn: conn} do
      problem = problem_fixture()

      conn = get(conn, ~p"/api/resource/problem/#{problem.id}")
      assert json_response(conn, 404)
    end
  end

  describe "GET /api/resource/test/:id/problems (no lang_code)" do
    test "returns each test problem once with all languages", %{conn: conn} do
      en = language_fixture("abe", "AB EN")
      hi = language_fixture("abh", "AB HI")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      en_meta = %{"text" => "test EN"}
      hi_meta = %{"text" => "test HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      test = test_fixture([problem.id])

      conn = get(conn, ~p"/api/resource/test/#{test.id}/problems?curriculum_id=#{curriculum.id}")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id

      assert entry["lang_versions"] == [
               %{"lang_code" => "abe", "meta_data" => en_meta},
               %{"lang_code" => "abh", "meta_data" => hi_meta}
             ]
    end

    test "includes the paragraph for a comprehension problem (issue #664)", %{conn: conn} do
      en = language_fixture("bbe", "BB EN")
      hi = language_fixture("bbh", "BB HI")
      curriculum = curriculum_fixture()
      problem = comprehension_problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      paragraph = paragraph_fixture("Test passage body")
      problem_language_fixture(problem, en, %{"text" => "EN"}, paragraph_id: paragraph.id)
      problem_language_fixture(problem, hi, %{"text" => "HI"}, paragraph_id: paragraph.id)

      test = test_fixture([problem.id])

      conn = get(conn, ~p"/api/resource/test/#{test.id}/problems?curriculum_id=#{curriculum.id}")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["paragraph"] == %{"id" => paragraph.id, "body" => "Test passage body"}
    end
  end

  describe "GET /api/resource/test/:id/problems (curriculum_id optional, issue #651)" do
    test "returns problems when curriculum_id is omitted (all languages)", %{conn: conn} do
      en = language_fixture("cae", "CA EN")
      hi = language_fixture("cah", "CA HI")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      en_meta = %{"text" => "no curr EN"}
      hi_meta = %{"text" => "no curr HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      test = test_fixture([problem.id])

      # No curriculum_id query param at all.
      conn = get(conn, ~p"/api/resource/test/#{test.id}/problems")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      # Top-level curriculum fields resolve from the single resource_curriculum row.
      assert entry["curriculum_id"] == curriculum.id
      assert entry["difficulty_level"] == "medium"

      assert entry["lang_versions"] == [
               %{"lang_code" => "cae", "meta_data" => en_meta},
               %{"lang_code" => "cah", "meta_data" => hi_meta}
             ]
    end

    test "ignores a lang_code query param and returns every language", %{conn: conn} do
      en = language_fixture("cbe", "CB EN")
      hi = language_fixture("cbh", "CB HI")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      en_meta = %{"text" => "single no curr"}
      hi_meta = %{"text" => "single no curr HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      test = test_fixture([problem.id])

      conn = get(conn, ~p"/api/resource/test/#{test.id}/problems?lang_code=cbe")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      refute Map.has_key?(entry, "meta_data")
      refute Map.has_key?(entry, "lang_id")

      assert entry["lang_versions"] == [
               %{"lang_code" => "cbe", "meta_data" => en_meta},
               %{"lang_code" => "cbh", "meta_data" => hi_meta}
             ]

      assert entry["curriculum_id"] == curriculum.id
      assert entry["difficulty_level"] == "medium"
    end

    test "still accepts curriculum_id for backward compatibility", %{conn: conn} do
      en = language_fixture("cce", "CC EN")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      en_meta = %{"text" => "with curr"}
      problem_language_fixture(problem, en, en_meta)

      test = test_fixture([problem.id])

      conn =
        get(
          conn,
          ~p"/api/resource/test/#{test.id}/problems?curriculum_id=#{curriculum.id}"
        )

      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      assert entry["lang_versions"] == [%{"lang_code" => "cce", "meta_data" => en_meta}]
      assert entry["curriculum_id"] == curriculum.id
    end
  end

  describe "GET /api/problems (no lang_code)" do
    test "returns each problem once (deduped) with all languages", %{conn: conn} do
      en = language_fixture("ace", "AC EN")
      hi = language_fixture("ach", "AC HI")
      curriculum = curriculum_fixture()
      topic = topic_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      resource_topic_fixture(problem, topic)

      en_meta = %{"text" => "topic EN"}
      hi_meta = %{"text" => "topic HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      conn = get(conn, ~p"/api/problems?topic_id=#{topic.id}&curriculum_id=#{curriculum.id}")
      body = json_response(conn, 200)

      # Two languages, but the problem appears exactly once.
      assert [entry] = body
      assert entry["id"] == problem.id

      assert entry["lang_versions"] == [
               %{"lang_code" => "ace", "meta_data" => en_meta},
               %{"lang_code" => "ach", "meta_data" => hi_meta}
             ]
    end

    test "ignores a lang_code query param (issue #679)", %{conn: conn} do
      en = language_fixture("ade", "AD EN")
      hi = language_fixture("adh", "AD HI")
      curriculum = curriculum_fixture()
      topic = topic_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      resource_topic_fixture(problem, topic)

      en_meta = %{"text" => "single EN"}
      hi_meta = %{"text" => "single HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      conn =
        get(
          conn,
          ~p"/api/problems?topic_id=#{topic.id}&curriculum_id=#{curriculum.id}&lang_code=ade"
        )

      body = json_response(conn, 200)
      assert [entry] = body
      refute Map.has_key?(entry, "meta_data")
      refute Map.has_key?(entry, "lang_id")

      assert entry["lang_versions"] == [
               %{"lang_code" => "ade", "meta_data" => en_meta},
               %{"lang_code" => "adh", "meta_data" => hi_meta}
             ]
    end

    test "includes the paragraph for a comprehension problem (issue #664)", %{conn: conn} do
      en = language_fixture("bce", "BC EN")
      hi = language_fixture("bch", "BC HI")
      curriculum = curriculum_fixture()
      topic = topic_fixture()
      problem = comprehension_problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      resource_topic_fixture(problem, topic)

      paragraph = paragraph_fixture("Topic passage body")
      problem_language_fixture(problem, en, %{"text" => "EN"}, paragraph_id: paragraph.id)
      problem_language_fixture(problem, hi, %{"text" => "HI"}, paragraph_id: paragraph.id)

      conn = get(conn, ~p"/api/problems?topic_id=#{topic.id}&curriculum_id=#{curriculum.id}")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["paragraph"] == %{"id" => paragraph.id, "body" => "Topic passage body"}
    end

    test "returns problems when curriculum_id is omitted (all languages, issue #651)",
         %{conn: conn} do
      en = language_fixture("dce", "DC EN")
      hi = language_fixture("dch", "DC HI")
      curriculum = curriculum_fixture()
      topic = topic_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      resource_topic_fixture(problem, topic)

      en_meta = %{"text" => "no curr topic EN"}
      hi_meta = %{"text" => "no curr topic HI"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      # No curriculum_id query param.
      conn = get(conn, ~p"/api/problems?topic_id=#{topic.id}")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      assert entry["curriculum_id"] == curriculum.id
      assert entry["difficulty_level"] == "medium"

      assert entry["lang_versions"] == [
               %{"lang_code" => "dce", "meta_data" => en_meta},
               %{"lang_code" => "dch", "meta_data" => hi_meta}
             ]
    end
  end

  describe "GET /api/problems/search (no lang_code)" do
    test "dedupes a problem that matches in multiple languages", %{conn: conn} do
      en = language_fixture("aee", "AE EN")
      hi = language_fixture("aeh", "AE HI")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      # Same unique term in both languages -> two problem_lang rows match.
      term = "zzsearchtoken"
      en_meta = %{"text" => "english #{term}"}
      hi_meta = %{"text" => "hindi #{term}"}
      problem_language_fixture(problem, en, en_meta)
      problem_language_fixture(problem, hi, hi_meta)

      conn = get(conn, ~p"/api/problems/search?search=#{term}")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      assert get_resp_header(conn, "x-total-count") == ["1"]

      assert entry["lang_versions"] == [
               %{"lang_code" => "aee", "meta_data" => en_meta},
               %{"lang_code" => "aeh", "meta_data" => hi_meta}
             ]
    end

    test "ignores a lang_code query param (issue #679)", %{conn: conn} do
      en = language_fixture("afe", "AF EN")
      hi = language_fixture("afh", "AF HI")
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum_fixture())

      # Only the Hindi text matches; lang_code=afe used to hide it.
      problem_language_fixture(problem, en, %{"text" => "english"})
      problem_language_fixture(problem, hi, %{"text" => "hindi zzlangtoken"})

      conn = get(conn, ~p"/api/problems/search?search=zzlangtoken&lang_code=afe")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      refute Map.has_key?(entry, "meta_data")
      assert length(entry["lang_versions"]) == 2
      assert get_resp_header(conn, "x-total-count") == ["1"]
    end

    test "includes the paragraph for a comprehension problem (issue #664)", %{conn: conn} do
      en = language_fixture("bde", "BD EN")
      curriculum = curriculum_fixture()
      problem = comprehension_problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      term = "zzparagraphtoken"
      paragraph = paragraph_fixture("Search passage body")

      problem_language_fixture(problem, en, %{"text" => "english #{term}"},
        paragraph_id: paragraph.id
      )

      conn = get(conn, ~p"/api/problems/search?search=#{term}")
      body = json_response(conn, 200)

      assert [entry] = body
      assert entry["id"] == problem.id
      assert entry["paragraph"] == %{"id" => paragraph.id, "body" => "Search passage body"}
    end
  end

  # Issue #836: the CMS filters its per-chapter problem list by created date in
  # the browser, so every endpoint that serializes a problem has to carry it.
  # The CMS reads only the leading YYYY-MM-DD, hence the prefix assertion.
  describe "inserted_at (created date, issue #836)" do
    test "GET /api/problems returns it", %{conn: conn} do
      en = language_fixture("cae", "CA EN")
      hi = language_fixture("cah", "CA HI")
      curriculum = curriculum_fixture()
      topic = topic_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      resource_topic_fixture(problem, topic)

      problem_language_fixture(problem, en, %{"text" => "created EN"})
      problem_language_fixture(problem, hi, %{"text" => "created HI"})

      all_langs =
        conn
        |> get(~p"/api/problems?topic_id=#{topic.id}&curriculum_id=#{curriculum.id}")
        |> json_response(200)

      assert [entry] = all_langs
      assert_created_date(entry, problem)
    end

    test "GET /api/problems/search returns it", %{conn: conn} do
      en = language_fixture("cbe", "CB EN")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)

      term = "zzcreatedtoken"
      problem_language_fixture(problem, en, %{"text" => "english #{term}"})

      body =
        conn
        |> get(~p"/api/problems/search?search=#{term}")
        |> json_response(200)

      assert [entry] = body
      assert entry["id"] == problem.id
      assert_created_date(entry, problem)
    end

    test "GET /api/resource/test/:id/problems returns it", %{conn: conn} do
      en = language_fixture("cce", "CC EN")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      problem_language_fixture(problem, en, %{"text" => "test created"})

      test = test_fixture([problem.id])

      body =
        conn
        |> get(~p"/api/resource/test/#{test.id}/problems?curriculum_id=#{curriculum.id}")
        |> json_response(200)

      assert [entry] = body
      assert entry["id"] == problem.id
      assert_created_date(entry, problem)
    end

    test "GET /api/resource/problem/:problem_id returns it", %{conn: conn} do
      en = language_fixture("cde", "CD EN")
      curriculum = curriculum_fixture()
      problem = problem_fixture()
      resource_curriculum_fixture(problem, curriculum)
      problem_language_fixture(problem, en, %{"text" => "by id created"})

      body =
        conn
        |> get(~p"/api/resource/problem/#{problem.id}/#{curriculum.id}")
        |> json_response(200)

      assert body["id"] == problem.id
      assert_created_date(body, problem)
    end

    test "GET /api/resource/:id returns it", %{conn: conn} do
      problem = problem_fixture()

      body =
        conn
        |> get(~p"/api/resource/#{problem.id}")
        |> json_response(200)

      assert body["id"] == problem.id
      assert_created_date(body, problem)
    end
  end
end
