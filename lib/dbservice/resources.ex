defmodule Dbservice.Resources do
  @moduledoc """
  The Resources context.
  """

  import Ecto.Query, warn: false
  alias Dbservice.Repo

  alias Dbservice.Resources.Resource
  alias Dbservice.Resources.ProblemLanguage
  alias Dbservice.Resources.Paragraph
  alias Dbservice.Resources.ProblemText
  alias Dbservice.Languages.Language
  alias Dbservice.Resources.{ResourceTopic, ResourceChapter, ResourceConcept}
  alias Dbservice.Utils.Util
  alias Dbservice.Utils.Pagination
  alias Dbservice.CmsStatuses
  alias Dbservice.CmsStatuses.CmsStatus
  alias Dbservice.Chapters.Chapter
  alias Dbservice.Topics.Topic
  alias Dbservice.ChapterCurriculums
  alias Dbservice.Paragraphs

  # Type + subtype → code_prefix; keep in sync with resource_types in priv/repo/seeds/resources.exs
  @non_problem_code_prefixes %{
    {"document", "Module"} => "M",
    {"video", "Video Lectures"} => "V",
    {"quiz", "Assessment"} => "Q",
    {"document", "Previous Year Questions"} => "PYQ"
  }

  @doc """
  Returns the list of resource.
  ## Examples
      iex> list_resource()
      [%Resource{}, ...]
  """
  def list_resource do
    Repo.all(Resource)
  end

  @doc """
  Gets a single resource.
  Raises `Ecto.NoResultsError` if the resource does not exist.
  ## Examples
      iex> get_resource!(123)
      %Resource{}
      iex> get_resource!(456)
      ** (Ecto.NoResultsError)
  """
  def get_resource!(id), do: Repo.get!(Resource, id)

  @doc """
  Gets all problems for a specific test in a specific language.

  ## Parameters
    - test_id: ID of the test resource
    - lang_code: Code of the language to fetch problems in (e.g., "en", "hi")
    - curriculum_id: optional; deprecated. Each problem has exactly one
      resource_curriculum row, so no curriculum filtering is needed. Accepted
      for backward compatibility and ignored when nil (issue #651).

  ## Returns
    - List of problem resources with their metadata from problem_lang table and difficulty_level from resource_curriculum
  """
  def get_problems_by_test_and_language(test_id, lang_code, curriculum_id \\ nil) do
    language = from(l in Language, where: l.code == ^lang_code, select: l) |> Repo.one()

    case language do
      nil -> {:error, :language_not_found}
      %Language{id: lang_id} -> get_problems_for_test(test_id, lang_id, curriculum_id)
    end
  end

  @doc """
  All-languages counterpart of `get_problems_by_test_and_language/3`. Returns
  every problem in the test once (no language filter); each problem's languages
  are attached as `lang_versions` by the JSON layer.

  `curriculum_id` is optional and deprecated (see issue #651): each problem has
  exactly one resource_curriculum row, so it is only used to pick which
  curriculum's fields to surface and falls back to that single row when nil.
  """
  def get_problems_by_test(test_id, curriculum_id \\ nil) do
    test_resource = Repo.get(Resource, test_id)

    cond do
      is_nil(test_resource) -> {:error, :test_not_found}
      test_resource.type != "test" -> {:error, :resource_not_test_type}
      true -> fetch_and_format_problems_all_langs(test_resource, curriculum_id)
    end
  end

  defp fetch_and_format_problems_all_langs(test_resource, curriculum_id) do
    problem_ids = extract_problem_ids_from_test(test_resource.type_params)

    problems =
      from(r in Resource,
        where: r.id in ^problem_ids and r.type == "problem",
        preload: [:resource_curriculum, :chapter]
      )
      |> Repo.all()
      # SQL `IN` does not preserve list order, so re-sort to match the order the
      # ids appear in the test's type_params (the order the test defines).
      |> order_problems_by_ids(problem_ids)

    Enum.map(problems, fn resource ->
      %{
        resource: resource,
        resource_curriculums: resource.resource_curriculum,
        problem_lang: %{},
        requested_curriculum_id: curriculum_id
      }
    end)
  end

  defp get_problems_for_test(test_id, lang_id, curriculum_id) do
    test_resource = Repo.get(Resource, test_id)

    cond do
      is_nil(test_resource) -> {:error, :test_not_found}
      test_resource.type != "test" -> {:error, :resource_not_test_type}
      true -> fetch_and_format_problems(test_resource, lang_id, curriculum_id)
    end
  end

  defp fetch_and_format_problems(test_resource, lang_id, curriculum_id) do
    problem_ids = extract_problem_ids_from_test(test_resource.type_params)

    problem_lang_query =
      from(pl in ProblemLanguage, where: pl.lang_id == ^lang_id, preload: :paragraph)

    problems =
      from(r in Resource,
        where: r.id in ^problem_ids and r.type == "problem",
        preload: [
          :resource_curriculum,
          :chapter,
          problem_language: ^problem_lang_query
        ]
      )
      |> Repo.all()
      # SQL `IN` does not preserve list order, so re-sort the fetched problems to match the
      # order the ids appear in the test's type_params (the order the test defines).
      |> order_problems_by_ids(problem_ids)

    Enum.map(problems, fn resource ->
      problem_lang = Enum.find(resource.problem_language, &(&1.lang_id == lang_id))

      %{
        resource: resource,
        resource_curriculums: resource.resource_curriculum,
        problem_lang: problem_lang || %{},
        requested_curriculum_id: curriculum_id
      }
    end)
  end

  # Re-sorts fetched problem resources to match the order the ids appear in the test's
  # type_params. Ids that don't resolve to a problem resource are dropped; duplicate ids
  # collapse to a single (first) occurrence.
  defp order_problems_by_ids(problems, problem_ids) do
    problems_by_id = Map.new(problems, &{&1.id, &1})

    problem_ids
    |> Enum.uniq()
    |> Enum.map(&Map.get(problems_by_id, &1))
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  Extracts all problem IDs from a test's type_params structure.
  Keeps nesting depth at maximum of 2 levels.
  Handles both string and atom keys (Ecto/DB may return either from jsonb).
  """
  def extract_problem_ids_from_test(type_params) do
    type_params = ensure_map(type_params)
    # Some tests have "subjects" at top level; others nest under "type_params" (e.g. test id 4).
    subjects = get_attr(type_params, "subjects") || get_attr(type_params, :subjects)

    subjects =
      if is_nil(subjects) || subjects == [] do
        inner = get_attr(type_params, "type_params") || get_attr(type_params, :type_params)
        get_attr(ensure_map(inner), "subjects") || get_attr(ensure_map(inner), :subjects) || []
      else
        subjects
      end

    extract_problems_from_subjects(List.wrap(subjects))
  end

  defp extract_problems_from_subjects(subjects) when is_list(subjects) do
    Enum.flat_map(subjects, fn subject ->
      sections = get_attr(subject, "sections") || get_attr(subject, :sections) || []
      extract_problems_from_sections(List.wrap(sections))
    end)
  end

  defp extract_problems_from_subjects(_), do: []

  defp extract_problems_from_sections(sections) when is_list(sections) do
    Enum.flat_map(sections, fn section ->
      extract_problems_from_section(section)
    end)
  end

  defp extract_problems_from_sections(_), do: []

  defp extract_problems_from_section(section) do
    compulsory = get_attr(section, "compulsory") || get_attr(section, :compulsory) || %{}
    optional = get_attr(section, "optional") || get_attr(section, :optional) || %{}

    (problems_list_from_sub(compulsory) ++ problems_list_from_sub(optional))
    |> Enum.map(&problem_id_from_map/1)
    |> Enum.reject(&is_nil/1)
  end

  defp problems_list_from_sub(sub) do
    List.wrap(get_attr(sub, "problems") || get_attr(sub, :problems) || [])
  end

  defp problem_id_from_map(problem), do: get_attr(problem, "id") || get_attr(problem, :id)

  # Ensure we have a map (decode JSON string if needed).
  defp ensure_map(nil), do: %{}
  defp ensure_map(%{} = m), do: m

  defp ensure_map(bin) when is_binary(bin) do
    case Jason.decode(bin) do
      {:ok, map} when is_map(map) -> map
      _ -> %{}
    end
  end

  defp ensure_map(_), do: %{}

  # Get map value by string or atom key (Ecto/DB may return either for jsonb).
  defp get_attr(map, _key) when not is_map(map), do: nil

  defp get_attr(map, key) when is_map(map) do
    case Map.get(map, key) do
      nil when is_binary(key) ->
        try do
          Map.get(map, String.to_existing_atom(key))
        rescue
          ArgumentError -> nil
        end

      nil when is_atom(key) ->
        Map.get(map, Atom.to_string(key))

      val ->
        val
    end
  end

  @doc """
  Returns all tests that contain any of the given problem IDs.
  Used to determine if selected problems can be moved (e.g. if they are part of a test).

  ## Parameters
    - problem_ids: List of resource (problem) IDs to look up.

  ## Returns
    - List of maps: `%{test_id: id, test: %Resource{}, problem_ids_in_test: [ids]}` where
      `problem_ids_in_test` are the requested problem IDs that appear in that test.

  ## Examples
      iex> get_tests_containing_problems([5014, 5015])
      [%{test_id: 100, test: %Resource{}, problem_ids_in_test: [5014]}, ...]
  """
  def get_tests_containing_problems(problem_ids) when is_list(problem_ids) do
    requested_set =
      problem_ids
      |> Enum.map(&to_id/1)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    if MapSet.size(requested_set) == 0 do
      []
    else
      tests = from(r in Resource, where: r.type == "test", select: r) |> Repo.all()

      tests
      |> Enum.map(fn test ->
        test_problem_ids = extract_problem_ids_from_test(test.type_params || %{})

        contained =
          test_problem_ids
          |> Enum.map(&to_id/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.filter(&MapSet.member?(requested_set, &1))
          |> Enum.uniq()

        {test, contained}
      end)
      |> Enum.reject(fn {_test, contained} -> contained == [] end)
      |> Enum.map(fn {test, contained} ->
        %{
          test_id: test.id,
          test: test,
          problem_ids_in_test: contained
        }
      end)
    end
  end

  @doc """
  Returns the tests that contain the given problem, as
  `[%{test_id: id, test_code: code}]` ordered by test id.

  A test references its problems inside `type_params` rather than through a join
  table, so the ids are pulled out in Elixir with the same extractor
  `get_tests_containing_problems/1` uses. Only the columns the caller needs are
  loaded, since this runs on every single-problem fetch.
  """
  def get_tests_containing_problem(problem_id) do
    case to_id(problem_id) do
      nil ->
        []

      id ->
        from(r in Resource,
          where: r.type == "test",
          order_by: [asc: r.id],
          select: %{id: r.id, code: r.code, type_params: r.type_params}
        )
        |> Repo.all()
        |> Enum.filter(&test_contains_problem?(&1, id))
        |> Enum.map(&%{test_id: &1.id, test_code: &1.code})
    end
  end

  defp test_contains_problem?(test, problem_id) do
    test.type_params
    |> extract_problem_ids_from_test()
    |> Enum.any?(fn id -> to_id(id) == problem_id end)
  end

  defp to_id(id) when is_integer(id), do: id

  defp to_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, _} -> int
      :error -> id
    end
  end

  defp to_id(id), do: id

  @doc """
  Returns a list of unique subtypes for a given type.

  ## Examples

      iex> list_subtypes_by_type("test")
      ["subtype1", "subtype2", "subtype3"]

      iex> list_subtypes_by_type("nonexistent")
      []
  """
  def list_subtypes_by_type(type) do
    query =
      from(r in Resource,
        where: r.type == ^type and not is_nil(r.subtype),
        select: r.subtype,
        distinct: true,
        order_by: r.subtype
      )

    Repo.all(query)
  end

  @doc """
  Lists the sequence numbers already used by test codes for a
  program/type_code/year combination.

  A test code is `<program>-<type_code>-<sequence>-<year>`, e.g. `JN-P-1-26`.
  Returns every used sequence number, sorted and deduplicated, so a caller can
  work out the free numbers itself — including gaps in the middle, which a
  "next available sequence" answer would hide.

  Matching is case sensitive, because type codes are not uniformly cased
  (`MoT` alongside `P` and `FST`).

  ## Examples

      iex> list_used_test_sequences("JN", "P", "26")
      [1, 2, 3, 7, 10]

      iex> list_used_test_sequences("JN", "P", "99")
      []
  """
  def list_used_test_sequences(program, type_code, year) do
    pattern = "#{program}-#{type_code}-%-#{year}"

    from(r in Resource,
      where: r.type == "test" and like(r.code, ^pattern),
      select: r.code
    )
    |> Repo.all()
    |> Enum.flat_map(&test_code_sequence(&1, program, type_code, year))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The `%` in the LIKE pattern spans hyphens, so `JN-P-%-26` also matches codes
  # with extra parts such as `JN-P-1-2-26`. Split each code back into its four
  # parts and keep only an exact `<program>-<type_code>-<sequence>-<year>` match
  # with a numeric sequence.
  defp test_code_sequence(code, program, type_code, year) do
    with [^program, ^type_code, sequence, ^year] <- String.split(code, "-"),
         {number, ""} <- Integer.parse(sequence) do
      [number]
    else
      _ -> []
    end
  end

  @doc """
  Gets a resource by name and sourceId.

  Raises `Ecto.NoResultsError` if the School does not exist.

  ## Examples

      iex> get_resource_by_type_and_type_params("abc",{"src_link": "youtube"})
      %Resource{}

      iex> get_resource_by_type_and_type_params("abc", {"src_link": "youtube"})
      ** (Ecto.NoResultsError)

  """
  def get_resource_by_type_and_type_params(type, type_params) do
    Repo.get_by(Resource, type: type, type_params: type_params)
  end

  @doc """
  Gets a resource by type and src_link from type_params.
  Returns nil if not found.
  """
  def get_resource_by_type_and_src_link(type, src_link) do
    query =
      from(r in Resource,
        where: r.type == ^type and fragment("?->>'src_link' = ?", r.type_params, ^src_link)
      )

    Repo.one(query)
  end

  @doc """
  Gets a resource by code.
  Returns nil if not found.
  """
  def get_resource_by_code(code) do
    Repo.get_by(Resource, code: code)
  end

  @doc """
  Creates a resource.
  ## Examples
      iex> create_resource(%{field: value})
      {:ok, %Resource{}}
      iex> create_resource(%{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def create_resource(attrs \\ %{}) do
    with {:ok, attrs} <- CmsStatuses.ensure_cms_status_id(attrs) do
      %Resource{}
      |> Resource.changeset(attrs)
      |> Repo.insert()
    end
  end

  @doc """
  After insert: problems always get `P` + zero-padded id; other types get `<prefix>-<id>` when `code` is blank.
  Prefix comes from type/subtype (see seeds `resource_types`); unknown combinations use the first letter of `type`.
  """
  def assign_code_after_insert(%Resource{type: "problem"} = resource) do
    code = generate_next_resource_code(resource.id)

    case update_resource(resource, %{code: code}) do
      {:ok, updated} -> updated
      {:error, _} -> resource
    end
  end

  def assign_code_after_insert(%Resource{} = resource) do
    if code_blank?(resource.code) do
      prefix = code_prefix_for_non_problem(resource)
      new_code = "#{prefix}-#{resource.id}"

      case update_resource(resource, %{code: new_code}) do
        {:ok, updated} -> updated
        {:error, _} -> resource
      end
    else
      resource
    end
  end

  defp code_blank?(nil), do: true
  defp code_blank?(""), do: true

  defp code_blank?(s) when is_binary(s) do
    s |> String.trim() |> Kernel.==("")
  end

  defp code_blank?(_), do: true

  defp code_prefix_for_non_problem(%Resource{type: type, subtype: subtype}) do
    t = normalize_type_subtype_string(type)
    s = normalize_type_subtype_string(subtype)

    Map.get(@non_problem_code_prefixes, {t, s}) || fallback_code_prefix(t)
  end

  defp normalize_type_subtype_string(nil), do: ""
  defp normalize_type_subtype_string(s) when is_binary(s), do: String.trim(s)

  defp normalize_type_subtype_string(s),
    do: s |> to_string() |> String.trim()

  defp fallback_code_prefix(""), do: "R"

  defp fallback_code_prefix(t) do
    case String.first(t) do
      nil -> "R"
      c -> String.upcase(c)
    end
  end

  @doc """
  Updates a resource.
  ## Examples
      iex> update_resource(resource, %{field: new_value})
      {:ok, %Resource{}}
      iex> update_resource(resource, %{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def update_resource(%Resource{} = resource, attrs) do
    with {:ok, attrs} <- CmsStatuses.ensure_cms_status_id(attrs) do
      resource
      |> Resource.changeset(attrs)
      |> Repo.update()
    end
  end

  @doc """
  Deletes a resource.
  ## Examples
      iex> delete_resource(resource)
      {:ok, %Resource{}}
      iex> delete_resource(resource)
      {:error, %Ecto.Changeset{}}
  """
  def delete_resource(%Resource{} = resource) do
    Repo.transaction(fn ->
      delete_resource_associations(resource.id)

      resource
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.foreign_key_constraint(:id,
        name: "resource_chapter_resource_id_fkey",
        message: "cannot delete: linked to a chapter (resource_chapter)"
      )
      |> Ecto.Changeset.foreign_key_constraint(:id,
        name: "resource_curriculum_resource_id_fkey",
        message: "cannot delete: linked to a curriculum/grade/subject (resource_curriculum)"
      )
      |> Repo.delete()
    end)
    |> case do
      {:ok, {:ok, deleted}} -> {:ok, deleted}
      {:ok, {:error, %Ecto.Changeset{} = changeset}} -> {:error, changeset}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  defp delete_resource_associations(resource_id) do
    [
      {Dbservice.Resources.ResourceChapter, :resource_id},
      {Dbservice.Resources.ResourceCurriculum, :resource_id},
      {Dbservice.Resources.ResourceTopic, :resource_id},
      {Dbservice.Resources.ResourceConcept, :resource_id},
      {Dbservice.Resources.ProblemLanguage, :res_id}
    ]
    |> Enum.each(fn {schema, fk_field} ->
      from(r in schema, where: field(r, ^fk_field) == ^resource_id)
      |> Repo.delete_all()
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking resource changes.
  ## Examples
      iex> change_resource(resource)
      %Ecto.Changeset{data: %Resource{}}
  """
  def change_resource(%Resource{} = resource, attrs \\ %{}) do
    Resource.changeset(resource, attrs)
  end

  @doc """
  Creates multiple ResourceCurriculum entries for a given resource using a params map.

  - `resource`: The resource struct.
  - `params`: Map expected to contain:
      - "curriculum_grades": List of maps, each with "curriculum_id" and "grade_id".
      - "subject_id": The subject_id to use for all entries (global for this resource).
      - "difficulty_level": The difficulty_level to use for all entries (global for this resource).

  Each ResourceCurriculum will be created with the same subject_id and difficulty_level.

  `grade_id` is optional for most resource types: resources under grade-less curricula
  (e.g. CA, CLAT) are created without a grade. It stays mandatory only for `problem` and
  `test` resources (see `@grade_required_resource_types`).
  """
  def create_resource_curriculums_for_resource(resource, params) when is_map(params) do
    curriculum_grades = Map.get(params, "curriculum_grades", [])
    subject_id = Map.get(params, "subject_id")
    difficulty_level = Map.get(params, "difficulty_level")

    with :ok <- validate_grade_required_for_type(resource, curriculum_grades) do
      Enum.reduce_while(curriculum_grades, :ok, fn cg, _acc ->
        attrs = %{
          resource_id: resource.id,
          curriculum_id: cg["curriculum_id"] || cg[:curriculum_id],
          grade_id: cg["grade_id"] || cg[:grade_id],
          subject_id: subject_id,
          difficulty_level: difficulty_level
        }

        case Dbservice.ResourceCurriculums.create_resource_curriculum(attrs) do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end
  end

  def create_resource_curriculums_for_resource(_resource, _params), do: :ok

  @doc """
  Adds the resource_curriculum, resource_chapter and resource_topic rows that `params`
  asks for and the resource does not have yet. Rows already there are left alone and
  nothing is removed, so the same link can sit under several curricula (issue #894).

  A curriculum row counts as present when one with the same curriculum, grade and
  subject exists. Takes the same params as create (`curriculum_grades`, `subject_id`,
  `difficulty_level`, `chapter_id`, `topic_ids` / `topic_id`).
  Returns `:ok` or `{:error, reason}`.
  """
  def add_missing_resource_links(%Resource{} = resource, params) when is_map(params) do
    with :ok <- add_missing_resource_curriculums(resource, params),
         :ok <- add_missing_resource_chapter(resource, params["chapter_id"]) do
      add_missing_resource_topics(resource, params)
    end
  end

  defp add_missing_resource_curriculums(resource, params) do
    subject_id = normalize_chapter_topic_id(params["subject_id"])

    existing =
      resource.id
      |> Dbservice.ResourceCurriculums.list_resource_curriculums_by_resource_id()
      |> MapSet.new(&{&1.curriculum_id, &1.grade_id, &1.subject_id})

    missing =
      params
      |> Map.get("curriculum_grades")
      |> List.wrap()
      |> Enum.uniq_by(&curriculum_grade_key(&1, subject_id))
      |> Enum.reject(&MapSet.member?(existing, curriculum_grade_key(&1, subject_id)))

    create_resource_curriculums_for_resource(
      resource,
      Map.put(params, "curriculum_grades", missing)
    )
  end

  defp curriculum_grade_key(cg, subject_id) do
    {normalize_chapter_topic_id(cg["curriculum_id"] || cg[:curriculum_id]),
     normalize_chapter_topic_id(cg["grade_id"] || cg[:grade_id]), subject_id}
  end

  defp add_missing_resource_chapter(resource, chapter_id) do
    case normalize_chapter_topic_id(chapter_id) do
      nil ->
        :ok

      chapter_id ->
        exists? =
          Repo.exists?(
            from(rc in ResourceChapter,
              where: rc.resource_id == ^resource.id and rc.chapter_id == ^chapter_id
            )
          )

        if exists?,
          do: :ok,
          else:
            ok_or_error(
              Dbservice.ResourceChapters.create_resource_chapter(%{
                resource_id: resource.id,
                chapter_id: chapter_id
              })
            )
    end
  end

  # `topic_ids` wins over the legacy singular `topic_id`, as on create.
  defp add_missing_resource_topics(resource, params) do
    topic_ids =
      case params do
        %{"topic_ids" => topic_ids} when is_list(topic_ids) -> normalize_topic_ids(topic_ids)
        %{"topic_id" => topic_id} -> normalize_topic_ids([topic_id])
        _ -> []
      end

    existing =
      MapSet.new(
        Repo.all(
          from(rt in ResourceTopic, where: rt.resource_id == ^resource.id, select: rt.topic_id)
        )
      )

    topic_ids
    |> Enum.reject(&MapSet.member?(existing, &1))
    |> Enum.reduce_while(:ok, fn topic_id, :ok ->
      case Dbservice.ResourceTopics.create_resource_topic(%{
             resource_id: resource.id,
             topic_id: topic_id
           }) do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp ok_or_error({:ok, _}), do: :ok
  defp ok_or_error({:error, reason}), do: {:error, reason}

  # Resource types that must always carry a grade. Every other type may be created or
  # updated without a `grade_id` (resources under grade-less curricula like CA / CLAT).
  @grade_required_resource_types ["problem", "test"]

  defp validate_grade_required_for_type(%{type: type}, curriculum_grades)
       when type in @grade_required_resource_types do
    if Enum.all?(curriculum_grades, &grade_present?/1) do
      :ok
    else
      {:error, "grade_id is required for #{type} resources"}
    end
  end

  defp validate_grade_required_for_type(_resource, _curriculum_grades), do: :ok

  defp grade_present?(cg) do
    grade_id = cg["grade_id"] || cg[:grade_id]
    not is_nil(grade_id) and grade_id != ""
  end

  @doc """
  Generates a resource code in the format P{7digitcode} (e.g., P0000024) using the resource's ID.
  """
  def generate_next_resource_code(id) when is_integer(id) do
    "P" <> String.pad_leading(Integer.to_string(id), 7, "0")
  end

  def update_resource_and_associations(resource, params) do
    params = drop_problem_topic_id(resource, params)

    # Validate move params before any updates: topic must be under chapter, chapter under curriculum/grade/subject
    with :ok <- validate_test_code_unused(resource, params),
         :ok <- validate_move_association_params(params) do
      do_update_resource_and_associations(resource, params)
    end
  end

  # Problems take `topic_ids` only (issue #855): a singular `topic_id` sent with a
  # problem is ignored like any unknown param, so it neither drives the move
  # validation nor changes the problem's topics. Other resource types keep it.
  defp drop_problem_topic_id(%Resource{type: "problem"}, params),
    do: Map.delete(params, "topic_id")

  defp drop_problem_topic_id(_resource, params), do: params

  # A test's code identifies it outside this system, so moving one onto a code
  # another resource already holds is rejected the same way creating a duplicate
  # is. Only a change to the code is checked: duplicates already in the database
  # stay editable, and a test keeps its own code.
  defp validate_test_code_unused(%Resource{} = resource, params) do
    code = params["code"] || params[:code]

    if test_resource?(resource, params) and is_binary(code) and code != resource.code and
         code_taken?(code, resource.id) do
      {:error, "This test code has already been used."}
    else
      :ok
    end
  end

  defp test_resource?(resource, params) do
    (params["type"] || params[:type] || resource.type) == "test"
  end

  defp code_taken?(code, resource_id) do
    Repo.exists?(from(r in Resource, where: r.code == ^code and r.id != ^resource_id))
  end

  # The resource row and every association change commit together. Several
  # association updates delete rows before recreating them (resource_curriculum,
  # resource_chapter), so a failure part way through must roll back the deletes
  # too, not leave the resource without its curriculum while reporting success
  # (issue #715).
  defp do_update_resource_and_associations(resource, params) do
    Repo.transaction(fn ->
      # Handle tags: resolve tag names to IDs if present
      params =
        if Map.has_key?(params, "tags") do
          Map.put(params, "tag_ids", resolve_tag_ids(params["tags"]))
        else
          params
        end

      with {:ok, resource} <- update_resource(resource, params),
           :ok <- update_resource_associations(resource, params) do
        resource
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Validates that move params are consistent: topic belongs to chapter, chapter belongs to curriculum/grade/subject.
  # Returns :ok or {:error, message}.
  defp validate_move_association_params(params) do
    chapter_id = params["chapter_id"]
    topic_id = params["topic_id"]
    curriculum_grades = List.wrap(params["curriculum_grades"] || [])
    subject_id = params["subject_id"]

    with :ok <-
           validate_chapter_belongs_to_curriculum(
             chapter_id,
             topic_id,
             curriculum_grades,
             subject_id
           ) do
      validate_topic_belongs_to_chapter(topic_id, chapter_id)
    end
  end

  defp validate_chapter_belongs_to_curriculum(chapter_id, topic_id, curriculum_grades, subject_id) do
    has_curriculum_info = (curriculum_grades != [] || subject_id) && subject_id != nil

    if has_curriculum_info do
      chapter = resolve_chapter_for_validation(chapter_id, topic_id)

      validate_chapter_and_curriculum(
        chapter_id,
        topic_id,
        chapter,
        curriculum_grades,
        subject_id
      )
    else
      :ok
    end
  end

  defp resolve_chapter_for_validation(chapter_id, _topic_id)
       when not is_nil(chapter_id) and chapter_id != "" do
    id = normalize_chapter_topic_id(chapter_id)
    id && Repo.get(Chapter, id)
  end

  defp resolve_chapter_for_validation(_chapter_id, topic_id)
       when not is_nil(topic_id) and topic_id != "" do
    id = normalize_chapter_topic_id(topic_id)

    case id && Repo.get(Topic, id) do
      nil -> nil
      topic -> Repo.get(Chapter, topic.chapter_id)
    end
  end

  defp resolve_chapter_for_validation(_, _), do: nil

  defp normalize_chapter_topic_id(id) when is_integer(id), do: id

  defp normalize_chapter_topic_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp normalize_chapter_topic_id(_), do: nil

  defp validate_chapter_and_curriculum(
         chapter_id,
         topic_id,
         chapter,
         curriculum_grades,
         subject_id
       ) do
    case chapter_validation_error(chapter_id, topic_id, chapter, subject_id) do
      nil -> validate_chapter_curriculum_grades(chapter, curriculum_grades)
      err -> err
    end
  end

  defp chapter_validation_error(chapter_id, topic_id, chapter, subject_id) do
    chapter_lookup_error(chapter_id, topic_id, chapter) ||
      chapter_subject_error(chapter, subject_id)
  end

  defp chapter_lookup_error(chapter_id, topic_id, chapter) do
    cond do
      present?(chapter_id) && !chapter -> {:error, "Chapter not found"}
      present?(topic_id) && topic_not_found?(topic_id) -> {:error, "Topic not found"}
      !chapter -> {:error, "Topic's chapter not found"}
      true -> nil
    end
  end

  defp topic_not_found?(topic_id) do
    tid = normalize_chapter_topic_id(topic_id)
    is_nil(tid) || is_nil(Repo.get(Topic, tid))
  end

  defp chapter_subject_error(chapter, subject_id) do
    if chapter && chapter.subject_id != subject_id do
      {:error, "Chapter does not belong to the given subject"}
    else
      nil
    end
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_), do: true

  defp validate_chapter_curriculum_grades(chapter, curriculum_grades) do
    result =
      Enum.reduce_while(curriculum_grades, :ok, fn cg, :ok ->
        validate_one_curriculum_grade(chapter, cg)
      end)

    if result == :ok, do: :ok, else: result
  end

  defp validate_one_curriculum_grade(chapter, cg) do
    grade_id = cg["grade_id"] || cg[:grade_id]
    curriculum_id = cg["curriculum_id"] || cg[:curriculum_id]

    cond do
      chapter.grade_id != grade_id ->
        {:halt, {:error, "Chapter does not belong to the given grade for curriculum"}}

      is_nil(
        ChapterCurriculums.get_chapter_curriculum_by_chapter_id_and_curriculum_id(
          chapter.id,
          curriculum_id
        )
      ) ->
        {:halt, {:error, "Chapter is not linked to the given curriculum"}}

      true ->
        {:cont, :ok}
    end
  end

  defp validate_topic_belongs_to_chapter(topic_id, chapter_id) do
    if present?(topic_id) and present?(chapter_id) do
      tid = normalize_chapter_topic_id(topic_id)
      cid = normalize_chapter_topic_id(chapter_id)

      if is_nil(tid) || is_nil(cid),
        do: {:error, "Invalid topic or chapter id"},
        else: do_validate_topic_belongs_to_chapter(tid, cid)
    else
      :ok
    end
  end

  defp do_validate_topic_belongs_to_chapter(topic_id, chapter_id) do
    case Repo.get(Topic, topic_id) do
      nil ->
        {:error, "Topic not found"}

      topic ->
        if topic.chapter_id == chapter_id,
          do: :ok,
          else: {:error, "Topic does not belong to the given chapter"}
    end
  end

  # Returns :ok or the first {:error, reason}. Steps that can only fail by
  # raising (topics, concepts, problem_lang) abort the surrounding transaction
  # that way instead.
  defp update_resource_associations(resource, params) do
    with :ok <- update_resource_curriculums(resource, params),
         :ok <- update_resource_curriculum_difficulty_level(resource, params),
         :ok <- update_resource_topic(resource, params),
         :ok <- update_resource_chapter(resource, params) do
      update_resource_concepts(resource, params)

      if resource.type == "problem" do
        update_problem_language(resource, params)
      end

      :ok
    end
  end

  # difficulty_level lives on resource_curriculum, so update existing rows whenever it is sent.
  # This also covers the case where `curriculum_grades` is present but unchanged (so
  # `update_resource_curriculums` skips the replace): only the difficulty changed and must
  # still be applied. When rows were replaced above, they already carry the new difficulty,
  # so the `!=` guard below makes this a no-op.
  defp update_resource_curriculum_difficulty_level(resource, params) do
    if Map.has_key?(params, "difficulty_level") do
      difficulty_level = Map.get(params, "difficulty_level")

      resource.id
      |> Dbservice.ResourceCurriculums.list_resource_curriculums_by_resource_id()
      |> Enum.reject(&(&1.difficulty_level == difficulty_level))
      |> Enum.reduce_while(:ok, fn rc, :ok ->
        case Dbservice.ResourceCurriculums.update_resource_curriculum(rc, %{
               difficulty_level: difficulty_level
             }) do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    else
      :ok
    end
  end

  # When curriculum_grades (and optionally subject_id) are present, replace all resource_curriculum
  # rows only if there is a change in at least one of curriculum, grade or subject.
  defp update_resource_curriculums(resource, params) do
    if Map.has_key?(params, "curriculum_grades") do
      curriculum_grades = List.wrap(params["curriculum_grades"] || [])
      subject_id = params["subject_id"]

      requested_set =
        curriculum_grades
        |> Enum.map(fn cg ->
          {cg["curriculum_id"] || cg[:curriculum_id], cg["grade_id"] || cg[:grade_id], subject_id}
        end)
        |> MapSet.new()

      current_rcs =
        Dbservice.ResourceCurriculums.list_resource_curriculums_by_resource_id(resource.id)

      current_set =
        current_rcs
        |> Enum.map(fn rc -> {rc.curriculum_id, rc.grade_id, rc.subject_id} end)
        |> MapSet.new()

      if requested_set != current_set do
        replace_resource_curriculums(resource, params, curriculum_grades, current_rcs)
      else
        :ok
      end
    else
      :ok
    end
  end

  # Deletes then recreates, so it must run inside the update transaction: an
  # {:error, _} from the recreate is returned for the caller to roll back on.
  defp replace_resource_curriculums(resource, params, curriculum_grades, current_rcs) do
    params = ensure_difficulty_level_in_params(params, current_rcs)

    from(rc in Dbservice.Resources.ResourceCurriculum, where: rc.resource_id == ^resource.id)
    |> Repo.delete_all()

    if Enum.empty?(curriculum_grades) do
      :ok
    else
      create_resource_curriculums_for_resource(resource, params)
    end
  end

  defp ensure_difficulty_level_in_params(params, current_rcs) do
    if Map.has_key?(params, "difficulty_level") do
      params
    else
      case current_rcs do
        [rc | _] -> Map.put(params, "difficulty_level", rc.difficulty_level)
        [] -> params
      end
    end
  end

  @doc """
  Normalizes a `topic_ids` list from request params into a deduplicated list of
  integer topic ids, dropping anything that is not a usable id.
  """
  def normalize_topic_ids(topic_ids) when is_list(topic_ids) do
    topic_ids
    |> Enum.map(&normalize_chapter_topic_id/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def normalize_topic_ids(_), do: []

  # `topic_ids` is the full desired set of topics for the resource: topics missing
  # from the database are added, topics no longer listed are removed, and `[]`
  # clears every mapping. The singular `topic_id`, which non-problem resources
  # still send (problems never reach here with it, see drop_problem_topic_id/2),
  # describes the same set with at most one member. When neither key is sent the
  # mappings are left alone, which is what lets a move to another chapter keep
  # the problem's topics (issue #784).
  defp update_resource_topic(resource, params) do
    cond do
      Map.has_key?(params, "topic_ids") ->
        sync_resource_topics(resource, normalize_topic_ids(params["topic_ids"]))

      Map.has_key?(params, "topic_id") ->
        sync_resource_topics(resource, normalize_topic_ids(List.wrap(params["topic_id"])))

      true ->
        :ok
    end
  end

  # The deletes and inserts run in one transaction (nested inside the one
  # update_resource_and_associations/2 opens). create_resource_topic!/1 raises
  # rather than returning an {:error, changeset}, which aborts the transaction
  # and leaves the existing mappings as they were.
  defp sync_resource_topics(resource, requested_topic_ids) do
    current_topic_ids =
      from(rt in ResourceTopic, where: rt.resource_id == ^resource.id, select: rt.topic_id)
      |> Repo.all()
      |> MapSet.new()

    requested_set = MapSet.new(requested_topic_ids)
    removed = MapSet.difference(current_topic_ids, requested_set)
    added = MapSet.difference(requested_set, current_topic_ids)

    if Enum.empty?(removed) and Enum.empty?(added) do
      :ok
    else
      {:ok, :ok} =
        Repo.transaction(fn ->
          delete_resource_topics(resource, removed)

          Enum.each(added, fn topic_id ->
            Dbservice.ResourceTopics.create_resource_topic!(%{
              "resource_id" => resource.id,
              "topic_id" => topic_id
            })
          end)
        end)

      :ok
    end
  end

  defp delete_resource_topics(resource, removed) do
    if not Enum.empty?(removed) do
      removed = MapSet.to_list(removed)

      from(rt in ResourceTopic,
        where: rt.resource_id == ^resource.id and rt.topic_id in ^removed
      )
      |> Repo.delete_all()
    end
  end

  defp update_resource_chapter(resource, params) do
    if Map.has_key?(params, "chapter_id") do
      requested_chapter_id = params["chapter_id"]

      current_chapter_ids =
        from(rch in ResourceChapter,
          where: rch.resource_id == ^resource.id,
          select: rch.chapter_id
        )
        |> Repo.all()
        |> MapSet.new()

      requested_set =
        if requested_chapter_id, do: MapSet.new([requested_chapter_id]), else: MapSet.new()

      if requested_set != current_chapter_ids do
        replace_resource_chapter(resource, requested_chapter_id)
      else
        :ok
      end
    else
      :ok
    end
  end

  defp replace_resource_chapter(resource, requested_chapter_id) do
    from(rch in ResourceChapter, where: rch.resource_id == ^resource.id)
    |> Repo.delete_all()

    if requested_chapter_id do
      case Dbservice.ResourceChapters.create_resource_chapter(%{
             "resource_id" => resource.id,
             "chapter_id" => requested_chapter_id
           }) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      :ok
    end
  end

  defp update_problem_language(resource, params) do
    cond do
      has_lang_versions?(params) ->
        params = pre_sync_shared_paragraph(resource, params)
        sync_problem_lang_versions(resource, params)

      has_lang_code?(params) ->
        params = pre_sync_shared_paragraph(resource, params)
        update_problem_language_for_lang(resource, params)

      has_problem_language_fields?(params) ->
        params = pre_sync_shared_paragraph(resource, params)
        update_all_problem_languages(resource, params)

      true ->
        :ok
    end
  end

  # New multi-language path (issue #611): syncs problem_lang rows to exactly
  # the languages present in lang_versions — upserts one row per entry and
  # deletes rows whose language is absent from the request. Takes precedence
  # over the flat lang_code/meta_data format, which remains as a backward
  # compatibility fallback until the new frontend is deployed.
  defp sync_problem_lang_versions(resource, %{"lang_versions" => versions} = params) do
    existing = Repo.all(from(pl in ProblemLanguage, where: pl.res_id == ^resource.id))
    existing_by_lang_id = Map.new(existing, &{&1.lang_id, &1})

    # New rows of a comprehension problem must join the problem's shared paragraph.
    shared_paragraph_id = params["paragraph_id"] || Enum.find_value(existing, & &1.paragraph_id)

    base_params = Map.drop(params, ["lang_versions", "lang_code", "meta_data"])

    kept_lang_ids =
      versions
      |> Enum.map(
        &upsert_problem_lang_version(
          resource,
          base_params,
          shared_paragraph_id,
          existing_by_lang_id,
          &1
        )
      )
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    existing
    |> Enum.reject(&MapSet.member?(kept_lang_ids, &1.lang_id))
    |> Enum.each(&Dbservice.ProblemLanguages.delete_problem_language/1)
  end

  # Upserts the problem_lang row for one lang_versions entry and returns its
  # lang_id, or nil when the lang_code doesn't resolve to a language (skipped,
  # matching the flat lang_code path which no-ops on unknown languages).
  defp upsert_problem_lang_version(
         resource,
         base_params,
         shared_paragraph_id,
         existing_by_lang_id,
         version
       ) do
    lang_code = version["lang_code"]
    lang = is_binary(lang_code) && Dbservice.Languages.get_language_by_code(lang_code)

    case lang do
      %Language{id: lang_id} ->
        version_params = Map.put(base_params, "meta_data", version["meta_data"])

        case Map.get(existing_by_lang_id, lang_id) do
          nil ->
            insert_problem_lang_version(resource, version_params, shared_paragraph_id, lang_id)

          pl ->
            do_update_problem_language(resource, version_params, pl)
        end

        lang_id

      _ ->
        nil
    end
  end

  defp insert_problem_lang_version(resource, version_params, shared_paragraph_id, lang_id) do
    version_params =
      if shared_paragraph_id,
        do: Map.put_new(version_params, "paragraph_id", shared_paragraph_id),
        else: version_params

    case Paragraphs.problem_language_insert_attrs(resource, version_params, lang_id) do
      {:ok, attrs} ->
        Dbservice.ProblemLanguages.create_problem_language(attrs)

      # Comprehension language with no resolvable paragraph: skip the insert,
      # consistent with how the other association updates swallow errors.
      {:error, _} ->
        :ok
    end
  end

  defp has_lang_versions?(%{"lang_versions" => [_ | _]}), do: true
  defp has_lang_versions?(_), do: false

  # When `params["paragraph"]` carries a body for a comprehension problem, upsert the
  # shared paragraph once. Existing distinct paragraphs are updated via a single helper;
  # if no problem_lang row has a paragraph yet, one is created and injected via
  # `paragraph_id` so per-row updates assign it. `paragraph` is then stripped so the
  # per-row update path doesn't redundantly re-upsert.
  defp pre_sync_shared_paragraph(resource, params) do
    body = Paragraphs.paragraph_body_for_comprehension(params)

    if is_binary(body) and Paragraphs.comprehension_problem?(resource, params) do
      do_pre_sync_shared_paragraph(resource, params, body)
    else
      params
    end
  end

  defp do_pre_sync_shared_paragraph(resource, params, body) do
    existing_paragraph_ids =
      from(pl in ProblemLanguage,
        where: pl.res_id == ^resource.id and not is_nil(pl.paragraph_id),
        select: pl.paragraph_id,
        distinct: true
      )
      |> Repo.all()

    case existing_paragraph_ids do
      [] ->
        inject_new_shared_paragraph(params, body)

      _ ->
        :ok = Paragraphs.update_paragraphs_for_resources([resource.id], body)
        Map.drop(params, ["paragraph"])
    end
  end

  defp inject_new_shared_paragraph(params, body) do
    case Paragraphs.create_paragraph(%{"body" => body}) do
      {:ok, %Paragraph{id: pid}} ->
        params
        |> Map.drop(["paragraph"])
        |> Map.put("paragraph_id", pid)

      _ ->
        params
    end
  end

  defp has_lang_code?(%{"lang_code" => code}) when is_binary(code) and code != "", do: true
  defp has_lang_code?(_), do: false

  defp has_problem_language_fields?(params) do
    Map.has_key?(params, "meta_data") or Map.has_key?(params, "paragraph")
  end

  defp update_problem_language_for_lang(resource, params) do
    lang = Dbservice.Languages.get_language_by_code(params["lang_code"])
    lang_id = lang && lang.id

    if lang_id do
      pl =
        Dbservice.ProblemLanguages.get_problem_language_by_problem_id_and_language_id(
          resource.id,
          lang_id
        )

      if pl, do: do_update_problem_language(resource, params, pl)
    end
  end

  defp update_all_problem_languages(resource, params) do
    from(pl in ProblemLanguage, where: pl.res_id == ^resource.id)
    |> Repo.all()
    |> Enum.each(&do_update_problem_language(resource, params, &1))
  end

  defp do_update_problem_language(resource, params, pl) do
    attrs = Dbservice.Paragraphs.problem_language_update_attrs(resource, params, pl)
    Dbservice.ProblemLanguages.update_problem_language(pl, attrs)
  end

  def resolve_tag_ids(tags) do
    Enum.map(tags, &resolve_tag_id/1)
  end

  def resolve_tag_id(tag) when is_integer(tag), do: tag

  def resolve_tag_id(tag) when is_binary(tag) do
    case Dbservice.Tags.get_tag_by_name(tag) do
      nil ->
        {:ok, new_tag} = Dbservice.Tags.create_tag(%{"name" => tag})
        new_tag.id

      tag_struct ->
        tag_struct.id
    end
  end

  def resolve_tag_id(tag), do: tag

  defp update_resource_concepts(resource, %{"concept_ids" => new_concept_ids})
       when is_list(new_concept_ids) do
    # Get current concept IDs
    current_concept_ids =
      from(rc in ResourceConcept, where: rc.resource_id == ^resource.id, select: rc.concept_id)
      |> Repo.all()

    # Find concepts to add and remove
    concepts_to_add = new_concept_ids -- current_concept_ids
    concepts_to_remove = current_concept_ids -- new_concept_ids

    # Remove concepts
    if not Enum.empty?(concepts_to_remove) do
      from(rc in ResourceConcept,
        where: rc.resource_id == ^resource.id and rc.concept_id in ^concepts_to_remove
      )
      |> Repo.delete_all()
    end

    # Add new concepts
    if not Enum.empty?(concepts_to_add) do
      resource_concepts_to_insert =
        Enum.map(concepts_to_add, fn concept_id ->
          %{
            resource_id: resource.id,
            concept_id: concept_id,
            inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second),
            updated_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
          }
        end)

      Repo.insert_all(ResourceConcept, resource_concepts_to_insert)
    end
  end

  defp update_resource_concepts(_, _), do: :ok

  @doc """
  Lists resources with optional filtering, sorting and pagination.

  ## Examples

      iex> list_resources(%{})
      [%Resource{}, ...]

      iex> list_resources(%{"search" => "elixir", "limit" => 10, "sort_by" => "code", "sort_order" => "desc"})
      [%Resource{}, ...]
  """
  def list_resources(params \\ %{}) do
    Resource
    |> apply_filters(params)
    |> apply_language_filter(params)
    |> apply_sorting(params)
    |> apply_pagination(params)
    |> Repo.all()
  end

  @doc """
  Counts resources matching the given filters.
  """
  def count_resources(params \\ %{}) do
    Resource
    |> apply_filters(params)
    |> apply_language_filter(params)
    |> select([r], count(r.id))
    |> Repo.one()
  end

  # Private query building functions

  defp apply_filters(query, params) do
    Enum.reduce(params, query, &apply_filter/2)
  end

  defp apply_filter({"topic_id", value}, query) when not is_nil(value) do
    from(r in query,
      join: rt in ResourceTopic,
      on: rt.resource_id == r.id,
      where: rt.topic_id == ^value
    )
  end

  defp apply_filter({"chapter_id", value}, query) when not is_nil(value) do
    from(r in query,
      join: rc in ResourceChapter,
      on: rc.resource_id == r.id,
      where: rc.chapter_id == ^value
    )
  end

  defp apply_filter({"search", value}, query) when not is_nil(value) and value != "" do
    search_term = "%#{value}%"

    from(r in query,
      where:
        ilike(r.code, ^search_term) or
          fragment(
            "EXISTS (SELECT 1 FROM JSONB_ARRAY_ELEMENTS(?) obj WHERE LOWER(obj->>'resource') LIKE LOWER(?))",
            r.name,
            ^search_term
          )
    )
  end

  defp apply_filter({key, _value}, query)
       when key in ["offset", "limit", "lang_code", "sort_by", "sort_order"] do
    query
  end

  defp apply_filter({key, value}, query) do
    apply_field_filter(query, key, value)
  end

  defp apply_field_filter(query, "name", value) when not is_nil(value) do
    from(r in query,
      where:
        fragment(
          "EXISTS (SELECT 1 FROM JSONB_ARRAY_ELEMENTS(?) obj WHERE obj->>'resource' = ?)",
          r.name,
          ^value
        )
    )
  end

  defp apply_field_filter(query, "resource_type", value) when not is_nil(value) do
    from(r in query,
      where: fragment("?->>'resource_type' = ?", r.type_params, ^value)
    )
  end

  defp apply_field_filter(query, key, value) when not is_nil(value) do
    try do
      field_atom = String.to_existing_atom(key)
      from(r in query, where: field(r, ^field_atom) == ^value)
    rescue
      ArgumentError -> query
    end
  end

  defp apply_field_filter(query, _key, _value), do: query

  defp apply_language_filter(query, params) do
    Util.filter_by_lang(query, params)
  end

  defp apply_sorting(query, params) do
    sort_by = params["sort_by"]
    sort_order = get_sort_order(params["sort_order"])

    case sort_by do
      "code" ->
        from(r in query, order_by: [{^sort_order, r.code}])

      "name" ->
        # Sort by the first element's 'resource' field in the name JSONB array
        from(r in query,
          order_by: [
            {^sort_order,
             fragment(
               "LOWER((JSONB_ARRAY_ELEMENTS(?) -> 'resource')::text)",
               r.name
             )}
          ]
        )

      # TBD: Implement sorting by curriculum and grade

      # "curriculum" ->
      #   from(r in query,
      #     left_join: rc in assoc(r, :resource_curriculum),
      #     left_join: c in Dbservice.Curriculums.Curriculum,
      #     on: rc.curriculum_id == c.id,
      #     order_by: [{^sort_order, c.name}],
      #     distinct: r.id
      #   )

      # "grade" ->
      #   from(r in query,
      #     left_join: rc in assoc(r, :resource_curriculum),
      #     left_join: g in Dbservice.Grades.Grade,
      #     on: rc.grade_id == g.id,
      #     order_by: [{^sort_order, g.number}],
      #     distinct: r.id
      #   )

      "subtype" ->
        from(r in query, order_by: [{^sort_order, r.subtype}])

      _ ->
        # Default sorting by id
        from(r in query, order_by: [asc: r.id])
    end
  end

  defp get_sort_order("desc"), do: :desc
  defp get_sort_order("DESC"), do: :desc
  defp get_sort_order(_), do: :asc

  defp apply_pagination(query, params) do
    from(r in query,
      offset: ^Pagination.offset(params),
      limit: ^Pagination.limit(params)
    )
  end

  @doc """
  Searches for problems with optional filtering, sorting and pagination.
  Searches in problem_lang table and includes resource + resource_curriculum details.

  ## Examples

      iex> search_problems(%{"search" => "che", "limit" => 10, "offset" => 0, "sort_by" => "subtype", "sort_order" => "asc"})
      [%{resource: %Resource{}, problem_lang: %ProblemLanguage{}, resource_curriculums: [%ResourceCurriculum{}]}, ...]

      iex> count_problems(%{"search" => "che"})
      25
  """
  def search_problems(params \\ %{}) do
    ProblemLanguage
    |> from(as: :pl)
    |> apply_problem_search_filters(params)
    |> apply_problem_sorting(params)
    |> apply_problem_pagination(params)
    |> Repo.all()
    |> Repo.preload(:paragraph)
    |> Enum.map(fn problem_lang ->
      resource = Repo.get!(Resource, problem_lang.res_id)

      resource_curriculums =
        Repo.all(
          from(rc in Dbservice.Resources.ResourceCurriculum,
            where: rc.resource_id == ^resource.id
          )
        )

      %{
        resource: resource,
        problem_lang: problem_lang,
        resource_curriculums: resource_curriculums
      }
    end)
  end

  def count_problems(params \\ %{}) do
    ProblemLanguage
    |> from(as: :pl)
    |> apply_problem_search_filters(params)
    |> select([pl], count(pl.id))
    |> Repo.one()
  end

  @doc """
  All-languages counterpart of `search_problems/1`. A problem can match the
  search in more than one language, so results are deduped to one entry per
  problem (`problem_lang` is left empty; every language is attached as
  `lang_versions` by the JSON layer). Sorting supports `code`/`subtype`;
  `text` is language-specific and falls back to problem order.
  """
  def search_problems_all_langs(params \\ %{}) do
    page =
      ProblemLanguage
      |> from(as: :pl)
      |> apply_problem_search_filters(params)
      |> all_langs_resources_query(params)
      |> apply_problem_pagination(params)
      |> Repo.all()

    page
    |> Enum.map(& &1.res_id)
    |> build_all_langs_results()
  end

  @doc """
  Counts distinct problems matching the search filters, ignoring language (the
  count for `search_problems_all_langs/1`).
  """
  def count_problems_all_langs(params \\ %{}) do
    ProblemLanguage
    |> from(as: :pl)
    |> apply_problem_search_filters(params)
    |> select([pl], count(pl.res_id, :distinct))
    |> Repo.one()
  end

  @similarity_threshold 0.75
  @similarity_limit 10

  @doc """
  Finds problems whose question text is a near-duplicate of the supplied text,
  for duplicate-problem detection (issue #700).

  `languages` is a list of `%{"lang_code" => code, "text" => html}` entries (one
  per language of the problem being saved), each optionally carrying
  `"options" => [html, ...]`. Matching is scoped per language: each entry's text
  is normalized (see `ProblemText`) and trigram-compared only against
  `problem_lang` rows in the same language. Returns matches with
  `match_score > #{@similarity_threshold}` (the pg_trgm `%` operator is strictly
  greater than the threshold), at most #{@similarity_limit} per language, each
  tagged with the `lang_code` it matched on, merged and sorted by `match_score`
  descending:

      [%{id: 123, code: "P0001234", lang_code: "en", match_score: 0.83}, ...]

  `curriculum_id` restricts candidates to problems mapped to that curriculum via
  `resource_curriculum` (issue #745) — a near-duplicate in an unrelated
  curriculum is not this problem's duplicate. It is optional for now: when it is
  nil the search falls back to matching across all curricula, so clients that
  have not been updated keep working. Once every client sends it, the fallback
  goes away.

  Archived problems are never returned, with or without a curriculum: a
  near-duplicate that has already been archived should not block saving a new
  problem. Problems with no cms_status are treated as not archived.

  Entries with blank text, an unknown `lang_code`, or no matches contribute
  nothing.

  ## Options (issue #777)

  When an entry carries a non-empty `options` list, `match_score` becomes
  `least(question similarity, options similarity)` instead of the question
  similarity alone, so a candidate has to be close on *both* to clear the
  threshold. This is what the CMS needs: a stem like "Which of the following is
  correct?" is shared by many unrelated problems, and warning the editor about
  every one of them is worse than not warning at all. On real data this drops
  about three quarters of today's flagged pairs, and the ones it drops have
  options that are nowhere near each other.

  The options of one problem are compared as a single joined string. pg_trgm
  scores trigram *sets*, so the same four options in a different order score
  1.0 - shuffling the options of a duplicate does not hide it.

  A candidate with no options stored (a subjective problem, or a row written
  before the backfill) is scored on its question alone rather than being
  dropped: having nothing to compare is not evidence that it is not a
  duplicate.

  Omitting `options`, or sending an empty list, leaves behaviour exactly as it
  was, so callers that have not been updated are unaffected.
  """
  def similar_problems(languages, curriculum_id \\ nil)

  def similar_problems(languages, curriculum_id) when is_list(languages) do
    languages
    |> Enum.flat_map(&similar_problems_for_entry(&1, curriculum_id))
    |> Enum.sort_by(& &1.match_score, :desc)
  end

  def similar_problems(_, _), do: []

  defp similar_problems_for_entry(entry, curriculum_id) when is_map(entry) do
    lang_code = entry["lang_code"] || entry[:lang_code]
    text = entry["text"] || entry[:text]
    normalized = ProblemText.to_plain_text(text)
    options = normalized_options(entry)

    with true <- is_binary(lang_code) and normalized != "",
         %Language{id: lang_id} <- Repo.get_by(Language, code: lang_code) do
      query_similar_problems(lang_id, lang_code, normalized, options, curriculum_id)
    else
      _ -> []
    end
  end

  defp similar_problems_for_entry(_, _), do: []

  # nil, not "", for "this request has no options to compare": an entry that
  # omits options, sends an empty list, sends something that is not a list, or
  # sends options that are blank once the HTML is stripped all take the
  # question-only path that callers had before issue #777.
  defp normalized_options(entry) do
    case ProblemText.options_to_plain_text(entry["options"] || entry[:options]) do
      "" -> nil
      options -> options
    end
  end

  # Uses the `%` operator (backed by the GIN trigram index) with a
  # transaction-local similarity threshold to pick candidates on the question,
  # then scores, filters and orders those candidates in an outer query. Runs
  # inside a transaction so set_config's local scope applies to the query on the
  # same connection.
  #
  # The score has to be available to the SELECT, the WHERE and the ORDER BY, so
  # it is computed once in a subquery and read back as a column rather than
  # written out three times. The planner inlines the subquery, so the GIN index
  # still drives candidate selection.
  defp query_similar_problems(lang_id, lang_code, normalized, options, curriculum_id) do
    {:ok, matches} =
      Repo.transaction(fn ->
        Repo.query!("SELECT set_config('pg_trgm.similarity_threshold', $1, true)", [
          Float.to_string(@similarity_threshold)
        ])

        scored =
          from(pl in ProblemLanguage,
            join: r in Resource,
            as: :res,
            on: r.id == pl.res_id,
            where:
              pl.lang_id == ^lang_id and fragment("? % ?", pl.question_plain_text, ^normalized)
          )
          |> select_match_score(normalized, options)
          |> scope_similar_to_curriculum(curriculum_id)
          |> exclude_archived_problems()

        # Redundant for the question-only score, which the `%` operator has
        # already filtered on, and the point of the exercise for the combined
        # one: a candidate whose options are far away is cut here.
        from(s in subquery(scored),
          where: s.match_score > ^@similarity_threshold,
          order_by: [desc: s.match_score],
          limit: @similarity_limit
        )
        |> Repo.all()
      end)

    Enum.map(matches, fn m ->
      %{
        id: m.id,
        code: m.code,
        lang_code: lang_code,
        match_score: Float.round(m.match_score * 1.0, 4)
      }
    end)
  end

  # Question only — the behaviour every caller had before issue #777.
  defp select_match_score(query, normalized, nil) do
    from([pl, res: r] in query,
      select: %{
        id: r.id,
        code: r.code,
        match_score: fragment("similarity(?, ?)", pl.question_plain_text, ^normalized)
      }
    )
  end

  # `least`, not an average: the ask is that a candidate only scores high when
  # the question *and* the options are close, and an average lets a perfect stem
  # carry completely different options over the threshold. `least` also keeps
  # the score on the same 0-1 scale and comparable against the one threshold,
  # so nothing downstream has to learn a second number.
  #
  # A candidate with no comparable options text splits in two (issue #777 review),
  # and `meta_data` is what tells them apart, since both store '':
  #
  #   * options exist but strip to nothing - image-only options, 1,119 of 17,054
  #     rows - so the stem is the only signal there is. Scored on the question
  #     alone: having nothing to compare is not evidence that it is not a
  #     duplicate, and dropping these would let an editor re-create an
  #     image-option problem with no warning at all.
  #   * no options at all - a subjective problem, 1,526 rows. A request carrying
  #     options is for a different kind of problem, so `least(q, 0)` drops it,
  #     which is what requirement 2 of the issue asks for.
  defp select_match_score(query, normalized, options) do
    from([pl, res: r] in query,
      select: %{
        id: r.id,
        code: r.code,
        match_score:
          fragment(
            """
            CASE WHEN coalesce(?, '') <> ''
                   THEN least(similarity(?, ?), similarity(?, ?))
                 WHEN jsonb_typeof(? -> 'options') = 'array'
                      AND jsonb_array_length(? -> 'options') > 0
                   THEN similarity(?, ?)
                 ELSE 0
            END
            """,
            pl.options_plain_text,
            pl.question_plain_text,
            ^normalized,
            pl.options_plain_text,
            ^options,
            pl.meta_data,
            pl.meta_data,
            pl.question_plain_text,
            ^normalized
          )
      }
    )
  end

  # A semi-join, not a plain join: a problem can have several resource_curriculum
  # rows for the same curriculum (one per grade/subject), and a plain join would
  # return it once per row — duplicating matches and eating into the per-language
  # limit before ten distinct problems had been found.
  defp scope_similar_to_curriculum(query, nil), do: query

  defp scope_similar_to_curriculum(query, curriculum_id) do
    from([res: r] in query,
      where:
        exists(
          from(rc in Dbservice.Resources.ResourceCurriculum,
            where: rc.resource_id == parent_as(:res).id and rc.curriculum_id == ^curriculum_id
          )
        )
    )
  end

  # An archived near-duplicate should not block saving a new problem (issue
  # #745). Problems with no cms_status are kept — only "archived" is excluded.
  # When the archived status row does not exist, nothing is archived and the
  # query is left untouched. Mirrors `Chapters.exclude_archived_topics/1`.
  defp exclude_archived_problems(query) do
    case CmsStatuses.get_cms_status_by_name("archived") do
      %CmsStatus{id: archived_id} ->
        from([res: r] in query,
          where: is_nil(r.cms_status_id) or r.cms_status_id != ^archived_id
        )

      _ ->
        query
    end
  end

  # Distinct problems (by res_id) for the current search filters, ordered for
  # stable pagination. code/subtype are functionally dependent on res_id, so
  # selecting them alongside keeps DISTINCT one-row-per-problem while allowing
  # ORDER BY on those columns.
  defp all_langs_resources_query(query, params) do
    sort_order = get_sort_order(params["sort_order"])

    base =
      from(pl in query,
        join: r in Resource,
        as: :res,
        on: r.id == pl.res_id,
        distinct: true,
        select: %{res_id: pl.res_id, code: r.code, subtype: r.subtype}
      )

    case params["sort_by"] do
      "code" -> from([res: r] in base, order_by: [{^sort_order, r.code}])
      "subtype" -> from([res: r] in base, order_by: [{^sort_order, r.subtype}])
      _ -> from([pl: pl] in base, order_by: [{^sort_order, pl.res_id}])
    end
  end

  defp build_all_langs_results([]), do: []

  defp build_all_langs_results(ordered_ids) do
    resources_by_id =
      from(r in Resource, where: r.id in ^ordered_ids)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    curriculums_by_res_id =
      from(rc in Dbservice.Resources.ResourceCurriculum, where: rc.resource_id in ^ordered_ids)
      |> Repo.all()
      |> Enum.group_by(& &1.resource_id)

    Enum.map(ordered_ids, fn id ->
      %{
        resource: Map.get(resources_by_id, id),
        problem_lang: %{},
        resource_curriculums: Map.get(curriculums_by_res_id, id, [])
      }
    end)
  end

  # Private query building functions for problem search

  defp apply_problem_search_filters(query, params) do
    Enum.reduce(params, query, &apply_problem_search_filter/2)
  end

  defp apply_problem_search_filter({"search", value}, query)
       when not is_nil(value) and value != "" do
    search_term = "%#{value}%"

    from(pl in query,
      join: r in Resource,
      on: pl.res_id == r.id,
      where:
        r.type == "problem" and
          (ilike(r.code, ^search_term) or
             ilike(fragment("?->>'text'", pl.meta_data), ^search_term) or
             ilike(fragment("?->>'hint'", pl.meta_data), ^search_term) or
             ilike(fragment("?->>'solution'", pl.meta_data), ^search_term))
    )
  end

  defp apply_problem_search_filter({"type", value}, query) when not is_nil(value) do
    from(pl in query,
      join: r in Resource,
      on: pl.res_id == r.id,
      where: r.type == ^value
    )
  end

  defp apply_problem_search_filter({"subtype", value}, query) when not is_nil(value) do
    from(pl in query,
      join: r in Resource,
      on: pl.res_id == r.id,
      where: r.subtype == ^value
    )
  end

  defp apply_problem_search_filter({"lang_code", value}, query)
       when not is_nil(value) and value != "" do
    from(pl in query,
      join: l in Language,
      on: pl.lang_id == l.id,
      where: l.code == ^value
    )
  end

  defp apply_problem_search_filter({"subject_id", value}, query)
       when not is_nil(value) and value != "" do
    from(q in query,
      where:
        exists(
          from(rc in Dbservice.Resources.ResourceCurriculum,
            where:
              rc.resource_id == parent_as(:pl).res_id and
                rc.subject_id == ^value
          )
        )
    )
  end

  defp apply_problem_search_filter({key, _value}, query)
       when key in ["offset", "limit", "sort_by", "sort_order"] do
    query
  end

  defp apply_problem_search_filter({_key, _value}, query) do
    query
  end

  defp apply_problem_sorting(query, params) do
    sort_by = params["sort_by"]
    sort_order = get_sort_order(params["sort_order"])

    case sort_by do
      "code" ->
        from(pl in query,
          join: r in Resource,
          on: pl.res_id == r.id,
          order_by: [{^sort_order, r.code}],
          select: pl
        )

      "subtype" ->
        from(pl in query,
          join: r in Resource,
          on: pl.res_id == r.id,
          order_by: [{^sort_order, r.subtype}],
          select: pl
        )

      "text" ->
        from(pl in query,
          order_by: [{^sort_order, fragment("?->>'text'", pl.meta_data)}]
        )

      _ ->
        # Default sorting by id
        from(pl in query, order_by: [asc: pl.id])
    end
  end

  defp apply_problem_pagination(query, params) do
    from(pl in query,
      offset: ^Pagination.offset(params),
      limit: ^Pagination.limit(params)
    )
  end
end
