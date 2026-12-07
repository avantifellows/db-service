defmodule Dbservice.Repo.Migrations.AddUserIdToAlumni do
  use Ecto.Migration

  # alumni.user_id is always the user of alumni.student_id: dbservice sets it from
  # the student on every write, it is never taken from a caller.
  def up do
    alter table(:alumni) do
      add :user_id, references(:user, on_delete: :nothing)
    end

    execute """
    UPDATE alumni a
    SET user_id = s.user_id
    FROM student s
    WHERE s.id = a.student_id
    """

    create unique_index(:alumni, [:user_id])
  end

  def down do
    drop index(:alumni, [:user_id])

    alter table(:alumni) do
      remove :user_id
    end
  end
end
