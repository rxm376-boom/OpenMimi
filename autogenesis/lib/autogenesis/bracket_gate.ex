defmodule Autogenesis.BracketGate do
  @moduledoc """
  WHO RECORDS A WINNER (TOURNAMENT-AND-MONEY-RULINGS §2, Oct 3 2026).

  Walk, Journey 33: at a bar's beer pong night anybody on the event could tap
  a winner in the bracket, and Mia crowned herself from her own device. A
  Bracket now says who records its results – `recorded_by`:

    * `"players"` (the default) – the two sides of that match, and the hosts.
      A side is known by the `user_id` its entry carries (the guest put
      themselves in the draw); a side the host typed in carries none, so a
      match between two typed-in teams is the hosts' to record.
    * `"anyone"` – everybody on the event (how every bracket worked before).
    * `"hosts"` – owner and co-hosts only.

  The renderer draws the tap only for those allowed; this is the server's
  half, because the page cannot be trusted to have hidden it. It finds every
  Bracket whose `advance_action` is the action being run, rebuilds the round
  pairings the renderer draws (`render_booking_nav.dart` `_bracket`: entry
  order, byes padding the field, a bye advancing only past a slot nobody can
  fill) and checks the caller against the match in the payload. A faithful
  port on purpose: a server that disagreed with the screen about who is
  playing would refuse the one tap it shows.
  """

  @modes ~w(anyone players hosts)

  @doc "The modes a Bracket's `recorded_by` takes."
  def modes, do: @modes

  @doc "The mode in force for a Bracket node."
  def mode(%{"recorded_by" => m}) when m in @modes, do: m
  def mode(_), do: "players"

  @doc """
  `:ok` | `{:error, {:bracket, mode}}`. `lists` is a function from a binding
  ("$state.entrants") to the list it names, so the caller decides where the
  rows come from; `host?` is the caller's standing on the event.
  """
  def check(ast, action_id, payload, caller, host?, lists) when is_binary(action_id) do
    ast
    |> brackets([])
    |> Enum.filter(&(&1["advance_action"] == action_id))
    |> Enum.reduce_while(:ok, fn node, :ok ->
      case allowed?(node, payload, caller, host?, lists) do
        true -> {:cont, :ok}
        false -> {:halt, {:error, {:bracket, mode(node)}}}
      end
    end)
  rescue
    _ -> :ok
  end

  def check(_ast, _action_id, _payload, _caller, _host?, _lists), do: :ok

  defp allowed?(node, payload, caller, host?, lists) do
    case mode(node) do
      "anyone" -> true
      "hosts" -> host? == true
      "players" -> host? == true or caller_in_match?(node, payload, caller, lists)
    end
  end

  defp caller_in_match?(node, %{"match_id" => match_id}, caller, lists) when is_binary(match_id) do
    caller = to_string(caller || "")
    caller != "" and caller in match_ids(node, match_id, lists)
  end

  defp caller_in_match?(_node, _payload, _caller, _lists), do: false

  @doc false
  # The identities of the two sides of `match_id` ("r2m0"), as the bracket
  # draws it now. Public for the tests.
  def match_ids(node, match_id, lists) do
    entries = entries(node, lists)
    names = Enum.map(entries, &elem(&1, 0))
    ids = Enum.reduce(entries, %{}, fn {name, id}, acc -> if id != "", do: Map.update(acc, name, [id], &[id | &1]), else: acc end)

    decided =
      node["results_source"]
      |> lists.()
      |> Enum.reduce(%{}, fn
        %{"match_id" => m, "winner" => w} = r, acc when is_binary(m) and is_binary(w) and m != "" and w != "" ->
          Map.update(acc, m, [r], &[r | &1])

        _, acc ->
          acc
      end)

    case pairing(names, decided, match_id) do
      {a, b} -> Map.get(ids, a, []) ++ Map.get(ids, b, [])
      _ -> []
    end
  end

  # {name, identity} per entry, in entry order – the renderer's reading of
  # `entrants` / `entrants_source` (a name, or a row's name / label). With
  # `from_rsvp` the going answers come first, each as its team when the RSVP
  # plays in teams, known by its member key.
  defp entries(node, lists) do
    going =
      if node["from_rsvp"] == true do
        "$rsvp.going"
        |> lists.()
        |> Enum.flat_map(fn
          %{} = r -> [{str(r["team"] || r["name"]), str(r["key"])}]
          _ -> []
        end)
      else
        []
      end

    raw =
      case node["entrants"] do
        l when is_list(l) -> l
        _ -> lists.(node["entrants_source"])
      end

    added =
      Enum.map(raw, fn
        %{} = e -> {str(e["name"] || e["label"]), str(e["user_id"])}
        e -> {str(e), ""}
      end)

    Enum.reject(going ++ added, fn {name, _} -> name == "" end)
  end

  @doc false
  # The two sides entering `match_id`, or nil when it has none yet.
  def pairing(names, decided, match_id) do
    size = next_pow2(max(length(names), 2))
    seeds = Enum.map(0..(size - 1), &Enum.at(names, &1))
    byes = Enum.map(seeds, &is_nil/1)
    walk(seeds, byes, 1, decided, match_id)
  end

  defp walk([_], _byes, _round, _decided, _match_id), do: nil

  defp walk(entering, byes, round, decided, match_id) do
    pairs = Enum.chunk_every(entering, 2)
    bye_pairs = Enum.chunk_every(byes, 2)

    {advancing, advancing_byes, found} =
      pairs
      |> Enum.zip(bye_pairs)
      |> Enum.with_index()
      |> Enum.reduce({[], [], nil}, fn {{[a, b], [a_bye, b_bye]}, m}, {adv, adv_byes, found} ->
        id = "r#{round}m#{m}"
        found = if id == match_id and a != nil and b != nil, do: {a, b}, else: found

        winner =
          cond do
            a != nil and b == nil and b_bye -> a
            a == nil and b != nil and a_bye -> b
            a != nil and b != nil -> decided_between(Map.get(decided, id, []), a, b)
            true -> nil
          end

        {[winner | adv], [a_bye and b_bye | adv_byes], found}
      end)

    found || walk(Enum.reverse(advancing), Enum.reverse(advancing_byes), round + 1, decided, match_id)
  end

  @doc """
  The winner of a match between `a` and `b`, from the rows recorded for its
  position – only a row played between these two sides (F94, Journey 70: a
  losing semifinalist withdrew and the old semifinal's result crowned an
  unplayed final). A row from before results named their `loser` counts as
  it always did, by its winner alone. Mirrors the renderer's `_bracket`.
  """
  def decided_between(rows, a, b) when is_list(rows) do
    Enum.find_value(rows, fn r ->
      w = str(r["winner"])
      l = str(r["loser"])

      cond do
        w not in [a, b] -> nil
        l == "" -> w
        Enum.sort([w, l]) == Enum.sort([a, b]) -> w
        true -> nil
      end
    end)
  end

  defp next_pow2(n), do: if(n <= 2, do: 2, else: 2 * next_pow2(div(n + 1, 2)))

  defp brackets(%{"type" => "Bracket"} = node, acc), do: Enum.reduce(Map.values(node), [node | acc], &brackets/2)
  defp brackets(%{} = node, acc), do: Enum.reduce(Map.values(node), acc, &brackets/2)
  defp brackets(list, acc) when is_list(list), do: Enum.reduce(list, acc, &brackets/2)
  defp brackets(_, acc), do: acc

  defp str(nil), do: ""
  defp str(v) when is_binary(v), do: String.trim(v)
  defp str(v), do: v |> to_string() |> String.trim()
end
