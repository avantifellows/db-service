defmodule Dbservice.G10Boards.G10Board do
  @moduledoc false

  use Ecto.Schema

  schema "g10_boards" do
    field(:code, :string)
    field(:name, :string)
    field(:board_group, :string)
    field(:sort_order, :integer)
    field(:is_active, :boolean, default: true)
    field(:search_aliases, {:array, :string}, default: [])

    timestamps()
  end
end
