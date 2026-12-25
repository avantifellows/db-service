defmodule Dbservice.CommsPhotos do
  @moduledoc """
  Centre photos (`comms_photos`, `comms_photo_events`, `comms_photo_students`) are owned and
  written by the LMS (af_lms). db-service only needs them when deleting a student or a school:
  a photo the LMS deleted is a soft-deleted row that still points at both, so it would block
  the delete for ever.

  Before such a delete, rows the LMS deleted more than `erase_after_days/0` days ago are erased
  for good. The window matches the S3 rule that expires `photos/deleted/` after 30 days, so a
  deleted photo's file and row go at the same time. Newer
  deleted rows are kept: they are the tombstones the CRM's nightly feed reads to erase its own
  copy, so erasing them early would leave the photo in the CRM. Live photos, and photos deleted
  more recently, still block the delete.
  """
  import Ecto.Query, warn: false
  alias Dbservice.Repo

  @erase_after_days 30

  def erase_after_days, do: @erase_after_days

  defp erasable(query) do
    from(r in query,
      where:
        not is_nil(r.deleted_at) and
          r.deleted_at <
            fragment("(now() AT TIME ZONE 'UTC') - make_interval(days => ?)", @erase_after_days)
    )
  end

  @doc "Erases a student's portraits that the LMS deleted long enough ago. Returns the count."
  def erase_deleted_for_student(student_id) do
    {count, _} =
      from(p in "comms_photos", where: p.student_id == ^student_id)
      |> erasable()
      |> Repo.delete_all()

    count
  end

  @doc """
  Erases a school's photos and events that the LMS deleted long enough ago (photos first: an
  event's photos point at it). Returns the number of rows erased.
  """
  def erase_deleted_for_school(school_id) do
    {photos, _} =
      from(p in "comms_photos", where: p.school_id == ^school_id)
      |> erasable()
      |> Repo.delete_all()

    {events, _} =
      from(e in "comms_photo_events",
        where:
          e.school_id == ^school_id and
            fragment("NOT EXISTS (SELECT 1 FROM comms_photos p WHERE p.event_id = ?)", e.id)
      )
      |> erasable()
      |> Repo.delete_all()

    photos + events
  end
end
