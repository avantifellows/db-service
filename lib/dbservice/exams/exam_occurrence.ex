defmodule Dbservice.Exams.ExamOccurrence do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  # Matches the index in the migration that created it: one occurrence per
  # exam, year and session, with a missing session counted as session 0.
  @unique_index :exam_occurrence_exam_id_year_session_unique_index

  schema "exam_occurrence" do
    field :year, :integer
    field :exam_session, :integer
    field :registration_start_date, :date
    field :registration_end_date, :date
    field :session_date, :string

    belongs_to :exam, Dbservice.Exams.Exam
    has_many :cutoffs, Dbservice.Cutoffs.Cutoff

    timestamps()
  end

  @doc false
  def changeset(exam_occurrence, attrs) do
    exam_occurrence
    |> cast(attrs, [
      :exam_id,
      :year,
      :exam_session,
      :registration_start_date,
      :registration_end_date,
      :session_date
    ])
    |> validate_required([:exam_id, :year])
    |> validate_registration_window()
    |> foreign_key_constraint(:exam_id)
    |> unique_constraint([:exam_id, :year, :exam_session],
      name: @unique_index,
      message: "already has an occurrence for this year and session"
    )
  end

  # Registration may open and close on the same day, but cannot close before
  # it opens. Either date may be missing while the dates are not announced.
  defp validate_registration_window(changeset) do
    opens = get_field(changeset, :registration_start_date)
    closes = get_field(changeset, :registration_end_date)

    if opens && closes && Date.compare(closes, opens) == :lt do
      add_error(
        changeset,
        :registration_end_date,
        "cannot be earlier than registration_start_date"
      )
    else
      changeset
    end
  end
end
