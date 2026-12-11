defmodule DbserviceWeb.ChapterController do
  use DbserviceWeb, :controller

  alias Dbservice.Utils.Pagination

  import Ecto.Query
  alias Dbservice.Repo
  alias Dbservice.Chapters
  alias Dbservice.Chapters.Chapter
  alias Dbservice.ChapterCurriculums.ChapterCurriculum
  alias Dbservice.Utils.Util

  action_fallback(DbserviceWeb.FallbackController)

  use PhoenixSwagger

  alias DbserviceWeb.SwaggerSchema.Chapter, as: SwaggerSchemaChapter

  def swagger_definitions do
    Map.merge(
      SwaggerSchemaChapter.chapter(),
      SwaggerSchemaChapter.chapters()
    )
  end

  swagger_path :index do
    get("/api/chapter")

    parameters do
      params(:query, :string, "The chapter of a subject",
        required: false,
        name: "name"
      )

      params(:query, :string, "The code of the chapter",
        required: false,
        name: "code"
      )

      params(:query, :integer, "Filter by curriculum id; also scopes topic_count",
        required: false,
        name: "curriculum_id"
      )

      params(:query, :integer, "Filter by grade id",
        required: false,
        name: "grade_id"
      )

      params(:query, :integer, "Filter by subject id",
        required: false,
        name: "subject_id"
      )

      params(
        :query,
        :string,
        "Comma-separated subject ids, e.g. 2,3,4. Returns chapters of any of these subjects. " <>
          "Cannot be combined with subject_id (400 if both are sent).",
        required: false,
        name: "subject_ids"
      )
    end

    response(200, "OK", Schema.ref(:Chapters))

    response(
      400,
      "Bad Request: both subject_id and subject_ids were sent, or subject_ids has a non-numeric or blank entry"
    )
  end

  def index(conn, params) do
    case parse_subject_ids(params) do
      {:ok, params} ->
        list_chapters(conn, params)

      {:error, message} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: message})
    end
  end

  defp parse_subject_ids(%{"subject_id" => _, "subject_ids" => _}),
    do: {:error, "Send either subject_id or subject_ids, not both"}

  defp parse_subject_ids(%{"subject_ids" => value} = params) when is_binary(value) do
    value
    |> String.split(",")
    |> Enum.reduce_while({:ok, []}, fn part, {:ok, acc} ->
      case Integer.parse(String.trim(part)) do
        {id, ""} -> {:cont, {:ok, [id | acc]}}
        _ -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, ids} -> {:ok, Map.put(params, "subject_ids", Enum.reverse(ids))}
      :error -> {:error, subject_ids_error()}
    end
  end

  defp parse_subject_ids(%{"subject_ids" => _}), do: {:error, subject_ids_error()}

  defp parse_subject_ids(params), do: {:ok, params}

  defp subject_ids_error,
    do: "subject_ids must be a comma-separated list of integer ids, e.g. 2,3,4"

  defp list_chapters(conn, params) do
    base_query =
      from(m in Chapter,
        as: :chapter,
        order_by: [asc: m.id],
        offset: ^Pagination.offset(params),
        limit: ^Pagination.limit(params)
      )

    query =
      Enum.reduce(params, base_query, fn
        {"curriculum_id", value}, acc ->
          # Semi-join so a chapter is returned once even if it has more than one
          # chapter_curriculum row for this curriculum (no unique index on the pair).
          from(u in acc,
            where:
              exists(
                from(cc in ChapterCurriculum,
                  where: cc.chapter_id == parent_as(:chapter).id and cc.curriculum_id == ^value
                )
              )
          )

        {"subject_ids", ids}, acc ->
          from(u in acc, where: u.subject_id in ^ids)

        {key, value}, acc ->
          case String.to_existing_atom(key) do
            :offset ->
              acc

            :limit ->
              acc

            :lang_code ->
              acc

            :name ->
              from(u in acc,
                where:
                  fragment(
                    "EXISTS (SELECT 1 FROM JSONB_ARRAY_ELEMENTS(?) obj WHERE obj->>'chapter' = ?)",
                    u.name,
                    ^value
                  )
              )

            atom ->
              from(u in acc, where: field(u, ^atom) == ^value)
          end
      end)

    query = Util.filter_by_lang(query, params)

    chapter =
      Repo.all(query)
      |> Repo.preload(:chapter_curriculum)

    # topic_count is scoped to the requested curriculum_id (a chapter can hold a
    # different number of topics per curriculum — see issue #633). Batched into a
    # single query keyed by chapter_id to avoid an N+1 in the JSON layer.
    topic_counts =
      Chapters.topic_count_by_chapter_ids(Enum.map(chapter, & &1.id), params["curriculum_id"])

    render(conn, :index, chapter: chapter, topic_counts: topic_counts)
  end

  swagger_path :create do
    post("/api/chapter")

    parameters do
      body(:body, Schema.ref(:Chapter), "Chapter to create", required: true)
    end

    response(201, "Created", Schema.ref(:Chapter))
  end

  def create(conn, params) do
    case Chapters.get_chapter_by_code(params["code"]) do
      nil ->
        create_new_chapter(conn, params)

      existing_chapter ->
        update_existing_chapter(conn, existing_chapter, params)
    end
  end

  swagger_path :show do
    get("/api/chapter/{chapterId}")

    parameters do
      chapterId(:path, :integer, "The id of the chapter record", required: true)
    end

    response(200, "OK", Schema.ref(:Chapter))
  end

  def show(conn, %{"id" => id}) do
    chapter =
      Chapters.get_chapter!(id)
      |> Repo.preload(:chapter_curriculum)

    render(conn, :show, chapter: chapter)
  end

  swagger_path :update do
    patch("/api/chapter/{chapterId}")

    parameters do
      chapterId(:path, :integer, "The id of the chapter record", required: true)
      body(:body, Schema.ref(:Chapter), "Chapter to create", required: true)
    end

    response(200, "Updated", Schema.ref(:Chapter))
  end

  def update(conn, params) do
    chapter = Chapters.get_chapter!(params["id"])

    # Use update_chapter_with_curriculum/2 (not update_chapter/2) so curriculum-
    # scoped fields (priority/priority_text/weightage) on chapter_curriculum are
    # updated for the given curriculum_id — matching the POST upsert path. Plain
    # update_chapter/2 only touches the chapter table and silently ignored them
    # (issue #688).
    with {:ok, %Chapter{} = chapter} <- Chapters.update_chapter_with_curriculum(chapter, params) do
      render(conn, :show, chapter: chapter)
    end
  end

  swagger_path :delete do
    PhoenixSwagger.Path.delete("/api/chapter/{chapterId}")

    parameters do
      chapterId(:path, :integer, "The id of the chapter record", required: true)
    end

    response(204, "No Content")
  end

  def delete(conn, %{"id" => id}) do
    Repo.transaction(fn ->
      # First delete related chapter_curriculum records
      from(cc in ChapterCurriculum, where: cc.chapter_id == ^id)
      |> Repo.delete_all()

      # Then retrieve and delete the chapter
      chapter = Chapters.get_chapter!(id)
      Chapters.delete_chapter(chapter)
    end)
    |> case do
      {:ok, {:ok, %Chapter{}}} ->
        send_resp(conn, :no_content, "")

      _ ->
        conn
        |> put_status(:unprocessable_entity)
        |> put_view(DbserviceWeb.ErrorView)
        |> render("422.json", message: "Failed to delete chapter")
    end
  end

  defp create_new_chapter(conn, params) do
    with {:ok, %Chapter{} = chapter} <- Chapters.create_chapter_with_curriculum(params) do
      conn
      |> put_status(:created)
      |> put_resp_header("location", ~p"/api/chapter/#{chapter}")
      |> render(:show, chapter: chapter)
    end
  end

  defp update_existing_chapter(conn, existing_chapter, params) do
    with {:ok, %Chapter{} = chapter} <-
           Chapters.update_chapter_with_curriculum(existing_chapter, params) do
      conn
      |> put_status(:ok)
      |> render(:show, chapter: chapter)
    end
  end
end
