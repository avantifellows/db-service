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
  # role and admins. Events outside centres stay out of these tables. Rows are soft-deleted;
  # the LMS moves the file to a `deleted/` prefix that S3 expires after 30 days.
  #
  # The database, not the LMS, keeps these honest (triggers at the end):
  # - updated_at is set on every update, and tagging/untagging a student touches the photo, so
  #   the CRM feed sees every change.
  # - an event photo takes its school and centre from its event; a centre must be in the school.
  # - an event can't be soft-deleted while it has live photos (the LMS deletes them first, in
  #   the same transaction).
  # Deleting a student who has a portrait, or a school/centre with photos, is refused (the files
  # in S3 must be removed deliberately); tag links go with the student; user links are nulled
  # (the email stays).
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
      add(:created_by_user_id, references(:user, on_delete: :nilify_all))
      add(:deleted_at, :utc_datetime)
      add(:deleted_by_email, :string, size: 255)
      add(:deleted_by_user_id, references(:user, on_delete: :nilify_all))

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
      # takes its event's, by trigger): visibility and the CRM's donor attribution follow it, not
      # later transfers.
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
      add(:uploaded_by_user_id, references(:user, on_delete: :nilify_all))
      add(:deleted_at, :utc_datetime)
      add(:deleted_by_email, :string, size: 255)
      add(:deleted_by_user_id, references(:user, on_delete: :nilify_all))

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
    # Tagging or untagging touches the photo's updated_at (trigger) so the CRM feed picks it up.
    create table(:comms_photo_students) do
      add(:photo_id, references(:comms_photos, on_delete: :delete_all), null: false)
      add(:student_id, references(:student, on_delete: :delete_all), null: false)
      add(:added_by_email, :string, size: 255, null: false)
      add(:added_by_user_id, references(:user, on_delete: :nilify_all))

      timestamps(default: fragment("now()"), null: false, updated_at: false)
    end

    create(
      unique_index(:comms_photo_students, [:photo_id, :student_id],
        name: :comms_photo_students_photo_student_idx
      )
    )

    create(index(:comms_photo_students, [:student_id]))

    create_triggers()
  end

  # Columns are UTC `timestamp without time zone`, as Ecto writes them.
  @now "(now() AT TIME ZONE 'UTC')"

  defp create_triggers do
    execute(
      """
      CREATE FUNCTION comms_photos_touch() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        NEW.updated_at := #{@now};
        RETURN NEW;
      END;
      $$
      """,
      "DROP FUNCTION comms_photos_touch()"
    )

    for table <- ["comms_photos", "comms_photo_events"] do
      execute(
        "CREATE TRIGGER #{table}_touch BEFORE UPDATE ON #{table} FOR EACH ROW EXECUTE FUNCTION comms_photos_touch()",
        "DROP TRIGGER #{table}_touch ON #{table}"
      )
    end

    execute(
      """
      CREATE FUNCTION comms_photo_students_touch_photo() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        UPDATE comms_photos SET updated_at = #{@now}
        WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.photo_id ELSE NEW.photo_id END;
        RETURN NULL;
      END;
      $$
      """,
      "DROP FUNCTION comms_photo_students_touch_photo()"
    )

    execute(
      """
      CREATE TRIGGER comms_photo_students_touch_photo AFTER INSERT OR DELETE ON comms_photo_students
      FOR EACH ROW EXECUTE FUNCTION comms_photo_students_touch_photo()
      """,
      "DROP TRIGGER comms_photo_students_touch_photo ON comms_photo_students"
    )

    # A centre must be in the school when both are set (photos and events).
    execute(
      """
      CREATE FUNCTION comms_photos_check_place() RETURNS trigger LANGUAGE plpgsql AS $$
      DECLARE
        event_deleted_at timestamp;
      BEGIN
        -- Nested: NEW.event_id exists only on comms_photos.
        IF TG_TABLE_NAME = 'comms_photos' THEN
          IF NEW.event_id IS NOT NULL THEN
            -- FOR SHARE: waits for a concurrent move of the event, so the photo can't keep a
            -- stale place. A live photo can't join (or be restored into) a deleted event.
            SELECT e.school_id, e.centre_id, e.deleted_at INTO NEW.school_id, NEW.centre_id, event_deleted_at
            FROM comms_photo_events e WHERE e.id = NEW.event_id FOR SHARE;
            IF event_deleted_at IS NOT NULL AND NEW.deleted_at IS NULL THEN
              RAISE EXCEPTION 'comms photo event % is deleted', NEW.event_id USING ERRCODE = '23514';
            END IF;
          END IF;
        END IF;
        -- Only when the place is set or changed: an admin may later move a centre to another
        -- school, and that must not stop old photos being deleted. An event photo's place comes
        -- from its event, which was checked when it was filed.
        IF TG_TABLE_NAME = 'comms_photos' THEN
          IF NEW.event_id IS NOT NULL THEN
            RETURN NEW;
          END IF;
        END IF;
        IF TG_OP = 'UPDATE' AND NEW.school_id IS NOT DISTINCT FROM OLD.school_id
          AND NEW.centre_id IS NOT DISTINCT FROM OLD.centre_id THEN
          RETURN NEW;
        END IF;
        IF NEW.school_id IS NOT NULL AND NEW.centre_id IS NOT NULL AND NOT EXISTS (
          SELECT 1 FROM centres c WHERE c.id = NEW.centre_id AND c.school_id = NEW.school_id
        ) THEN
          RAISE EXCEPTION 'comms photo centre % is not in school %', NEW.centre_id, NEW.school_id
            USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
      END;
      $$
      """,
      "DROP FUNCTION comms_photos_check_place()"
    )

    execute(
      """
      CREATE TRIGGER comms_photos_check_place
      BEFORE INSERT OR UPDATE OF event_id, school_id, centre_id, deleted_at ON comms_photos
      FOR EACH ROW EXECUTE FUNCTION comms_photos_check_place()
      """,
      "DROP TRIGGER comms_photos_check_place ON comms_photos"
    )

    execute(
      """
      CREATE TRIGGER comms_photo_events_check_place
      BEFORE INSERT OR UPDATE OF school_id, centre_id ON comms_photo_events
      FOR EACH ROW EXECUTE FUNCTION comms_photos_check_place()
      """,
      "DROP TRIGGER comms_photo_events_check_place ON comms_photo_events"
    )

    # Moving an event moves its photos with it.
    execute(
      """
      CREATE FUNCTION comms_photo_events_move_photos() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        UPDATE comms_photos SET school_id = NEW.school_id, centre_id = NEW.centre_id
        WHERE event_id = NEW.id;
        RETURN NULL;
      END;
      $$
      """,
      "DROP FUNCTION comms_photo_events_move_photos()"
    )

    execute(
      """
      CREATE TRIGGER comms_photo_events_move_photos
      AFTER UPDATE OF school_id, centre_id ON comms_photo_events
      FOR EACH ROW
      WHEN (OLD.school_id IS DISTINCT FROM NEW.school_id OR OLD.centre_id IS DISTINCT FROM NEW.centre_id)
      EXECUTE FUNCTION comms_photo_events_move_photos()
      """,
      "DROP TRIGGER comms_photo_events_move_photos ON comms_photo_events"
    )

    execute(
      """
      CREATE FUNCTION comms_photo_events_keep_live_photos() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF EXISTS (SELECT 1 FROM comms_photos WHERE event_id = NEW.id AND deleted_at IS NULL) THEN
          RAISE EXCEPTION 'comms photo event % still has live photos; delete them first', NEW.id
            USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
      END;
      $$
      """,
      "DROP FUNCTION comms_photo_events_keep_live_photos()"
    )

    execute(
      """
      CREATE TRIGGER comms_photo_events_keep_live_photos
      BEFORE UPDATE OF deleted_at ON comms_photo_events
      FOR EACH ROW WHEN (OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL)
      EXECUTE FUNCTION comms_photo_events_keep_live_photos()
      """,
      "DROP TRIGGER comms_photo_events_keep_live_photos ON comms_photo_events"
    )
  end
end
