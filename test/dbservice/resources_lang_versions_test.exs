defmodule Dbservice.ResourcesLangVersionsTest do
  use Dbservice.DataCase

  import Ecto.Query

  alias Dbservice.Paragraphs
  alias Dbservice.ProblemLanguages
  alias Dbservice.Repo
  alias Dbservice.Resources
  alias Dbservice.Resources.ProblemLanguage

  # Unique codes to avoid colliding with any pre-existing language in the test DB.
  defp language_fixture(code, name) do
    {:ok, language} = Dbservice.Languages.create_language(%{"name" => name, "code" => code})
    language
  end

  defp problem_fixture(attrs \\ %{}) do
    {:ok, resource} =
      Resources.create_resource(Map.merge(%{"type" => "problem", "type_params" => %{}}, attrs))

    resource
  end

  defp problem_language_fixture(resource, language, meta_data, extra \\ %{}) do
    {:ok, problem_lang} =
      ProblemLanguages.create_problem_language(
        Map.merge(
          %{res_id: resource.id, lang_id: language.id, meta_data: meta_data},
          extra
        )
      )

    problem_lang
  end

  defp problem_lang_rows(resource_id) do
    from(pl in ProblemLanguage, where: pl.res_id == ^resource_id, order_by: [asc: pl.id])
    |> Repo.all()
  end

  describe "update_resource_and_associations/2 with lang_versions" do
    test "updates existing languages and inserts new ones" do
      en = language_fixture("upe", "Update EN")
      hi = language_fixture("uph", "Update HI")
      problem = problem_fixture()
      problem_language_fixture(problem, en, %{"text" => "old en"})

      {:ok, _} =
        Resources.update_resource_and_associations(problem, %{
          "lang_versions" => [
            %{"lang_code" => "upe", "meta_data" => %{"text" => "new en"}},
            %{"lang_code" => "uph", "meta_data" => %{"text" => "new hi"}}
          ]
        })

      rows = problem_lang_rows(problem.id)
      assert Enum.map(rows, & &1.lang_id) == [en.id, hi.id]
      assert Enum.map(rows, & &1.meta_data) == [%{"text" => "new en"}, %{"text" => "new hi"}]
    end

    test "deletes languages absent from lang_versions" do
      en = language_fixture("dle", "Delete EN")
      hi = language_fixture("dlh", "Delete HI")
      problem = problem_fixture()
      problem_language_fixture(problem, en, %{"text" => "en"})
      problem_language_fixture(problem, hi, %{"text" => "hi"})

      {:ok, _} =
        Resources.update_resource_and_associations(problem, %{
          "lang_versions" => [
            %{"lang_code" => "dle", "meta_data" => %{"text" => "en updated"}}
          ]
        })

      assert [row] = problem_lang_rows(problem.id)
      assert row.lang_id == en.id
      assert row.meta_data == %{"text" => "en updated"}
    end

    test "skips unknown lang_codes without touching valid entries" do
      en = language_fixture("ske", "Skip EN")
      problem = problem_fixture()
      problem_language_fixture(problem, en, %{"text" => "en"})

      {:ok, _} =
        Resources.update_resource_and_associations(problem, %{
          "lang_versions" => [
            %{"lang_code" => "ske", "meta_data" => %{"text" => "en updated"}},
            %{"lang_code" => "nope", "meta_data" => %{"text" => "bad"}}
          ]
        })

      assert [row] = problem_lang_rows(problem.id)
      assert row.lang_id == en.id
      assert row.meta_data == %{"text" => "en updated"}
    end

    test "rejects the old flat lang_code + meta_data format before writing anything" do
      en = language_fixture("ofe", "Old Flat EN")
      hi = language_fixture("ofh", "Old Flat HI")
      problem = problem_fixture(%{"code" => "OLD-FLAT"})
      problem_language_fixture(problem, en, %{"text" => "en"})
      problem_language_fixture(problem, hi, %{"text" => "hi"})

      for params <- [
            %{"lang_code" => "ofe", "meta_data" => %{"text" => "en updated"}},
            %{"meta_data" => %{"text" => "en updated"}}
          ] do
        assert {:error, message} =
                 Resources.update_resource_and_associations(
                   problem,
                   Map.put(params, "code", "CHANGED")
                 )

        assert message =~ "lang_versions is required"
      end

      assert Resources.get_resource!(problem.id).code == "OLD-FLAT"
      rows = problem_lang_rows(problem.id)
      assert Enum.map(rows, & &1.meta_data) == [%{"text" => "en"}, %{"text" => "hi"}]
    end

    test "an update that does not touch content needs no lang_versions" do
      en = language_fixture("ofs", "Status Only EN")
      problem = problem_fixture()
      problem_language_fixture(problem, en, %{"text" => "en"})

      # The CMS archive call sends a stray lang_code; it is ignored.
      assert {:ok, updated} =
               Resources.update_resource_and_associations(problem, %{
                 "is_active" => false,
                 "lang_code" => "ofs"
               })

      refute updated.is_active
      assert [%{meta_data: %{"text" => "en"}}] = problem_lang_rows(problem.id)
    end

    test "a new language of a comprehension problem joins the shared paragraph" do
      en = language_fixture("cpe", "Comprehension EN")
      hi = language_fixture("cph", "Comprehension HI")
      problem = problem_fixture(%{"subtype" => "comprehension"})
      {:ok, paragraph} = Paragraphs.create_paragraph(%{"body" => "Shared passage"})
      problem_language_fixture(problem, en, %{"text" => "en"}, %{paragraph_id: paragraph.id})

      {:ok, _} =
        Resources.update_resource_and_associations(problem, %{
          "lang_versions" => [
            %{"lang_code" => "cpe", "meta_data" => %{"text" => "en"}},
            %{"lang_code" => "cph", "meta_data" => %{"text" => "hi"}}
          ]
        })

      rows = problem_lang_rows(problem.id)
      assert Enum.map(rows, & &1.lang_id) == [en.id, hi.id]
      assert Enum.map(rows, & &1.paragraph_id) == [paragraph.id, paragraph.id]
    end

    test "paragraph body in the request updates the shared paragraph once" do
      en = language_fixture("pbe", "Paragraph EN")
      problem = problem_fixture(%{"subtype" => "comprehension"})
      {:ok, paragraph} = Paragraphs.create_paragraph(%{"body" => "Old passage"})
      problem_language_fixture(problem, en, %{"text" => "en"}, %{paragraph_id: paragraph.id})

      {:ok, _} =
        Resources.update_resource_and_associations(problem, %{
          "paragraph" => "New passage",
          "lang_versions" => [
            %{"lang_code" => "pbe", "meta_data" => %{"text" => "en updated"}}
          ]
        })

      assert Paragraphs.fetch_paragraph!(paragraph.id).body == "New passage"
      assert [row] = problem_lang_rows(problem.id)
      assert row.meta_data == %{"text" => "en updated"}
    end
  end
end
