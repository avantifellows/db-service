defmodule Dbservice.Repo.Migrations.AddHistoryToCareerCatalystPermissions do
  use Ecto.Migration

  # Durable history of every grant/revoke against career_catalyst_permissions (#895), so the table can answer "who
  # let this person in, and when" without a separate table to keep in sync. One UPDATE sets role and appends to
  # history together, so the two can't drift apart. No trigger: only the app's scoped write role touches this
  # table, and full tamper-proofing isn't needed at this scale (a handful of admins, two dashboards).
  #
  # Every write to this table must set updated_at and updated_by, and append one entry to history, in the same
  # UPDATE — there is no trigger or Ecto changeset doing this automatically for raw SQL. Each history entry is
  # stamped by the database itself (`'at', now()`), not passed in from the app, and looks like:
  #   history || jsonb_build_array(jsonb_build_object('at', now(), 'action', 'grant', 'role', 'admin', 'by', actor))
  # 'role' is omitted on a 'revoke' entry — the row's own (pre-revoke) role is what's being revoked from.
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
