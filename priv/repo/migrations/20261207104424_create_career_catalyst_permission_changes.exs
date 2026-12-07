defmodule Dbservice.Repo.Migrations.CreateCareerCatalystPermissionChanges do
  use Ecto.Migration

  # Durable history of every grant/revoke against career_catalyst_permissions (#895) — that table only keeps
  # current state (a re-grant clears revoked_at in place), so on its own it can't answer "who let this person in,
  # and when." Raised in review of the architecture plan; Pritam asked for it up front rather than deferred.
  #
  # Append-only by trigger, not just convention (mirrors lms_visit_concern_events,
  # 20261028120000_create_lms_visit_concerns.exs): one row per action, never edited or removed.
  def change do
    create table(:career_catalyst_permission_changes) do
      add :email, :text, null: false
      add :action, :text, null: false
      add :role, :text
      add :actor, :text, null: false

      timestamps(
        type: :utc_datetime_usec,
        default: fragment("now()"),
        null: false,
        updated_at: false
      )
    end

    create index(:career_catalyst_permission_changes, [:email, :inserted_at])

    create constraint(
             :career_catalyst_permission_changes,
             :career_catalyst_permission_changes_action_values,
             check: "action IN ('grant', 'revoke')"
           )

    # role is recorded for a grant (what they were given), left null for a revoke — the action alone says access
    # ended; the row in career_catalyst_permissions still has the role they're being revoked from if that's ever
    # needed.
    # Spelled out with an explicit IS NOT NULL, not just `role IN (...)`: SQL's `NULL IN (...)` is NULL rather
    # than false, and a NULL check result passes — which would otherwise let a grant through with no role
    # recorded at all.
    create constraint(
             :career_catalyst_permission_changes,
             :career_catalyst_permission_changes_role_values,
             check: """
             (action = 'grant' AND role IS NOT NULL AND role IN ('admin', 'viewer')) OR
             (action = 'revoke' AND role IS NULL)
             """
           )

    create constraint(
             :career_catalyst_permission_changes,
             :career_catalyst_permission_changes_email_check,
             check: "email ~ '[^[:space:]]' AND email = lower(email) AND email = btrim(email)"
           )

    create constraint(
             :career_catalyst_permission_changes,
             :career_catalyst_permission_changes_actor_check,
             check: "actor ~ '[^[:space:]]' AND actor = lower(actor) AND actor = btrim(actor)"
           )

    execute(
      """
      CREATE FUNCTION career_catalyst_protect_permission_changes()
      RETURNS trigger
      LANGUAGE plpgsql
      AS $$
      BEGIN
        RAISE EXCEPTION 'Career Catalyst permission changes are append-only'
          USING ERRCODE = '23514';
      END;
      $$;
      """,
      "DROP FUNCTION career_catalyst_protect_permission_changes()"
    )

    execute(
      """
      CREATE TRIGGER career_catalyst_permission_changes_append_only
      BEFORE UPDATE OR DELETE ON career_catalyst_permission_changes
      FOR EACH ROW EXECUTE FUNCTION career_catalyst_protect_permission_changes()
      """,
      "DROP TRIGGER career_catalyst_permission_changes_append_only ON career_catalyst_permission_changes"
    )
  end
end
