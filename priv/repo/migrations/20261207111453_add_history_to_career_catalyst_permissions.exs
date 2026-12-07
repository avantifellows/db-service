defmodule Dbservice.Repo.Migrations.AddHistoryToCareerCatalystPermissions do
  use Ecto.Migration

  # Durable history of every grant/revoke against career_catalyst_permissions (#895), so the table can answer "who
  # let this person in, and when" without a separate table to keep in sync. One UPDATE sets role and appends to
  # history together, so the two can't drift apart. No trigger: only the app's scoped write role touches this
  # table, and full tamper-proofing isn't needed at this scale (a handful of admins, two dashboards).
  def change do
    alter table(:career_catalyst_permissions) do
      add :history, :jsonb, null: false, default: fragment("'[]'::jsonb")
      add :updated_by, :text
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_updated_by_check,
             check: """
             updated_by IS NULL OR
               (updated_by ~ '[^[:space:]]' AND updated_by = lower(updated_by) AND updated_by = btrim(updated_by))
             """
           )
  end
end
