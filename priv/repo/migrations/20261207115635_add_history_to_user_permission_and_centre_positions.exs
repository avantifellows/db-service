defmodule Dbservice.Repo.Migrations.AddHistoryToUserPermissionAndCentrePositions do
  use Ecto.Migration

  # Change history for LMS staff, written by af_lms (it writes both tables directly;
  # there is no context/schema for them here). Same shape Career Catalyst settled on
  # (#900): an append-only jsonb `history` array on the row plus `updated_by`, rather
  # than a separate change table. Each af_lms write appends its entry in the same
  # UPDATE (`history = history || $n::jsonb`), so a change and its record can't drift.
  #
  # user_permission — who granted, edited or revoked LMS access. Entry:
  #   {at, by, source, action, changes, reason?}; `changes` holds only the fields that changed,
  #   with their new values. Starts empty: there is no record of past grants to backfill.
  #
  # centre_positions — who sat in which seat, from when (payroll splits salary across
  # centres by date). Entry:
  #   {at, by, source, action, user_id, role, hr_code, effective_on, reason?}
  #   action: assigned | vacated | role_changed | deleted
  #   effective_on: the date it actually happened (YYYY-MM-DD), which payroll needs;
  #     `at` is only when it was recorded.
  #   source: lms_ui today; org_sync once the org tool (HR's record) feeds seats.
  # Backfill: one `assigned` entry per currently filled live seat, with effective_on
  # null (the start date was never recorded) and reason "backfill", so every current
  # occupant has an open interval to close when they next move.
  def up do
    # Both ALTERs take an ACCESS EXCLUSIVE lock. Bounded so that, if a long or
    # idle transaction holds either table, the deploy fails fast instead of
    # queueing every LMS read behind it.
    execute("SET LOCAL lock_timeout = '5s'")

    alter table(:user_permission) do
      add :updated_by, :text
      add :history, :jsonb, null: false, default: fragment("'[]'::jsonb")
    end

    alter table(:centre_positions) do
      add :updated_by, :text
      add :history, :jsonb, null: false, default: fragment("'[]'::jsonb")
    end

    create constraint(:user_permission, :user_permission_history_is_array,
             check: "jsonb_typeof(history) = 'array'"
           )

    create constraint(:centre_positions, :centre_positions_history_is_array,
             check: "jsonb_typeof(history) = 'array'"
           )

    execute("""
    UPDATE centre_positions
    SET history = jsonb_build_array(jsonb_build_object(
      'at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
      'by', 'system',
      'source', 'backfill',
      'action', 'assigned',
      'user_id', user_id,
      'role', role,
      'hr_code', hr_code,
      'effective_on', NULL,
      'reason', 'backfill'
    ))
    WHERE user_id IS NOT NULL AND deleted_at IS NULL
    """)
  end

  def down do
    drop constraint(:centre_positions, :centre_positions_history_is_array)
    drop constraint(:user_permission, :user_permission_history_is_array)

    alter table(:centre_positions) do
      remove :history
      remove :updated_by
    end

    alter table(:user_permission) do
      remove :history
      remove :updated_by
    end
  end
end
