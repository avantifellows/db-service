defmodule Dbservice.Repo.Migrations.MoveTestInstructionsIntoLangVersions do
  @moduledoc """
  Issue #698: test instructions move from the flat `type_params.instructions`
  string into `type_params.instruction_lang_versions`, an array of
  `{lang_code, instructions}` entries (same idea as `lang_versions` on
  problems). nex-gen-cms#176 already reads and writes the array natively; this
  brings the older rows in line. The value is moved, not copied: the top-level
  `instructions` key is removed.

  Every case is decided so that what the CMS shows doesn't change. Its
  `ResolveInstructions` takes a language's entry from the array and only falls
  back to the flat key for English when the array has no `en` entry:

    * no array yet → array becomes `[{"lang_code": "en", "instructions": <value>}]`
    * array already there with an `en` entry → the flat key is stale (the CMS
      already ignores it), so it is just dropped. Native entries are never
      overwritten.
    * array already there but no `en` entry → the flat value becomes the `en`
      entry, put in front of the existing ones. Nothing is lost.
    * flat value is JSON null or "" → the key is just dropped, no empty `en`
      entry is made. An empty `en` entry would count as "this test has its own
      instructions" in the CMS and hide the test rule's default ones.
    * `instruction_lang_versions` present but not an array (or null) → row left
      alone entirely, it needs a look by hand. None exist today.

  On the prod copy (2026-12-07): 365 tests, 113 with a flat `instructions`
  (all non-empty strings), 31 with the array already, 0 with both. Only
  `type = 'test'` rows are touched. Re-running is a no-op since the flat key
  is gone after the first run.
  """
  use Ecto.Migration

  def up do
    execute(migrate_sql())
  end

  # No inverse on purpose (see #698). Once nex-gen-cms#176 is live the array is
  # written natively and can hold several languages, so a generic down can't
  # tell a migrated row from a natively authored one and would risk throwing
  # away real regional-language content. If a rollback is ever needed, scope it
  # by hand to the rows and time window this migration touched.
  def down do
    raise Ecto.MigrationError,
      message:
        "MoveTestInstructionsIntoLangVersions is irreversible: instruction_lang_versions " <>
          "is also written natively by nex-gen-cms, so migrated rows can't be told apart " <>
          "from authored ones. Roll back by hand, scoped to the rows this touched (#698)."
  end

  def migrate_sql do
    """
    UPDATE resource r
    SET type_params =
      CASE
        WHEN s.legacy_empty OR s.has_en THEN r.type_params - 'instructions'
        ELSE (r.type_params - 'instructions')
             || jsonb_build_object(
                  'instruction_lang_versions',
                  jsonb_build_array(
                    jsonb_build_object('lang_code', 'en', 'instructions', s.legacy)
                  ) || s.existing
                )
      END
    FROM (
      SELECT
        id,
        type_params->'instructions' AS legacy,
        jsonb_typeof(type_params->'instructions') = 'null'
          OR type_params->'instructions' = '""'::jsonb AS legacy_empty,
        COALESCE(
          CASE WHEN jsonb_typeof(type_params->'instruction_lang_versions') = 'array'
               THEN type_params->'instruction_lang_versions' END,
          '[]'::jsonb
        ) AS existing,
        CASE WHEN jsonb_typeof(type_params->'instruction_lang_versions') = 'array'
             THEN EXISTS (
               SELECT 1
               FROM jsonb_array_elements(type_params->'instruction_lang_versions') v
               WHERE v->>'lang_code' = 'en'
             )
             ELSE false
        END AS has_en
      FROM resource
      WHERE type = 'test'
        AND type_params ? 'instructions'
        AND (
          NOT type_params ? 'instruction_lang_versions'
          OR jsonb_typeof(type_params->'instruction_lang_versions') = 'array'
        )
    ) s
    WHERE r.id = s.id
    """
  end
end
