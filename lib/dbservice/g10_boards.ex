defmodule Dbservice.G10Boards do
  @moduledoc """
  The G10Boards context for Grade 10 education boards.
  """

  import Ecto.Query, warn: false

  alias Dbservice.G10Boards.G10Board
  alias Dbservice.Repo

  @doc """
  Returns all Grade 10 boards ordered by `sort_order`.
  """
  def list_g10_boards do
    from(b in G10Board, order_by: [asc: b.sort_order, asc: b.id])
    |> Repo.all()
  end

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

  @doc """
  Gets a single Grade 10 board by id.
  """
  def get_g10_board(id), do: Repo.get(G10Board, id)

  @doc """
  Gets a single Grade 10 board by code.
  """
  def get_g10_board_by_code(code) when is_binary(code) do
    Repo.get_by(G10Board, code: code)
  end

  def get_g10_board_by_code(_code), do: nil

  @doc """
  Creates a Grade 10 board.
  """
  def create_g10_board(attrs \\ %{}) do
    %G10Board{}
    |> G10Board.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a Grade 10 board.
  """
  def update_g10_board(%G10Board{} = g10_board, attrs) do
    g10_board
    |> G10Board.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a Grade 10 board.
  """
  def delete_g10_board(%G10Board{} = g10_board) do
    Repo.delete(g10_board)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking Grade 10 board changes.
  """
  def change_g10_board(%G10Board{} = g10_board, attrs \\ %{}) do
    G10Board.changeset(g10_board, attrs)
  end
end
