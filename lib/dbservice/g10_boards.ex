defmodule Dbservice.G10Boards do
  @moduledoc """
  The G10Boards context for Grade 10 education boards.
  """

  import Ecto.Query, warn: false

  alias Dbservice.G10Boards.G10Board
  alias Dbservice.Repo

  @doc """
  Returns active Grade 10 boards ordered by `sort_order`.
  """
  def list_active_g10_boards do
    from(b in G10Board,
      where: b.is_active == true,
      order_by: [asc: b.sort_order, asc: b.id]
    )
    |> Repo.all()
  end

  @doc """
  Returns whether `code` matches an active Grade 10 board code.
  """
  def active_code?(code) when is_binary(code) do
    from(b in G10Board,
      where: b.code == ^code and b.is_active == true
    )
    |> Repo.exists?()
  end

  def active_code?(_code), do: false
end
