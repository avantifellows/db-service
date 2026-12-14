defmodule Dbservice.G10BoardsTest do
  use Dbservice.DataCase, async: false

  alias Dbservice.G10Boards
  alias Dbservice.G10Boards.G10Board
  alias Dbservice.Repo

  describe "g10_boards table and seed data" do
    test "has all 43 seeded boards in order with unique codes and expected entries" do
      boards = G10Boards.list_g10_boards()
      assert length(boards) == 43

      codes = Enum.map(boards, & &1.code)
      assert length(Enum.uniq(codes)) == 43
      assert Enum.map(boards, & &1.sort_order) == Enum.to_list(1..43)
      assert Enum.all?(boards, & &1.is_active)

      cbse = G10Boards.get_g10_board_by_code("CBSE")
      assert cbse.name == "Central Board of Secondary Education"
      assert cbse.board_group == "National"
      assert cbse.sort_order == 1
      assert cbse.search_aliases == []

      cisce = G10Boards.get_g10_board_by_code("CISCE")
      assert cisce.board_group == "National"
      assert cisce.search_aliases == ["ICSE"]

      pseb = G10Boards.get_g10_board_by_code("PSEB")
      assert pseb.name == "Punjab School Education Board"
      assert pseb.board_group == "State"

      bse_odisha = G10Boards.get_g10_board_by_code("BSE Odisha")
      assert bse_odisha.name == "Board of Secondary Education, Odisha"
      assert bse_odisha.board_group == "State"

      punjab_open = G10Boards.get_g10_board_by_code("Punjab Open School")
      assert punjab_open.name == "Punjab Open School"
      assert punjab_open.board_group == "Open schooling"
    end

    test "enforces unique code and valid board_group" do
      assert {:error, changeset} =
               G10Boards.create_g10_board(%{
                 code: "CBSE",
                 name: "Duplicate CBSE",
                 board_group: "National",
                 sort_order: 99
               })

      assert "has already been taken" in errors_on(changeset).code

      assert {:error, changeset} =
               G10Boards.create_g10_board(%{
                 code: "TEST_INVALID_GROUP",
                 name: "Invalid Group Board",
                 board_group: "International",
                 sort_order: 99
               })

      assert "is invalid" in errors_on(changeset).board_group
    end

    test "active_code?/1 and list_active_g10_boards/0 respect is_active and exclude aliases" do
      assert G10Boards.active_code?("CBSE")
      assert G10Boards.active_code?("PSEB")
      assert G10Boards.active_code?("BSE Odisha")
      assert G10Boards.active_code?("Punjab Open School")
      refute G10Boards.active_code?("ICSE")
      refute G10Boards.active_code?("Others")
      refute G10Boards.active_code?(nil)

      pseb = G10Boards.get_g10_board_by_code("PSEB")
      {:ok, %G10Board{is_active: false}} = G10Boards.update_g10_board(pseb, %{is_active: false})

      refute G10Boards.active_code?("PSEB")
      assert length(G10Boards.list_active_g10_boards()) == 42
    end

    test "re-inserting an existing code with ON CONFLICT DO NOTHING is a no-op" do
      Repo.query!(
        """
        INSERT INTO g10_boards
          (code, name, board_group, sort_order, is_active, search_aliases, inserted_at, updated_at)
        VALUES ($1, $2, $3, $4, true, $5, NOW(), NOW())
        ON CONFLICT (code) DO NOTHING
        """,
        ["CBSE", "Central Board of Secondary Education", "National", 1, []]
      )

      assert length(G10Boards.list_g10_boards()) == 43
    end
  end
end
