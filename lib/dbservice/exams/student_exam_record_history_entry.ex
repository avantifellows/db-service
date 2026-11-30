defmodule Dbservice.Exams.StudentExamRecordHistoryEntry do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  @actions ~w(
    created
    updated
    deleted
    document_added
    document_replaced
    document_retired
    document_removed
  )

  schema "student_exam_record_history" do
    field :student_exam_record_id, :integer
    field :student_id, :integer
    field :action, :string
    field :source, :string
    field :actor_email, :string
    field :changes, :map, default: %{}
    field :document_id, :integer

    timestamps(updated_at: false)
  end

  def actions, do: @actions

  @doc false
  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [
      :student_exam_record_id,
      :student_id,
      :action,
      :source,
      :actor_email,
      :changes,
      :document_id
    ])
    |> validate_required([:student_exam_record_id, :student_id, :action, :changes])
    |> validate_inclusion(:action, @actions)
    |> check_constraint(:action, name: :student_exam_record_history_action_check)
  end
end
