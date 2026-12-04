defmodule Autogenesis.SettleUp do
  @moduledoc """
  WHO OWES WHOM, AS THE SERVER READS IT (Sep 17 2026).

  `pay_member_intent` hands back another person's Venmo, Cash App and PayPal
  handles. It is the Settlement row's own "Pay" button (P2P-PLAN §1), and the
  button is only ever drawn on the viewer's own debt – but the server used to
  hand the handles to anybody on the event who named anybody else, because its
  only gate was "both of you are on the list". A single RSVP puts you on the
  list, so one tap was a way to harvest every member's payment handles.

  This module is the server's reading of the same ledger the renderer draws
  (`render_navigation.dart` `_settlement`), so the question "does the caller
  owe this person, or is the caller owed by them" has an answer that can be
  checked rather than trusted:

    * `relation/3` finds every Settlement on the page whose roster is the
      PLATFORM's (`members_source` "$rsvp.<list>" – the only roster whose ids
      name people the server can resolve a handle for, and the only case the
      client offers Pay on), rebuilds its members, expenses and recorded
      payments, and runs the renderer's algorithm: per-person net (paid minus
      owed, with shares / split_among weighting and settlements applied) and
      the greedy largest-debtor-to-largest-creditor transfer list.
    * `:related` – a transfer runs between the two people, either way.
    * `:unrelated` – the page has a platform settle-up and they are not in a
      transfer together. The caller is refused.
    * `:underivable` – no such Settlement on the page. The caller falls back
      to the membership rule in `Accounts.MemberProfile`.

  Kept a faithful port on purpose: a server that disagreed with the client
  about who owes whom would refuse the one Pay button it draws.
  """

  alias Autogenesis.Sandbox.Build

  @epsilon 0.005

  @doc "`:related` | `:unrelated` | `:underivable` for accounts/tokens `a` and `b`."
  def relation(%Build{} = build, a, b) do
    ast = decode(build)

    case settlements(ast) do
      [] ->
        :underivable

      nodes ->
        ka = to_string(a)
        kb = to_string(b)
        rsvp = rsvp_lists(build, ast)
        state = app_state(build)

        related? =
          Enum.any?(nodes, fn node ->
            node
            |> transfers(rsvp, state, build.id)
            |> Enum.any?(fn {from, to} -> (from == ka and to == kb) or (from == kb and to == ka) end)
          end)

        if related?, do: :related, else: :unrelated
    end
  rescue
    _ -> :underivable
  end

  def relation(_build, _a, _b), do: :underivable

  @doc false
  # Pure over already-resolved lists, so the algorithm is pinned without a
  # database. `members`, `expenses`, `payments` are lists of maps.
  def transfers_for(node, members, expenses, payments) do
    name_key = to_string(node["member_name_field"] || "name")
    id_key = to_string(node["member_id_field"] || "id")

    {order, alias_of} =
      Enum.reduce(members, {[], %{}}, fn m, {order, aliases} ->
        name = if is_map(m), do: str(m[name_key]), else: str(m)
        id = if is_map(m), do: str(m[id_key]), else: ""
        key = if id != "", do: id, else: name

        if key == "" or key in order do
          {order, aliases}
        else
          aliases =
            aliases
            |> Map.put(key, key)
            |> then(&if(name != "", do: Map.put(&1, name, key), else: &1))
            |> then(&if(id != "", do: Map.put(&1, id, key), else: &1))

          {order ++ [key], aliases}
        end
      end)

    amount_key = to_string(node["amount_field"] || "amount")
    payer_key = to_string(node["payer_field"] || "paid_by")

    # WHOEVER PAID IS IN THE SPLIT (the renderer's rule, walk Journey 31): a
    # payer the roster does not hold – a host who never tapped Going – joins
    # it, so the cabin they paid for is credited to somebody. Ported so the
    # server and the screen agree on who owes whom.
    {order, alias_of} =
      expenses
      |> Enum.filter(&is_map/1)
      |> Enum.reduce({order, alias_of}, fn e, {order, aliases} ->
        raw = str(e[payer_key])

        if raw == "" or Map.has_key?(aliases, raw) do
          {order, aliases}
        else
          label = str(e[payer_key <> "_name"])
          aliases = Map.put(aliases, raw, raw)
          aliases = if label != "", do: Map.put_new(aliases, label, raw), else: aliases
          {order ++ [raw], aliases}
        end
      end)

    member_key = fn raw ->
      case str(raw) do
        "" -> nil
        s -> Map.get(alias_of, s)
      end
    end
    split_key = to_string(node["split_field"] || "split_among")
    shares_key = to_string(node["shares_field"] || "shares")

    zero = Map.new(order, &{&1, 0.0})

    {paid, owed} =
      expenses
      |> Enum.filter(&is_map/1)
      |> Enum.reduce({zero, zero}, fn e, {paid, owed} ->
        amt = parse(e[amount_key])

        paid =
          case member_key.(e[payer_key]) do
            nil -> paid
            p -> Map.update!(paid, p, &(&1 + amt))
          end

        weights =
          case {e[shares_key], e[split_key]} do
            {%{} = shares, _} when map_size(shares) > 0 ->
              Enum.reduce(shares, %{}, fn {k, v}, acc ->
                w = parse(v)

                case member_key.(k) do
                  n when is_binary(n) and w > 0 -> Map.put(acc, n, w)
                  _ -> acc
                end
              end)

            {_, [_ | _] = among} ->
              Enum.reduce(among, %{}, fn s, acc ->
                case member_key.(s) do
                  nil -> acc
                  n -> Map.put(acc, n, 1.0)
                end
              end)

            _ ->
              %{}
          end

        weights = if weights == %{}, do: Map.new(order, &{&1, 1.0}), else: weights
        total = weights |> Map.values() |> Enum.sum()

        owed =
          if total > 0,
            do: Enum.reduce(weights, owed, fn {n, w}, acc -> Map.update!(acc, n, &(&1 + amt * (w / total))) end),
            else: owed

        {paid, owed}
      end)

    net = Map.new(order, fn n -> {n, paid[n] - owed[n]} end)

    net =
      payments
      |> Enum.filter(&is_map/1)
      |> Enum.reduce(net, fn s, acc ->
        amt = parse(s["amount"])

        acc
        |> then(fn a -> case member_key.(s["from"]) do nil -> a; f -> Map.update!(a, f, &(&1 + amt)) end end)
        |> then(fn a -> case member_key.(s["to"]) do nil -> a; t -> Map.update!(a, t, &(&1 - amt)) end end)
      end)

    # Stable sorts in roster order, largest first – the renderer's order.
    creditors =
      order
      |> Enum.filter(&(net[&1] > @epsilon))
      |> Enum.map(&{&1, net[&1]})
      |> Enum.sort_by(fn {_k, v} -> -v end)

    debtors =
      order
      |> Enum.filter(&(net[&1] < -@epsilon))
      |> Enum.map(&{&1, -net[&1]})
      |> Enum.sort_by(fn {_k, v} -> -v end)

    greedy(creditors, debtors, [])
  end

  # The renderer's walk: the largest debtor pays the largest creditor the
  # smaller of the two amounts, and whichever is squared (under a half-cent)
  # moves on.
  defp greedy([{to, c} | cs], [{from, d} | ds], acc) do
    amt = min(c, d)
    c = c - amt
    d = d - amt
    creditors = if c < @epsilon, do: cs, else: [{to, c} | cs]
    debtors = if d < @epsilon, do: ds, else: [{from, d} | ds]
    greedy(creditors, debtors, [{from, to} | acc])
  end

  defp greedy(_, _, acc), do: Enum.reverse(acc)

  @doc """
  HOW MANY PAYMENTS ARE STILL OPEN across the page's settle-ups – the
  transfers the page itself shows, after every one marked paid. The desk's
  "N transfers still to settle" reads this. It used to count the rows of the
  marked-paid list, which are the payments already MADE: nothing until
  somebody paid, then one more for each payment (review of Journeys 33–34).

  Every Settlement counts, whichever roster it splits between. `state` is the
  page's state as the caller holds it; a list it lacks is read from its
  collection.
  """
  def open_transfers(build, ast, state) when is_map(ast) do
    case collect(ast, []) do
      [] ->
        0

      nodes ->
        rsvp =
          if Enum.any?(nodes, &String.starts_with?(str(&1["members_source"]), "$rsvp.")),
            do: rsvp_lists(build, ast),
            else: %{}

        state = if is_map(state), do: state, else: %{}
        nodes |> Enum.map(&length(transfers(&1, rsvp, state, build.id))) |> Enum.sum()
    end
  rescue
    _ -> 0
  end

  def open_transfers(_build, _ast, _state), do: 0

  defp transfers(node, rsvp, state, build_id) do
    transfers_for(
      node,
      resolve_list(node["members_source"], rsvp, state, build_id),
      resolve_list(node["expenses_source"], rsvp, state, build_id),
      resolve_list(node["settlements_source"], rsvp, state, build_id)
    )
  end

  defp resolve_list("$rsvp." <> path, rsvp, _state, _build_id) do
    case get_in(rsvp, String.split(path, ".")) do
      l when is_list(l) -> l
      _ -> []
    end
  end

  defp resolve_list("$state." <> path, _rsvp, state, build_id) do
    segs = String.split(path, ".")

    case get_in(state, segs) do
      l when is_list(l) ->
        l

      _ ->
        case segs do
          [name] -> Autogenesis.Collections.list(build_id, name)
          _ -> []
        end
    end
  rescue
    _ -> []
  end

  defp resolve_list(_, _rsvp, _state, _build_id), do: []

  defp settlements(ast) do
    ast
    |> collect([])
    |> Enum.filter(fn n -> String.starts_with?(str(n["members_source"]), "$rsvp.") end)
  end

  defp collect(%{"type" => "Settlement"} = node, acc) do
    Enum.reduce(Map.values(node), [node | acc], &collect/2)
  end

  defp collect(%{} = node, acc), do: Enum.reduce(Map.values(node), acc, &collect/2)
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_, acc), do: acc

  # The full, ungated lists: this is the server asking itself, and nothing
  # read here leaves the server.
  defp rsvp_lists(build, ast) do
    Autogenesis.Rsvps.payload(build, AutogenesisWeb.BuildChannel.Access.roster_members(build), nil, Date.utc_today(), ast)
  rescue
    _ -> %{}
  end

  defp app_state(build) do
    AutogenesisWeb.BuildChannel.Writes.current_app_state(build, "internal")
  rescue
    _ -> %{}
  end

  defp decode(%{raw_code: raw}) when is_binary(raw) and raw not in ["", "bad_code"] do
    case Jason.decode(raw) do
      {:ok, %{} = m} -> m
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp str(nil), do: ""
  defp str(v) when is_binary(v), do: String.trim(v)
  defp str(v), do: v |> to_string() |> String.trim()

  defp parse(v) when is_number(v), do: v * 1.0

  defp parse(v) do
    case Float.parse(String.replace(to_string(v || ""), ~r/[^0-9.\-]/, "")) do
      {f, _} -> f
      :error -> 0.0
    end
  end
end
