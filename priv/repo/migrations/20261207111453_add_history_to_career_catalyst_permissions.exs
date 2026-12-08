defmodule Dbservice.Repo.Migrations.AddHistoryToCareerCatalystPermissions do
  use Ecto.Migration

  # Durable history of every grant/revoke against career_catalyst_permissions (#895), so the table can answer "who
  # let this person in, and when" without a separate table to keep in sync. No trigger: only the app's scoped write
  # role touches this table at this scale (a handful of admins, two dashboards), so history/updated_by/updated_at
  # are only as good as every caller using one of the two statements below — nothing in the database enforces it.
  #
  # The first grant for an email is an INSERT (ON CONFLICT DO UPDATE for everything after), so it has to carry its
  # own history entry too — appending only inside the UPDATE branch would silently drop the first entry for every
  # new person:
  #
  #   INSERT INTO career_catalyst_permissions AS p (email, role, created_by, updated_by, history)
  #   VALUES ($1, $2, $3, $3, jsonb_build_array(jsonb_build_object(
  #     'at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
  #     'action', 'grant', 'role', $2, 'by', $3)))
  #   ON CONFLICT (email) DO UPDATE
  #      SET role = EXCLUDED.role, revoked_at = NULL, revoked_by = NULL,
  #          updated_by = EXCLUDED.updated_by, updated_at = timezone('UTC', now()),
  #          history = p.history || EXCLUDED.history
  #    WHERE p.revoked_at IS NOT NULL OR p.role IS DISTINCT FROM EXCLUDED.role;
  #
  # A revoke entry carries the role it's revoking (role on the right-hand side of an UPDATE is the pre-change
  # value), since a later re-grant overwrites the row's own `role` column:
  #
  #   UPDATE career_catalyst_permissions
  #      SET revoked_at = timezone('UTC', now()), revoked_by = $2,
  #          updated_by = $2, updated_at = timezone('UTC', now()),
  #          history = history || jsonb_build_array(jsonb_build_object(
  #            'at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
  #            'action', 'revoke', 'role', role, 'by', $2))
  #    WHERE email = $1 AND revoked_at IS NULL;
  #
  # Both WHERE clauses make a repeat click a no-op instead of a duplicate history line. The 'at' value is pinned to
  # UTC as formatted text — plain now() would write the session's own offset, so entries from different sessions
  # would compare and sort wrongly. updated_at's own default below is UTC-converted for the same reason.
  #
  # The table is empty in every environment as of this migration — nothing reads or writes it outside local dev
  # yet — so there's nothing to backfill.
  def change do
    alter table(:career_catalyst_permissions) do
      add :history, :jsonb, null: false, default: fragment("'[]'::jsonb")
      add :updated_by, :text

      add :updated_at, :utc_datetime_usec,
        null: false,
        default: fragment("timezone('UTC', now())")
    end

    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_updated_by_check,
             check: """
             updated_by IS NULL OR
               (updated_by ~ '[^[:space:]]' AND updated_by = lower(updated_by) AND updated_by = btrim(updated_by))
             """
           )

    create constraint(:career_catalyst_permissions, :career_catalyst_permissions_history_is_array,
             check: "jsonb_typeof(history) = 'array'"
           )
  end
end
