defmodule Dbservice.Repo.Migrations.CreateG10Boards do
  use Ecto.Migration

  @boards [
    {"National", "Central Board of Secondary Education", "CBSE", []},
    {"National", "Council for the Indian School Certificate Examinations", "CISCE", ["ICSE"]},
    {"State", "Assam State School Education Board", "ASSEB", ["SEBA"]},
    {"State", "Bihar School Examination Board", "BSEB", []},
    {"State", "Board of High School and Intermediate Education, Uttar Pradesh", "UPMSP", []},
    {"State", "Board of School Education Haryana", "BSEH", ["HBSE"]},
    {"State", "Board of Secondary Education, Andhra Pradesh", "BSEAP", []},
    {"State", "Board of Secondary Education, Madhya Pradesh", "MPBSE", []},
    {"State", "Board of Secondary Education, Manipur", "BOSEM", []},
    {"State", "Board of Secondary Education, Odisha", "BSE Odisha", []},
    {"State", "Board of Secondary Education, Rajasthan", "RBSE", ["BSER"]},
    {"State", "Board of Secondary Education, Telangana", "BSE Telangana", []},
    {"State", "Chhattisgarh Board of Secondary Education", "CGBSE", []},
    {"State", "Delhi Board of School Education", "DBSE", []},
    {"State", "Goa Board of Secondary and Higher Secondary Education", "GBSHSE", []},
    {"State", "Gujarat Secondary and Higher Secondary Education Board", "GSEB", ["GSHSEB"]},
    {"State", "H.P. Board of School Education", "HPBOSE", []},
    {"State", "J&K Board of School Education", "JKBOSE", []},
    {"State", "Jharkhand Academic Council", "JAC", []},
    {"State", "Karnataka School Examination and Assessment Board", "KSEAB", ["KSEEB"]},
    {"State", "Kerala Board of Public Examination", "KBPE", []},
    {"State", "Maharashtra State Board of Secondary and Higher Secondary Education", "MSBSHSE",
     []},
    {"State", "Meghalaya Board of School Education", "MBOSE", []},
    {"State", "Mizoram Board of School Education", "MBSE", []},
    {"State", "Nagaland Board of School Education", "NBSE", []},
    {"State", "Punjab School Education Board", "PSEB", []},
    {"State", "State Board of School Examinations (Secondary), Tamil Nadu", "DGE TN", []},
    {"State", "Tripura Board of Secondary Education", "TBSE", []},
    {"State", "Uttarakhand Board of School Education", "UBSE", []},
    {"State", "West Bengal Board of Secondary Education", "WBBSE", []},
    {"Open schooling", "A.P. Open School Society", "APOSS", []},
    {"Open schooling", "Bihar Board of Open Schooling & Examination", "BBOSE", []},
    {"Open schooling", "Board of Open Schooling & Skill Education", "BOSSE", []},
    {"Open schooling", "Chhattisgarh State Open School", "CGSOS", []},
    {"Open schooling", "Gujarat State Open School", "GSOS", []},
    {"Open schooling", "Haryana Open School", "HOS", []},
    {"Open schooling", "Himachal Pradesh State Open School", "HPSOS", []},
    {"Open schooling", "M.P. State Open School Education Board", "MPSOS", []},
    {"Open schooling", "National Institute of Open Schooling", "NIOS", []},
    {"Open schooling", "Punjab Open School", "Punjab Open School", []},
    {"Open schooling", "Rajasthan State Open School", "RSOS", []},
    {"Open schooling", "Telangana Open School Society", "TOSS", []},
    {"Open schooling", "The West Bengal Council of Rabindra Open Schooling", "WBCROS", []}
  ]

  def up do
    create_if_not_exists table(:g10_boards) do
      add :code, :string, null: false
      add :name, :string, null: false
      add :board_group, :string, null: false
      add :sort_order, :integer, null: false
      add :is_active, :boolean, default: true, null: false
      add :search_aliases, {:array, :string}, default: [], null: false

      timestamps(default: fragment("now()"), null: false)
    end

    create_if_not_exists unique_index(:g10_boards, [:code], name: :g10_boards_code_unique)

    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'g10_boards_board_group_check'
      ) THEN
        ALTER TABLE g10_boards
          ADD CONSTRAINT g10_boards_board_group_check
          CHECK (board_group IN ('National', 'State', 'Open schooling'));
      END IF;
    END $$;
    """)

    flush()

    @boards
    |> Enum.with_index(1)
    |> Enum.each(fn {{board_group, name, code, search_aliases}, sort_order} ->
      repo().query!(
        """
        INSERT INTO g10_boards
          (code, name, board_group, sort_order, is_active, search_aliases, inserted_at, updated_at)
        VALUES ($1, $2, $3, $4, true, $5, NOW(), NOW())
        ON CONFLICT (code) DO NOTHING
        """,
        [code, name, board_group, sort_order, search_aliases]
      )
    end)
  end

  def down do
    drop_if_exists table(:g10_boards)
  end
end
