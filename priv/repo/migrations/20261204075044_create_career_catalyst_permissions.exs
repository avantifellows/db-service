defmodule Dbservice.Repo.Migrations.CreateCareerCatalystPermissions do
  use Ecto.Migration

  # Who may sign in to Career Catalyst, and what they can do there. db-service owns
  # this schema; the Career Catalyst app (avantifellows/career-catalyst, built from
  # app-template) reads and writes it directly, same pattern as
  # lms_exam_password_reveals. There is no context/schema for it here.
  #
  # One row per person, not one row per login: revoked_at is the single enforcement
  # point for "no longer allowed in" (mirrors af_lms's user_permission.revoked_at) —
  # the app denies by default and checks this table on every request, not just at
  # sign-in, so a revoke takes effect on that person's very next click.
  #
  # Single `role` column rather than a role x feature matrix (contrast
  # af_lms/lib/dbservice/permissions.ex): Career Catalyst has exactly two
  # dashboards and one of them (Survey Dashboard) has no edit feature at all, so
  # access only ever splits "edit both", "view both", or "no access".
  #
  # The unique index on email covers revoked rows too, on purpose: granting access
  # again to someone who was revoked is an UPDATE (clear revoked_at, set role),
  # never a fresh INSERT — email stays the one durable identity for a person, and
  # created_at/created_by keep recording when they were first ever granted access.
  def change do
    create table(:career_catalyst_permissions) do
      add :email, :text, null: false
      add :name, :text
      add :role, :text, null: false
      add :revoked_at, :utc_datetime_usec
      add :revoked_by, :text
      add :created_by, :text
      add :notes, :text

      timestamps(
        type: :utc_datetime_usec,
        default: fragment("now()"),
        null: false,
        updated_at: false
      )
    end

    create unique_index(:career_catalyst_permissions, [:email])

    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_role_values,
             check: "role IN ('admin', 'viewer')"
           )

    # Mirrors lms_exam_password_reveals's viewer_email check, plus btrim: a
    # mixed-case, blank, or merely padded email would let the same person end up
    # as two different rows, or let the app's lookup silently miss an existing one.
    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_email_check,
             check: "email ~ '[^[:space:]]' AND email = lower(email) AND email = btrim(email)"
           )

    # created_by (and revoked_by) are nullable — not every row is attributable to
    # an admin action, e.g. a backfill — but when present they get the same
    # normalisation as email, so one admin's grants aren't split across spellings.
    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_created_by_check,
             check: """
             created_by IS NULL OR
               (created_by ~ '[^[:space:]]' AND created_by = lower(created_by) AND created_by = btrim(created_by))
             """
           )

    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_revoked_by_check,
             check: """
             revoked_by IS NULL OR
               (revoked_by ~ '[^[:space:]]' AND revoked_by = lower(revoked_by) AND revoked_by = btrim(revoked_by))
             """
           )
  end
end
