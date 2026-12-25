defmodule DbserviceWeb.ResourceController do
  use DbserviceWeb, :controller

  import Ecto.Query

  alias Dbservice.Chapters.Chapter
  alias Dbservice.Languages
  alias Dbservice.Languages.Language
  alias Dbservice.Paragraphs
  alias Dbservice.ProblemLanguages
  alias Dbservice.Repo
  alias Dbservice.ResourceCurriculums
  alias Dbservice.Resources
  alias Dbservice.Resources.Paragraph
  alias Dbservice.Resources.ProblemLanguage
  alias Dbservice.Resources.Resource
  alias Dbservice.Resources.ResourceChapter
  alias Dbservice.Resources.ResourceCurriculum
  alias Dbservice.Resources.ResourceTopic
  alias Dbservice.TopicCurriculums.TopicCurriculum
  alias Dbservice.Topics.Topic
  alias Dbservice.Utils.Pagination

  action_fallback(DbserviceWeb.FallbackController)

  use PhoenixSwagger

  alias DbserviceWeb.SwaggerSchema.Resource, as: SwaggerSchemaResource

  def swagger_definitions do
    Map.merge(
      SwaggerSchemaResource.resource(),
      SwaggerSchemaResource.resources()
    )
    |> Map.merge(SwaggerSchemaResource.problem_resource())
    |> Map.merge(SwaggerSchemaResource.move_resources())
    |> Map.merge(SwaggerSchemaResource.tests_containing_problems())
    |> Map.merge(SwaggerSchemaResource.problems_batch())
    |> Map.merge(SwaggerSchemaResource.similar_search())
  end

  swagger_path :index do
    get("/api/resource")

    parameters do
      params(:query, :string, "The resource of the content",
        required: false,
        name: "name"
      )
    end

    response(200, "OK", Schema.ref(:Resources))
  end

  def index(conn, params) do
    resources = Resources.list_resources(params)
    render(conn, :index, resource: resources)
  end

  swagger_path :create do
    post("/api/resource")

    parameters do
      body(:body, Schema.ref(:Resource), "Resource to create", required: true)
    end

    response(201, "Created", Schema.ref(:Resource))
  end

  def get_subtypes(conn, %{"type" => type}) do
    subtypes = Resources.list_subtypes_by_type(type)
    json(conn, subtypes)
  end

  swagger_path :test_sequences do
    get("/api/resources/test-sequences")
    summary("List the test-code sequence numbers already in use")

    description(
      "Test codes are `<program>-<type_code>-<sequence>-<year>`, e.g. `JN-P-1-26`. " <>
        "Given a program, type code and year, returns every sequence number already " <>
        "used by an existing test, sorted ascending. The caller derives the free " <>
        "numbers from this list, so gaps in the middle are visible rather than only " <>
        "the numbers after the current maximum. Matching is case sensitive."
    )

    parameters do
      program(:query, :string, "Program code, e.g. 'JN'", required: true)
      type_code(:query, :string, "Test type code, e.g. 'P' or 'MoT'", required: true)
      year(:query, :string, "Two-digit year, e.g. '26'", required: true)
    end

    response(200, "OK")
    response(400, "Bad Request - missing or malformed parameter")
  end

  def test_sequences(conn, params) do
    with {:ok, program} <- fetch_code_part(params, "program"),
         {:ok, type_code} <- fetch_code_part(params, "type_code"),
         {:ok, year} <- fetch_code_year(params) do
      json(conn, %{used_sequences: Resources.list_used_test_sequences(program, type_code, year)})
    else
      {:error, message} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: message})
    end
  end

  # Restricting the code parts to letters and digits keeps LIKE wildcards (`%`,
  # `_`) out of the pattern built in `Resources.list_used_test_sequences/3`. The
  # allowed program and type codes are not hardcoded here, so a newly added code
  # works without a change to this endpoint.
  defp fetch_code_part(params, key) do
    value = params[key]

    if is_binary(value) and Regex.match?(~r/\A[A-Za-z0-9]{1,10}\z/, value) do
      {:ok, value}
    else
      {:error, "#{key} is required and must be 1-10 letters or digits"}
    end
  end

  defp fetch_code_year(params) do
    value = params["year"]

    if is_binary(value) and Regex.match?(~r/\A[0-9]{2}\z/, value) do
      {:ok, value}
    else
      {:error, ~s(year is required and must be a two-digit string such as "26")}
    end
  end

  def create(conn, params) do
    type = params["type"]
    type_params = params["type_params"] || %{}

    case type do
      "test" -> handle_test_resource(conn, params)
      "video" -> handle_video_resource(conn, params, type_params)
      "problem" -> create_new_resource(conn, params)
      _ -> handle_default_resource(conn, params, type, type_params)
    end
  end

  defp handle_test_resource(conn, params) do
    code = params["code"]

    case Resources.get_resource_by_code(code) do
      nil -> create_new_resource(conn, params)
      _existing_resource -> {:error, "This test code has already been used."}
    end
  end

  defp handle_video_resource(conn, params, type_params) do
    link = type_params["src_link"]

    case Resources.get_resource_by_type_and_src_link("video", link) do
      nil -> create_new_resource(conn, params)
      existing_resource -> update_existing_resource(conn, existing_resource, params)
    end
  end

  defp handle_default_resource(conn, params, type, type_params) do
    case Resources.get_resource_by_type_and_type_params(type, type_params) do
      nil -> create_new_resource(conn, params)
      existing_resource -> update_existing_resource(conn, existing_resource, params)
    end
  end

  swagger_path :show do
    get("/api/resource/{resourceId}")

    parameters do
      resourceId(:path, :integer, "The id of the resource record", required: true)
    end

    response(200, "OK", Schema.ref(:Resource))
  end

  def show(conn, %{"id" => id}) do
    resource = Resources.get_resource!(id)
    render(conn, :show, resource: resource)
  end

  swagger_path :update do
    patch("/api/resource/{resourceId}")

    parameters do
      resourceId(:path, :integer, "The id of the resource record", required: true)
      body(:body, Schema.ref(:Resource), "Resource to create", required: true)
    end

    response(200, "Updated", Schema.ref(:Resource))
  end

  def update(conn, params) do
    resource = Resources.get_resource!(params["id"])

    with {:ok, %Resource{} = resource} <-
           Resources.update_resource_and_associations(resource, params) do
      render_updated_resource(conn, resource, params)
    end
  end

  # For problems, the response must also include the problem_lang data (meta_data)
  # and, for comprehension subtypes, the associated paragraph. Reuse the same
  # representation as GET /api/resource/problem/.../... . Fall back to the base
  # resource representation when the language data cannot be resolved.
  defp render_updated_resource(conn, %Resource{type: "problem"} = resource, params) do
    case fetch_problem_lang_for_render(resource, params["lang_code"]) do
      {%ProblemLanguage{} = problem_lang, resource_curriculum} ->
        render(conn, :problem_lang,
          resource: resource,
          meta_data: problem_lang.meta_data,
          lang_code: problem_lang.language.code,
          resource_curriculum: resource_curriculum,
          paragraph: problem_lang.paragraph
        )

      nil ->
        render(conn, :show, resource: resource)
    end
  end

  defp render_updated_resource(conn, resource, _params) do
    render(conn, :show, resource: resource)
  end

  defp fetch_problem_lang_for_render(resource, lang_code) do
    with %ProblemLanguage{} = problem_lang <- get_problem_language(resource, lang_code),
         %_{} = resource_curriculum <- first_resource_curriculum(resource) do
      {Repo.preload(problem_lang, [:paragraph, :language]), resource_curriculum}
    else
      _ -> nil
    end
  end

  defp get_problem_language(resource, lang_code) when is_binary(lang_code) and lang_code != "" do
    case Languages.get_language_by_code(lang_code) do
      %Language{id: lang_id} ->
        ProblemLanguages.get_problem_language_by_problem_id_and_language_id(resource.id, lang_id)

      _ ->
        nil
    end
  end

  defp get_problem_language(resource, _lang_code) do
    Repo.one(from(pl in ProblemLanguage, where: pl.res_id == ^resource.id, limit: 1))
  end

  defp first_resource_curriculum(resource) do
    resource.id
    |> ResourceCurriculums.list_resource_curriculums_by_resource_id()
    |> List.first()
  end

  swagger_path :move_resources do
    post("/api/resources/move")

    description(
      "Move one or more problems to a new curriculum/grade/subject/chapter/topic. Same body as PATCH resource but with resource_ids array."
    )

    parameters do
      body(:body, Schema.ref(:MoveResourcesRequest), "Resource IDs and target association params",
        required: true
      )
    end

    response(200, "OK", Schema.ref(:MoveResourcesResponse))
  end

  swagger_path :tests_containing_problems do
    post("/api/resources/tests-containing-problems")

    description(
      "Returns which tests contain any of the given problem IDs. Use to check if selected problems can be moved (e.g. they are used in tests)."
    )

    parameters do
      body(:body, Schema.ref(:TestsContainingProblemsRequest), "List of problem (resource) IDs",
        required: true
      )
    end

    response(200, "OK", Schema.ref(:TestsContainingProblemsResponse))
  end

  swagger_path :create_problems_batch do
    post("/api/resources/problems/batch")

    description(
      "Create multiple problems in one request. Optional top-level `paragraph` is created once and shared " <>
        "by all comprehension problems in the same request (no duplicate paragraph rows). Each `problems[i]` " <>
        "entry uses the same body shape as POST /api/resource for type problem. " <>
        "Returns created resources and per-index failures (partial success)."
    )

    parameters do
      body(
        :body,
        Schema.ref(:ProblemsBatchCreateRequest),
        "Top-level `paragraph` and `problems` array",
        required: true
      )
    end

    response(200, "OK", Schema.ref(:ProblemsBatchResponse))
  end

  def create_problems_batch(conn, params) do
    problems = params["problems"] || []

    if problems == [] do
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "problems must be a non-empty array"})
    else
      handle_batch_create_with_shared_paragraph(conn, problems, params)
    end
  end

  defp handle_batch_create_with_shared_paragraph(conn, problems, params) do
    case resolve_shared_paragraph_id(params) do
      {:ok, shared_paragraph_id} ->
        run_batch_create(conn, problems, shared_paragraph_id)

      {:error, %Ecto.Changeset{} = cs} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{errors: DbserviceWeb.ChangesetJSON.translate_errors(cs)})
    end
  end

  defp run_batch_create(conn, problems, shared_paragraph_id) do
    {created, failed} =
      problems
      |> Enum.with_index()
      |> Enum.map(fn {item, idx} ->
        {inject_shared_paragraph_id(item, shared_paragraph_id), idx}
      end)
      |> Enum.reduce({[], []}, &accumulate_batch_create/2)

    conn
    |> put_status(:ok)
    |> json(%{
      created: Enum.map(Enum.reverse(created), &DbserviceWeb.ResourceJSON.show(%{resource: &1})),
      failed: Enum.reverse(failed)
    })
  end

  defp resolve_shared_paragraph_id(params) do
    case nonempty_string(params["paragraph"]) do
      nil ->
        {:ok, nil}

      body ->
        case Paragraphs.create_paragraph(%{"body" => body}) do
          {:ok, %{id: pid}} -> {:ok, pid}
          {:error, _} = err -> err
        end
    end
  end

  defp inject_shared_paragraph_id(item, nil), do: item

  defp inject_shared_paragraph_id(item, paragraph_id) when is_integer(paragraph_id) do
    item
    |> Map.drop(["paragraph"])
    |> Map.put_new("paragraph_id", paragraph_id)
  end

  defp nonempty_string(s) when is_binary(s) do
    t = String.trim(s)
    if t == "", do: nil, else: t
  end

  defp nonempty_string(_), do: nil

  swagger_path :update_problems_batch do
    PhoenixSwagger.Path.patch("/api/resources/problems/batch")

    description(
      "Update multiple problems in one request. Each entry must include id (resource id) " <>
        "and the same fields as PATCH /api/resource. Only resources with type problem are updated. " <>
        "Optional top-level `paragraph` updates the body of the shared paragraph(s) linked to the " <>
        "comprehension problems being updated."
    )

    parameters do
      body(:body, Schema.ref(:ProblemsBatchUpdateRequest), "Array of problem patches with id",
        required: true
      )
    end

    response(200, "OK", Schema.ref(:ProblemsBatchUpdateResponse))
  end

  def update_problems_batch(conn, params) do
    problems = params["problems"] || []

    if problems == [] do
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "problems must be a non-empty array"})
    else
      update_shared_paragraph_if_provided(problems, params["paragraph"])

      {updated, failed} =
        problems
        |> Enum.with_index()
        |> Enum.reduce({[], []}, &accumulate_batch_update/2)

      conn
      |> put_status(:ok)
      |> json(%{
        updated:
          Enum.map(Enum.reverse(updated), &DbserviceWeb.ResourceJSON.show(%{resource: &1})),
        failed: Enum.reverse(failed)
      })
    end
  end

  defp update_shared_paragraph_if_provided(problems, paragraph) do
    case nonempty_string(paragraph) do
      nil ->
        :ok

      body ->
        problem_ids =
          problems
          |> Enum.map(&extract_batch_problem_id/1)
          |> Enum.reject(&is_nil/1)

        update_paragraphs_for_problem_ids(problem_ids, body)
    end
  end

  defp update_paragraphs_for_problem_ids(problem_ids, body),
    do: Paragraphs.update_paragraphs_for_resources(problem_ids, body)

  def tests_containing_problems(conn, params) do
    problem_ids = params["problem_ids"] || []

    if Enum.empty?(problem_ids) do
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "problem_ids is required and must be a non-empty array"})
    else
      results = Resources.get_tests_containing_problems(problem_ids)

      problem_tests =
        Enum.map(problem_ids, fn raw_id ->
          problem_id = normalize_id(raw_id)
          problem = problem_id && Repo.get(Resource, problem_id)
          problem_code = if problem, do: problem.code, else: nil

          tests_for_problem =
            results
            |> Enum.filter(fn %{problem_ids_in_test: pids} -> problem_id in pids end)
            |> Enum.map(fn %{test_id: id, test: test} ->
              %{
                test_id: id,
                test_code: test.code,
                name: format_resource_name(test.name)
              }
            end)
            |> Enum.uniq_by(& &1.test_id)

          %{
            problem_id: problem_id,
            problem_code: problem_code,
            tests: tests_for_problem
          }
        end)
        |> Enum.reject(fn %{problem_id: id} -> is_nil(id) end)

      conn
      |> put_status(:ok)
      |> json(%{problem_tests: problem_tests})
    end
  end

  defp normalize_id(id) when is_integer(id), do: id

  defp normalize_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp normalize_id(_), do: nil

  # Formats resource.name array to [%{lang_code: "en", resource: "..."}, ...]
  defp format_resource_name(nil), do: []

  defp format_resource_name(name) when is_list(name) do
    Enum.map(name, fn item ->
      item = item || %{}
      lang_code = item["lang_code"] || item["lang"] || item[:lang_code] || item[:lang]
      text = item["resource"] || item["value"] || item[:resource] || item[:value] || ""
      %{lang_code: lang_code, resource: text}
    end)
  end

  defp format_resource_name(_), do: []

  def move_resources(conn, params) do
    resource_ids = params["resource_ids"] || []
    # Association params only (no resource_ids)
    association_params = Map.drop(params, ["resource_ids"])

    if Enum.empty?(resource_ids) do
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "resource_ids is required and must be a non-empty array"})
    else
      result =
        Enum.reduce_while(resource_ids, {:ok, []}, fn id, {:ok, acc} ->
          resource = Resources.get_resource!(id)

          case Resources.update_resource_and_associations(resource, association_params) do
            {:ok, updated} -> {:cont, {:ok, [updated | acc]}}
            error -> {:halt, error}
          end
        end)

      case result do
        {:ok, resources} ->
          conn
          |> put_status(:ok)
          |> render(:index, resource: Enum.reverse(resources))

        {:error, %Ecto.Changeset{} = changeset} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{errors: DbserviceWeb.ChangesetJSON.translate_errors(changeset)})

        {:error, msg} when is_binary(msg) ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: msg})

        {:error, _} = err ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: inspect(err)})
      end
    end
  end

  swagger_path :delete do
    PhoenixSwagger.Path.delete("/api/resource/{resourceId}")

    parameters do
      resourceId(:path, :integer, "The id of the resource record", required: true)
    end

    response(204, "No Content")
  end

  def delete(conn, %{"id" => id}) do
    resource = Resources.get_resource!(id)

    with {:ok, %Resource{}} <- Resources.delete_resource(resource) do
      send_resp(conn, :no_content, "")
    end
  end

  defp transaction_create_resource(params) do
    Repo.transaction(fn ->
      params =
        Map.put(params, "tag_ids", Dbservice.Resources.resolve_tag_ids(params["tags"] || []))

      handle_resource_creation_and_association(params)
    end)
  end

  defp create_new_resource(conn, params) do
    result = transaction_create_resource(params)

    case result do
      {:ok, resource} ->
        conn
        |> put_status(:created)
        |> put_resp_header("location", ~p"/api/resource/#{resource}")
        |> render(:show, resource: resource)

      {:error, {:changeset_error, changeset}} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{errors: DbserviceWeb.ChangesetJSON.translate_errors(changeset)})

      {:error, {:curriculum_error, reason}} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "Failed to create resource curriculum entries: #{inspect(reason)}"})

      {:error, {:cms_status_error, reason}} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: reason})

      {:error, {:comprehension_error, reason}} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: reason})

      {:error, {:language_error, reason}} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: reason})
    end
  end

  defp accumulate_batch_create({item, index}, {created_acc, failed_acc}) do
    case safe_batch_call(fn -> batch_create_one_problem(item, index) end, index) do
      {:ok, resource} -> {[resource | created_acc], failed_acc}
      {:error, row} -> {created_acc, [row | failed_acc]}
    end
  end

  defp batch_create_one_problem(item, index) do
    item = Map.put_new(item, "type", "problem")

    if item["type"] != "problem" do
      {:error, %{index: index, error: "type must be \"problem\""}}
    else
      case transaction_create_resource(item) do
        {:ok, resource} ->
          {:ok, resource}

        {:error, reason} ->
          {:error, Map.merge(%{index: index}, format_batch_transaction_error(reason))}
      end
    end
  end

  defp accumulate_batch_update({item, index}, {ok_acc, failed_acc}) do
    case safe_batch_call(fn -> batch_update_one_problem(item, index) end, index) do
      {:ok, resource} -> {[resource | ok_acc], failed_acc}
      {:error, row} -> {ok_acc, [row | failed_acc]}
    end
  end

  defp safe_batch_call(fun, index) do
    fun.()
  rescue
    e ->
      {:error, %{index: index, error: Exception.message(e)}}
  end

  defp batch_update_one_problem(item, index) do
    id = extract_batch_problem_id(item)

    if is_nil(id) do
      {:error, %{index: index, error: "id is required"}}
    else
      do_batch_update_one_problem(item, index, id)
    end
  end

  defp extract_batch_problem_id(item) do
    id = Map.get(item, "id") || Map.get(item, :id)
    normalize_id(id)
  end

  defp do_batch_update_one_problem(item, index, id) do
    case Repo.get(Resource, id) do
      nil ->
        {:error, %{index: index, error: "resource not found"}}

      %Resource{type: "problem"} = resource ->
        item_with_id = Map.put(item, "id", id)
        apply_problem_batch_update(resource, item_with_id, index)

      _ ->
        {:error, %{index: index, error: "resource #{id} is not type problem"}}
    end
  end

  defp apply_problem_batch_update(resource, item_with_id, index) do
    case Resources.update_resource_and_associations(resource, item_with_id) do
      {:ok, %Resource{} = u} ->
        {:ok, u}

      {:error, %Ecto.Changeset{} = cs} ->
        {:error, %{index: index, errors: DbserviceWeb.ChangesetJSON.translate_errors(cs)}}

      {:error, msg} when is_binary(msg) ->
        {:error, %{index: index, error: msg}}

      {:error, other} ->
        {:error, %{index: index, error: inspect(other)}}
    end
  end

  defp format_batch_transaction_error({:changeset_error, changeset}) do
    %{errors: DbserviceWeb.ChangesetJSON.translate_errors(changeset)}
  end

  defp format_batch_transaction_error({:curriculum_error, reason}) do
    %{error: "Failed to create resource curriculum entries: #{inspect(reason)}"}
  end

  defp format_batch_transaction_error({:cms_status_error, reason}) do
    %{error: reason}
  end

  defp format_batch_transaction_error({:comprehension_error, reason}) do
    %{error: reason}
  end

  defp format_batch_transaction_error({:language_error, reason}) do
    %{error: reason}
  end

  defp format_batch_transaction_error(other) do
    %{error: inspect(other)}
  end

  defp handle_resource_creation_and_association(params) do
    case Resources.create_resource(params) do
      {:ok, %Resource{} = resource} ->
        resource = Resources.assign_code_after_insert(resource)
        handle_curriculum_and_related_inserts(resource, params)

      {:error, %Ecto.Changeset{} = changeset} ->
        Repo.rollback({:changeset_error, changeset})

      {:error, reason} ->
        Repo.rollback({:cms_status_error, reason})
    end
  end

  defp handle_curriculum_and_related_inserts(resource, params) do
    case Resources.create_resource_curriculums_for_resource(resource, params) do
      :ok ->
        insert_problem_language(resource, params)
        insert_resource_chapter(resource, params)
        insert_resource_topic(resource, params)
        insert_resource_concepts(resource, params)
        resource

      {:error, reason} ->
        Repo.rollback({:curriculum_error, reason})
    end
  end

  # New multi-language path (issues #602/#603): one problem_lang row per
  # lang_versions entry. Takes precedence over the flat lang_code/meta_data
  # format when both are present.
  defp insert_problem_language(resource, %{"lang_versions" => [_ | _] = lang_versions} = params) do
    params = resolve_shared_paragraph_for_lang_versions(resource, params)

    Enum.each(lang_versions, fn version ->
      lang_code = version["lang_code"]

      case lang_code && Repo.get_by(Language, code: lang_code) do
        %Language{} = language ->
          version_params = Map.put(params, "meta_data", version["meta_data"])
          do_insert_problem_language(resource, version_params, language.id)

        _ ->
          Repo.rollback({:language_error, "Language with code '#{lang_code}' not found"})
      end
    end)
  end

  # Old single-language path — kept for backward compatibility until the new
  # frontend (which sends lang_versions) is deployed.
  defp insert_problem_language(resource, %{"lang_code" => lang_code} = params)
       when not is_nil(lang_code) do
    if language = Repo.get_by(Language, code: lang_code) do
      do_insert_problem_language(resource, params, language.id)
    end
  end

  defp insert_problem_language(_, _), do: :ok

  defp do_insert_problem_language(resource, params, lang_id) do
    case Paragraphs.problem_language_insert_attrs(resource, params, lang_id) do
      {:ok, attrs} ->
        case Dbservice.ProblemLanguages.create_problem_language(attrs) do
          {:ok, _} -> :ok
          {:error, cs} -> Repo.rollback({:changeset_error, cs})
        end

      {:error, %Ecto.Changeset{} = cs} ->
        Repo.rollback({:changeset_error, cs})

      {:error, {:missing_paragraph_body, msg}} ->
        Repo.rollback({:comprehension_error, msg})
    end
  end

  # For comprehension problems with multiple language versions, the paragraph
  # body must become ONE shared paragraph row referenced by every problem_lang
  # row — creating it inside the per-version insert would duplicate it per language.
  defp resolve_shared_paragraph_for_lang_versions(resource, params) do
    body = Paragraphs.paragraph_body_for_comprehension(params)

    if is_binary(body) and Paragraphs.comprehension_problem?(resource, params) and
         not is_integer(params["paragraph_id"]) do
      case Paragraphs.create_paragraph(%{"body" => body}) do
        {:ok, paragraph} ->
          params |> Map.drop(["paragraph"]) |> Map.put("paragraph_id", paragraph.id)

        {:error, cs} ->
          Repo.rollback({:changeset_error, cs})
      end
    else
      params
    end
  end

  defp insert_resource_chapter(resource, %{"chapter_id" => chapter_id})
       when not is_nil(chapter_id) do
    Dbservice.ResourceChapters.create_resource_chapter(%{
      resource_id: resource.id,
      chapter_id: chapter_id
    })
  end

  defp insert_resource_chapter(_, _), do: :ok

  # A problem may be mapped to any number of topics, including topics outside its
  # own chapter (issue #784), so `topic_ids` is the list of every topic to map.
  # Other resource types (videos, documents, ...) still send the singular
  # `topic_id`; when both are present `topic_ids` wins. Problems take `topic_ids`
  # only, so a `topic_id` sent with a problem is ignored (issue #855). Create
  # paths deliberately do not check that a topic sits under the problem's chapter.
  defp insert_resource_topic(resource, %{"topic_ids" => topic_ids}) when is_list(topic_ids) do
    Enum.each(Resources.normalize_topic_ids(topic_ids), fn topic_id ->
      Dbservice.ResourceTopics.create_resource_topic(%{
        resource_id: resource.id,
        topic_id: topic_id
      })
    end)
  end

  defp insert_resource_topic(%Resource{type: type} = resource, %{"topic_id" => topic_id})
       when type != "problem" and not is_nil(topic_id) do
    Dbservice.ResourceTopics.create_resource_topic(%{
      resource_id: resource.id,
      topic_id: topic_id
    })
  end

  defp insert_resource_topic(_, _), do: :ok

  defp insert_resource_concepts(resource, %{"concept_ids" => concept_ids})
       when is_list(concept_ids) do
    Enum.each(concept_ids, fn concept_id ->
      Dbservice.ResourceConcepts.create_resource_concept(%{
        resource_id: resource.id,
        concept_id: concept_id
      })
    end)
  end

  defp insert_resource_concepts(_, _), do: :ok

  # Video, document, quiz and quiz_template resources are one row per link, so a
  # POST for a link that already exists updates that row. The same link is often
  # added under another curriculum/chapter/topic, so the incoming links are added
  # alongside the existing ones, and the CMS's blank `code` must not wipe the
  # generated one (issue #894).
  defp update_existing_resource(conn, existing_resource, params) do
    merged_params =
      existing_resource
      |> merge_tag_ids(params)
      |> keep_existing_code(existing_resource)

    Repo.transaction(fn ->
      with {:ok, %Resource{} = resource} <-
             Resources.update_resource(existing_resource, merged_params),
           resource = Resources.assign_code_after_insert(resource),
           :ok <- Resources.add_missing_resource_links(resource, merged_params) do
        resource
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, resource} ->
        conn
        |> put_status(:ok)
        |> render(:show, resource: resource)

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, changeset}

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, reason} ->
        {:error, inspect(reason)}
    end
  end

  defp keep_existing_code(params, %Resource{code: code}) do
    if blank_string?(code) or not blank_string?(params["code"]) do
      params
    else
      Map.delete(params, "code")
    end
  end

  defp blank_string?(nil), do: true
  defp blank_string?(s) when is_binary(s), do: String.trim(s) == ""
  defp blank_string?(_), do: false

  defp merge_tag_ids(existing_resource, params) do
    existing_tags = existing_resource.tag_ids || []
    new_tags = Map.get(params, "tag_ids") || []

    # Ensure unique tags, cast to integers if necessary
    merged_tags =
      (existing_tags ++ new_tags)
      # Normalize to integers
      |> Enum.map(&String.to_integer(to_string(&1)))
      |> Enum.uniq()

    Map.put(params, "tag_ids", merged_tags)
  end

  swagger_path :curriculum_resources do
    get("/api/resources/curriculum")

    parameters do
      curriculumId(
        :query,
        :integer,
        "The ID of the curriculum",
        required: true
      )

      gradeId(
        :query,
        :integer,
        "The ID of the grade (optional - if not provided, returns resources for all grades)",
        required: false
      )

      subjectId(
        :query,
        :integer,
        "The ID of the subject (optional)",
        required: false
      )

      chapterId(
        :query,
        :integer,
        "The ID of the chapter (optional)",
        required: false
      )

      topicId(
        :query,
        :integer,
        "The ID of the topic (optional)",
        required: false
      )

      type(
        :query,
        :string,
        "The type of resource (optional - e.g., 'video', 'test', 'problem')",
        required: false
      )

      subtype(
        :query,
        :string,
        "The subtype of resource (optional)",
        required: false
      )

      is_active(
        :query,
        :boolean,
        "Only resources that are active, or only retired ones (optional - omit for both)",
        required: false
      )

      limit(
        :query,
        :integer,
        "Number of resources to return (optional)",
        required: false
      )

      offset(
        :query,
        :integer,
        "Number of resources to skip (optional)",
        required: false
      )
    end

    response(200, "OK", Schema.ref(:Resources))
  end

  def curriculum_resources(conn, params) do
    query =
      if topic_scoped_curriculum_request?(params) do
        build_topic_scoped_curriculum_query(params)
      else
        build_default_curriculum_resources_query(params)
      end

    query =
      query
      |> filter_by_type(params)
      |> filter_by_subtype(params)
      |> filter_by_is_active(params)
      |> apply_pagination(params)

    resources = Repo.all(query)
    render(conn, "curriculum_index.json", resource: resources)
  end

  defp topic_scoped_curriculum_request?(params),
    do: Map.get(params, "topic_id") not in [nil, ""]

  # In-curriculum if resource_curriculum matches OR topic_curriculum links this topic.
  defp build_topic_scoped_curriculum_query(params) do
    curriculum_id = param_as_integer!(params, "curriculum_id")
    topic_id = param_as_integer!(params, "topic_id")

    query =
      from(r in Resource,
        as: :resource,
        join: rt in ResourceTopic,
        on: rt.resource_id == r.id,
        join: t in Topic,
        on: t.id == rt.topic_id,
        where: rt.topic_id == ^topic_id,
        where:
          exists(
            from(rc in ResourceCurriculum,
              where:
                rc.resource_id == parent_as(:resource).id and rc.curriculum_id == ^curriculum_id
            )
          ) or
            exists(
              from(tc in TopicCurriculum,
                where: tc.topic_id == ^topic_id and tc.curriculum_id == ^curriculum_id
              )
            ),
        distinct: r.id,
        order_by: [asc: r.id]
      )

    query =
      case param_as_integer(params, "chapter_id") do
        nil -> query
        chapter_id -> from([r, rt, t] in query, where: t.chapter_id == ^chapter_id)
      end

    filter_topic_scoped_by_grade_and_subject(query, params)
  end

  defp build_default_curriculum_resources_query(params) do
    curriculum_id = param_as_integer!(params, "curriculum_id")

    from(r in Resource,
      join: rc in ResourceCurriculum,
      on: rc.resource_id == r.id,
      where: rc.curriculum_id == ^curriculum_id,
      distinct: r.id,
      order_by: [asc: r.id]
    )
    |> filter_by_grade(params)
    |> filter_by_subject(params)
    |> filter_by_chapter(params)
  end

  defp filter_topic_scoped_by_grade_and_subject(query, params) do
    grade_id = param_as_integer(params, "grade_id")
    subject_id = param_as_integer(params, "subject_id")

    case {grade_id, subject_id} do
      {nil, nil} ->
        query

      {g, s} ->
        dyn =
          case {g, s} do
            {g, nil} -> dynamic([_, _, _, ch], ch.grade_id == ^g)
            {nil, s} -> dynamic([_, _, _, ch], ch.subject_id == ^s)
            {g, s} -> dynamic([_, _, _, ch], ch.grade_id == ^g and ch.subject_id == ^s)
          end

        from([r, rt, t] in query,
          join: ch in Chapter,
          on: ch.id == t.chapter_id,
          where: ^dyn
        )
    end
  end

  defp param_as_integer(params, key) do
    case Map.get(params, key) do
      nil -> nil
      "" -> nil
      v when is_integer(v) -> v
      v when is_binary(v) -> String.to_integer(v)
    end
  end

  defp param_as_integer!(params, key) do
    case param_as_integer(params, key) do
      nil -> raise ArgumentError, "missing or invalid query param: #{key}"
      v -> v
    end
  end

  defp filter_by_subject(query, %{"subject_id" => subject_id})
       when not is_nil(subject_id) do
    from([r, rc] in query,
      where: rc.subject_id == ^subject_id
    )
  end

  defp filter_by_subject(query, _), do: query

  defp filter_by_chapter(query, %{"chapter_id" => chapter_id}) when not is_nil(chapter_id) do
    from(r in query,
      join: rch in ResourceChapter,
      on: rch.resource_id == r.id,
      where: rch.chapter_id == ^chapter_id
    )
  end

  defp filter_by_chapter(query, _), do: query

  defp filter_by_grade(query, %{"grade_id" => grade_id}) when not is_nil(grade_id) do
    from([r, rc] in query,
      where: rc.grade_id == ^grade_id
    )
  end

  defp filter_by_grade(query, _), do: query

  defp filter_by_type(query, %{"type" => type}) when not is_nil(type) do
    from(r in query, where: r.type == ^type)
  end

  defp filter_by_type(query, _), do: query

  defp filter_by_subtype(query, %{"subtype" => subtype}) when not is_nil(subtype) do
    from(r in query, where: r.subtype == ^subtype)
  end

  defp filter_by_subtype(query, _), do: query

  # Opt-in: the CMS lists every resource so that a retired one can be brought
  # back, while Gurukul asks for is_active=true and sees only what is current.
  defp filter_by_is_active(query, %{"is_active" => is_active}) when is_active in [true, "true"] do
    from(r in query, where: r.is_active == true)
  end

  defp filter_by_is_active(query, %{"is_active" => is_active})
       when is_active in [false, "false"] do
    from(r in query, where: r.is_active == false)
  end

  defp filter_by_is_active(query, _), do: query

  defp apply_pagination(query, params) do
    from(r in query, limit: ^Pagination.limit(params), offset: ^Pagination.offset(params))
  end

  swagger_path :test_problems do
    get("/api/resource/test/{testId}/problems")

    parameters do
      testId(:path, :integer, "The ID of the test resource", required: true)

      langCode(
        :query,
        :string,
        "The code of the language to fetch problems in (e.g., 'en', 'hi'). " <>
          "Omit to get every problem once with all languages in lang_versions.",
        required: false
      )

      curriculumId(
        :query,
        :integer,
        "Deprecated and optional. Each problem has exactly one resource_curriculum " <>
          "row, so no curriculum filtering is needed. Accepted for backward " <>
          "compatibility and ignored otherwise.",
        required: false
      )
    end

    response(200, "OK", Schema.ref(:ProblemResource))
  end

  @doc """
  Returns all problems for a specific test.

  GET /api/resource/test/:id/problems

  - `lang_code` (optional): when given, returns problems in that single language
    (top-level meta_data is that language); when omitted, every problem is
    returned once with all languages in `lang_versions`.
  - `curriculum_id` (optional, deprecated): each problem has exactly one
    resource_curriculum row, so no curriculum filtering is needed. Accepted for
    backward compatibility and ignored when absent (issue #651).
  """
  def test_problems(conn, %{"id" => test_id} = params) do
    test_id = String.to_integer(test_id)
    lang_code = params["lang_code"]
    curriculum_id = param_as_integer(params, "curriculum_id")

    conn
    |> render_test_problems(fetch_test_problems(test_id, lang_code, curriculum_id), lang_code)
  end

  defp fetch_test_problems(test_id, lang_code, curriculum_id)
       when is_binary(lang_code) and lang_code != "" do
    Resources.get_problems_by_test_and_language(test_id, lang_code, curriculum_id)
  end

  defp fetch_test_problems(test_id, _lang_code, curriculum_id) do
    Resources.get_problems_by_test(test_id, curriculum_id)
  end

  defp render_test_problems(conn, result, lang_code) do
    case result do
      {:error, :language_not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Language with code '#{lang_code}' not found"})

      {:error, :test_not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Test resource not found"})

      {:error, :resource_not_test_type} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "The specified resource is not a test"})

      problems ->
        conn
        |> put_status(:ok)
        |> render("index.json", resource: problems)
    end
  end

  swagger_path :fetch_problems do
    get("/api/problems")
    summary("Fetch problems by chapter, optionally filtered to one topic")

    description(
      "Returns the problems of a chapter. An optional topic_id narrows the result to " <>
        "problems tagged with that topic; a problem may carry several topics (including " <>
        "topics from other chapters) and is still returned once. Problems with no topic " <>
        "at all are listed. When lang_code is given, results are limited to that language " <>
        "(top-level meta_data is that language). When lang_code is omitted, every problem " <>
        "is returned once with all languages in lang_versions for client-side filtering. " <>
        "Problems are ordered by code, then id. Paging is opt-in: send limit (with an " <>
        "optional offset) for one page at a time; omit limit and every matching problem is " <>
        "returned, as before. The x-total-count response header carries the number of " <>
        "matching problems, which never counts paragraph siblings."
    )

    parameters do
      chapter_id(:query, :integer, "Chapter ID", required: true)

      topic_id(
        :query,
        :integer,
        "Optional filter: only problems tagged with this topic. Sending topic_id without " <>
          "chapter_id is deprecated and lists problems by topic instead, for the currently " <>
          "deployed CMS only; it will be removed once that is updated.",
        required: false
      )

      curriculum_id(
        :query,
        :integer,
        "Deprecated and optional. Each problem/topic belongs to a single curriculum, so " <>
          "no curriculum filtering is needed. Accepted for backward compatibility.",
        required: false
      )

      lang_code(:query, :string, "Language code (omit for all languages)", required: false)

      limit(
        :query,
        :integer,
        "Page size, counted in matching problems. Omit it and every matching problem is " <>
          "returned unpaged. Values above the server maximum are clamped down to it.",
        required: false
      )

      offset(
        :query,
        :integer,
        "Number of matching problems to skip. Only meaningful alongside limit.",
        required: false
      )

      include_paragraph_siblings(
        :query,
        :boolean,
        "When true, also include comprehension problems that share a paragraph with any " <>
          "comprehension problem in the result, even if they belong to a different chapter " <>
          "or topic (curriculum_id and lang_code still apply). A sibling that matches the " <>
          "filter itself is listed on its own page; one that does not is appended to the " <>
          "page holding the first matching problem of that paragraph, so a page may be " <>
          "longer than limit. x-total-count excludes these siblings.",
        required: false
      )
    end

    response(200, "OK", Schema.ref(:ProblemResource))
  end

  # curriculum_id is optional and deprecated (issue #651): each problem belongs to
  # a single curriculum, so no curriculum filtering is needed. It is still
  # accepted (and applied) for backward compatibility.
  def fetch_problems(conn, params) do
    curriculum_id = param_as_integer(params, "curriculum_id")

    case problem_listing_scope(params) do
      {:ok, scope} ->
        fetch_problems_for_language(conn, scope, curriculum_id, params["lang_code"], params)

      :error ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "chapter_id is required"})
    end
  end

  # Problems are listed by chapter (issue #785); topic_id is only a filter within
  # that chapter. The topic-only form is the shape the currently deployed CMS
  # sends and is kept until it is updated.
  defp problem_listing_scope(params) do
    chapter_id = param_as_integer(params, "chapter_id")
    topic_id = param_as_integer(params, "topic_id")

    cond do
      chapter_id -> {:ok, {:chapter, chapter_id, topic_id}}
      topic_id -> {:ok, {:topic, topic_id}}
      true -> :error
    end
  end

  # Paging is opt-in: only a request that sends `limit` is paged, so the Question
  # Bank and the CMS that is live today keep getting every row. Pagination.limit/1
  # falls back to its default page size when `limit` is absent, so it is only
  # called once we know the caller asked for a page.
  defp problem_page(params) do
    if Map.has_key?(params, "limit") do
      %{limit: Pagination.limit(params), offset: Pagination.offset(params)}
    else
      nil
    end
  end

  defp fetch_problems_for_language(conn, scope, curriculum_id, lang_code, params)
       when is_binary(lang_code) and lang_code != "" do
    case Repo.get_by(Language, code: lang_code) do
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Language not found"})

      _language ->
        {page_query, total_count} =
          scope
          |> problems_query(curriculum_id, lang_code)
          |> page_of_problems(problem_page(params))

        matching =
          page_query
          |> Repo.all()
          |> Enum.uniq_by(& &1.resource.id)
          |> preload_paragraphs()

        problems = maybe_add_paragraph_siblings(matching, params, scope, curriculum_id, lang_code)

        conn
        |> put_total_count(total_count, matching)
        |> render("problems.json", problems: problems)
    end
  end

  defp fetch_problems_for_language(conn, scope, curriculum_id, _lang_code, params) do
    {page_query, total_count} =
      scope
      |> problems_query_all_langs(curriculum_id)
      |> page_of_problems(problem_page(params))

    matching =
      page_query
      |> Repo.all()
      |> Enum.uniq_by(& &1.resource.id)

    problems = maybe_add_paragraph_siblings_all_langs(matching, params, scope, curriculum_id)

    conn
    |> put_total_count(total_count, matching)
    |> render("problems.json", problems: problems)
  end

  # Mirrors GET /api/problems/search. The count is of matching problems only;
  # paragraph siblings are appended to a page but are not part of the result set
  # being paged over. An unpaged request already holds every matching problem, so
  # it needs no second query to know how many there are.
  defp put_total_count(conn, nil, matching),
    do: put_resp_header(conn, "x-total-count", Integer.to_string(length(matching)))

  defp put_total_count(conn, total_count, _matching),
    do: put_resp_header(conn, "x-total-count", Integer.to_string(total_count))

  # A page is cut over distinct problem ids and the rows then fetched for exactly
  # those ids: the resource_curriculum join (and problem_lang, in the
  # single-language shape) can emit several rows for one problem, so a LIMIT on
  # the joined query would hand back short or repeated pages.
  #
  # Returns the row query for this page plus the total number of matching
  # problems, or nil for the total when nothing was paged away.
  defp page_of_problems(query, nil), do: {query, nil}

  defp page_of_problems(query, %{limit: page_limit, offset: page_offset}) do
    ids_query = distinct_problem_ids(query)

    total_count =
      ids_query
      |> exclude(:order_by)
      |> subquery()
      |> Repo.aggregate(:count)

    page_ids =
      ids_query
      |> limit(^page_limit)
      |> offset(^page_offset)
      |> Repo.all()
      |> Enum.map(& &1.id)

    {from([resource: r] in query, where: r.id in ^page_ids), total_count}
  end

  # code is carried alongside the id because the pages are cut in code-then-id
  # order, and SELECT DISTINCT needs every ORDER BY expression in its select list.
  defp distinct_problem_ids(query) do
    query
    |> exclude(:select)
    |> distinct(true)
    |> select([resource: r], %{id: r.id, code: r.code})
  end

  # Scoped by chapter, not topic (issue #785): a problem's chapter is the one
  # thing it always has exactly one of, and joining resource_topic here would
  # both hide problems with no topic and return multi-topic problems more than
  # once. Topic is applied separately, as a filter.
  #
  # The chapter join is a LEFT join so that the deprecated topic-only listing
  # keeps returning a problem that has no resource_chapter row (the backfill
  # migration leaves none behind, but the legacy path should not depend on it).
  # A chapter-scoped request filters on rch.chapter_id, which drops those rows.
  defp problems_base_query(curriculum_id, lang_code) do
    from(r in Resource,
      as: :resource,
      left_join: rch in ResourceChapter,
      as: :resource_chapter,
      on: rch.resource_id == r.id,
      join: rc in ResourceCurriculum,
      as: :resource_curriculum,
      on: rc.resource_id == r.id,
      join: pl in ProblemLanguage,
      as: :problem_lang,
      on: pl.res_id == r.id,
      join: l in Language,
      on: l.id == pl.lang_id,
      where: l.code == ^lang_code,
      where: r.type == "problem",
      order_by: [asc: r.code, asc: r.id],
      select: %{
        resource: r,
        chapter_id: rch.chapter_id,
        resource_curriculums: [rc],
        requested_curriculum_id: rc.curriculum_id,
        problem_lang: pl
      }
    )
    |> maybe_filter_by_curriculum(curriculum_id)
  end

  # curriculum_id is optional (issue #651). Each problem belongs to a single
  # curriculum, so when it is omitted the ResourceCurriculum join already yields
  # that one row; when provided, restrict to it for backward compatibility.
  defp maybe_filter_by_curriculum(query, nil), do: query

  defp maybe_filter_by_curriculum(query, curriculum_id) do
    from([resource_curriculum: rc] in query, where: rc.curriculum_id == ^curriculum_id)
  end

  defp problems_query(scope, curriculum_id, lang_code) do
    curriculum_id
    |> problems_base_query(lang_code)
    |> apply_listing_scope(scope)
  end

  defp problems_query_all_langs(scope, curriculum_id) do
    curriculum_id
    |> problems_base_query_all_langs()
    |> apply_listing_scope(scope)
  end

  defp apply_listing_scope(query, {:chapter, chapter_id, topic_id}) do
    from([resource_chapter: rch] in query, where: rch.chapter_id == ^chapter_id)
    |> maybe_filter_by_topic(topic_id)
  end

  # Deprecated, transition only: list by topic across chapters, as the currently
  # deployed CMS still asks for.
  defp apply_listing_scope(query, {:topic, topic_id}) do
    maybe_filter_by_topic(query, topic_id)
  end

  defp maybe_filter_by_topic(query, nil), do: query

  # An `exists` subquery rather than a join, so a problem tagged with several
  # topics is not returned once per topic.
  defp maybe_filter_by_topic(query, topic_id) do
    from([resource: r] in query,
      where:
        exists(
          from(rt in ResourceTopic,
            where: rt.resource_id == parent_as(:resource).id and rt.topic_id == ^topic_id,
            select: 1
          )
        )
    )
  end

  defp preload_paragraphs(problems) do
    Enum.map(problems, fn p ->
      %{p | problem_lang: Repo.preload(p.problem_lang, :paragraph)}
    end)
  end

  defp maybe_add_paragraph_siblings(problems, params, scope, curriculum_id, lang_code) do
    if params["include_paragraph_siblings"] == "true" do
      paragraph_ids =
        problems
        |> Enum.map(fn p -> Map.get(p.problem_lang, :paragraph_id) end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      add_paragraph_siblings(problems, paragraph_ids, scope, curriculum_id, lang_code)
    else
      problems
    end
  end

  defp add_paragraph_siblings(problems, [], _scope, _curriculum_id, _lang_code), do: problems

  defp add_paragraph_siblings(problems, paragraph_ids, scope, curriculum_id, lang_code) do
    members =
      scope
      |> passage_members_query(curriculum_id, lang_code, paragraph_ids)
      |> Repo.all()

    {owned_paragraph_ids, matching_res_ids} = passage_ownership(members, problems)

    siblings =
      owned_paragraph_ids
      |> paragraph_siblings_query(curriculum_id, lang_code)
      |> Repo.all()
      |> Enum.reject(fn p -> MapSet.member?(matching_res_ids, p.resource.id) end)
      |> Enum.uniq_by(& &1.resource.id)
      |> preload_paragraphs()

    problems ++ siblings
  end

  # Which passages this page is responsible for, and every matching problem that
  # belongs to them.
  #
  # A sibling that matches the filter itself is left out here and simply listed on
  # its own page; only out-of-filter siblings are appended, and only once — to the
  # page holding the passage's first matching problem. `members` comes back in
  # code-then-id order, the order the pages are cut in, so the first row for a
  # passage is that problem. An unpaged request is a single page holding every
  # matching problem, so every passage on it qualifies, as before.
  defp passage_ownership(members, problems) do
    page_res_ids = MapSet.new(problems, & &1.resource.id)

    owned_paragraph_ids =
      members
      |> Enum.uniq_by(& &1.paragraph_id)
      |> Enum.filter(&MapSet.member?(page_res_ids, &1.id))
      |> Enum.map(& &1.paragraph_id)

    {owned_paragraph_ids, MapSet.new(members, & &1.id)}
  end

  defp passage_members_query(scope, curriculum_id, lang_code, paragraph_ids) do
    scope
    |> problems_query(curriculum_id, lang_code)
    |> exclude(:select)
    |> distinct(true)
    |> where([problem_lang: pl], pl.paragraph_id in ^paragraph_ids)
    |> select([resource: r, problem_lang: pl], %{
      id: r.id,
      code: r.code,
      paragraph_id: pl.paragraph_id
    })
  end

  defp paragraph_siblings_query(paragraph_ids, curriculum_id, lang_code) do
    from([problem_lang: pl] in problems_base_query(curriculum_id, lang_code),
      where: pl.paragraph_id in ^paragraph_ids
    )
  end

  # All-languages counterpart of problems_base_query/2. No problem_lang/language
  # join, so a problem appears at most once regardless of how many languages it
  # has; the per-language data is attached as lang_versions by the JSON layer.
  defp problems_base_query_all_langs(curriculum_id) do
    from(r in Resource,
      as: :resource,
      left_join: rch in ResourceChapter,
      as: :resource_chapter,
      on: rch.resource_id == r.id,
      join: rc in ResourceCurriculum,
      as: :resource_curriculum,
      on: rc.resource_id == r.id,
      where: r.type == "problem",
      order_by: [asc: r.code, asc: r.id],
      select: %{
        resource: r,
        chapter_id: rch.chapter_id,
        resource_curriculums: [rc],
        requested_curriculum_id: rc.curriculum_id
      }
    )
    |> maybe_filter_by_curriculum(curriculum_id)
  end

  defp maybe_add_paragraph_siblings_all_langs(problems, params, scope, curriculum_id) do
    if params["include_paragraph_siblings"] == "true" do
      res_ids = Enum.map(problems, & &1.resource.id)

      paragraph_ids =
        from(pl in ProblemLanguage,
          where: pl.res_id in ^res_ids and not is_nil(pl.paragraph_id),
          distinct: true,
          select: pl.paragraph_id
        )
        |> Repo.all()

      add_paragraph_siblings_all_langs(problems, paragraph_ids, scope, curriculum_id)
    else
      problems
    end
  end

  defp add_paragraph_siblings_all_langs(problems, [], _scope, _curriculum_id), do: problems

  defp add_paragraph_siblings_all_langs(problems, paragraph_ids, scope, curriculum_id) do
    members =
      scope
      |> passage_members_query_all_langs(curriculum_id, paragraph_ids)
      |> Repo.all()

    {owned_paragraph_ids, matching_res_ids} = passage_ownership(members, problems)

    # Any problem sharing one of these paragraphs, in any language.
    sibling_res_ids =
      from(pl in ProblemLanguage,
        where: pl.paragraph_id in ^owned_paragraph_ids,
        distinct: true,
        select: pl.res_id
      )
      |> Repo.all()

    siblings =
      from([resource: r] in problems_base_query_all_langs(curriculum_id),
        where: r.id in ^sibling_res_ids
      )
      |> Repo.all()
      |> Enum.reject(fn p -> MapSet.member?(matching_res_ids, p.resource.id) end)
      |> Enum.uniq_by(& &1.resource.id)

    problems ++ siblings
  end

  defp passage_members_query_all_langs(scope, curriculum_id, paragraph_ids) do
    scope
    |> problems_query_all_langs(curriculum_id)
    |> exclude(:select)
    |> distinct(true)
    |> join(:inner, [resource: r], pl in ProblemLanguage,
      on: pl.res_id == r.id,
      as: :problem_lang
    )
    |> where([problem_lang: pl], pl.paragraph_id in ^paragraph_ids)
    |> select([resource: r, problem_lang: pl], %{
      id: r.id,
      code: r.code,
      paragraph_id: pl.paragraph_id
    })
  end

  swagger_path :get_problem do
    get("/api/resource/problem/{problem_id}/{lang_code}/{curriculum_id}")

    parameters do
      problem_id(:path, :integer, "The id of the problem resource", required: true)
      lang_code(:path, :string, "The language code", required: true)
      curriculum_id(:path, :integer, "The curriculum ID", required: true)
    end

    response(200, "OK", Schema.ref(:ProblemResource))
    response(404, "Not Found")
  end

  @doc """
  Get a specific problem by resource ID, language code and curriculum ID.

  This endpoint returns problem data by joining the resource and problem_lang tables
  based on the provided problem_id, lang_code and curriculum_id parameters.
  """
  def get_problem(conn, %{
        "problem_id" => res_id,
        "lang_code" => lang_code,
        "curriculum_id" => curriculum_id
      }) do
    query =
      from(p in ProblemLanguage,
        join: r in Resource,
        on: r.id == p.res_id,
        join: l in Language,
        on: l.id == p.lang_id,
        where: p.res_id == ^res_id and l.code == ^lang_code,
        preload: [:paragraph, resource: {r, [:resource_curriculum]}, language: l]
      )

    case Repo.one(query) do
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Problem not found for given inputs"})

      problem_lang ->
        resource_curriculum =
          Enum.find(problem_lang.resource.resource_curriculum, fn rc ->
            rc.curriculum_id == String.to_integer(curriculum_id)
          end)

        case resource_curriculum do
          nil ->
            conn
            |> put_status(:not_found)
            |> json(%{error: "No resource found for given curriculum_id"})

          rc ->
            render(conn, "problem_lang.json",
              resource: problem_lang.resource,
              meta_data: problem_lang.meta_data,
              lang_code: problem_lang.language.code,
              resource_curriculum: rc,
              paragraph: problem_lang.paragraph
            )
        end
    end
  end

  swagger_path :get_problem_all_languages do
    get("/api/resource/problem/{problem_id}/{curriculum_id}")
    summary("Fetch a problem in all languages")

    description(
      "All-languages variant of the problem endpoint. Returns the problem with every " <>
        "available language in `lang_versions`, so the frontend can filter by language " <>
        "client-side. Top-level `meta_data`/`lang_code` are null since no single language " <>
        "is requested. `curriculum_id` is optional and deprecated (issue #651): each " <>
        "problem belongs to a single curriculum, so `/api/resource/problem/{problem_id}` " <>
        "returns the same result. The path segment is kept for backward compatibility."
    )

    parameters do
      problem_id(:path, :integer, "The id of the problem resource", required: true)

      curriculum_id(:path, :integer, "Deprecated and optional. The curriculum ID.",
        required: false
      )
    end

    response(200, "OK", Schema.ref(:ProblemResource))
    response(404, "Not Found")
  end

  @doc """
  Get a specific problem in all languages by resource ID.

  Unlike `get_problem/2`, this does not take a lang_code: the response carries
  every language in `lang_versions` and leaves the top-level single-language
  fields (`meta_data`, `lang_code`, `paragraph`) empty.

  `curriculum_id` is optional and deprecated (issue #651): each problem belongs
  to a single curriculum, so it is only used to pick which curriculum's fields
  to surface and falls back to the problem's single row when omitted.
  """
  def get_problem_all_languages(conn, %{"problem_id" => res_id, "curriculum_id" => curriculum_id}) do
    render_problem_all_languages(conn, res_id, curriculum_id)
  end

  def get_problem_all_languages(conn, %{"problem_id" => res_id}) do
    render_problem_all_languages(conn, res_id, nil)
  end

  defp render_problem_all_languages(conn, res_id, curriculum_id) do
    query =
      from(r in Resource,
        where: r.id == ^res_id and r.type == "problem",
        preload: [:resource_curriculum, problem_language: :paragraph]
      )

    case Repo.one(query) do
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Problem not found for given inputs"})

      resource ->
        case select_resource_curriculum(resource.resource_curriculum, curriculum_id) do
          nil ->
            conn
            |> put_status(:not_found)
            |> json(%{error: curriculum_not_found_message(curriculum_id)})

          rc ->
            render(conn, "problem_lang.json",
              resource: resource,
              meta_data: nil,
              lang_code: nil,
              resource_curriculum: rc,
              paragraph: paragraph_for_all_languages(resource)
            )
        end
    end
  end

  # With no curriculum_id, fall back to the problem's single resource_curriculum
  # row (issue #651); with one, restrict to the matching row as before.
  defp select_resource_curriculum(resource_curriculums, nil), do: List.first(resource_curriculums)

  defp select_resource_curriculum(resource_curriculums, curriculum_id) do
    Enum.find(resource_curriculums, fn rc ->
      rc.curriculum_id == String.to_integer(curriculum_id)
    end)
  end

  defp curriculum_not_found_message(nil), do: "No curriculum mapping found for this problem"
  defp curriculum_not_found_message(_), do: "No resource found for given curriculum_id"

  # For the all-languages variant we still surface the comprehension paragraph
  # even though no single language is requested. The passage is shared across a
  # comprehension problem's language versions, so any loaded problem_lang row's
  # paragraph works — pick the first one that has one.
  defp paragraph_for_all_languages(%Resource{problem_language: problem_languages})
       when is_list(problem_languages) do
    problem_languages
    |> Enum.map(& &1.paragraph)
    |> Enum.find(&match?(%Paragraph{}, &1))
  end

  defp paragraph_for_all_languages(_resource), do: nil

  swagger_path :search_problems do
    get("/api/problems/search")

    parameters do
      query(:string, "search", "Search term to find in problem text, hint, or solution",
        required: false
      )

      query(:string, "type", "Resource type (e.g., 'problem')", required: false)

      query(:string, "subtype", "Resource subtype", required: false)

      query(:string, "lang_code", "Language code for the problem (e.g., 'en', 'hi')",
        required: false
      )

      query(:integer, "limit", "Number of results per page", required: false)

      query(:integer, "offset", "Number of results to skip", required: false)

      query(:string, "sort_by", "Field to sort by (e.g., 'subtype', 'text')", required: false)

      query(:string, "sort_order", "Sort order: 'asc' or 'desc'", required: false)

      query(:string, "subject_id", "Subject id of the Resource", required: false)
    end

    response(200, "OK")
  end

  def search_problems(conn, params) do
    # Ensure type is set to "problem" for problem search
    params = Map.put(params, "type", "problem")

    # Ensure default values for pagination
    params =
      params
      |> Map.put_new("limit", 10)
      |> Map.put_new("offset", 0)

    # With a lang_code, results are one row per problem in that language. Without
    # it, the same problem can match on several languages, so use the deduped
    # all-languages search (one entry per problem, all languages in lang_versions).
    {total_count, problems} =
      if lang_code_present?(params) do
        {Resources.count_problems(params), Resources.search_problems(params)}
      else
        {Resources.count_problems_all_langs(params), Resources.search_problems_all_langs(params)}
      end

    conn
    |> put_resp_header("x-total-count", Integer.to_string(total_count))
    |> render("problems.json", problems: problems)
  end

  defp lang_code_present?(%{"lang_code" => code}) when is_binary(code) and code != "", do: true
  defp lang_code_present?(_), do: false

  swagger_path :similar_search do
    post("/api/problems/similar-search")
    summary("Fuzzy/similarity search for near-duplicate problems")

    description(
      "Given a problem's language texts (as stored in meta_data.text, HTML/LaTeX " <>
        "intact), returns existing problems whose question text is a near-duplicate " <>
        "(trigram similarity > 0.75), scoped per language. db-service normalizes " <>
        "the text internally, so the client sends it raw. Each language entry may " <>
        "also carry options, the answer options as stored in meta_data.options; " <>
        "when it does, match_score is the lower of the question and options " <>
        "similarity, so a shared stem with different options no longer matches. " <>
        "Options are compared as a set, so reordering them does not change the " <>
        "score, and a candidate with no options stored is scored on its question " <>
        "alone. Omit options and behaviour is unchanged. Pass the optional " <>
        "curriculum_id to restrict matches to problems in that curriculum; omit it " <>
        "and matching falls back to all curricula (deprecated — it will become " <>
        "required once every client sends it). Archived problems are never " <>
        "returned. Results are capped per language and sorted by match_score " <>
        "descending, each tagged with the lang_code it matched on."
    )

    parameters do
      body(:body, Schema.ref(:SimilarSearchRequest), "Per-language question texts",
        required: true
      )
    end

    response(200, "OK", Schema.ref(:SimilarSearchResponse))
  end

  @doc """
  POST /api/problems/similar-search — near-duplicate detection (issue #700).

  Body: `%{"languages" => [%{"lang_code" => "en", "text" => "<html>"}, ...]}`,
  plus an optional `curriculum_id` restricting matches to that curriculum
  (issue #745). Omitting it matches across all curricula, which is the
  pre-#745 behaviour and is deprecated.

  A language entry may also carry `"options" => ["<html>", ...]`, the answer
  options as stored in `meta_data.options`, which are then scored alongside the
  question (issue #777). Omitting them keeps the pre-#777 behaviour.
  """
  def similar_search(conn, %{"languages" => languages} = params) when is_list(languages) do
    curriculum_id = param_as_integer(params, "curriculum_id")
    json(conn, %{problems: Resources.similar_problems(languages, curriculum_id)})
  end

  def similar_search(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{
      error: "Request body must include a \"languages\" list of {lang_code, text, options?}"
    })
  end
end
