defmodule Autogenesis.AstRepair.Contracts do
  @moduledoc """
  Component and action contract repairs: component contracts, ListRow trailing, empty and typeless nodes, Match null cases, scroll-action synthesis, sibling-surface adoption, on_mount hoisting, action shapes, collections-macro screens, action authorization, payload derivations.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """

  require Logger
  import Autogenesis.AstRepair.Walk

  # ====================================================================
  # COMPONENT CONTRACT NORMALIZATION — shapes that have exactly one sensible
  # interpretation and otherwise become invisible/broken UI or a fix_code retry.
  # This keeps the model's job smaller without constraining the app's design.
  # ====================================================================
  @choice_components ~w(Select RadioGroup SegmentedControl MultiSelect)

  # Single-node slots whose garbage value is dropped key-and-all. An %{}
  # template/branch means "render nothing", which is exactly what the absent
  # key does — loss-free. ("cases" is handled separately: it is a MAP of
  # branches, and only its %{}-valued entries are dropped.)
  @empty_prunable_slots ~w(template default master detail)

  # ====================================================================
  # MATCH NULL-CASE ALIAS — Match resolves its "value" through resolveString,
  # so a null/missing binding arrives as "" — never the literal "null". Models
  # regularly key the empty branch "null" (JSON intuition) and the intro
  # state silently never renders. Exactly one correct fix: alias "" to the
  # same branch. Additive (the "null" key stays), idempotent, and skipped
  # when the author already handles "".
  # ====================================================================
  @null_case_keys ~w(null nil none)

  # ====================================================================
  # SCROLL-ACTION SYNTHESIS — the navigation twin: models wire a Button to
  # action_id "scroll_to_quote_form" as if scrolling were a built-in verb,
  # without defining the action, and the build burns a fix_code round on an
  # integrity error. The intent is fully encoded in the id, so synthesize it:
  #   scroll_to_top / scroll_top          -> {"type": "scroll_to_top"}
  #   scroll_to_<anchor> / scrollto_<a>   -> {"type": "scroll_to", "anchor"}
  # Zero-risk preconditions: the id is UNDEFINED and scroll-shaped by name.
  # An unresolvable anchor is harmless at runtime (the client no-ops), and
  # the validator still owns every other undefined action.
  # ====================================================================
  @scroll_top_re ~r/^scroll(_to)?_?top$/i
  @scroll_to_re ~r/^scroll_?to_(.+)$/i

  # Every action id the UI trees reference (action_id / toggle_action /
  # toggle_action_id), plus on_mount entries. Deep string-position walk over
  # the ROOTS only — the actions map itself is not a reference site.
  @action_ref_keys ~w(action_id toggle_action toggle_action_id)

  # ====================================================================
  # WIRE (OR RETIRE) THE COLLECTIONS MACRO'S SCREENS
  # ====================================================================
  # AstMacros.expand generates "<name>_list" / "<name>_form" and eight actions,
  # and deliberately does NOT touch "nav" — the author is expected to wire it.
  # A model that declares "collections" and then also writes its own nav leaves
  # every generated screen unreachable. Observed on a real build ("reading
  # club"): two collections expanded, the model built its own home/library/
  # suggestions screens and a three-item nav, and TWO fix_code passes went on
  # deleting the orphans — the second pass alone reporting eight errors.
  #
  # Both outcomes are mechanical once you ask ONE question: is this entity
  # surfaced anywhere ELSE in the app?
  #
  #   * NO  → the author asked for the feature and forgot the wiring. Add the
  #           nav item. Additive, reversible, delivers what was declared.
  #   * YES → the author built their own screen for the same collection, so the
  #           generated pair is dead weight the model would be told to delete
  #           anyway. Retire it (and only the actions nothing else references).
  #
  # Fires ONLY on the macro's own fingerprint — a "<n>_list" screen alongside
  # "open_new_<n>" and "view_<n>" actions, which nothing else produces — so a
  # hand-written screen that happens to end in "_list" is never touched.
  @macro_action_prefixes ~w(load_ view_ open_new_ edit_ save_ delete_ bulk_delete_ restore_)

  # ====================================================================
  # A DERIVATION SPEC USED AS A PAYLOAD VALUE
  # ====================================================================
  # {"update_payload":{"balance":{"from":"compute","expression":"$state.x - $y"}}}
  #
  # compute_derivation/2 is reachable from exactly ONE place —
  # recompute_derived_keys/2, over top-level "derived_keys". A spec map sitting
  # in a payload never gets there. It goes through resolve_action_value/3, whose
  # is_map clause recursively resolves each VALUE as a literal, so "expression"
  # (a "$state."-prefixed string) is deep-looked-up as a path, misses, and the
  # record is written:
  #
  #     %{"expression" => nil, "from" => "compute"}
  #
  # The numeric column now holds a MAP. Every later read of it — a stat, an
  # "$item.balance pts" row, and worst of all a guard like
  # "$local.bid_amount <= $state.my_balance.balance" — is comparing against an
  # object. On the real build this came from (a classroom points auction) that
  # guard meant no student could ever place a bid, and nothing anywhere logged
  # a thing. Validation was clean.
  #
  # THE ACCUMULATOR FORM HAS EXACTLY ONE CORRECT ANSWER. A payload that writes
  # field F as `<current value of F> ± <delta>` is an INCREMENT, and the
  # executor has had collection_increment_field / array_increment_field (and
  # their decrement twins) all along — with match_key, field and `by`, applied
  # to the MATCHED ROW's own value.
  #
  # That last part is why this repair fixes a second bug for free. The same
  # build wrote the winner's balance as "$state.my_balance.balance - cost" —
  # my_balance is the CALLER's row, so closing an auction stamped the teacher's
  # balance onto the student. An increment reads the row it is updating, so the
  # wrong-person bug cannot be expressed.
  #
  # WHICH SIDE IS THE ACCUMULATOR. Self-referential (a path ending in the field
  # being written, "$state.my_balance.balance" for field "balance"), or a
  # $state path that resolves to NOTHING — undeclared and underived, which is
  # what "$state.current_student_balance" was: the model naming a current value
  # that does not exist. Anything else is refused and left to the validator,
  # so a genuine cross-field write ("total" = "$state.subtotal + $local.tip",
  # where subtotal is a real key) is never turned into an increment.
  # ====================================================================

  @payload_write_keys ~w(value_source update_payload merge_payload)

  def normalize_component_contracts(ast) do
    repair_ui_roots(ast, &normalize_component_node/1)
  end

  # ====================================================================
  # LISTROW `trailing` IS A SCALAR SLOT
  # ====================================================================
  # A Chip/Badge NODE placed in `trailing` is resolved with resolveString, so it
  # rendered its own Dart map text into the row ("{type: Chip, label: Applied,
  # …}"). The row already has the slots the model was reaching for —
  # `trailing_badge` for the pill, `tone_source`/`tone_map` for its color — so
  # lifting them out of the child has exactly one correct answer.
  def normalize_listrow_trailing(ast), do: repair_ui_roots(ast, &lift_listrow_trailing/1)

  defp lift_listrow_trailing(%{"type" => "ListRow", "trailing" => %{} = child} = node) do
    text = child["label"] || child["content"] || child["title"] || child["value"]

    node
    |> Map.delete("trailing")
    |> maybe_put_new("trailing_badge", if(is_binary(text), do: text))
    |> maybe_put_new("tone_source", if(is_binary(child["tone_source"]), do: child["tone_source"]))
    |> maybe_put_new("tone_map", if(is_map(child["tone_map"]), do: child["tone_map"]))
  end

  defp lift_listrow_trailing(node), do: node

  defp maybe_put_new(map, _key, nil), do: map
  defp maybe_put_new(map, key, value), do: Map.put_new(map, key, value)

  defp normalize_component_node(%{"type" => type} = node) when type in @choice_components do
    case node["options"] do
      options when is_list(options) ->
        Map.put(node, "options", Enum.map(options, &normalize_option/1))

      _ ->
        node
    end
  end

  defp normalize_component_node(%{"type" => "Button"} = node) do
    if blank?(node["label"]) do
      Map.put(node, "label", label_from_action(node["action_id"], "Continue"))
    else
      node
    end
  end

  defp normalize_component_node(%{"type" => "Link"} = node) do
    if blank?(node["label"]) and present?(node["action_id"]) do
      Map.put(node, "label", label_from_action(node["action_id"], "Open"))
    else
      node
    end
  end

  defp normalize_component_node(node), do: node

  defp normalize_option(%{} = opt) do
    label = opt["label"] || opt["title"] || opt["name"] || opt["value"] || opt["id"]
    value = opt["value"] || opt["id"] || opt["key"] || label

    opt
    |> put_if_missing("label", label)
    |> put_if_missing("value", value)
  end

  defp normalize_option(value) when is_binary(value) or is_number(value) or is_boolean(value) do
    text = to_string(value)
    %{"value" => text, "label" => text}
  end

  defp normalize_option(other), do: other

  defp put_if_missing(map, _key, nil), do: map

  defp put_if_missing(map, key, value),
    do: if(Map.has_key?(map, key), do: map, else: Map.put(map, key, value))

  defp label_from_action(action_id, fallback) when is_binary(action_id) do
    action_id
    |> String.replace(~r/^(btn|button|action|do)_/i, "")
    |> String.replace(~r/[_\-]+/, " ")
    |> String.trim()
    |> case do
      "" -> fallback
      label -> label |> String.split() |> Enum.map_join(" ", &String.capitalize/1)
    end
  end

  defp label_from_action(_action_id, fallback), do: fallback

  defp blank?(v), do: not present?(v)
  defp present?(v) when is_binary(v), do: String.trim(v) != ""
  defp present?(nil), do: false
  defp present?(_), do: true

  # ====================================================================
  # EMPTY-NODE PRUNING — drop garbage UI nodes BEFORE validation
  # ====================================================================
  # The generator occasionally leaves an empty map %{} (or a nil) as an element
  # of a children/items/tabs list. ComponentTypeValidator then rejects it
  # ("UI node is missing a `type` field: %{}") and the whole AST bounces to a
  # fix_code retry — a full LLM (Cerebras) round-trip costing seconds. A typeless
  # EMPTY node carries no content or children, so removing it is loss-free and
  # deterministic; no model call needed. Conservative by design: only truly-empty
  # maps and nils are pruned — a typeless map that still holds children/content
  # is left for the validators, since dropping it could discard a real subtree.
  #
  # COVERAGE: list positions (children/items/tabs), SINGLE-NODE SLOT positions
  # (AstWalker's registry: "template", Match "cases"/"default", SplitView
  # "master"/"detail"), and screen ROOTS. The slot/root cases sit as MAP
  # VALUES, so the original list-only sweep never saw them — but every
  # validator's walk DOES. Seen in the wild when fix_code, told to move an
  # input out of a List row template, left `"template": {}` behind: the
  # deterministic drop below is what that build paid a second LLM round-trip
  # (and its third strike) for.
  def prune_empty_nodes(%{"screens" => screens} = ast)
       when is_map(screens) and map_size(screens) > 0 do
    Map.put(
      ast,
      "screens",
      Map.new(screens, fn {k, root} -> {k, prune_node(prune_screen_root(root))} end)
    )
  end

  def prune_empty_nodes(%{"ui" => ui} = ast) when is_map(ui) do
    Map.put(ast, "ui", prune_node(ui))
  end

  def prune_empty_nodes(ast), do: ast

  # A screen ROOT that is %{} / nil is still a navigate target — replacing it
  # with an empty Page keeps every navigate/initial_screen reference valid
  # instead of bouncing the whole build on "missing type: %{}".
  defp prune_screen_root(root) when is_map(root) and map_size(root) == 0,
    do: %{"type" => "Page", "children" => []}

  defp prune_screen_root(nil), do: %{"type" => "Page", "children" => []}
  defp prune_screen_root(root), do: root

  defp prune_node(node) when is_map(node) do
    node
    |> Enum.reject(fn {k, v} -> k in @empty_prunable_slots and garbage_node?(v) end)
    |> Map.new(fn
      {"cases", cases} when is_map(cases) ->
        {"cases",
         cases
         |> Enum.reject(fn {_k, v} -> garbage_node?(v) end)
         |> Map.new(fn {k, v} -> {k, prune_node(v)} end)}

      {k, v} ->
        {k, prune_node(v)}
    end)
  end

  defp prune_node(list) when is_list(list),
    do: list |> Enum.reject(&garbage_node?/1) |> Enum.map(&prune_node/1)

  defp prune_node(other), do: other

  # Worth dropping: nil, or an empty map (no keys). A typeless map that still
  # carries any key is left alone (the validators decide its fate).
  defp garbage_node?(nil), do: true
  defp garbage_node?(node) when is_map(node) and map_size(node) == 0, do: true
  defp garbage_node?(_), do: false

  # ====================================================================
  # TYPELESS WRAPPERS — a node with no "type" but a non-empty "children" list
  # is unambiguously a grouping wrapper: the renderer's neutral group is
  # Container, so name it and keep the subtree instead of burning a fix_code
  # round-trip on "UI node is missing a `type` field" (fix_code itself emits
  # this shape when rewriting). A typeless node whose only content is a
  # binary "content" is the Text degenerate of the same slip. Anything else
  # typeless is left for the validator (dropping/guessing could lose intent).
  # Walks through AstWalker.map_ast, which only visits genuine NODE positions
  # (TabView tab wrapper maps, Form/DetailView "fields", StatRow "items" etc.
  # are never visited, so data specs can't be mistyped into components).
  # ====================================================================
  def fix_typeless_wrappers(ast) do
    Autogenesis.AstWalker.map_ast(ast, fn
      %{"type" => _} = node ->
        node

      node when is_map(node) ->
        cond do
          is_list(node["children"]) and node["children"] != [] ->
            Map.put(node, "type", "Container")

          is_binary(node["content"]) and node["content"] != "" ->
            Map.put(node, "type", "Text")

          true ->
            node
        end
    end)
  end

  def alias_match_null_cases(ast) do
    Autogenesis.AstWalker.map_ast(ast, fn
      %{"type" => "Match", "cases" => cases} = node when is_map(cases) ->
        if Map.has_key?(cases, "") do
          node
        else
          case Enum.find(@null_case_keys, &Map.has_key?(cases, &1)) do
            nil -> node
            key -> Map.put(node, "cases", Map.put(cases, "", Map.fetch!(cases, key)))
          end
        end

      node ->
        node
    end)
  end

  def synthesize_scroll_actions(ast) do
    actions =
      case Map.get(ast, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    synth =
      ast
      |> collect_referenced_action_ids()
      |> Enum.reject(&Map.has_key?(actions, &1))
      |> Enum.reduce(%{}, fn id, acc ->
        cond do
          Regex.match?(@scroll_top_re, id) ->
            Map.put(acc, id, %{"type" => "scroll_to_top"})

          match = Regex.run(@scroll_to_re, id) ->
            case List.last(match) do
              anchor when is_binary(anchor) and anchor != "" and anchor != "top" ->
                Map.put(acc, id, %{"type" => "scroll_to", "anchor" => anchor})

              _ ->
                Map.put(acc, id, %{"type" => "scroll_to_top"})
            end

          true ->
            acc
        end
      end)

    if synth == %{}, do: ast, else: Map.put(ast, "actions", Map.merge(synth, actions))
  end

  defp collect_referenced_action_ids(ast) do
    mount_ids = ast |> Map.get("on_mount") |> List.wrap() |> Enum.filter(&is_binary/1)

    root_ids =
      Autogenesis.AstRoots.roots(ast)
      |> Enum.reduce([], &collect_ui_action_ids/2)

    Enum.uniq(mount_ids ++ root_ids)
  end

  # Its own name on purpose. These clauses were once a second
  # `collect_action_refs/2` group; Elixir merged it with the one near the top of
  # the module, whose catch-all always matched first, so only on_mount ids were
  # ever seen and a Button wired to an undefined scroll_to_* was never repaired.
  defp collect_ui_action_ids(node, acc) when is_map(node) do
    acc =
      Enum.reduce(@action_ref_keys, acc, fn key, a ->
        case Map.get(node, key) do
          id when is_binary(id) and id != "" -> [id | a]
          _ -> a
        end
      end)

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_ui_action_ids(v, a) end)
  end

  defp collect_ui_action_ids(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_ui_action_ids/2)

  defp collect_ui_action_ids(_other, acc), do: acc

  # ====================================================================
  # SIBLING-SURFACE ACTION ADOPTION — audience forks carry their OWN actions
  # maps, and models regularly wire a control in one surface to an action they
  # defined in another (the button lands in the private fork, the action at
  # the base). Each surface validates/executes against its own map, so the
  # reference is dead where it stands — but the definition EXISTS, so the fix
  # is mechanical: clone the sibling's definition into the referencing
  # surface. Base definitions win a name clash between forks. No-op on docs
  # without an "audiences" key (the common single-surface case).
  # ====================================================================
  def adopt_sibling_actions(%{"audiences" => audiences} = ast) when is_map(audiences) do
    base = Map.delete(ast, "audiences")
    forks = for {k, v} <- audiences, is_map(v), into: %{}, do: {k, v}

    # Fork maps first, base last — base definitions win a name clash.
    pool =
      (Map.values(forks) ++ [base])
      |> Enum.map(fn doc ->
        case Map.get(doc, "actions") do
          m when is_map(m) -> m
          _ -> %{}
        end
      end)
      |> Enum.reduce(%{}, fn m, acc -> Map.merge(acc, m) end)

    base2 = adopt_into(base, pool)
    forks2 = Map.new(forks, fn {k, doc} -> {k, adopt_into(doc, pool)} end)

    Map.put(base2, "audiences", Map.merge(audiences, forks2))
  end

  def adopt_sibling_actions(ast), do: ast

  defp adopt_into(doc, pool) do
    own =
      case Map.get(doc, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    adopted =
      for id <- collect_referenced_action_ids(doc),
          not Map.has_key?(own, id),
          Map.has_key?(pool, id),
          into: %{},
          do: {id, Map.fetch!(pool, id)}

    if adopted == %{} do
      doc
    else
      Logger.info("AstRepair: adopted sibling-surface actions #{inspect(Map.keys(adopted))}")
      Map.put(doc, "actions", Map.merge(adopted, own))
    end
  end

  # ====================================================================
  # ON_MOUNT INLINE-ACTION HOISTING
  # ====================================================================
  # on_mount must be a list of STRING action_ids — run_on_mount looks each up
  # with get_in(ast, ["actions", id]). When the model inlines an action OBJECT
  # there (e.g. a collection_query to load data on mount), it (a) fails
  # AstIntegrityValidator -> fix_code round-trip, AND (b) even after that it would
  # never run (a map key into "actions" resolves to nil). The intent is
  # unambiguous — "run this action on mount" — so hoist each inline object into
  # "actions" under a fresh id and reference it by string. Deterministic,
  # intent-preserving, and it makes the on-mount load actually happen. Only
  # well-formed inline actions (a map with a string "type") are hoisted; other
  # non-string junk is left for the validator.
  def hoist_inline_on_mount(%{"on_mount" => on_mount} = ast) when is_list(on_mount) do
    # NOT Map.get(ast, "actions", %{}) — a JSON "actions": null makes that
    # return nil (defaults only apply to ABSENT keys) and Map.put would raise.
    actions =
      case Map.get(ast, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    {reversed_ids, new_actions, _n} =
      Enum.reduce(on_mount, {[], actions, 0}, fn entry, {ids, acts, n} ->
        if is_map(entry) and is_binary(Map.get(entry, "type")) do
          key = unique_action_key(acts, n)
          {[key | ids], Map.put(acts, key, entry), n + 1}
        else
          {[entry | ids], acts, n}
        end
      end)

    ast
    |> Map.put("on_mount", Enum.reverse(reversed_ids))
    |> Map.put("actions", new_actions)
  end

  def hoist_inline_on_mount(ast), do: ast

  # A readable, collision-free key for a hoisted on_mount action.
  defp unique_action_key(actions, n) do
    key = "on_mount_action_#{n}"
    if Map.has_key?(actions, key), do: unique_action_key(actions, n + 1), else: key
  end

  def normalize_action_shapes(ast) do
    ast
    |> update_present("actions", fn actions when is_map(actions) ->
      Map.new(actions, fn {id, a} -> {id, normalize_action_node(a)} end)
    end)
    |> update_present("triggers", fn triggers when is_list(triggers) ->
      Enum.map(triggers, fn
        %{} = trig -> update_present(trig, "do", &normalize_step_list/1)
        other -> other
      end)
    end)
  end

  def wire_macro_screens(ast) when is_map(ast) do
    screens = as_map(Map.get(ast, "screens"))
    actions = as_map(Map.get(ast, "actions"))

    case macro_entities(screens, actions) do
      [] -> ast
      entities -> Enum.reduce(entities, ast, &resolve_macro_entity/2)
    end
  end

  def wire_macro_screens(ast), do: ast

  defp macro_entities(screens, actions) do
    screens
    |> Map.keys()
    |> Enum.filter(&is_binary/1)
    |> Enum.flat_map(fn key ->
      case String.split(key, "_list") do
        [name, ""] when name != "" ->
          if Map.has_key?(actions, "open_new_#{name}") and Map.has_key?(actions, "view_#{name}"),
            do: [name],
            else: []

        _ ->
          []
      end
    end)
    |> Enum.uniq()
  end

  defp resolve_macro_entity(name, ast) do
    list_screen = "#{name}_list"

    if macro_screen_reachable?(ast, list_screen) do
      ast
    else
      if entity_surfaced_elsewhere?(ast, name), do: retire_macro_entity(ast, name), else: add_macro_nav_item(ast, name, list_screen)
    end
  end

  # Reachable = a nav item, the initial screen, or ANY navigate/then_navigate
  # edge pointing at it (view_<name> is itself a navigate, so a button wired to
  # it counts — but only if something actually fires that button).
  defp macro_screen_reachable?(ast, screen) do
    nav_screens =
      ast
      |> Map.get("nav", %{})
      |> as_map()
      |> Map.get("items", [])
      |> List.wrap()
      |> Enum.filter(&is_map/1)
      |> Enum.map(&Map.get(&1, "screen"))

    cond do
      screen in nav_screens -> true
      Map.get(ast, "initial_screen") == screen -> true
      true -> navigable_to?(ast, screen)
    end
  end

  # Any live navigate/then_navigate edge to the screen, EXCLUDING the macro's
  # own actions — those are the thing being checked, and letting them vouch for
  # the screen would make every orphan look reachable.
  defp navigable_to?(ast, screen) do
    ast
    |> Map.get("actions", %{})
    |> as_map()
    |> Enum.reject(fn {id, _} -> macro_action?(id) end)
    |> Enum.any?(fn {_id, action} ->
      encoded = Jason.encode!(action)
      String.contains?(encoded, ~s("screen":"#{screen}")) or
        String.contains?(encoded, ~s("then_navigate":"#{screen}"))
    end)
  rescue
    _ -> false
  end

  defp macro_action?(id) when is_binary(id),
    do: Enum.any?(@macro_action_prefixes, &String.starts_with?(id, &1))

  defp macro_action?(_), do: false

  # Does a screen OTHER than the generated pair already render this collection?
  defp entity_surfaced_elsewhere?(ast, name) do
    ast
    |> Map.get("screens", %{})
    |> as_map()
    |> Enum.reject(fn {k, _} -> k in ["#{name}_list", "#{name}_form"] end)
    |> Enum.any?(fn {_k, screen} ->
      Autogenesis.AstWalker.reduce_node(screen, false, fn node, acc ->
        acc or Map.get(node, "data_source") == "$state.#{name}"
      end)
    end)
  end

  defp add_macro_nav_item(ast, name, list_screen) do
    nav = ast |> Map.get("nav", %{}) |> as_map()
    items = nav |> Map.get("items", []) |> List.wrap() |> Enum.filter(&is_map/1)

    label = name |> String.replace("_", " ") |> String.capitalize()
    item = %{"label" => label, "icon" => "list", "screen" => list_screen}
    Map.put(ast, "nav", Map.put(nav, "items", items ++ [item]))
  end

  # Drop the generated pair and the generated actions nothing else references.
  # Author-written actions are never touched — only ids matching the macro's own
  # naming, and only when the rest of the AST has no remaining mention.
  defp retire_macro_entity(ast, name) do
    screens = ast |> Map.get("screens", %{}) |> as_map()
    ast = Map.put(ast, "screens", Map.drop(screens, ["#{name}_list", "#{name}_form"]))

    actions = ast |> Map.get("actions", %{}) |> as_map()
    generated = Enum.map(@macro_action_prefixes, &"#{&1}#{name}")

    # The load action stays: the collection still needs hydrating for whatever
    # screen DOES render it.
    candidates = generated -- ["load_#{name}"]

    remaining = Map.drop(actions, candidates)
    encoded = Jason.encode!(Map.delete(ast, "actions"))

    still_used =
      Enum.filter(candidates, fn id -> String.contains?(encoded, ~s("#{id}")) end)

    kept = Map.merge(remaining, Map.take(actions, still_used))

    Map.put(ast, "actions", kept)
  rescue
    _ -> ast
  end

  defp as_map(m) when is_map(m), do: m
  defp as_map(_), do: %{}

  # ====================================================================
  # HOIST ACTION AUTHORIZATION — "owner_only" / "host_only" / "open_to" on a nested
  # step gates NOTHING.
  # ====================================================================
  # authorize_action/4 (build_channel) matches on the NAMED action's top-level
  # map, and the executor never reads either key — grep "owner_only" in
  # action_executor.ex and there are zero hits. So
  #
  #   "promote": {"type":"sequence","steps":[
  #      {"type":"collection_update", ..., "owner_only":true}, ...]}
  #
  # is an action any member can dispatch, that reads as owner-gated to anyone
  # auditing the AST — the worst possible failure mode for a security flag.
  # It is not a rare typo: it is in the exemplar corpus (event-rsvp's `promote`
  # and `remove_rsvp`, photo-wall's `delete_any_photo`), so generated apps
  # inherit it by imitation.
  #
  # SCOPED TO `sequence` STEPS, which is what makes it mechanical rather than
  # fix_code's job. Authorization is per-DISPATCH: the whole action runs or none
  # of it does. In a sequence EVERY step runs, so "this step is owner-only" has
  # exactly one expressible meaning — the action is owner-only. Inside a
  # `conditional` branch or a `dispatch` case it does NOT: the author may have
  # meant "the owner branch" of an action members also reach, and hoisting would
  # lock them out of the other branch. Those are left alone for fix_code /
  # AstIntegrityValidator's privileged-gate check, because a repair must have
  # exactly one correct answer.
  #
  # An author guard on the action always wins. A legacy "allowed_roles" on a
  # step is carried up as-is; AstIntegrityValidator migrates it to open_to.
  #
  # NOT TOUCHED: "own_only", the ROW guard (created_by == caller), which the
  # executor reads on the collection op itself and which belongs on the step.
  def hoist_action_authorization(ast) do
    update_present(ast, "actions", fn
      actions when is_map(actions) ->
        Map.new(actions, fn {id, action} -> {id, hoist_one_action(action)} end)

      other ->
        other
    end)
  end

  defp hoist_one_action(action) when is_map(action) do
    {owner_only?, host_only?, roles} =
      collect_nested_authorization(nested_steps(action), false, false, [])

    open? = Enum.any?(nested_steps(action), &(Map.get(&1, "open_to") == "everyone"))

    action
    |> strip_nested_authorization()
    |> apply_hoisted_authorization(owner_only?, host_only?, Enum.uniq(roles))
    |> hoist_open_to(open?)
  end

  defp hoist_one_action(other), do: other

  # Opening an action to everyone widens nobody's guard, so it rides up only
  # when the action has no guard or open_to of its own.
  defp hoist_open_to(action, true) do
    if Map.get(action, "owner_only") == true or Map.get(action, "host_only") == true or
         Map.has_key?(action, "open_to"),
       do: action,
       else: Map.put(action, "open_to", "everyone")
  end

  defp hoist_open_to(action, false), do: action

  defp apply_hoisted_authorization(action, false, false, []), do: action

  defp apply_hoisted_authorization(action, owner_only?, host_only?, roles) do
    cond do
      # An author guard on the action is the intent of record.
      Map.get(action, "owner_only") == true or Map.get(action, "host_only") == true or
          is_list(Map.get(action, "allowed_roles")) ->
        action

      # The NARROWER guard wins when a sequence carries both: hoisting is
      # reading intent off steps that authorize nothing, and reading it too
      # generously would widen who may run the whole action.
      owner_only? ->
        Map.put(action, "owner_only", true)

      host_only? ->
        Map.put(action, "host_only", true)

      true ->
        Map.put(action, "allowed_roles", roles)
    end
  end

  # Only the unconditional chain: a sequence's steps, and the steps of any
  # sequence nested inside it. Branch bodies are deliberately not walked.
  defp nested_steps(action) when is_map(action) do
    direct =
      action
      |> Map.get("steps")
      |> List.wrap()
      |> Enum.filter(&is_map/1)

    direct ++ Enum.flat_map(direct, &nested_steps/1)
  end

  defp nested_steps(_other), do: []

  defp collect_nested_authorization([], owner_only?, host_only?, roles),
    do: {owner_only?, host_only?, roles}

  defp collect_nested_authorization([step | rest], owner_only?, host_only?, roles) do
    owner_only? = owner_only? or Map.get(step, "owner_only") == true
    host_only? = host_only? or Map.get(step, "host_only") == true

    roles =
      case Map.get(step, "allowed_roles") do
        list when is_list(list) -> roles ++ Enum.filter(list, &is_binary/1)
        _ -> roles
      end

    collect_nested_authorization(rest, owner_only?, host_only?, roles)
  end

  defp strip_nested_authorization(action) when is_map(action) do
    update_present(action, "steps", fn
      steps when is_list(steps) -> Enum.map(steps, &strip_step_authorization/1)
      other -> other
    end)
  end

  defp strip_nested_authorization(other), do: other

  defp strip_step_authorization(step) when is_map(step) do
    step
    |> Map.drop(["owner_only", "host_only", "allowed_roles", "open_to"])
    |> strip_nested_authorization()
  end

  defp strip_step_authorization(other), do: other

  def payload_derivation_repair(ast) when is_map(ast) do
    known =
      MapSet.union(
        ast |> Map.get("state") |> keys_of() |> MapSet.new(),
        ast |> Map.get("derived_keys") |> keys_of() |> MapSet.new()
      )

    ast
    |> update_present("actions", fn
      actions when is_map(actions) ->
        Map.new(actions, fn {id, a} -> {id, hoist_action_steps(pd_node(a, known))} end)

      other ->
        other
    end)
    |> update_present("triggers", fn
      triggers when is_list(triggers) ->
        Enum.map(triggers, fn
          %{} = trig -> update_present(trig, "do", &pd_steps(&1, known))
          other -> other
        end)

      other ->
        other
    end)
  end

  def payload_derivation_repair(ast), do: ast

  defp keys_of(m) when is_map(m), do: Map.keys(m)
  defp keys_of(_), do: []

  # A top-level action that expanded into several steps becomes a sequence,
  # carrying its authorization keys up with it (a guard on the original must not
  # be lost, and authorize_action reads only the NAMED action's top level).
  defp hoist_action_steps([single]), do: single

  defp hoist_action_steps([first | _] = steps) when is_list(steps) do
    %{"type" => "sequence", "steps" => steps}
    |> copy_auth_from(first)
  end

  defp hoist_action_steps(other), do: other

  defp copy_auth_from(seq, %{} = src) do
    Enum.reduce(~w(owner_only host_only open_to allowed_roles own_only), seq, fn key, acc ->
      case Map.get(src, key) do
        nil -> acc
        v -> Map.put(acc, key, v)
      end
    end)
  end

  defp copy_auth_from(seq, _), do: seq

  defp pd_steps(steps, known) when is_list(steps), do: Enum.flat_map(steps, &pd_node(&1, known))
  defp pd_steps(other, _known), do: other

  # Returns a LIST of steps: a repaired write may expand into two (the original
  # payload minus the accumulator field, then the increment).
  defp pd_node(node, known) when is_map(node) do
    node =
      node
      |> update_present("steps", &pd_steps(&1, known))
      |> update_present("on_true", &pd_steps(&1, known))
      |> update_present("on_false", &pd_steps(&1, known))
      |> update_present("on_fire", &pd_steps(&1, known))
      |> update_present("do", &pd_steps(&1, known))
      |> update_present("cases", fn
        cases when is_map(cases) ->
          Map.new(cases, fn
            {k, steps} when is_list(steps) -> {k, pd_steps(steps, known)}
            {k, other} -> {k, other}
          end)

        other ->
          other
      end)

    split_accumulator_payload(node, known)
  end

  defp pd_node(node, _known), do: [node]

  defp split_accumulator_payload(node, known) do
    payload_key = Enum.find(@payload_write_keys, fn k -> is_map(Map.get(node, k)) end)

    with key when is_binary(key) <- payload_key,
         payload = Map.get(node, key),
         {field, spec} <- Enum.find(payload, fn {_f, v} -> derivation_spec?(v) end),
         {:ok, op, delta} <- accumulator_delta(spec["expression"], field, known),
         step when is_map(step) <- increment_step(node, field, op, delta) do
      rest = Map.delete(payload, field)

      if map_size(rest) == 0 do
        [step]
      else
        [Map.put(node, key, rest), step]
      end
    else
      _ -> [node]
    end
  end

  defp derivation_spec?(%{"from" => from}) when is_binary(from), do: true
  defp derivation_spec?(_), do: false

  # `<accumulator> + <delta>` / `<accumulator> - <delta>` -> {:ok, :inc|:dec, delta}.
  # The accumulator MUST be on the left: "delta - current" is not a decrement.
  defp accumulator_delta(expr, field, known) when is_binary(expr) do
    with false <- String.contains?(expr, "(") or String.contains?(expr, ")"),
         {:ok, op, left, right} <- single_additive(expr),
         true <- accumulator?(left, field, known),
         false <- accumulator?(right, field, known),
         true <- resolvable_delta?(right, known) do
      {:ok, op, right}
    else
      _ -> :error
    end
  end

  defp accumulator_delta(_expr, _field, _known), do: :error

  defp single_additive(expr) do
    plus = length(String.split(expr, "+")) - 1
    minus = length(String.split(expr, "-")) - 1

    cond do
      plus == 1 and minus == 0 -> halves_additive(expr, "+", :inc)
      minus == 1 and plus == 0 -> halves_additive(expr, "-", :dec)
      true -> :error
    end
  end

  defp halves_additive(expr, sep, op) do
    case String.split(expr, sep, parts: 2) do
      [l, r] ->
        {left, right} = {String.trim(l), String.trim(r)}
        if left == "" or right == "", do: :error, else: {:ok, op, left, right}

      _ ->
        :error
    end
  end

  # Self-referential (path ends in the field being written), or a $state path
  # that resolves to nothing — the model naming a current value that does not
  # exist. Both mean "the value this row already has".
  defp accumulator?(side, field, known) do
    with true <- String.starts_with?(side, "$state."),
         path = String.replace_prefix(side, "$state.", ""),
         segments = String.split(path, ".") do
      List.last(segments) == field or not MapSet.member?(known, List.first(segments))
    else
      _ -> false
    end
  end

  # The delta must be a plain reference or number — never an undefined $state
  # path, which would make BOTH sides accumulators and the intent unknowable.
  defp resolvable_delta?(side, known) do
    cond do
      Regex.match?(~r/^-?\d+(?:\.\d+)?$/, side) -> true
      String.starts_with?(side, "$local.") -> true
      String.starts_with?(side, "$action_payload") -> true
      String.starts_with?(side, "$item.") -> true
      String.starts_with?(side, "$state.") -> MapSet.member?(known, state_root(side))
      true -> false
    end
  end

  defp state_root(side) do
    side |> String.replace_prefix("$state.", "") |> String.split(".") |> List.first()
  end

  defp increment_step(node, field, op, delta) do
    {kind, target_key, target} =
      cond do
        is_binary(node["collection"]) -> {"collection", "collection", node["collection"]}
        is_binary(node["target"]) -> {"array", "target", node["target"]}
        true -> {nil, nil, nil}
      end

    if kind == nil do
      nil
    else
      base = %{
        "type" => "#{kind}_#{if op == :inc, do: "increment", else: "decrement"}_field",
        target_key => target,
        "field" => field,
        "by" => delta
      }

      base
      |> put_if_binary("match_key", node["match_key"])
      |> put_if_present("match_value", node["match_value"])
      |> put_if_present("match", node["match"])
      |> copy_auth_from(node)
    end
  end

  defp put_if_binary(map, key, v) when is_binary(v), do: Map.put(map, key, v)
  defp put_if_binary(map, _key, _v), do: map
end
