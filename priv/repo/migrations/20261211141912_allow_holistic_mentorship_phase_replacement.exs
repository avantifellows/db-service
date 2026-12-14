defmodule Dbservice.Repo.Migrations.AllowHolisticMentorshipPhaseReplacement do
  use Ecto.Migration

  @original_phase_state_check "state IN ('locked', 'open')"
  @updated_phase_state_check "state IN ('locked', 'open', 'replacement_draft', 'archived')"

  @original_transition_states_check """
  from_state IN ('locked', 'open') AND to_state IN ('locked', 'open') AND from_state <> to_state
  """
  @updated_transition_states_check """
  (from_state, to_state) IN (
    ('locked', 'open'),
    ('open', 'locked'),
    ('open', 'archived'),
    ('replacement_draft', 'open'),
    ('open', 'replacement_draft'),
    ('archived', 'open')
  )
  """

  def up do
    replace_state_checks(@updated_phase_state_check, @updated_transition_states_check)

    alter table(:holistic_mentorship_phases) do
      add :replaces_phase_id, references(:holistic_mentorship_phases, on_delete: :nothing)
    end

    create unique_index(:holistic_mentorship_phases, [:replaces_phase_id],
             where: "replaces_phase_id IS NOT NULL",
             name: :hm_phases_replaces_phase_unique
           )

    create constraint(:holistic_mentorship_phases, :hm_phases_replacement_draft_link_check,
             check: "state <> 'replacement_draft' OR replaces_phase_id IS NOT NULL"
           )

    create constraint(:holistic_mentorship_phases, :hm_phases_locked_not_replacement_check,
             check: "state <> 'locked' OR replaces_phase_id IS NULL"
           )

    create constraint(:holistic_mentorship_phases, :hm_phases_not_self_replacement_check,
             check: "replaces_phase_id IS NULL OR replaces_phase_id <> id"
           )

    execute("""
    CREATE FUNCTION holistic_mentorship_validate_phase_replacement_scope()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    BEGIN
      IF NEW.replaces_phase_id IS NOT NULL AND NEW.replaces_phase_id IS DISTINCT FROM NEW.id THEN
        IF NOT EXISTS (
          SELECT 1
          FROM holistic_mentorship_phases AS replaced
          WHERE replaced.id = NEW.replaces_phase_id
            AND replaced.phase_plan_id = NEW.phase_plan_id
            AND replaced.grade_id = NEW.grade_id
          FOR SHARE
        ) THEN
          RAISE EXCEPTION 'Replacement Holistic Mentorship Phase must belong to the same Phase Plan and Grade'
            USING ERRCODE = '23514', CONSTRAINT = 'hm_phases_replacement_scope_check';
        END IF;
      END IF;

      IF TG_OP = 'UPDATE'
        AND (
          NEW.phase_plan_id IS DISTINCT FROM OLD.phase_plan_id
          OR NEW.grade_id IS DISTINCT FROM OLD.grade_id
        )
      THEN
        IF EXISTS (
          SELECT 1
          FROM holistic_mentorship_phases AS replacement
          WHERE replacement.replaces_phase_id = NEW.id
            AND (
              replacement.phase_plan_id IS DISTINCT FROM NEW.phase_plan_id
              OR replacement.grade_id IS DISTINCT FROM NEW.grade_id
            )
        ) THEN
          RAISE EXCEPTION 'Holistic Mentorship Phase Plan and Grade must match its replacement Phase'
            USING ERRCODE = '23514', CONSTRAINT = 'hm_phases_replacement_scope_check';
        END IF;
      END IF;

      RETURN NEW;
    END;
    $$;
    """)

    execute("""
    CREATE TRIGGER hm_phases_replacement_scope_check
    BEFORE INSERT OR UPDATE OF replaces_phase_id, phase_plan_id, grade_id ON holistic_mentorship_phases
    FOR EACH ROW EXECUTE FUNCTION holistic_mentorship_validate_phase_replacement_scope()
    """)
  end

  # PostgreSQL rejects rollback once Phases or transitions use the replacement
  # states. Keep Holistic Mentorship data intact; never run a down migration
  # against populated Holistic tables.
  def down do
    execute("DROP TRIGGER hm_phases_replacement_scope_check ON holistic_mentorship_phases")
    execute("DROP FUNCTION holistic_mentorship_validate_phase_replacement_scope()")

    drop constraint(:holistic_mentorship_phases, :hm_phases_not_self_replacement_check)
    drop constraint(:holistic_mentorship_phases, :hm_phases_locked_not_replacement_check)
    drop constraint(:holistic_mentorship_phases, :hm_phases_replacement_draft_link_check)

    drop index(:holistic_mentorship_phases, [:replaces_phase_id],
           name: :hm_phases_replaces_phase_unique
         )

    alter table(:holistic_mentorship_phases) do
      remove :replaces_phase_id
    end

    replace_state_checks(@original_phase_state_check, @original_transition_states_check)
  end

  defp replace_state_checks(phase_state_check, transition_states_check) do
    drop constraint(:holistic_mentorship_phases, :hm_phases_state_check)

    create constraint(:holistic_mentorship_phases, :hm_phases_state_check,
             check: phase_state_check
           )

    drop constraint(
           :holistic_mentorship_phase_state_transitions,
           :hm_phase_state_transitions_states_check
         )

    create constraint(
             :holistic_mentorship_phase_state_transitions,
             :hm_phase_state_transitions_states_check,
             check: transition_states_check
           )
  end
end
