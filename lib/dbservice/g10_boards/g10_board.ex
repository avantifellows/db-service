defmodule Dbservice.G10Boards.G10Board do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  @valid_board_groups ["National", "State", "Open schooling"]

  schema "g10_boards" do
    field(:code, :string)
    field(:name, :string)
    field(:board_group, :string)
    field(:sort_order, :integer)
    field(:is_active, :boolean, default: true)
    field(:search_aliases, {:array, :string}, default: [])

    timestamps()
  end

  def valid_board_groups, do: @valid_board_groups

  @doc false
  def changeset(g10_board, attrs) do
    g10_board
    |> cast(attrs, [:code, :name, :board_group, :sort_order, :is_active, :search_aliases])
    |> validate_required([:code, :name, :board_group, :sort_order, :is_active, :search_aliases])
    |> validate_inclusion(:board_group, @valid_board_groups)
    |> unique_constraint(:code, name: :g10_boards_code_unique)
    |> check_constraint(:board_group, name: :g10_boards_board_group_check)
  end
end
