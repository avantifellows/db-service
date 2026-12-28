defmodule Dbservice.DataImport do
  @moduledoc """
  The DataImport context.
  """

  import Ecto.Query, warn: false
  alias Dbservice.Repo
  alias Dbservice.DataImport.Import
  alias Dbservice.DataImport.ImportWorker
  alias Dbservice.Constants.Mappings

  @doc """
  Returns a human-readable name for the import type.
  """
  def format_type_name("student"), do: "Student Addition"
  def format_type_name("student_update"), do: "Update Student Details"
  def format_type_name("student_enrollment"), do: "Enroll Existing Students"
  def format_type_name("batch_movement"), do: "Student Batch Movement"
  def format_type_name("teacher_batch_assignment"), do: "Teacher Batch Assignment"
  def format_type_name("teacher_addition"), do: "Teacher Addition"
  def format_type_name("chapter_addition"), do: "Chapter Addition"
  def format_type_name("subject_addition"), do: "Subject Addition"
  def format_type_name("resource_addition"), do: "Resource Addition"
  def format_type_name("topic_addition"), do: "Topic Addition"
  def format_type_name("auth_group_addition"), do: "Auth Group Addition"
  def format_type_name("product_addition"), do: "Product Addition"
  def format_type_name("program_addition"), do: "Program Addition"
  def format_type_name("batch_addition"), do: "Batch Addition"
  def format_type_name("school_addition"), do: "School Addition"
  def format_type_name("school_deletion"), do: "School Deletion"
  def format_type_name("alumni_addition"), do: "Alumni Addition"

  def format_type_name("batch_id_correction"), do: "Batch ID Correction"

  def format_type_name("update_incorrect_batch_id_to_correct_batch_id"),
    do: "Update Incorrect Batch ID to Correct Batch ID"

  def format_type_name("update_incorrect_school_to_correct_school"),
    do: "Update Incorrect School to Correct School"

  def format_type_name("student_school_movement"), do: "Student School Movement"

  def format_type_name("update_incorrect_grade_to_correct_grade"),
    do: "Update Incorrect Grade to Correct Grade"

  def format_type_name("update_incorrect_auth_group_to_correct_auth_group"),
    do: "Update Incorrect Auth Group to Correct Auth Group"

  def format_type_name("blended_learning_mentor_assignment"),
    do: "Blended Learning Mentor Assignment"

  def format_type_name("dropout"), do: "Student Dropout"
  def format_type_name("archive"), do: "Student Archive"
  def format_type_name("re_enrollment"), do: "Student Re-Enrollment After Dropout"

  def format_type_name(type), do: String.capitalize(type)

  @doc """
  Returns the list of Import.
  ## Examples
      iex> list_imports()
      [%Import{}, ...]
  """
  def list_imports do
    Repo.all(from i in Import, order_by: [desc: i.inserted_at])
  end

  @doc """
  Returns a paginated list of imports and the total count.

  The `page` is 1-based. `page_size` is the number of records per page.
  """
  def list_imports_paginated(page, page_size) when page >= 1 and page_size >= 1 do
    offset = (page - 1) * page_size

    imports_query =
      from i in Import,
        order_by: [desc: i.inserted_at],
        limit: ^page_size,
        offset: ^offset

    total_count_query = from i in Import, select: count(i.id)

    {
      Repo.all(imports_query),
      Repo.one(total_count_query)
    }
  end

  @doc """
  Returns the total number of imports.
  """
  def count_imports do
    Repo.one(from i in Import, select: count(i.id))
  end

  @doc """
  Returns a map of status => count for all imports.
  """
  def count_imports_by_status do
    from(i in Import,
      group_by: i.status,
      select: {i.status, count(i.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Gets a single Import.
  Raises `Ecto.NoResultsError` if the Import does not exist.
  ## Examples
      iex> get_import!(123)
      %Import{}
      iex> get_import!(456)
      ** (Ecto.NoResultsError)
  """
  def get_import!(id), do: Repo.get!(Import, id)

  @doc """
  Creates a import.
  ## Examples
      iex> create_import(%{field: value})
      {:ok, %Import{}}
      iex> create_import(%{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def create_import(attrs \\ %{}) do
    %Import{}
    |> Import.changeset(attrs)
    |> Repo.insert()
  end

  def change_import(%Import{} = import_record, attrs \\ %{}) do
    Import.changeset(import_record, attrs)
  end

  @doc """
  Updates a import.
  ## Examples
      iex> update_import(Import, %{field: new_value})
      {:ok, %Import{}}
      iex> update_import(Import, %{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """

  def update_import(%Import{} = data_import, attrs) do
    data_import
    |> Import.changeset(attrs)
    |> Repo.update()
  end

  def start_import(params) when not is_map_key(params, "sheet_url") do
    {:error, "URL is required for starting an import"}
  end

  def start_import(%{"sheet_url" => url}) when url == "" do
    {:error, "URL cannot be empty"}
  end

  def start_import(params) when not is_map_key(params, "type") do
    {:error, "Import type is required"}
  end

  def start_import(params) when not is_map_key(params, "start_row") do
    {:error, "Start row is required"}
  end

  def start_import(%{
        "sheet_url" => url,
        "type" => type,
        "start_row" => start_row
      })
      when url != "" do
    start_row = String.to_integer(start_row)

    case download_google_sheet(url) do
      {:ok, filename} ->
        # Validate CSV format and start row before creating import record
        case validate_csv_format(filename, type, start_row) do
          :ok ->
            {:ok, import_record} =
              create_import(%{
                filename: filename,
                status: "pending",
                type: type,
                total_rows: 0,
                processed_rows: 0,
                start_row: start_row
              })

            %{id: import_record.id}
            |> ImportWorker.new()
            |> Oban.insert()

            {:ok, import_record}

          {:error, reason} ->
            # Clean up the downloaded file if validation fails
            # Create a temporary import record structure for cleanup
            temp_import = %Import{filename: filename}
            cleanup_import_file(temp_import)
            {:error, reason}
        end

      {:error, reason} ->
        {:error, "Failed to download sheet: #{reason}"}
    end
  end

  @doc """
  Deletes the CSV file associated with an import after processing is complete.
  Should be called from the ImportWorker after import is done.
  """
  def cleanup_import_file(%Import{} = import_record) do
    if import_record.filename do
      case Dbservice.Storage.delete(import_record.filename) do
        :ok ->
          # Update the import record to indicate the file has been removed
          update_import(import_record, %{filename: nil})
          {:ok, "File deleted successfully"}

        {:error, reason} ->
          # Log the error but don't fail the import process
          require Logger

          Logger.warning(
            "Failed to delete import file #{import_record.filename}: #{inspect(reason)}"
          )

          {:error, "Failed to delete file: #{inspect(reason)}"}
      end
    else
      {:ok, "No file to delete"}
    end
  end

  @doc """
  Completes an import process, updating its status and cleaning up the file.
  To be called when import is successfully finished.
  """
  def complete_import(import_id, total_rows) do
    import_record = get_import!(import_id)

    attrs =
      if import_record.status == "stopped" do
        %{processed_rows: total_rows}
      else
        %{
          status: "completed",
          processed_rows: total_rows,
          completed_at: DateTime.utc_now()
        }
      end

    {:ok, updated_import} = update_import(import_record, attrs)

    Phoenix.PubSub.broadcast(Dbservice.PubSub, "imports", {:import_updated, import_record.id})
    cleanup_import_file(updated_import)

    {:ok, updated_import}
  end

  @doc """
  Marks an import as failed and cleans up the file.
  """
  def fail_import(import_id, reason) do
    import_record = get_import!(import_id)

    # Preserve existing error details and add the failure reason
    existing_error_details = import_record.error_details || []

    error_details =
      case existing_error_details do
        [] -> [%{error: reason}]
        _ -> existing_error_details
      end

    # Update the import record with failure status
    {:ok, updated_import} =
      update_import(import_record, %{
        status: "failed",
        error_details: error_details,
        completed_at: DateTime.utc_now()
      })

    # Broadcast failure update
    Phoenix.PubSub.broadcast(Dbservice.PubSub, "imports", {:import_updated, import_record.id})

    # Clean up the file
    cleanup_import_file(updated_import)

    {:ok, updated_import}
  end

  @doc """
  Halts an import process, updating its status to stopped and cleaning up the file.
  """
  def halt_import(import_id) do
    import_record = get_import!(import_id)

    # Only allow halting if the import is currently processing or pending
    if import_record.status in ["processing", "pending"] do
      # Update the import record with stopped status
      {:ok, updated_import} =
        update_import(import_record, %{
          status: "stopped",
          completed_at: DateTime.utc_now()
        })

      # Broadcast halt update
      Phoenix.PubSub.broadcast(Dbservice.PubSub, "imports", {:import_updated, import_record.id})

      # Clean up the file
      cleanup_import_file(updated_import)

      {:ok, updated_import}
    else
      {:error, "Import cannot be halted. Current status: #{import_record.status}"}
    end
  end

  @doc """
  Validates the CSV file format based on the import type.
  Checks if the headers match the expected format and validates start row.
  """
  def validate_csv_format(filename, type, start_row \\ 2) do
    case Dbservice.Storage.read(filename) do
      {:ok, content} ->
        validate_csv_content(content, type, start_row)

      {:error, reason} ->
        {:error, "Failed to read CSV file: #{inspect(reason)}"}
    end
  end

  # Extract CSV content validation to reduce nesting
  defp validate_csv_content(content, type, start_row) do
    lines = String.split(content, "\n")
    total_rows = Enum.count(lines, &(String.trim(&1) != ""))

    case validate_start_row(start_row, total_rows) do
      :ok ->
        validate_csv_headers(lines, type)

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Extract header validation to reduce nesting
  defp validate_csv_headers(lines, type) do
    case lines do
      [header_line | _] when header_line != "" ->
        headers = parse_header_line(header_line)
        validate_headers(headers, type)

      [] ->
        {:error, "CSV file is empty"}

      _ ->
        {:error, "CSV file has no valid header row"}
    end
  end

  # Extract header parsing logic
  defp parse_header_line(header_line) do
    header_line
    |> String.trim()
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.map(&String.replace(&1, "\"", ""))
    |> Enum.map(&String.trim/1)
  end

  # Private function to validate start row
  defp validate_start_row(start_row, total_rows) do
    cond do
      start_row <= 1 ->
        {:error, "Start row must be at least 2 (row 1 is reserved for headers)"}

      start_row - 1 > total_rows ->
        {:error,
         "Start row (#{start_row}) cannot be greater than total rows (#{total_rows}). Please enter a valid start row number."}

      start_row - 1 == total_rows ->
        {:error,
         "Start row (#{start_row}) is the last row. There must be at least one data row after the header row. Please enter a valid start row number."}

      true ->
        :ok
    end
  end

  # Private function to validate headers based on type
  defp validate_headers(headers, type) do
    required_headers = Mappings.get_required_headers(type)
    all_headers = Mappings.get_all_headers(type)

    validate_headers_against_schema(
      headers,
      required_headers,
      all_headers,
      format_type_name(type) <> " sheet"
    )
  end

  # Shared helper function for header validation
  defp validate_headers_against_schema(headers, required_headers, all_headers, sheet_type) do
    # Remove empty headers and normalize
    normalized_headers = Enum.reject(headers, &(&1 == ""))

    # Check if all required headers are present
    missing_required = required_headers -- normalized_headers
    # Check for extra headers (allow optional fields)
    extra_headers = normalized_headers -- all_headers

    if not Enum.empty?(missing_required) or not Enum.empty?(extra_headers) do
      {:error,
       "Invalid format for #{sheet_type}" <> header_problems(missing_required, extra_headers)}
    else
      :ok
    end
  end

  # Ops get this message as a flash on a sheet they then have to fix, so it names the
  # columns. Rollout of a newly required column (user_id) depends on it.
  defp header_problems(missing_required, extra_headers) do
    [
      {"missing required column(s): ", missing_required},
      {"unexpected column(s): ", extra_headers}
    ]
    |> Enum.reject(fn {_label, columns} -> columns == [] end)
    |> Enum.map_join("; ", fn {label, columns} -> label <> Enum.join(columns, ", ") end)
    |> case do
      "" -> ""
      problems -> " - " <> problems
    end
  end

  defp download_google_sheet(url) do
    case extract_sheet_info(url) do
      {:ok, sheet_id, gid} ->
        with {:ok, token} <- get_google_access_token(),
             {:ok, content} <- fetch_google_sheet(sheet_id, gid, token),
             {:ok, filename} <- save_csv_file(content) do
          {:ok, filename}
        else
          {:error, reason} -> {:error, "Failed to download or save file: #{inspect(reason)}"}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp get_google_access_token do
    case Goth.fetch(Dbservice.Goth) do
      {:ok, %Goth.Token{token: token}} -> {:ok, token}
      {:error, reason} -> {:error, "Failed to get Google OAuth token: #{inspect(reason)}"}
    end
  end

  @max_sheet_redirects 5
  @google_sheets_host "docs.google.com"

  defp fetch_google_sheet(sheet_id, gid, token) do
    # Build URL with gid parameter if provided
    csv_url =
      if gid do
        "https://#{@google_sheets_host}/spreadsheets/d/#{sheet_id}/export?format=csv&id=#{sheet_id}&gid=#{gid}"
      else
        "https://#{@google_sheets_host}/spreadsheets/d/#{sheet_id}/export?format=csv&id=#{sheet_id}"
      end

    fetch_google_sheet_url(csv_url, token, @max_sheet_redirects)
  end

  defp fetch_google_sheet_url(url, token, redirects_left) do
    headers = google_sheet_headers(url, token)

    case HTTPoison.get(url, headers, follow_redirect: false) do
      {:ok, %{status_code: 200, body: content}} when byte_size(content) > 0 ->
        {:ok, content}

      {:ok, %{status_code: 200, body: ""}} ->
        {:error, "Received empty response"}

      {:ok, %{status_code: code, headers: resp_headers}}
      when code in [301, 302, 303, 307, 308] ->
        follow_sheet_redirect(url, resp_headers, token, redirects_left)

      {:ok, %{status_code: status_code}} ->
        {:error, "Unexpected status code: #{status_code}"}

      {:error, %HTTPoison.Error{reason: reason}} ->
        {:error, "HTTP request failed: #{inspect(reason)}"}
    end
  end

  defp follow_sheet_redirect(_current_url, _resp_headers, _token, 0) do
    {:error, "Too many redirects while fetching Google Sheet"}
  end

  defp follow_sheet_redirect(current_url, resp_headers, token, redirects_left) do
    with location when is_binary(location) <- find_header(resp_headers, "location"),
         {:ok, next_url} <- resolve_allowed_redirect_url(current_url, location) do
      fetch_google_sheet_url(next_url, token, redirects_left - 1)
    else
      nil -> {:error, "Redirect response missing Location header"}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  def google_sheet_headers(url, token) when is_binary(url) and is_binary(token) do
    base_headers = [
      {"User-Agent", "Mozilla/5.0"},
      {"Accept", "text/csv,application/csv"}
    ]

    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) ->
        if String.downcase(host) == @google_sheets_host do
          [{"Authorization", "Bearer #{token}"} | base_headers]
        else
          base_headers
        end

      _ ->
        base_headers
    end
  end

  @doc false
  def resolve_allowed_redirect_url(current_url, location)
      when is_binary(current_url) and is_binary(location) do
    resolved = URI.merge(URI.parse(current_url), URI.parse(String.trim(location)))

    if allowed_sheet_redirect_uri?(resolved) do
      {:ok, URI.to_string(resolved)}
    else
      {:error, "Disallowed redirect host: #{inspect(resolved.host)}"}
    end
  end

  defp allowed_sheet_redirect_uri?(%URI{scheme: "https", host: host})
       when is_binary(host) and host != "" do
    downcased = String.downcase(host)

    downcased == @google_sheets_host or
      (String.ends_with?(downcased, ".googleusercontent.com") and
         downcased != ".googleusercontent.com")
  end

  defp allowed_sheet_redirect_uri?(_uri), do: false

  defp find_header(headers, name) do
    target = String.downcase(name)

    Enum.find_value(headers, fn
      {key, value} when is_binary(key) ->
        if String.downcase(key) == target, do: value

      _ ->
        nil
    end)
  end

  defp save_csv_file(content) do
    if byte_size(content) == 0 do
      {:error, "Failed to write file: empty content"}
    else
      filename = "#{Ecto.UUID.generate()}.csv"

      case Dbservice.Storage.put(content, filename) do
        {:ok, ^filename} -> {:ok, filename}
        {:error, reason} -> {:error, "Failed to write file: #{inspect(reason)}"}
      end
    end
  end

  @sheet_id_regex ~r/\A[a-zA-Z0-9_-]+\z/

  @doc """
  Extracts and validates a Google Sheets ID and optional `gid` from a sheet URL or raw ID.
  """
  def extract_sheet_info(url) when is_binary(url) do
    sheet_id =
      case Regex.run(~r/spreadsheets\/d\/([^\/?#]+)/, url) do
        [_, id] ->
          id

        nil ->
          case Regex.run(~r/(?:\A|[?&])id=([^&#]+)/, url) do
            [_, id] -> id
            nil -> String.trim(url)
          end
      end

    gid = extract_gid_from_url(url)

    if Regex.match?(@sheet_id_regex, sheet_id) do
      {:ok, sheet_id, gid}
    else
      {:error, "Invalid sheet ID: #{inspect(sheet_id)}"}
    end
  end

  def extract_sheet_info(other) do
    {:error, "Invalid sheet ID: #{inspect(other)}"}
  end

  # Extract gid from URL, safely handling cases with multiple gid occurrences
  defp extract_gid_from_url(url) do
    # First check query parameters (after ? and before #)
    query_gid =
      case Regex.run(~r/[?&]gid=([0-9]+)/, url) do
        [_, gid] -> gid
        _ -> nil
      end

    # If no query gid, check fragment (after #)
    fragment_gid =
      case Regex.run(~r/#.*gid=([0-9]+)/, url) do
        [_, gid] -> gid
        _ -> nil
      end

    # Prefer query parameter gid if available, otherwise use fragment gid
    query_gid || fragment_gid
  end

  @doc """
  Generates a CSV template for the specified import type with proper headers.
  """
  def generate_csv_template(import_type) do
    headers =
      import_type
      |> Mappings.get_all_headers()
      |> Enum.sort()

    # Create CSV content with headers only
    headers
    |> Enum.join(",")
    |> Kernel.<>("\n")
  end

  @doc """
  Gets the filename for a CSV template download.
  """
  def get_template_filename(import_type) do
    "#{import_type}_template.csv"
  end
end
