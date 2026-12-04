defmodule Autogenesis.RsvpRepair do
  @moduledoc """
  HOST-PLAN §1c — the hand-rolled RSVP becomes the platform `Rsvp` component.

  ## The problem

  Before the primitive existed, every event page rolled its own RSVP: an
  `array_upsert` / `collection_upsert` keyed on the caller into a list named
  rsvps / attendance / guests with a going-ish field, a couple of buttons
  firing it, a headcount derived key, a list of who's in. Correct, and
  BLIND: the platform could not read it, so the rail, the share card, the
  Blast audiences, the sweeper's chase and the manager all had nothing.

  The primitive makes the response a platform fact. Old builds and stale
  exemplars must inherit it on their next evolve, so the shape is repaired
  here — the same doctrine → mechanical repair loop every other contract
  uses — instead of being flagged.

  ## Detection (deliberately narrow)

  An action is a hand-rolled RSVP when ALL hold:
    * type ∈ array_upsert | collection_upsert | array_push | collection_insert
      (the last two only with `unique_by`)
    * its target list name matches rsvp / attend / guest / going / headcount
      / attendee
    * its match / unique_by key is CALLER-shaped (caller_id, user_id,
      member_id, voter_key, name) — one row per person
    * and its written value carries a going-ish field (status, going,
      attending, response, rsvp, answer) — a plain roster join is NOT one

  A claim list ("who's bringing what": two-key match, a slot/item field) is
  never touched — that is a mechanic the page owns.

  ## The rewrite

    * the FIRST UI node firing any detected action becomes
      `{"type":"Rsvp","title": <its section's heading, or "Are you in?">}`;
      every other node firing one is dropped (Going / Can't buttons collapse
      into the one component)
    * the detected actions are deleted from the actions map
    * UI nodes whose data binding reads the RSVP list — the who's-going List
      / AvatarGroup / Table / Chart / StatCard over it — are dropped, and so
      are derived keys computed from it (a headcount) and the nodes bound to
      THOSE; the component renders the counts and the list itself
    * the list's state seed / collection declaration go when nothing else
      reads them (so the orphan-state check stays quiet)

  Idempotent (no detected action → untouched). Any failure returns the AST
  unchanged; a repair never breaks a build that was already valid.
  """

  require Logger

  @rsvp_types ~w(array_upsert collection_upsert array_push collection_insert)
  @list_re ~r/rsvp|attend|guest|going|headcount|attendee/i
  @caller_keys ~w(caller_id user_id member_id voter_key name caller member owner_id id)
  @going_fields ~w(status going attending response rsvp answer coming)
  @readers ~w(data_source source items rows entrants members_source data value current avatars bind)
  @structural ~w(children template tabs cases default header footer)
  @text_props ~w(content subtitle caption meta title label overline description placeholder)

  @doc "Entry point for AstRepair.repair_all/1."
  def repair(ast) when is_map(ast) do
    case detect(ast) do
      [] ->
        ast

      detected ->
        Logger.info("[ast_repair] rsvp_repair: rewriting hand-rolled RSVP #{inspect(Enum.map(detected, &elem(&1, 0)))} into the Rsvp component")
        rewrite(ast, detected)
    end
  rescue
    e ->
      Logger.error("[ast_repair] rsvp_repair failed: #{inspect(e)}")
      ast
  end

  def repair(other), do: other

  @doc "The hand-rolled RSVP actions in an AST, as [{action_id, list_name}]."
  def detect(%{"actions" => actions} = _ast) when is_map(actions) do
    actions
    |> Enum.flat_map(fn {id, action} ->
      case rsvp_list(action) do
        nil -> []
        list -> [{id, list}]
      end
    end)
  end

  def detect(_), do: []

  # The list name when `action` (top level, or any nested step of a
  # sequence / conditional) is a hand-rolled RSVP write; nil otherwise.
  defp rsvp_list(action), do: action |> steps_of() |> Enum.find_value(&rsvp_step/1)

  defp rsvp_step(%{"type" => type} = a) when type in @rsvp_types do
    list = list_name(a)

    keyed =
      case type do
        t when t in ~w(array_upsert collection_upsert) ->
          caller_keyed?(a["match"]) or caller_keyed?(a["match_field"]) or caller_keyed?(a["match_key"])

        _ ->
          caller_keyed?(a["unique_by"])
      end

    if is_binary(list) and Regex.match?(@list_re, list) and keyed and going_field?(a),
      do: list,
      else: nil
  end

  defp rsvp_step(_), do: nil

  # Every leaf step of an action, through sequence / conditional / dispatch.
  defp steps_of(%{} = a) do
    nested =
      [a["steps"], a["on_true"], a["on_false"], a["then"], a["else"], a["do"]]
      |> Enum.flat_map(fn
        list when is_list(list) -> Enum.flat_map(list, &steps_of/1)
        %{} = m -> steps_of(m)
        _ -> []
      end)

    branches =
      case a["branches"] do
        %{} = b -> b |> Map.values() |> Enum.flat_map(&steps_of/1)
        list when is_list(list) -> Enum.flat_map(list, &steps_of/1)
        _ -> []
      end

    [a | nested ++ branches]
  end

  defp steps_of(_), do: []

  defp list_name(%{"collection" => c}) when is_binary(c), do: c

  defp list_name(%{"target" => t}) when is_binary(t),
    do: t |> String.replace_prefix("$state.", "") |> String.split(".") |> List.first()

  defp list_name(_), do: nil

  defp caller_keyed?(%{} = match) when map_size(match) == 1 do
    [key] = Map.keys(match)
    key in @caller_keys
  end

  defp caller_keyed?(key) when is_binary(key), do: key in @caller_keys
  defp caller_keyed?(_), do: false

  defp going_field?(a) do
    value = a["value_source"] || a["value"] || a["update_payload"] || a["fields"] || %{}

    case value do
      %{} = m -> Enum.any?(Map.keys(m), &(&1 in @going_fields))
      s when is_binary(s) -> Enum.any?(@going_fields, &String.contains?(s, &1))
      _ -> false
    end
  end

  # ── rewrite ────────────────────────────────────────────────────────────────

  defp rewrite(ast, detected) do
    write_ids = MapSet.new(Enum.map(detected, &elem(&1, 0)))
    lists = detected |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    # Every other action that only ever touches the dead list — the cancel,
    # the owner's remove/promote, the on_mount load — is dead with it.
    ids =
      (ast["actions"] || %{})
      |> Enum.filter(fn {id, a} -> MapSet.member?(write_ids, id) or only_touches?(a, lists) end)
      |> Enum.map(&elem(&1, 0))
      |> MapSet.new()

    derived = ast["derived_keys"] || %{}
    derived_from_lists = dead_derived(derived, lists)
    dead_bindings = lists ++ derived_from_lists

    {ast, _placed?} = walk_ui(ast, ids, dead_bindings)

    ast
    |> Map.update("actions", %{}, fn acts -> Map.drop(acts, MapSet.to_list(ids)) end)
    |> Map.update("derived_keys", %{}, fn d -> Map.drop(d, derived_from_lists) end)
    |> drop_from_on_mount(ids)
    |> drop_dead_pulse(dead_bindings)
    |> drop_unreferenced_lists(lists)
    |> drop_dead_triggers(ids)
  end

  # Derived keys computed from the dead lists — transitively (going_list ->
  # going_count -> headcount -> spots_left).
  defp dead_derived(derived, lists) do
    grow = fn dead ->
      derived
      |> Enum.filter(fn {k, spec} -> k not in dead and reads_any?(spec, dead) end)
      |> Enum.map(&elem(&1, 0))
    end

    Stream.unfold(lists, fn dead ->
      case grow.(dead) do
        [] -> nil
        more -> {dead ++ more, dead ++ more}
      end
    end)
    |> Enum.to_list()
    |> List.last()
    |> case do
      nil -> []
      all -> all -- lists
    end
  end

  # An action whose every mutating/query step targets one of the lists, and
  # that has at least one such step.
  defp only_touches?(action, lists) do
    steps =
      action
      |> steps_of()
      |> Enum.filter(fn s -> is_binary(s["type"]) and (String.starts_with?(s["type"], "collection_") or String.starts_with?(s["type"], "array_")) end)

    steps != [] and Enum.all?(steps, fn s -> list_name(s) in lists end)
  end

  defp drop_from_on_mount(ast, ids) do
    case ast["on_mount"] do
      list when is_list(list) ->
        Map.put(ast, "on_mount", Enum.reject(list, fn
          %{"action_id" => id} -> MapSet.member?(ids, id)
          id when is_binary(id) -> MapSet.member?(ids, id)
          _ -> false
        end))

      id when is_binary(id) ->
        if MapSet.member?(ids, id), do: Map.delete(ast, "on_mount"), else: ast

      _ ->
        ast
    end
  end

  # Walk screens/ui; replace the first trigger with Rsvp, drop other triggers
  # and readers of the dead bindings. Returns {ast, placed?}.
  defp walk_ui(ast, ids, dead) do
    {screens, placed} =
      case ast["screens"] do
        %{} = screens ->
          Enum.reduce(screens, {%{}, false}, fn {name, screen}, {acc, placed} ->
            case walk_node(screen, ids, dead, placed, nil) do
              {:drop, placed} -> {Map.put(acc, name, screen), placed}
              {node, placed} -> {Map.put(acc, name, node), placed}
            end
          end)

        _ ->
          {nil, false}
      end

    ast = if screens, do: Map.put(ast, "screens", screens), else: ast

    {ui, placed} =
      case ast["ui"] do
        %{} = ui ->
          case walk_node(ui, ids, dead, placed, nil) do
            {:drop, placed} -> {ui, placed}
            other -> other
          end

        list when is_list(list) ->
          walk_value(list, ids, dead, placed, nil)

        _ ->
          {nil, placed}
      end

    ast = if ui, do: Map.put(ast, "ui", ui), else: ast
    {ast, placed}
  end

  # Returns {node | :drop, placed?}. `heading` is the nearest enclosing
  # section title, used for the Rsvp's own.
  defp walk_node(%{} = node, ids, dead, placed, heading) do
    heading = section_heading(node) || heading

    cond do
      fires?(node, ids) and not placed ->
        {rsvp_node(heading), true}

      fires?(node, ids) ->
        {:drop, placed}

      reads_dead?(node, dead) ->
        {:drop, placed}

      true ->
        case scrub_node(node, dead) do
          :drop ->
            {:drop, placed}

          node ->
            {children, placed} =
              Enum.reduce(node, {%{}, placed}, fn {k, v}, {acc, p} ->
                case walk_value(v, ids, dead, p, heading) do
                  {:drop, p} -> {acc, p}
                  {v2, p} -> {Map.put(acc, k, v2), p}
                end
              end)

            {children, placed}
        end
    end
  end

  defp walk_node(other, _ids, _dead, placed, _heading), do: {other, placed}

  defp walk_value(list, ids, dead, placed, heading) when is_list(list) do
    {kept, placed} =
      Enum.reduce(list, {[], placed}, fn item, {acc, p} ->
        case walk_value(item, ids, dead, p, heading) do
          {:drop, p} -> {acc, p}
          {v, p} -> {[v | acc], p}
        end
      end)

    {Enum.reverse(kept), placed}
  end

  defp walk_value(%{"type" => _} = node, ids, dead, placed, heading),
    do: walk_node(node, ids, dead, placed, heading)

  defp walk_value(%{} = map, ids, dead, placed, heading) do
    # A typeless map (a template slot, a cases map) — recurse without
    # treating it as a node.
    Enum.reduce(map, {%{}, placed}, fn {k, v}, {acc, p} ->
      case walk_value(v, ids, dead, p, heading) do
        {:drop, p} -> {acc, p}
        {v2, p} -> {Map.put(acc, k, v2), p}
      end
    end)
  end

  defp walk_value(other, _ids, _dead, placed, _heading), do: {other, placed}

  defp fires?(%{} = node, ids) do
    Enum.any?(~w(action_id submit_action advance_action on_change on_select), fn k ->
      case node[k] do
        id when is_binary(id) -> MapSet.member?(ids, id)
        _ -> false
      end
    end) or
      (is_list(node["actions"]) and
         Enum.any?(node["actions"], fn
           %{"action_id" => id} -> MapSet.member?(ids, id)
           _ -> false
         end))
  end

  # A node DISPLAYING a dead binding, or GATED on one (a "you're full"
  # callout, a waitlist section shown when is_full) is RSVP chrome the
  # component now renders itself.
  defp reads_dead?(%{} = node, dead) do
    Enum.any?(@readers ++ ~w(visible_when hidden_when disabled_when show content label), fn k ->
      case node[k] do
        v when is_binary(v) -> Enum.any?(dead, &binding_of?(v, &1))
        _ -> false
      end
    end)
  end

  # A node that only MENTIONS a dead binding in a text prop ("$state.headcount
  # going" in a PageHeader subtitle) or in one entry of a stat list keeps
  # its place: the text prop is dropped, the entry is filtered out. A node
  # that has nothing left to say (a Text without content) is dropped.
  defp scrub_node(node, dead) do
    scrubbed =
      Enum.reduce(node, node, fn
        {k, _v}, acc when k in @structural ->
          acc

        {k, v}, acc when is_binary(v) ->
          if k in @text_props and Enum.any?(dead, &binding_of?(v, &1)), do: Map.delete(acc, k), else: acc

        {k, v}, acc when is_list(v) ->
          if v != [] and Enum.all?(v, &(is_map(&1) and not is_binary(&1["type"]))) do
            kept = Enum.reject(v, fn item -> mentions_dead?(item, dead) end)
            if kept == [], do: Map.delete(acc, k), else: Map.put(acc, k, kept)
          else
            acc
          end

        _, acc ->
          acc
      end)

    cond do
      scrubbed["type"] in ~w(Text Badge Stat Markdown) and not Map.has_key?(scrubbed, "content") and
          not Map.has_key?(scrubbed, "value") ->
        :drop

      scrubbed["type"] in ~w(StatCluster StatRow) and
          not (Map.has_key?(scrubbed, "stats") or Map.has_key?(scrubbed, "items")) ->
        :drop

      true ->
        scrubbed
    end
  end

  defp mentions_dead?(item, dead) do
    json = Jason.encode!(item)
    Enum.any?(dead, &binding_of?(json, &1))
  rescue
    _ -> false
  end

  defp binding_of?(value, name) do
    Regex.match?(~r/(^|[^A-Za-z0-9_])\$state\.#{Regex.escape(name)}($|[^A-Za-z0-9_])/, value)
  end

  # A derived spec reads a key through "$state.<key>" in an expression or a
  # bare "source"/"sources" name.
  defp reads_any?(spec, names) when is_map(spec) do
    sources =
      [spec["source"] | List.wrap(spec["sources"])]
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.replace_prefix(&1, "$state.", ""))

    json = Jason.encode!(spec)

    Enum.any?(names, fn n -> n in sources or binding_of?(json, n) end)
  rescue
    _ -> false
  end

  defp reads_any?(_, _), do: false

  defp section_heading(%{"type" => t} = node) when t in ~w(Section Card) do
    case node["title"] || node["heading"] do
      s when is_binary(s) and s != "" -> s
      _ -> nil
    end
  end

  defp section_heading(_), do: nil

  defp rsvp_node(heading) do
    title =
      if is_binary(heading) and Regex.match?(~r/rsvp|coming|in\?|going/i, heading),
        do: heading,
        else: "Are you in?"

    %{"type" => "Rsvp", "title" => title}
  end

  # The list seed / collection declaration / schema / scope / pulse tokens
  # go when NOTHING else reads them. Also unwinds a pulse that named the
  # dead headcount (the rail falls back to the platform's own "12 going").
  @declaration_roots ~w(state collections schemas scopes epochs pulse)

  defp drop_unreferenced_lists(ast, lists) do
    Enum.reduce(lists, ast, fn list, acc ->
      json = acc |> Map.drop(@declaration_roots) |> Jason.encode!()

      if binding_of?(json, list) or String.contains?(json, "\"collection\":\"" <> list <> "\"") do
        acc
      else
        acc
        |> drop_key("state", list)
        |> drop_key("collections", list)
        |> drop_key("schemas", list)
        |> drop_key("scopes", list)
        |> drop_epoch(list)
      end
    end)
  rescue
    _ -> ast
  end

  defp drop_key(ast, root, key) do
    case ast[root] do
      %{} = m -> Map.put(ast, root, Map.delete(m, key))
      _ -> ast
    end
  end

  defp drop_epoch(ast, key) do
    case ast["epochs"] do
      %{} = e ->
        e =
          e
          |> Map.update("state", [], fn l -> List.wrap(l) -- [key] end)
          |> Map.update("collections", [], fn l -> List.wrap(l) -- [key] end)

        Map.put(ast, "epochs", e)

      _ ->
        ast
    end
  end

  # A pulse over a removed derived key would render "" — drop it so the
  # platform's own RSVP headline takes over on the rail.
  defp drop_dead_pulse(ast, dead) do
    case ast["pulse"] do
      p when is_binary(p) -> if Enum.any?(dead, &binding_of?(p, &1)), do: Map.delete(ast, "pulse"), else: ast
      _ -> ast
    end
  end

  # Triggers that only fired a removed action are dead.
  defp drop_dead_triggers(ast, ids) do
    case ast["triggers"] do
      list when is_list(list) ->
        Map.put(
          ast,
          "triggers",
          Enum.reject(list, fn t ->
            steps = List.wrap(t["do"])
            steps != [] and Enum.all?(steps, fn s -> is_map(s) and MapSet.member?(ids, s["action_id"] || "") end)
          end)
        )

      _ ->
        ast
    end
  end
end
