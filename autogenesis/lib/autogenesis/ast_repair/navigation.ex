defmodule Autogenesis.AstRepair.Navigation do
  @moduledoc """
  Navigation and screen repairs: built-in navigate verbs, EditInline saves, gating vocabulary, screen-nav keys, nav integrity, guest-unusable navs, focused screens, bare binding roots, durable binds, EditInline payload reads.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """

  import Autogenesis.AstRepair.Walk

  # ====================================================================
  # BUILT-IN-VERB NAVIGATION — models reference action_id "navigate" /
  # "go_to_x" as if navigation were a built-in verb (screen in the payload)
  # WITHOUT defining the action, burning a fix_code round on an integrity
  # error. Intent is unambiguous when the node names a screen that exists:
  # rewrite the node to a synthesized per-screen action. Preconditions make
  # this zero-risk — it only touches action_ids that are (a) undefined,
  # (b) navigation-shaped by name, (c) carrying a REAL screen target.
  # Walks UI trees only (screens/ui), never state or actions themselves.
  # ====================================================================
  @nav_name_re ~r/^(navigate|nav$|nav_|go_?to|goto|open_?screen|show_?screen|go_?back|back_?to|back$)/i

  # ====================================================================
  # GATING VOCAB NORMALIZATION — the renderer's role-VIEW gate on a UI node is
  # "visible_roles" (a string list; the owner is always a superuser). The model
  # also reaches for "owner_only":true or a bare string "roles":[...] ON A NODE
  # to mean the same thing — both of which the node renderer SILENTLY IGNORES,
  # so the intended gate never applies (a live leak class). Fold them onto
  # visible_roles so the gate actually renders, AND so ast_integrity's
  # visible_roles -> host_only propagation secures the actions behind it.
  #
  # SCOPE: genuine UI nodes only. AstWalker.map_ast never visits the top-level
  # "roles" DEFINITIONS map, "nav" items (whose own "roles" gate is honored),
  # or the "actions" map (whose owner_only/host_only stay the action-security
  # keywords) — so each of those keeps its distinct meaning. A role-DEFINITION
  # list is entries of MAPS ({id,...}); a gate is entries of STRINGS — we fold
  # ONLY the string form, which also leaves MemberPicker untouched
  # (belt-and-suspenders: that type is excluded outright).
  # ====================================================================
  @role_def_components ~w(MemberPicker)

  # EVERY nav item needs an icon. The bar renders icon-over-label, so a single
  # item without one sits visibly shorter and misaligned from its neighbours --
  # it reads as a rendering bug, not as a style choice. Models drop the prop
  # when they reach for a noun the closed icon vocabulary lacks (there was no
  # "inventory" until recently), so infer one from the label/screen name rather
  # than leaving the hole. Never overwrites an icon the model did supply.
  @nav_icon_keywords [
    {~r/home|dashboard|overview|main|today/i, "home"},
    {~r/inventor|stock|supply|supplies|product|catalog/i, "inventory"},
    {~r/sell|sale|shop|store|checkout|order|buy|cart|pos\b/i, "cart"},
    {~r/histor|past|log\b|record|transaction|receipt/i, "history"},
    {~r/setting|config|admin|prefer/i, "settings"},
    {~r/profile|account|member|people|team|roster|player|guest/i, "user"},
    {~r/message|chat|comment|inbox|thread/i, "chat"},
    {~r/calendar|schedule|event|agenda|booking|shift/i, "calendar"},
    {~r/task|todo|to_do|checklist|chore|job/i, "check"},
    {~r/stat|report|analytic|chart|metric|insight|leaderboard|score/i, "chart"},
    {~r/money|payment|expense|budget|cost|price|revenue|financ|split|tip/i, "dollar"},
    {~r/map|location|place|route|trip|where/i, "map"},
    {~r/photo|gallery|image|picture|album/i, "image"},
    {~r/note|doc|file|form|entry/i, "notes"},
    {~r/alert|notif|remind/i, "bell"},
    {~r/search|find|browse|explore|discover/i, "search"},
    {~r/star|favorite|saved|wish|reward/i, "star"},
    {~r/food|menu|recipe|meal|restaurant|grocer/i, "restaurant"}
  ]

  # ====================================================================
  # SCREEN ROLES — focused task screens become present:"sheet" overlays.
  #
  # A create/edit/log/detail screen belongs OVER its parent (an adaptive sheet),
  # not as a full nav destination. This pass marks such screens present:"sheet"
  # and drops their nav item. It is deliberately CONSERVATIVE:
  #   * NAME-based only (add/new/create/edit/update/log/entry/compose/record/
  #     detail/view/item) — never input-sniffing, so a primary list that merely
  #     holds a search box is not mis-migrated;
  #   * requires an existing inbound navigate edge, so dropping the nav item can
  #     never orphan the screen (reachability preserved);
  #   * never touches the initial screen, a role home, or a settings/manage
  #     config home (those STAY nav destinations).
  # Also normalizes an unknown "present" value to a plain screen.
  # ====================================================================

  @focused_name_re ~r/(^|_)(add|new|create|edit|update|log|entry|compose|record|detail|view|item)(_|$)/i
  @config_name_re ~r/(setting|manage|admin|config|account)/i

  # ====================================================================
  # BARE BINDING ROOTS — "$apoel_row.points" where apoel_row is a real
  # state/derived key: the model dropped the "$state." namespace. The
  # renderer resolves nothing (empty Stat cards, blank charts), and
  # StateBindingValidator can't flag it — the root IS a valid key name.
  # Unambiguous to repair: "$<key>" -> "$state.<key>" when <key> is a
  # declared state/derived key AND isn't shadowed by a List iterator name
  # or a reserved root. Word-boundary anchored; skips shadowed keys
  # entirely rather than guessing scope.
  # ====================================================================
  @reserved_binding_roots ~w(state derived local context action_payload item payload)

  # ====================================================================
  # DURABLE-BIND NORMALIZATION. Currently / VideoEmbed / PhotoGallery /
  # AudioPlayer bind owner-writable DURABLE content: their writes go through
  # owner-gated channel paths (currently_add / update_owner_field) that write
  # SHARED app_state under the RAW key, and the renderer reads them back as
  # $state.<key>. A generated "$local.<key>" bind therefore splits the pair —
  # the write lands in app_state under the LITERAL string "$local.<key>",
  # the read watches per-client $local, and the component stays empty forever
  # with zero errors anywhere (the "$local.currently" ghost-rows bug).
  # Unambiguous to repair: these components have exactly one correct binding
  # namespace, so "$local."/"$state." prefixes are stripped to the bare state
  # key (bare = $state by renderer convention). Currently with NO bind renders
  # nothing at all — also always a mistake, with one canonical answer: the
  # starter templates' "currently" key. The renderer and channel normalize
  # the same way for ASTs that predate this repair.
  # ====================================================================
  @durable_bind_components ~w(Currently VideoEmbed PhotoGallery AudioPlayer MediaCard)

  # ====================================================================
  # EDITINLINE SELF-SAVE — an EditInline carrying a durable "bind" ($state.x)
  # but no working save action gets its owner-gated update_state synthesized
  # from the bind: target the bind, read $action_payload.value, gate owner_only
  # (or open_to / no gate when an explicit guest "roles" is set). We also mirror
  # bind -> "value" so the field still DISPLAYS its current durable value, and
  # drop the now-consumed "bind". Runs before propagate_owner_only_visibility so
  # the synthesized owner_only gate flows onto the affordance's visibility.
  # ====================================================================
  def synthesize_editinline_saves(ast) when is_map(ast) do
    actions =
      case Map.get(ast, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    {new_screens, actions} = walk_synth_edit(Map.get(ast, "screens", %{}), actions)
    {new_ui, actions} = walk_synth_edit(Map.get(ast, "ui"), actions)

    ast
    |> Map.put("screens", new_screens)
    |> then(fn a -> if new_ui == nil, do: a, else: Map.put(a, "ui", new_ui) end)
    |> Map.put("actions", actions)
  end

  def synthesize_editinline_saves(ast), do: ast

  defp walk_synth_edit(%{} = node, actions) do
    {node, actions} = maybe_synth_edit(node, actions)

    Enum.reduce(node, {%{}, actions}, fn {k, v}, {acc_map, acc_actions} ->
      {new_v, new_actions} = walk_synth_edit(v, acc_actions)
      {Map.put(acc_map, k, new_v), new_actions}
    end)
  end

  defp walk_synth_edit(list, actions) when is_list(list) do
    Enum.map_reduce(list, actions, fn item, acc -> walk_synth_edit(item, acc) end)
  end

  defp walk_synth_edit(other, actions), do: {other, actions}

  defp maybe_synth_edit(%{"type" => "EditInline"} = node, actions) do
    existing = node["action_id"]
    has_action = is_binary(existing) and Map.has_key?(actions, existing)

    with false <- has_action,
         b when is_binary(b) <- node["bind"],
         true <- durable_bind?(b) do
      # An update_state TARGET is the bare state path — "club_name", never
      # "$state.club_name" (bare IS $state; the "$" forms are $local/$context).
      # This emitted the prefixed spelling, which put_target/3 wrote to a flat
      # junk key nothing reads: the pencil appeared, the editor worked, and the
      # value snapped back on submit. put_target/3 now normalizes the prefix too
      # — belt and braces — but the generated action should be right at source,
      # because it is also what an owner reads when auditing the AST.
      target = strip_state_prefix(b)
      synth_id = "edit_" <> sanitize_bind_id(target)

      # HOST, not owner: fixing the event's words is running it (CRUD-PLAN
      # §7.1), the renderer shows the pencil to every host, and a co-host's
      # save used to be refused here. Only a node that names the owner alone
      # keeps the owner's gate.
      gate =
        case node["roles"] do
          ["owner"] ->
            %{"owner_only" => true}

          r when is_list(r) and r != [] ->
            cond do
              Enum.all?(r, &(&1 in ["owner", "host"])) -> %{"host_only" => true}
              "visitor" in r -> %{"open_to" => "everyone"}
              # "participant": everyone on the guest list, which is no gate.
              true -> %{}
            end

          _ ->
            %{"host_only" => true}
        end

      action =
        Map.merge(
          %{
            "type" => "update_state",
            "target" => target,
            "value_source" => "$action_payload.value"
          },
          gate
        )

      node =
        node
        |> Map.put("action_id", synth_id)
        |> Map.put_new("value", b)
        |> Map.delete("bind")

      {node, Map.put_new(actions, synth_id, action)}
    else
      _ -> {node, actions}
    end
  end

  defp maybe_synth_edit(node, actions), do: {node, actions}

  defp durable_bind?(b) when is_binary(b), do: String.starts_with?(b, "$state.")
  defp durable_bind?(_), do: false

  defp sanitize_bind_id(b) do
    b
    |> String.replace_prefix("$state.", "")
    |> String.replace(~r/[^A-Za-z0-9]+/, "_")
    |> String.trim("_")
  end

  def normalize_gating_vocab(ast) when is_map(ast) do
    Autogenesis.AstWalker.map_ast(ast, fn node -> node |> fold_bound_hidden() |> normalize_node_gate() end)
  end

  def normalize_gating_vocab(ast), do: ast

  # "hidden" is the HOST's hide switch (a literal true the block menu sets);
  # the renderer honours `hidden == true` and nothing else, so a BINDING
  # there ("hidden": "$state.done") never hides anything. The doctrine taught
  # that spelling until the doctrine test of Sep 30 2026 – the one correct
  # rewrite is the gate that means it.
  defp fold_bound_hidden(%{"hidden" => "$" <> _ = gate} = node) do
    node
    |> Map.delete("hidden")
    |> Map.put_new("hidden_when", gate)
  end

  defp fold_bound_hidden(node), do: node

  defp normalize_node_gate(%{"visible_roles" => vr} = node) when is_list(vr) and vr != [],
    do: node

  defp normalize_node_gate(%{"type" => type} = node) when type in @role_def_components,
    do: node

  defp normalize_node_gate(%{} = node) do
    cond do
      node["owner_only"] == true ->
        Map.put(node, "visible_roles", ["owner"])

      is_list(node["roles"]) and node["roles"] != [] and
          Enum.all?(node["roles"], &is_binary/1) ->
        node
        |> Map.put("visible_roles", node["roles"])
        |> Map.delete("roles")

      true ->
        node
    end
  end

  defp normalize_node_gate(node), do: node

  def synthesize_navigate_actions(ast) do
    screens =
      case Map.get(ast, "screens") do
        m when is_map(m) -> m |> Map.keys() |> Enum.map(&to_string/1) |> MapSet.new()
        _ -> MapSet.new()
      end

    actions =
      case Map.get(ast, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    if MapSet.size(screens) == 0 do
      ast
    else
      {new_screens, actions} =
        walk_synth_nav(Map.get(ast, "screens", %{}), actions, screens)

      {new_ui, actions} = walk_synth_nav(Map.get(ast, "ui"), actions, screens)

      ast
      |> Map.put("screens", new_screens)
      |> then(fn a -> if new_ui == nil, do: a, else: Map.put(a, "ui", new_ui) end)
      |> Map.put("actions", actions)
    end
  end

  defp walk_synth_nav(%{} = node, actions, screens) do
    {node, actions} = maybe_synth_nav(node, actions, screens)

    Enum.reduce(node, {%{}, actions}, fn {k, v}, {acc_map, acc_actions} ->
      {new_v, new_actions} = walk_synth_nav(v, acc_actions, screens)
      {Map.put(acc_map, k, new_v), new_actions}
    end)
  end

  defp walk_synth_nav(list, actions, screens) when is_list(list) do
    Enum.map_reduce(list, actions, fn item, acc -> walk_synth_nav(item, acc, screens) end)
  end

  defp walk_synth_nav(other, actions, _screens), do: {other, actions}

  # NAVIGATE_TO SHORTHAND — a node (Button, ListRow, Tile…) with "navigate_to":
  # "<screen>" and no action_id is the "just go to that screen" case that the
  # model kept spelling as a one-line "go_<screen>" navigate action. Synthesize
  # the shared nav_to_<screen> action and point the node at it. Only fires for a
  # REAL screen and only when there's no explicit action_id to respect.
  defp maybe_synth_nav(%{"navigate_to" => screen} = node, actions, screens)
       when is_binary(screen) and not is_map_key(node, "action_id") do
    if MapSet.member?(screens, screen) do
      synth_id = "nav_to_" <> screen

      {
        node |> Map.put("action_id", synth_id) |> Map.delete("navigate_to"),
        Map.put_new(actions, synth_id, %{"type" => "navigate", "screen" => screen})
      }
    else
      {node, actions}
    end
  end

  defp maybe_synth_nav(%{"action_id" => id} = node, actions, screens) when is_binary(id) do
    cond do
      Map.has_key?(actions, id) ->
        {node, actions}

      not Regex.match?(@nav_name_re, id) ->
        {node, actions}

      true ->
        case nav_target(node, screens) do
          nil ->
            {node, actions}

          screen ->
            synth_id = "nav_to_" <> screen

            {
              Map.put(node, "action_id", synth_id),
              Map.put_new(actions, synth_id, %{"type" => "navigate", "screen" => screen})
            }
        end
    end
  end

  defp maybe_synth_nav(node, actions, _screens), do: {node, actions}

  # The screen the node is trying to reach: its own "screen" prop, or the
  # payload's "screen" field, or a bare-string payload. Must be a REAL
  # screen — otherwise leave it for the validator (fix_code needs intent).
  defp nav_target(node, screens) do
    payload_screen =
      case node["action_payload"] do
        %{"screen" => s} -> s
        s when is_binary(s) -> s
        _ -> nil
      end

    [node["screen"], payload_screen]
    |> Enum.find(fn s -> is_binary(s) and MapSet.member?(screens, s) end)
  end

  # ====================================================================
  # SCREEN-NAV KEY — screen switching mis-wired to the wrong $local key.
  #
  # A VERY common generation slip (and a nasty one — the app renders fine but
  # NOTHING navigates, so a normal user is just stuck): the model builds separate
  # SCREENS but switches them with an update_state onto "$local.active_tab" (the
  # Tabs-component pattern) instead of the screen key "$local.__screen__" the
  # renderer actually reads. Every tile/back tap then writes a key nothing
  # observes. `synthesize_navigate_actions` misses it because the action IS
  # defined (it's a real update_state), so nothing repoints it.
  #
  # Detect it structurally and repair for free: an update_state action driven by
  # $action_payload, writing a $local key that NO Tabs/TabPanel reads, whose
  # CALLERS pass screen names → repoint its target at "$local.__screen__". Unknown
  # payloads (e.g. a "dashboard" back button) are harmless — __screen__ falls back
  # to the initial screen for a name that isn't a screen.
  # ====================================================================
  def fix_screen_nav_target(ast) do
    screens =
      case Map.get(ast, "screens") do
        m when is_map(m) -> m |> Map.keys() |> Enum.map(&to_string/1) |> MapSet.new()
        _ -> MapSet.new()
      end

    actions = Map.get(ast, "actions")

    if MapSet.size(screens) < 2 or not is_map(actions) do
      ast
    else
      payloads = collect_nav_payloads(ast)
      tab_keys = collect_tab_read_keys(ast, MapSet.new())

      fixed =
        Map.new(actions, fn {id, action} ->
          {id, repoint_nav_action(action, Map.get(payloads, id, []), screens, tab_keys)}
        end)

      Map.put(ast, "actions", fixed)
    end
  end

  # action_id => [payload strings] passed by any node in the tree.
  defp collect_nav_payloads(ast) do
    ast
    |> collect_payload_pairs([])
    |> Enum.reduce(%{}, fn {id, p}, acc -> Map.update(acc, id, [p], &[p | &1]) end)
  end

  defp collect_payload_pairs(%{} = node, acc) do
    acc =
      case {node["action_id"], node["action_payload"]} do
        {id, p} when is_binary(id) and is_binary(p) -> [{id, p} | acc]
        _ -> acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_payload_pairs(v, a) end)
  end

  defp collect_payload_pairs(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_payload_pairs/2)

  defp collect_payload_pairs(_other, acc), do: acc

  # "$local.x" keys READ as a tab selection (active_tab / current_tab) — a real
  # Tabs setup we must never touch.
  defp collect_tab_read_keys(%{} = node, acc) do
    acc =
      [node["active_tab"], node["current_tab"]]
      |> Enum.reduce(acc, fn v, a ->
        if is_binary(v) and String.starts_with?(v, "$local."),
          do: MapSet.put(a, v),
          else: a
      end)

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_tab_read_keys(v, a) end)
  end

  defp collect_tab_read_keys(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, fn item, a -> collect_tab_read_keys(item, a) end)

  defp collect_tab_read_keys(_other, acc), do: acc

  defp repoint_nav_action(
         %{"type" => "update_state", "target" => target, "value_source" => "$action_payload"} =
           action,
         payloads,
         screens,
         tab_keys
       )
       when is_binary(target) do
    cond do
      not String.starts_with?(target, "$local.") -> action
      target == "$local.__screen__" -> action
      MapSet.member?(tab_keys, target) -> action
      not screen_majority?(payloads, screens) -> action
      true -> Map.put(action, "target", "$local.__screen__")
    end
  end

  defp repoint_nav_action(action, _payloads, _screens, _tab_keys), do: action

  # ≥1 caller payload and at least half are real screen names — the signal that
  # this action switches screens rather than writing data / a tab.
  defp screen_majority?(payloads, screens) do
    hits = Enum.count(payloads, fn p -> MapSet.member?(screens, p) end)
    hits > 0 and hits * 2 >= length(payloads)
  end

  # ====================================================================
  # NAV INTEGRITY — the top-level "nav" shell must point at REAL screens.
  #
  # A nav item whose "screen" doesn't exist navigates nowhere: the renderer
  # falls back to the initial screen, so the tab reads (say) "Rewards" but shows
  # Home — a mislabeled destination, which is worse UX than no tab. So REPAIR
  # first (fuzzy-map a near-miss like "rewards"→"reward" or "Home"→"home" to the
  # real screen), and only DROP items that are truly unresolvable or screenless.
  # If nothing survives, or the app has <2 screens, drop the "nav" entirely (a
  # one-destination shell is noise) — buildPinnedNav then renders nothing.
  # ====================================================================
  # ====================================================================
  # NO TAB BAR (COMPONENT-CONTRACT-PLAN §3, owner, Sep 24 2026)
  #
  # An event is a page, never an app: there is no pinned tab bar at all, so
  # ANY "nav" is dropped – not only the one-guest-tab shape below, which was
  # the first rule of this kind. Each screen the bar was the only way into
  # gets a DOOR on the Plans page, exactly as below; the Memories page needs
  # none (the platform shows it once the event is over).
  #
  # The earlier rule, kept for its reasoning:
  #
  # A NAV THE GUESTS CANNOT USE (NAV-PLAN §3)
  #
  # An event is ONE page by default, and a second screen has to earn a
  # permanent slot in the shell. The shape that never earns it is a bar whose
  # only real destination is the host's own admin tab: the guest sees a tab
  # strip that cannot take them anywhere, and the host's room is the one thing
  # behind it. 47 of the 68 offerable exemplars now carry no nav at all, and
  # the five that used to ship one public tab plus a gated "Manage" were the
  # measurement that produced this rule.
  #
  # So when the guest-visible items come to one or none, drop the bar and put
  # each screen that the bar was the only way into behind a DOOR on the entry
  # screen — host-gated when its nav item was. The door is synthesized rather
  # than left to the model because dropping the nav would otherwise orphan the
  # screen, and an unreachable screen is an AstIntegrityValidator error: a
  # whole fix_code pass (a model call, a cold prefix) spent on an edge the
  # platform can wire itself. The back journey needs nothing — a PageHeader
  # renders the platform's own back control whenever there is a screen trail
  # to unwind (see _pageHeader), which is why no exemplar authors one.
  # ====================================================================
  def collapse_host_only_nav(ast) when is_map(ast) do
    case Map.get(ast, "nav") do
      %{"items" => items} when is_list(items) and items != [] ->
        entry = entry_screen_name(ast)
        edges = navigate_edge_targets(ast)
        memories = Autogenesis.EventPages.after_screen()

        orphans =
          items
          |> Enum.filter(fn it ->
            name = to_string(Map.get(it, "screen") || "")
            name not in ["", entry, memories] and not MapSet.member?(edges, name)
          end)
          # REVERSED so that inserting each at the same index leaves the
          # doors in the order the nav listed them.
          |> Enum.reverse()

        Enum.reduce(orphans, Map.delete(ast, "nav"), &wire_nav_door/2)

      %{} ->
        Map.delete(ast, "nav")

      _ ->
        ast
    end
  end

  def collapse_host_only_nav(ast), do: ast

  # ====================================================================
  # NEXT UP NEVER TAKES THE OPENING (walk, Journey 16). Added to a series,
  # the next-one block landed first, above the opening banner – which then
  # stopped being the page's opening: the event's name sank into a card under
  # a white "Next up" card and the artwork floated above both. A model-placed
  # NextUp leading a screen whose next block is the opening (a PageHeader, or
  # a Band with a background) goes right after it. A host who drags it there
  # by hand is never second-guessed – this runs on what a model wrote.
  # ====================================================================
  def next_up_after_opening(%{"screens" => %{} = screens} = ast) do
    Map.put(ast, "screens", Map.new(screens, fn {k, s} -> {k, next_up_after_opening_screen(s)} end))
  end

  def next_up_after_opening(ast), do: ast

  defp next_up_after_opening_screen(%{"children" => [%{"type" => "NextUp"} = next, second | rest]} = screen) do
    if opening?(second), do: Map.put(screen, "children", [second, next | rest]), else: screen
  end

  defp next_up_after_opening_screen(screen), do: screen

  defp opening?(%{"type" => "PageHeader"}), do: true
  defp opening?(%{"type" => "Band", "background" => bg}) when is_binary(bg) and bg != "none", do: true
  defp opening?(_), do: false

  # A nav item only the hosting team sees. "roles" is reserved for nav-item
  # gates and "owner" there admits every host (_navItemAllowed), so either
  # spelling counts.
  defp host_only_nav_item?(%{} = it) do
    roles = Map.get(it, "roles")
    vis = to_string(Map.get(it, "visible_when") || "")

    (is_list(roles) and roles != []) or String.contains?(vis, "is_host") or
      String.contains?(vis, "is_owner")
  end

  defp host_only_nav_item?(_), do: false

  defp entry_screen_name(ast) do
    case String.trim(to_string(Map.get(ast, "initial_screen") || "")) do
      "" ->
        case Map.get(ast, "screens") do
          m when is_map(m) and map_size(m) > 0 ->
            m |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort() |> List.first()

          _ ->
            ""
        end

      name ->
        name
    end
  end

  defp wire_nav_door(item, ast) do
    screen = to_string(Map.get(item, "screen") || "")
    entry = entry_screen_name(ast)
    screens = Map.get(ast, "screens")

    if is_map(screens) and is_map(Map.get(screens, screen)) and
         is_map(Map.get(screens, entry)) do
      page = Map.get(screens, entry)
      kids = Map.get(page, "children")
      kids = if is_list(kids), do: kids, else: []
      id = "nav_to_" <> screen

      door = %{
        "type" => "Button",
        "label" => door_label(item, Map.get(screens, screen)),
        "icon" => nav_door_icon(item),
        "variant" => "ghost",
        "size" => "sm",
        "action_id" => id
      }

      door =
        if host_only_nav_item?(item),
          do: Map.put(door, "visible_when", "$context.is_host"),
          else: door

      actions = Map.get(ast, "actions")
      actions = if is_map(actions), do: actions, else: %{}

      ast
      |> Map.put(
        "actions",
        Map.put_new(actions, id, %{"type" => "navigate", "screen" => screen})
      )
      |> Map.put(
        "screens",
        Map.put(
          screens,
          entry,
          Map.put(page, "children", List.insert_at(kids, min(1, length(kids)), door))
        )
      )
    else
      ast
    end
  end

  # The door and the room say the same thing: the nav item's own label first
  # (it is what the host was already reading), then the screen's own header.
  defp door_label(item, page) do
    from_item = String.trim(to_string(Map.get(item, "label") || ""))

    cond do
      from_item != "" -> from_item
      true -> screen_header_title(page) || "Manage"
    end
  end

  defp nav_door_icon(item) do
    case String.trim(to_string(Map.get(item, "icon") || "")) do
      "" -> "settings"
      icon -> icon
    end
  end

  defp screen_header_title(page) when is_map(page) do
    case Map.get(page, "children") do
      [%{"type" => type} = head | _] when type in ["PageHeader", "Toolbar"] ->
        case String.trim(to_string(Map.get(head, "title") || "")) do
          "" -> nil
          title -> title
        end

      _ ->
        nil
    end
  end

  defp screen_header_title(_), do: nil

  def fix_nav_integrity(ast) do
    case Map.get(ast, "nav") do
      %{"items" => items} = nav when is_list(items) ->
        screens = nav_screen_names(ast)

        if length(screens) < 2 do
          Map.delete(ast, "nav")
        else
          norm_map = Map.new(screens, fn s -> {normalize_screen_name(s), s} end)

          kept =
            items
            |> Enum.map(&resolve_nav_item(&1, screens, norm_map))
            |> Enum.reject(&is_nil/1)
            |> Enum.map(&backfill_nav_icon/1)

          if kept == [],
            do: Map.delete(ast, "nav"),
            else: Map.put(ast, "nav", Map.put(nav, "items", kept))
        end

      _ ->
        ast
    end
  end

  defp backfill_nav_icon(%{} = it) do
    case it |> Map.get("icon") |> to_string() |> String.trim() do
      "" ->
        hay = "#{Map.get(it, "label", "")} #{Map.get(it, "screen", "")}"

        icon =
          Enum.find_value(@nav_icon_keywords, "list", fn {re, name} ->
            if Regex.match?(re, hay), do: name
          end)

        Map.put(it, "icon", icon)

      _ ->
        it
    end
  end

  defp backfill_nav_icon(it), do: it

  defp nav_screen_names(ast) do
    case Map.get(ast, "screens") do
      m when is_map(m) -> m |> Map.keys() |> Enum.map(&to_string/1)
      _ -> []
    end
  end

  # Keep the item as-is when its screen is real; fuzzy-remap a near-miss to the
  # real screen; drop it (nil) when there's no screen or no resolvable match.
  defp resolve_nav_item(%{"screen" => s} = it, screens, norm_map) when is_binary(s) do
    cond do
      s in screens -> it
      true -> (Map.get(norm_map, normalize_screen_name(s)) || nil) |> put_item_screen(it)
    end
  end

  defp resolve_nav_item(_it, _screens, _norm_map), do: nil

  defp put_item_screen(nil, _it), do: nil
  defp put_item_screen(real, it), do: Map.put(it, "screen", real)

  def rearchitect_focused_screens(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 1 ->
        protected =
          MapSet.new([
            to_string(Map.get(ast, "initial_screen") || ""),
            Autogenesis.EventPages.after_screen()
          ])

        edge_targets = navigate_edge_targets(ast)

        screens2 =
          Map.new(screens, fn {name, s} ->
            {name, mark_sheet_screen(to_string(name), s, protected, edge_targets)}
          end)

        ast
        |> Map.put("screens", screens2)
        |> drop_sheet_nav_items(screens2)

      _ ->
        ast
    end
  end

  def rearchitect_focused_screens(ast), do: ast

  defp mark_sheet_screen(name, s, protected, edge_targets) when is_map(s) do
    s = normalize_present_value(s)

    cond do
      Map.get(s, "present") == "sheet" -> s
      MapSet.member?(protected, name) -> s
      Regex.match?(@config_name_re, name) -> s
      not MapSet.member?(edge_targets, name) -> s
      Regex.match?(@focused_name_re, name) -> Map.put(s, "present", "sheet")
      true -> s
    end
  end

  defp mark_sheet_screen(_name, s, _protected, _edge_targets), do: s

  # Only "sheet" | "screen" | absent are meaningful; anything else is a typo that
  # would render as a plain screen anyway — drop it so it never trips a gate.
  defp normalize_present_value(s) do
    case Map.get(s, "present") do
      p when p in [nil, "sheet", "screen"] -> s
      _ -> Map.delete(s, "present")
    end
  end

  # Screen names reachable via a navigate/navigate_to/then edge (NOT the nav).
  defp navigate_edge_targets(ast) do
    from_actions =
      ast
      |> Map.get("actions", %{})
      |> Map.values()
      |> Enum.flat_map(&action_navigate_targets/1)

    from_ui =
      ast
      |> Autogenesis.AstRoots.roots()
      |> Enum.flat_map(&node_navigate_targets/1)

    MapSet.new(Enum.map(from_actions ++ from_ui, &to_string/1))
  end

  defp action_navigate_targets(a) when is_map(a) do
    direct =
      case a do
        %{"type" => "navigate", "screen" => s} when is_binary(s) -> [s]
        _ -> []
      end

    then_t = for k <- ["then", "then_navigate"], is_binary(Map.get(a, k)), do: Map.get(a, k)

    nested =
      case Map.get(a, "steps") do
        steps when is_list(steps) -> Enum.flat_map(steps, &action_navigate_targets/1)
        _ -> []
      end

    direct ++ then_t ++ nested
  end

  defp action_navigate_targets(_), do: []

  defp node_navigate_targets(node) when is_map(node) do
    here =
      case Map.get(node, "navigate_to") do
        s when is_binary(s) -> [s]
        _ -> []
      end

    here ++ (node |> Map.values() |> Enum.flat_map(&node_navigate_targets/1))
  end

  defp node_navigate_targets(list) when is_list(list),
    do: Enum.flat_map(list, &node_navigate_targets/1)

  defp node_navigate_targets(_), do: []

  defp drop_sheet_nav_items(ast, screens) do
    case Map.get(ast, "nav") do
      %{"items" => items} = nav when is_list(items) ->
        kept =
          Enum.reject(items, fn it ->
            is_map(it) and is_binary(Map.get(it, "screen")) and
              sheet_screen?(screens, Map.get(it, "screen"))
          end)

        Map.put(ast, "nav", Map.put(nav, "items", kept))

      _ ->
        ast
    end
  end

  defp sheet_screen?(screens, name) do
    case Map.get(screens, name) do
      s when is_map(s) -> Map.get(s, "present") == "sheet"
      _ -> false
    end
  end

  # Case/space/punct-insensitive, singular-ish key for fuzzy screen matching.
  defp normalize_screen_name(s) do
    s
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]/, "")
    |> String.replace_suffix("s", "")
  end

  def normalize_durable_binds(ast) do
    repair_ui_roots(ast, fn
      %{"type" => type} = node when type in @durable_bind_components ->
        case Map.get(node, "bind") do
          "$state." <> key when key != "" ->
            Map.put(node, "bind", key)

          "$local." <> key when key != "" ->
            Map.put(node, "bind", key)

          b when type == "Currently" and (is_nil(b) or b == "") ->
            Map.put(node, "bind", "currently")

          _ ->
            node
        end

      node ->
        node
    end)
  end

  def fix_bare_binding_roots(ast) do
    derived =
      case Map.get(ast, "derived_keys") do
        m when is_map(m) -> Map.keys(m)
        _ -> []
      end

    iterators = collect_iterator_names(ast)

    renames =
      (state_key_names(ast) ++ derived)
      |> Enum.uniq()
      |> Enum.reject(&(&1 in @reserved_binding_roots or &1 in iterators or &1 == ""))
      |> Enum.map(fn k ->
        {Regex.compile!("\\$#{Regex.escape(k)}\\b"), "$state.#{k}"}
      end)

    if renames == [], do: ast, else: rewrite_strings(ast, renames)
  end

  # Iterator names in scope anywhere in the AST ("item" default included) —
  # a bare "$m.x" inside a List template is CORRECT, so any state key that
  # collides with an iterator name is left alone.
  defp collect_iterator_names(ast) do
    ["item" | walk_iterators(ast)] |> Enum.uniq()
  end

  defp walk_iterators(%{} = node) do
    own =
      case {node["type"], node["iterator"]} do
        {"List", it} when is_binary(it) and it != "" -> [it]
        {"List", _} -> ["item"]
        _ -> []
      end

    own ++ Enum.flat_map(Map.values(node), &walk_iterators/1)
  end

  defp walk_iterators(list) when is_list(list), do: Enum.flat_map(list, &walk_iterators/1)
  defp walk_iterators(_), do: []

  def normalize_update_state_values(ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) -> Map.put(ast, "actions", normalize_action_values(actions))
      _ -> ast
    end
  end

  defp normalize_action_values(%{"type" => "update_state"} = action) do
    action =
      if Map.has_key?(action, "value") and not Map.has_key?(action, "value_source") do
        action
        |> Map.put("value_source", action["value"])
        |> Map.delete("value")
      else
        action
      end

    normalize_action_children(action)
  end

  defp normalize_action_values(action) when is_map(action), do: normalize_action_children(action)

  defp normalize_action_values(list) when is_list(list),
    do: Enum.map(list, &normalize_action_values/1)

  defp normalize_action_values(other), do: other

  defp normalize_action_children(action) when is_map(action) do
    Map.new(action, fn {k, v} ->
      if k in ["steps", "on_true", "on_false", "on_fire"],
        do: {k, normalize_action_values(v)},
        else: {k, v}
    end)
  end

  # ====================================================================
  # EDITINLINE PAYLOAD READS — EditInline ALWAYS commits a MAP payload
  # ({"value": <text>} merged with the node's "payload" and optional "field"),
  # but models regularly wire its action like a scalar-payload button:
  # value_source:"$action_payload". That writes the whole map into state, so
  # the field renders as "{value: ...}" and each save nests another wrapper.
  # Unambiguous to repair: inside any action an EditInline fires,
  #   * "value"/"value_source" of exactly "$action_payload" → "$action_payload.value"
  #   * "field" of "$action_payload" (node sets "field")     → "$action_payload.field"
  #   * "match_value" of "$action_payload" when the node's "payload" map has
  #     exactly ONE key k                                    → "$action_payload.k"
  # Idempotent (rewritten strings no longer match) and recursive through
  # sequence steps / conditional branches.
  # ====================================================================
  def fix_editinline_payload_reads(ast) do
    metas = collect_editinline_metas(ast)

    case Map.get(ast, "actions") do
      actions when is_map(actions) and map_size(metas) > 0 ->
        patched =
          Map.new(actions, fn {id, action} ->
            case Map.get(metas, id) do
              nil -> {id, action}
              meta -> {id, rewrite_payload_reads(action, meta)}
            end
          end)

        Map.put(ast, "actions", patched)

      _ ->
        ast
    end
  end
end
