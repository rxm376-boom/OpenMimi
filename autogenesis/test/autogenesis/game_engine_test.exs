defmodule Autogenesis.GameEngineTest do
  @moduledoc """
  Server-authoritative game rules (events pivot, Phase 3): seats, turns,
  legality, wins, and rematch semantics — mirroring the renderer's shared
  two-seat contract exactly.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.GameEngine, as: E

  defp move(i), do: %{"type" => "move", "index" => i}
  defp drop(c), do: %{"type" => "move", "col" => c}

  defp play!(game, board, m, caller) do
    {:ok, b} = E.apply_move(game, board, m, caller)
    b
  end

  # ---- tictactoe ------------------------------------------------------

  test "first mover claims X, second distinct caller claims O, turns alternate" do
    b = play!("tictactoe", nil, move(0), "alice")
    assert b["x_id"] == "alice"
    assert b["turn"] == "O"
    assert Enum.at(b["cells"], 0) == "X"

    b = play!("tictactoe", b, move(4), "bob")
    assert b["o_id"] == "bob"
    assert b["turn"] == "X"
    assert b["moves"] == 2
    assert is_binary(b["nonce"]) and b["nonce"] != ""
  end

  test "the X player can never claim the O seat (solo owner waits for an opponent)" do
    b = play!("tictactoe", nil, move(0), "alice")
    assert {:error, :not_your_turn} = E.apply_move("tictactoe", b, move(1), "alice")
  end

  test "out-of-turn and spectator moves are refused" do
    b = play!("tictactoe", nil, move(0), "alice")
    b = play!("tictactoe", b, move(1), "bob")
    # Bob again, but it's X's (alice's) turn:
    assert {:error, :not_your_turn} = E.apply_move("tictactoe", b, move(2), "bob")
    # A third caller with both seats taken:
    assert {:error, :not_your_turn} = E.apply_move("tictactoe", b, move(2), "carol")
  end

  test "occupied cells and junk indexes are refused" do
    b = play!("tictactoe", nil, move(0), "alice")
    assert {:error, :occupied} = E.apply_move("tictactoe", b, move(0), "bob")
    assert {:error, :bad_move} = E.apply_move("tictactoe", b, move(9), "bob")
    assert {:error, :bad_move} = E.apply_move("tictactoe", b, %{"type" => "move"}, "bob")
  end

  test "a win is detected, stamps the winner, and freezes the board" do
    # X: 0,1,2 wins; O interleaves 3,4.
    b = play!("tictactoe", nil, move(0), "a")
    b = play!("tictactoe", b, move(3), "b")
    b = play!("tictactoe", b, move(1), "a")
    b = play!("tictactoe", b, move(4), "b")
    b = play!("tictactoe", b, move(2), "a")
    assert b["winner"] == "X"
    assert {:error, :finished} = E.apply_move("tictactoe", b, move(5), "b")
  end

  test "a full board with no line is a draw" do
    # X O X / X O O / O X X — no three-in-a-row.
    cells = ~w(X O X X O O O X X)
    board = %{"cells" => List.replace_at(cells, 8, ""), "turn" => "X", "x_id" => "a", "o_id" => "b"}
    b = play!("tictactoe", board, move(8), "a")
    assert b["winner"] == "draw"
  end

  test "reset needs a claimed seat, releases both seats, and mints a fresh nonce" do
    b = play!("tictactoe", nil, move(0), "alice")
    old_nonce = b["nonce"]
    assert {:error, :cannot_reset} = E.apply_move("tictactoe", b, %{"type" => "reset"}, "carol")

    {:ok, fresh} = E.apply_move("tictactoe", b, %{"type" => "reset"}, "alice")
    assert fresh["x_id"] == "" and fresh["o_id"] == ""
    assert Enum.all?(fresh["cells"], &(&1 == ""))
    assert fresh["nonce"] != old_nonce
    # An untouched board is resettable by anyone (nothing to protect).
    assert {:ok, _} = E.apply_move("tictactoe", fresh, %{"type" => "reset"}, "carol")
  end

  test "junk stored boards normalize instead of crashing" do
    b = play!("tictactoe", %{"cells" => "garbage", "turn" => 42, "winner" => "Q"}, move(0), "a")
    assert Enum.at(b["cells"], 0) == "X"
    assert b["moves"] == 1
  end

  # ---- connect four ---------------------------------------------------

  test "connect four: discs fall to the bottom of the column" do
    b = play!("connect_four", nil, drop(3), "a")
    assert Enum.at(b["cells"], 5 * 7 + 3) == "X"
    b = play!("connect_four", b, drop(3), "b")
    assert Enum.at(b["cells"], 4 * 7 + 3) == "O"
  end

  test "connect four: a full column is refused" do
    b =
      Enum.reduce(1..6, {nil, ["a", "b"]}, fn _, {board, [p, q]} ->
        {play!("connect_four", board, drop(0), p), [q, p]}
      end)
      |> elem(0)

    {:error, :occupied} = E.apply_move("connect_four", b, drop(0), "a")
  end

  test "connect four: vertical and diagonal wins are detected" do
    # Vertical: X stacks column 0; O wanders.
    b = play!("connect_four", nil, drop(0), "a")
    b = play!("connect_four", b, drop(1), "b")
    b = play!("connect_four", b, drop(0), "a")
    b = play!("connect_four", b, drop(2), "b")
    b = play!("connect_four", b, drop(0), "a")
    b = play!("connect_four", b, drop(3), "b")
    b = play!("connect_four", b, drop(0), "a")
    assert b["winner"] == "X"

    # Diagonal ↗ for X at cols 0-3.
    d = play!("connect_four", nil, drop(0), "a")
    d = play!("connect_four", d, drop(1), "b")
    d = play!("connect_four", d, drop(1), "a")
    d = play!("connect_four", d, drop(2), "b")
    d = play!("connect_four", d, drop(2), "a")
    d = play!("connect_four", d, drop(3), "b")
    d = play!("connect_four", d, drop(2), "a")
    d = play!("connect_four", d, drop(3), "b")
    d = play!("connect_four", d, drop(3), "a")
    d = play!("connect_four", d, drop(6), "b")
    d = play!("connect_four", d, drop(3), "a")
    assert d["winner"] == "X"
  end

  test "unknown games are refused" do
    assert {:error, :bad_move} = E.apply_move("chess", nil, move(0), "a")
  end
end
