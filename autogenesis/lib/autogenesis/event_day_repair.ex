defmodule Autogenesis.EventDayRepair do
  @moduledoc """
  MASTHEAD §4: the build side of "bind, don't seed".

  A key seeded with the bare `$event_date` anchor IS the event's own day by
  construction, so a page that renders it renders a COPY. Seeds expand once at
  first open and nothing rewrites them, so when the organizer moves the event
  the rail, the .ics, the share card, the change notice and the desk all move
  and the page's own date line does not. A guest opening the link is the one
  surface still showing the wrong day. `$context.event.date` resolves per
  render and carries the guest gate.

  `priv/dev/lint_template.py` enforces this on the CORPUS. This is the same
  rule where the platform can see it, on a generated build — and it is a
  mechanical repair rather than a validator lane because the fix is
  deterministic: repoint the read, drop the seed. A validator would spend a
  whole `fix_code` pass on something the platform can just correct.

  NARROWER THAN THE LINTER, and every narrowing is a case a repair must not
  decide on its own:

    * ONLY THE BARE ANCHOR. `$event_date+2d` is a page-owned moment and is
      exactly what the offset macro is for. `$event_date@19:30` is a copy when
      it is the party's start and a page-owned moment when it is when the van
      arrives — move-day has five of those — and nothing structural separates
      the two readings, so the @-form is left to the doctrine and to review.

    * A KEY THE PLATFORM WRITES IS A MIRROR, NOT A COPY. `date_target` and
      `slot_target` are written by DatePoll lock-in and by the availability
      lock, which is the whole point of those bridges.

    * EVERY OCCURRENCE MUST BE IN THE RENDER TREE. If the key is named
      anywhere else — an action's target, a derived key's source, the pulse, a
      pointer, on_mount, a trigger — the page owns it as data, and repointing
      its display alone would leave a writer feeding something nothing reads.
      That is the same half-fix the corpus sweep refused: six templates kept
      their own date EDITOR, and deleting a control is a functional change, not
      a rebind. Those builds keep their copy, and the doctrine is what reaches
      them.

  Idempotent: the seed is gone afterwards, so a second run finds nothing.
  Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # The page's own drawing. Everything else in the AST is the half that has to
  # stay mutually consistent, and a name that appears there is not a display.
  @tree_keys ~w(screens ui)

  @bound "$context.event.date"

  @doc "Rebinds the event's own day and drops the seed. See the moduledoc."
  def repair(%{"state" => state} = ast) when is_map(state) and map_size(state) > 0 do
    tree = Map.take(ast, @tree_keys)
    rest = Map.drop(ast, @tree_keys ++ ["state"])
    mirrors = mirrors(ast)

    keys =
      for {k, v} <- state,
          own_day?(v),
          not MapSet.member?(mirrors, k),
          not dotted?(ast, k),
          touches?(tree, k),
          not touches?(rest, k),
          not named?(rest, k),
          do: k

    case keys do
      [] ->
        ast

      keys ->
        rebound = Enum.reduce(keys, tree, &rebind(&2, &1))

        ast
        |> Map.merge(rebound)
        |> Map.put("state", Map.drop(state, keys))
    end
  end

  def repair(ast), do: ast

  defp own_day?(v) when is_binary(v), do: String.trim(v) == "$event_date"
  defp own_day?(_), do: false

  # Written by the platform (DatePoll lock-in, the availability lock), so the
  # seed is a mirror's starting value rather than a second copy.
  defp mirrors(ast) do
    ast
    |> collect(fn
      m when is_map(m) ->
        for k <- ["date_target", "slot_target"], v = Map.get(m, k), is_binary(v), do: v

      _ ->
        []
    end)
    |> MapSet.new()
  end

  defp collect(node, fun) do
    children =
      case node do
        m when is_map(m) -> Enum.flat_map(m, fn {_k, v} -> collect(v, fun) end)
        l when is_list(l) -> Enum.flat_map(l, &collect(&1, fun))
        _ -> []
      end

    fun.(node) ++ children
  end

  # "$state.<key>" as a whole token: "$state.sale" must not match
  # "$state.sale_date". The longest-token trap, which the venue sweep hit for
  # real.
  defp token(key), do: ~r/\$state\.#{Regex.escape(key)}(?![A-Za-z0-9_])/

  defp touches?(node, key), do: any_string?(node, &Regex.match?(token(key), &1))

  # A DOTTED read ("$state.k.something") anywhere: a date has no sub-fields, so
  # this is not the shape the rule is about, and rebinding it would produce a
  # path resolving to nothing. Leave the whole key alone.
  defp dotted?(node, key) do
    re = ~r/\$state\.#{Regex.escape(key)}\./
    any_string?(node, &Regex.match?(re, &1))
  end

  # The BARE name, which is how an action target, a derived source, a
  # `demo_rows` entry and a pointer field all name a state key.
  defp named?(node, key), do: any_string?(node, &(&1 == key))

  defp any_string?(s, fun) when is_binary(s), do: fun.(s)
  defp any_string?(m, fun) when is_map(m), do: Enum.any?(m, fn {_k, v} -> any_string?(v, fun) end)
  defp any_string?(l, fun) when is_list(l), do: Enum.any?(l, &any_string?(&1, fun))
  defp any_string?(_, _), do: false

  defp rebind(node, key) when is_binary(node), do: Regex.replace(token(key), node, @bound)
  defp rebind(node, key) when is_map(node), do: Map.new(node, fn {k, v} -> {k, rebind(v, key)} end)
  defp rebind(node, key) when is_list(node), do: Enum.map(node, &rebind(&1, key))
  defp rebind(node, _key), do: node
end
