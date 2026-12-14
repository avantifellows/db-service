defmodule Dbservice.Repo.Migrations.CreateCommsPhotos do
  use Ecto.Migration

  # Centre photos for Comms use: student portraits and photos of events held at a centre.
  # Uploaded and managed in AF LMS, which reads and writes these tables directly, so there is
  # no schema/context/controller here. Named for their purpose rather than `lms_` because other
  # apps read them too: the CRM indexes event photos through an LMS feed and reads the files
  # from S3.
  #
  # Every photo and event belongs to a school, a centre, or both (a city centre has no school):
  # the LMS grants access from them the same way it does for the rest of its data, plus the comms
  # role and admins. Events outside centres stay out of these tables. Rows are soft-deleted; the LMS moves the file to a `deleted/` prefix that S3 expires after 30 days.
  def change do
    # The foreign keys lock "school", "centres", "student" and "user" until the migration's transaction
    # ends. A bounded lock_timeout makes the deploy give up and retry instead of queueing every
    # later write behind a long one. SET LOCAL is scoped to the migration transaction.
    execute("SET LOCAL lock_timeout = '5s'", "SET LOCAL lock_timeout = '5s'")

    create table(:comms_photo_events) do
      add(:name, :string, size: 255, null: false)
      add(:held_on, :date)
      add(:school_id, references(:school, on_delete: :nothing))
      add(:centre_id, references(:centres, on_delete: :nothing))
      add(:description, :text)
      add(:created_by_email, :string, size: 255, null: false)
      add(:created_by_user_id, references(:user, on_delete: :nothing))
      add(:deleted_at, :utc_datetime)
      add(:deleted_by_email, :string, size: 255)
      add(:deleted_by_user_id, references(:user, on_delete: :nothing))

      timestamps(default: fragment("now()"), null: false)
    end

    create(
      index(:comms_photo_events, [:school_id, :held_on],
        where: "deleted_at IS NULL",
        name: :comms_photo_events_school_live_idx
      )
    )

    create(
      index(:comms_photo_events, [:centre_id, :held_on],
        where: "deleted_at IS NULL AND centre_id IS NOT NULL",
        name: :comms_photo_events_centre_live_idx
      )
    )

    create(index(:comms_photo_events, [:updated_at, :id], name: :comms_photo_events_feed_idx))

    create(
      constraint(:comms_photo_events, :comms_photo_events_place_check,
        check: "school_id IS NOT NULL OR centre_id IS NOT NULL"
      )
    )

    create(
      constraint(:comms_photo_events, :comms_photo_events_deleted_check,
        check: "(deleted_at IS NULL) = (deleted_by_email IS NULL)"
      )
    )

    create table(:comms_photos) do
      add(:kind, :string, null: false)
      # Portraits only: the one student a portrait shows, and which of the three versions it is.
      add(:student_id, references(:student, on_delete: :nothing))
      add(:variant, :string)
      # Where the photo belongs, set at upload from the page it was uploaded on (an event photo
      # copies its event's): visibility and the CRM's donor attribution follow it, not later
      # transfers.
      add(:school_id, references(:school, on_delete: :nothing))
      add(:centre_id, references(:centres, on_delete: :nothing))
      add(:event_id, references(:comms_photo_events, on_delete: :nothing))
      add(:visit_id, references(:lms_pm_school_visits, on_delete: :nothing))
      add(:description, :text)
      add(:taken_on, :date)
      add(:s3_key, :string, size: 512, null: false)
      add(:preview_key, :string, size: 512)
      add(:md5, :string, size: 32, null: false)
      add(:mime_type, :string, size: 100, null: false)
      add(:byte_size, :bigint, null: false)
      add(:width, :integer)
      add(:height, :integer)
      # `upload` for the LMS screens; a one-off load names itself (e.g. `seed-2026`) and carries
      # its source id so a re-run is idempotent.
      add(:source, :string, size: 64, null: false, default: "upload")
      add(:source_ref, :string, size: 255)
      add(:uploaded_by_email, :string, size: 255, null: false)
      add(:uploaded_by_user_id, references(:user, on_delete: :nothing))
      add(:deleted_at, :utc_datetime)
      add(:deleted_by_email, :string, size: 255)
      add(:deleted_by_user_id, references(:user, on_delete: :nothing))

      timestamps(default: fragment("now()"), null: false)
    end

    create(unique_index(:comms_photos, [:s3_key], name: :comms_photos_s3_key_idx))

    # One live portrait per student per version. Replace = soft-delete the old row and insert the
    # new one in one transaction.
    create(
      unique_index(:comms_photos, [:student_id, :variant],
        where: "kind = 'student_portrait' AND deleted_at IS NULL",
        name: :comms_photos_one_live_portrait_idx
      )
    )

    # Deliberately over ALL rows, deleted ones included: re-running a load must never bring back
    # a photo someone deleted.
    create(
      unique_index(:comms_photos, [:source, :source_ref],
        where: "source_ref IS NOT NULL",
        name: :comms_photos_source_ref_idx
      )
    )

    create(
      index(:comms_photos, [:school_id, :kind],
        where: "deleted_at IS NULL",
        name: :comms_photos_school_live_idx
      )
    )

    create(
      index(:comms_photos, [:centre_id, :kind],
        where: "deleted_at IS NULL AND centre_id IS NOT NULL",
        name: :comms_photos_centre_live_idx
      )
    )

    create(index(:comms_photos, [:event_id], where: "event_id IS NOT NULL"))

    # The CRM feed pages through changes by (updated_at, id); a delete is an update.
    create(index(:comms_photos, [:updated_at, :id], name: :comms_photos_feed_idx))

    create(
      constraint(:comms_photos, :comms_photos_place_check,
        check: "school_id IS NOT NULL OR centre_id IS NOT NULL"
      )
    )

    create(
      constraint(:comms_photos, :comms_photos_kind_check,
        check: "kind IN ('student_portrait', 'event', 'visit')"
      )
    )

    create(
      constraint(:comms_photos, :comms_photos_variant_check,
        check: "variant IS NULL OR variant IN ('colour', 'bnw', 'cutout')"
      )
    )

    create(
      constraint(:comms_photos, :comms_photos_portrait_fields_check,
        check: """
        (kind = 'student_portrait') = (student_id IS NOT NULL) AND
        (kind = 'student_portrait') = (variant IS NOT NULL)
        """
      )
    )

    create(
      constraint(:comms_photos, :comms_photos_event_fields_check,
        check: "(kind = 'event') = (event_id IS NOT NULL)"
      )
    )

    create(
      constraint(:comms_photos, :comms_photos_visit_fields_check,
        check: "(kind = 'visit') = (visit_id IS NOT NULL)"
      )
    )

    create(constraint(:comms_photos, :comms_photos_md5_check, check: "md5 ~ '^[0-9a-f]{32}$'"))

    create(
      constraint(:comms_photos, :comms_photos_source_check,
        check: "source <> '' AND (source = 'upload' OR source_ref IS NOT NULL)"
      )
    )

    create(
      constraint(:comms_photos, :comms_photos_deleted_check,
        check: "(deleted_at IS NULL) = (deleted_by_email IS NULL)"
      )
    )

    # Who appears in an event (or later visit) photo. A portrait's one student is on the photo row.
    # Tagging a student here must also touch the photo's updated_at so the CRM feed picks it up.
    create table(:comms_photo_students) do
      add(:photo_id, references(:comms_photos, on_delete: :delete_all), null: false)
      add(:student_id, references(:student, on_delete: :nothing), null: false)
      add(:added_by_email, :string, size: 255, null: false)
      add(:added_by_user_id, references(:user, on_delete: :nothing))

      timestamps(default: fragment("now()"), null: false, updated_at: false)
    end

    create(
      unique_index(:comms_photo_students, [:photo_id, :student_id],
        name: :comms_photo_students_photo_student_idx
      )
    )

    create(index(:comms_photo_students, [:student_id]))
  end
end
