defmodule Autogenesis.GameEngine do
  @moduledoc """
  SERVER-AUTHORITATIVE turn-based game rules (events pivot, Phase 3).

  The renderer's shared-board mode for TicTacToe / ConnectFour predates this
  module: the CLIENT applied the rules and pushed the whole board map through
  the open `update_input` path. That shape had three problems the pivot can't
  carry: rules on the client are advisory (any member could push an arbitrary
  board — turn order and win detection were honor-system), the external tier
  can't use `update_input` at all (so guests — the events audience — couldn't
  play a bound game), and a whole-map write can't be reasoned about by the
  write gates. Moves now dispatch as a dedicated channel event
  (`game_move` in BuildChannel) into THIS pure module: seat claims, turn
  order, legality, and win detection are decided here, and the client merely
  renders the broadcast state.

  BOARD SHAPE — identical to the renderer's `_twoSeatGame` normalization, so
  the two ends can never disagree about the wire format:

      %{"cells" => [.. "X"/"O"/"" ..], "turn" => "X"|"O",
        "winner" => nil | "X" | "O" | "draw",
        "x_id" => caller, "o_id" => caller, "moves" => n, "nonce" => s}

  SEAT RULES (mirroring the client's `canAct`, which stays as UX): the first
  mover claims X; the second DISTINCT caller claims O (the X player can never
  hold both seats); once both seats are claimed, only the seat whose turn it
  is may move. A reset needs a claimed seat (or a fully unclaimed board) and
  releases both seats — a rematch re-claims, which also lets two new people
  take over the board.

  Every field tolerates null/junk on input (an old client or a template seed
  may have written anything); the output always carries the full shape.
  """

  @games ~w(tictactoe connect_four)

  def games, do: @games

  @doc "Cell count for a game's board."
  def cells("tictactoe"), do: 9
  def cells("connect_four"), do: 42

  @doc """
  Apply a move for `caller` to a (possibly junk) stored board.

    * `%{"type" => "move", "index" => i}` — tictactoe cell 0..8
    * `%{"type" => "move", "col" => c}`   — connect_four column 0..6
    * `%{"type" => "reset"}`              — rematch (seats released)

  Returns `{:ok, board_map}` or `{:error, reason}` with reason in
  `:finished | :not_your_turn | :occupied | :bad_move | :cannot_reset`.
  """
  def apply_move(game, raw, move, caller) when game in @games do
    board = normalize(raw, cells(game))
    caller = to_string(caller)

    case move do
      %{"type" => "reset"} -> reset(board, caller, cells(game))
      %{"type" => "move"} = m -> do_move(game, board, m, caller)
      _ -> {:error, :bad_move}
    end
  end

  def apply_move(_game, _raw, _move, _caller), do: {:error, :bad_move}

  # ---- normalization (mirror of the Dart _twoSeatGame) ----------------

  @doc false
  def normalize(raw, count) do
    m = if is_map(raw), do: raw, else: %{}

    cells =
      case Map.get(m, "cells") do
        l when is_list(l) and length(l) == count -> Enum.map(l, &to_string/1)
        _ -> List.duplicate("", count)
      end

    winner =
      case to_string(Map.get(m, "winner") || "") do
        w when w in ["X", "O", "draw"] -> w
        _ -> ""
      end

    %{
      "cells" => cells,
      "turn" => if(to_string(Map.get(m, "turn") || "X") == "O", do: "O", else: "X"),
      "winner" => winner,
      "x_id" => to_string(Map.get(m, "x_id") || ""),
      "o_id" => to_string(Map.get(m, "o_id") || ""),
      "moves" => Enum.count(cells, &(&1 != "")),
      "nonce" => to_string(Map.get(m, "nonce") || "")
    }
  end

  # ---- moves ----------------------------------------------------------

  defp do_move(_game, %{"winner" => w}, _m, _caller) when w != "", do: {:error, :finished}

  defp do_move(game, board, m, caller) do
    %{"turn" => turn, "x_id" => x_id, "o_id" => o_id} = board

    eligible? =
      case turn do
        "X" -> x_id == "" or caller == x_id
        "O" -> if o_id == "", do: caller != x_id, else: caller == o_id
      end

    with true <- caller != "" and eligible?,
         {:ok, index} <- target_index(game, board["cells"], m) do
      cells = List.replace_at(board["cells"], index, turn)
      winner = decide_winner(game, cells)

      {x_id, o_id} =
        case turn do
          "X" -> {if(x_id == "", do: caller, else: x_id), o_id}
          "O" -> {x_id, if(o_id == "", do: caller, else: o_id)}
        end

      {:ok,
       %{
         "cells" => cells,
         "turn" => if(turn == "X", do: "O", else: "X"),
         "winner" => if(winner == "", do: nil, else: winner),
         "x_id" => x_id,
         "o_id" => o_id,
         "moves" => Enum.count(cells, &(&1 != "")),
         "nonce" => if(board["nonce"] == "", do: mint_nonce(), else: board["nonce"])
       }}
    else
      false -> {:error, :not_your_turn}
      {:error, _} = e -> e
    end
  end

  defp target_index("tictactoe", cells, %{"index" => i}) when is_integer(i) and i in 0..8 do
    if Enum.at(cells, i) == "", do: {:ok, i}, else: {:error, :occupied}
  end

  defp target_index("connect_four", cells, %{"col" => c}) when is_integer(c) and c in 0..6 do
    # Gravity: bottom-most empty cell of the column (6 rows x 7 cols).
    case Enum.find(5..0//-1, fn r -> Enum.at(cells, r * 7 + c) == "" end) do
      nil -> {:error, :occupied}
      r -> {:ok, r * 7 + c}
    end
  end

  defp target_index(_game, _cells, _m), do: {:error, :bad_move}

  # ---- reset ----------------------------------------------------------

  defp reset(board, caller, count) do
    %{"x_id" => x_id, "o_id" => o_id} = board
    my_seat? = caller != "" and (caller == x_id or caller == o_id)
    unclaimed? = x_id == "" and o_id == ""

    if my_seat? or unclaimed? do
      {:ok,
       %{
         "cells" => List.duplicate("", count),
         "turn" => "X",
         "winner" => nil,
         "x_id" => "",
         "o_id" => "",
         "moves" => 0,
         "nonce" => mint_nonce()
       }}
    else
      {:error, :cannot_reset}
    end
  end

  defp mint_nonce do
    "#{System.system_time(:microsecond)}-#{:rand.uniform(1_048_576)}"
  end

  # ---- win detection --------------------------------------------------

  @ttt_lines [
    [0, 1, 2], [3, 4, 5], [6, 7, 8],
    [0, 3, 6], [1, 4, 7], [2, 5, 8],
    [0, 4, 8], [2, 4, 6]
  ]

  defp decide_winner("tictactoe", cells) do
    win =
      Enum.find_value(@ttt_lines, fn [a, b, c] ->
        v = Enum.at(cells, a)
        if v != "" and v == Enum.at(cells, b) and v == Enum.at(cells, c), do: v
      end)

    cond do
      win -> win
      Enum.all?(cells, &(&1 != "")) -> "draw"
      true -> ""
    end
  end

  defp decide_winner("connect_four", cells) do
    at = fn r, c -> Enum.at(cells, r * 7 + c) end

    windows =
      for r <- 0..5, c <- 0..6, {dr, dc} <- [{0, 1}, {1, 0}, {1, 1}, {1, -1}],
          r + 3 * dr in 0..5,
          c + 3 * dc in 0..6 do
        for k <- 0..3, do: at.(r + k * dr, c + k * dc)
      end

    win =
      Enum.find_value(windows, fn [a, b, c, d] ->
        if a != "" and a == b and b == c and c == d, do: a
      end)

    cond do
      win -> win
      Enum.all?(cells, &(&1 != "")) -> "draw"
      true -> ""
    end
  end
end
