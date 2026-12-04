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
  # access only ever splits "edit both", "view both", or "no access" today. A
  # `mentor` role scoped to a person's own assigned students is intentionally not
  # built yet — not at that scale. When it is, that's a new role value here plus a
  # separate join table for the per-student scope, not more columns on this table.
  def change do
    create table(:career_catalyst_permissions) do
      add :email, :text, null: false
      add :name, :text
      add :role, :text, null: false
      add :revoked_at, :utc_datetime_usec
      add :created_by, :text
      add :notes, :text

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:career_catalyst_permissions, [:email])

    # Fast "is this person currently allowed in" lookup — the query the app's
    # sign-in gate runs on every request. Named explicitly: the default name
    # collides with the unique index above, since both are on [:email].
    create index(:career_catalyst_permissions, [:email],
             where: "revoked_at IS NULL",
             name: :career_catalyst_permissions_active_email_index
           )

    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_role_values,
             check: "role IN ('admin', 'viewer')"
           )

    # Mirrors lms_exam_password_reveals's viewer_email check: a mixed-case or
    # blank email would let the same person end up as two different rows, or let
    # the app's case-sensitive lookup silently miss an existing one.
    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_email_check,
             check: "email ~ '[^[:space:]]' AND email = lower(email)"
           )
  end
end
