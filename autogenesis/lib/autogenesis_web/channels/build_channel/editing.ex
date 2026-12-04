defmodule AutogenesisWeb.BuildChannel.Editing do
  @moduledoc """
  Edit-mode helpers: the draft session and publish gate, and capture diagnosis.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  require Logger
  import Phoenix.Channel
  alias Autogenesis.Builds
  alias Autogenesis.Sandbox

  # ====================================================================
  # CAPTURE DIAGNOSIS (Edit Mode) — "point at a problem". The owner
  # rubber-bands a region of the rendered app; the client crops the
  # screenshot, uploads it through the validated prompt-upload presign
  # flow (user-namespaced key, magic-byte re-verification on fetch), and
  # hands back {image_url, nids, note}. The vision model looks at the
  # pixels alongside the AST subtrees under the selection and returns
  # {diagnosis, severity, fix_prompt}. STRICTLY READ-ONLY: the fix itself
  # rides the normal evolve → draft → publish gate. Owner-only (spends a
  # vision call and reads the full document) + throttled per socket.
  # ====================================================================

  @diagnose_min_interval_ms 8_000

  # The manager markers this event's shape allows (HOST-PLAN §3b). Each
  # maps to an existing host-gated channel event — nothing new is
  # authorized by the assistant proposing it.
  @manager_kinds ~w(blast remind close_rsvp open_rsvp lock_date next_round details when admit_next chat change call_off back_on cohost artwork custom_address again look)

  # TWO DOORS (owner ruling, Sep 17 2026): the host controls that are not
  # facts – calling it off, co-hosts, the artwork, the custom address, running
  # it again – each one card, checked by `Autogenesis.HostCard` against the
  # build and applied by the tap through the static door's own channel event.
  # SAVED LOOKS (Sep 17 2026) added `look`: one of the owner's saved looks.
  # UX-AUDIT-4 M4 added `add_guest`: somebody on the list by name, any host –
  # the tap is People's own `add_by_name`.
  # UX-AUDIT-5 M5 added `hand_over`: the event to a co-host, the owner's, and
  # only ever when the owner asks (the tap is `offer_host`).
  # ROUND-DAY-PLAN §1 added `round_off`: one round of a series, any host, and
  # only when the host asks – the tap is Event details' own `round_off`.
  # (Sep 25 2026) added `rules`: the host's own moderation rules, any host –
  # the tap is the moderation job's own `set_screen_rules`.
  # TEAMS-PLAN §2 added `team`: who hosts it – the owner or one of their teams.
  @card_marker_kinds ~w(call_off round_off back_on cohost artwork custom_address again look page guest_list add_guest hand_over brand rules lock_place message zoom team)

  # TIME-SHAPE-PLAN §1: the marker kinds that are platform FACT changes. They
  # parse against the build (FactChange.normalize) rather than as bare text,
  # so a card is never shown for a change the server would refuse. `change`
  # is the one taught; `when` and `details` are still read so an older reply
  # shape lands on the same card instead of a second path.
  @fact_marker_kinds ~w(change when details)

  @doc """
  Every kind of card the desk's Ask Mimi can offer – read by
  `Autogenesis.AskDoors`, which routes Make it yours' Ask box by the same
  vocabulary (AI-DOOR audit, Sep 29 2026).
  """
  def card_kinds, do: Enum.uniq(@manager_kinds ++ @card_marker_kinds ++ @fact_marker_kinds ++ ~w(edit automation))

  # Pull [[edit: …]] / [[automation: …]] markers — and, for hosts, the
  # manager markers — out of an assistant reply. Returns {clean_text,
  # [%{"kind" => …, …}]}: edit/automation/remind carry "prompt"; blast
  # carries "audience" + "message"; lock_date carries "date"; change carries
  # "change" + "confirm" (FactChange words); again carries "shape" +
  # "confirm"; close_rsvp / open_rsvp / next_round carry nothing. Tolerant:
  # malformed markers are simply stripped; cap 2 actions.
  # `guest_list` (UX-AUDIT M6) was taught and listed as a card kind but never
  # in this pattern, so the marker could not match and reached the host as
  # raw "[[guest_list]]"; it is here now, beside `add_guest` (UX-AUDIT-4 M4).
  @marker_re ~r/\[\[(edit|automation|blast|remind|close_rsvp|open_rsvp|lock_date|next_round|details|when|admit_next|chat|change|call_off|round_off|back_on|cohost|artwork|custom_address|again|look|page|guest_list|add_guest|hand_over|brand|rules|lock_place|message|zoom|team)(?::\s*([^\]]*))?\]\]/

  # A client-supplied page window, kept inside bounds the server chose.
  # NOTE the parameters are lo/hi rather than min/max: naming them for the
  # Kernel functions used one line later shadows them.
  def clamp_int(value, lo, hi, default) do
    n =
      case value do
        v when is_integer(v) ->
          v

        v when is_binary(v) ->
          case Integer.parse(v) do
            {i, _} -> i
            :error -> default
          end

        _ ->
          default
      end

    n |> Kernel.max(lo) |> Kernel.min(hi)
  end

  @doc """
  COMPONENT-CONTRACT-PLAN §8 – the funnel for a node op from the host's door:
  a platform part's preset (`part_preset_set`), a block into or out of a
  part's slot (`part_slot_filled` / `part_slot_emptied`). Never raises into
  the op it follows.
  """
  def track_parts_and_pages(socket, build, op, path, type, props) do
    base = %{user_id: socket.assigns[:user_id], build_id: build.id}
    style = if op == "set_style" and is_map(props), do: props, else: %{}

    if Map.has_key?(style, "preset") do
      Autogenesis.Funnel.track("part_preset_set", Map.put(base, :props, %{"part" => type, "preset" => to_string(style["preset"] || ""), "door" => "host"}))
    end

    # LLM-CALLS-PLAN E: a host's font on one block (a clear is not a pick).
    case Autogenesis.ThemeTokenValidator.family_value(style["font"]) do
      family when is_binary(family) ->
        Autogenesis.Funnel.track("font_picked", Map.put(base, :props, %{"door" => "edit", "slot" => "block", "block" => type, "family" => family, "kind" => Autogenesis.Fonts.kind_of(family) || "", "how" => "exact"}))

      _ ->
        :ok
    end

    case {op, Enum.find_index(path, &(&1 == "slots"))} do
      {op, i} when op in ["insert", "delete"] and is_integer(i) ->
        event = if op == "insert", do: "part_slot_filled", else: "part_slot_emptied"
        Autogenesis.Funnel.track(event, Map.put(base, :props, %{"slot" => to_string(Enum.at(path, i + 1)), "block" => type}))

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  # SEMANTIC GATE for the one node op that can strand a binding.
  #
  # Every other quick op is structurally safe by inspection: a delete removes
  # a subtree the owner is looking at, a style change is a closed enum table,
  # a sibling swap can't change what any node can see. `move_node` can — it
  # is the only tap-driven op that changes a node's ANCESTRY, and a node's
  # ancestry is what decides whether its `$item` reads resolve. Dragging a
  # row out of a List's template and into the page body produces a perfectly
  # well-formed tree full of bindings that resolve to nothing.
  #
  # So it borrows the gate the model-driven lane already uses
  # (StructuralEdit.no_new_errors/2): run every validator independently
  # before and after, and refuse if the move INTRODUCED anything. A set
  # comparison rather than a pass/fail, because an app that already has
  # errors must still be draggable — the owner is not on the hook for
  # problems the move didn't cause.
  #
  # `flat/1` rather than `run/1` for the same reason StructuralEdit gives:
  # run/1 stops at the first failure in a category, so a new error could hide
  # behind a pre-existing one and land.
  # TO_PAGE (Sep 30 2026) changes ancestry too – a block sent to the other
  # page, or a copy of it there – so it is held to the same gate.
  def node_op_semantics_ok(op, before_ast, after_ast) when op in ["move_node", "to_page"] do
    base = Autogenesis.ValidatorSuite.flat(before_ast)
    now = Autogenesis.ValidatorSuite.flat(after_ast)

    if MapSet.subset?(now, base) do
      :ok
    else
      Logger.info(
        "#{op} refused — introduced: " <>
          inspect(MapSet.difference(now, base) |> Enum.take(3))
      )

      {:error, :unsafe_move}
    end
  end

  # CRUD-PLAN §4E — AN INSERT MAY NOT INTRODUCE A VALIDATOR ERROR EITHER.
  # A block used to be a lone node valid by construction; a fragment brings
  # actions, a load and a pointer, and a quick publish runs no validators, so
  # this gate is the only place a broken insert can be refused.
  def node_op_semantics_ok("insert", before_ast, after_ast) do
    base = Autogenesis.ValidatorSuite.flat(before_ast)
    now = Autogenesis.ValidatorSuite.flat(after_ast)

    if MapSet.subset?(now, base) do
      :ok
    else
      Logger.info("insert refused — introduced: " <> inspect(MapSet.difference(now, base) |> Enum.take(3)))
      {:error, :unsafe_move}
    end
  end

  def node_op_semantics_ok(_op, _before_ast, _after_ast), do: :ok

  @doc """
  THE LAST RSVP IS NOT A BLOCK LIKE ANY OTHER (PRODUCT-FLOW "Edit-mode safety
  rails that aren't there"). The RSVP is a platform primitive with no second
  door: take the only one off the page – deleted, or hidden – and guests have
  nowhere to answer. Most events can live with that, and the host is asked
  first on their device. But when the address or the guest list opens only
  to people who answered, removing it locks every guest out for good, so that
  op is refused with what to change first.

  Checked on every quick op, since a delete and a hide both do it.
  """
  def rsvp_removal_ok(build, before_ast, after_ast) do
    if visible_rsvps(before_ast) > 0 and visible_rsvps(after_ast) == 0 and rsvp_gated?(build),
      do: {:error, :rsvp_needed},
      else: :ok
  end

  @doc "Whether guests have an RSVP to answer (the gate the address rungs need)."
  def has_rsvp?(ast), do: visible_rsvps(ast) > 0

  defp rsvp_gated?(build) do
    Map.get(build, :guest_privacy) in ["rsvp", "approval"] or Map.get(build, :guest_list) in ["rsvp", "approval"]
  end

  defp visible_rsvps(%{"type" => "Rsvp"} = node),
    do: if(node["hidden"] == true, do: 0, else: 1) + visible_rsvps(Map.delete(node, "type"))

  defp visible_rsvps(%{"hidden" => true}), do: 0

  defp visible_rsvps(node) when is_map(node),
    do: node |> Map.drop(["actions", "state"]) |> Map.values() |> Enum.reduce(0, &(visible_rsvps(&1) + &2))

  defp visible_rsvps(list) when is_list(list), do: Enum.reduce(list, 0, &(visible_rsvps(&1) + &2))
  defp visible_rsvps(_), do: 0

  # ====================================================================
  # THEME STAGING — the one draft write behind `draft_theme` (edit mode's
  # restyle) and `apply_look` (a saved look while an edit session is open).
  # Sanitized, merged over the draft's (or the live page's) theme, staged via
  # put_ast (previewable, undoable, published or discarded with the session),
  # broadcast to the owner's devices and recorded as a `draft_theme` edit.
  # Permission is the caller's. `{:ok, new_ast}` | `:error`.
  # ====================================================================
  def stage_theme(build, theme, user_id, meta \\ %{}) when is_map(theme) do
    Autogenesis.Builds.Draft.start(build.id)

    base_json =
      Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build.id)) ||
        build.raw_code

    clean = theme |> Autogenesis.ThemeTokenValidator.sanitize_theme() |> Autogenesis.ThemeTokenValidator.reset_page_fonts()

    with ast when ast != %{} <- AutogenesisWeb.BuildChannel.Support.decode_raw_ast(base_json),
         merged <- Map.merge(Map.get(ast, "theme") || %{}, clean),
         {:ok, encoded} <- Jason.encode(Map.put(ast, "theme", merged)) do
      # A look Make it yours' Ask box asked for carries its ask's token, so
      # the reply's Undo undoes exactly this step (`Draft.undo_ask/2`).
      Autogenesis.Builds.Draft.put_ast(build.id, encoded, "theme", ask: meta["ask"])
      new_ast = Map.put(ast, "theme", merged)

      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:draft_changed, %{build: build, ast: new_ast, can_undo: true, can_redo: false}})

      Autogenesis.EditEvent.record(%{
        user_id: user_id,
        build_id: build.id,
        kind: "draft_theme",
        meta: Map.merge(%{"keys" => Map.keys(clean)}, meta)
      })

      # LLM-CALLS-PLAN E: the page's heading or body font, set by the host.
      for {key, slot} <- [{"heading_font", "heading"}, {"body_font", "body"}],
          family = clean[key],
          is_binary(family) and family != "" do
        Autogenesis.Funnel.track("font_picked", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"door" => "edit", "slot" => slot, "family" => family, "kind" => Autogenesis.Fonts.kind_of(family) || "", "how" => "exact"}
        })
      end

      {:ok, new_ast}
    else
      _ -> :error
    end
  end

  # A LIVE theme write (`DeclaredTheme.declare/2` already wrote raw_code, no
  # version row) repainted on every open page: the same `:ast_swapped` a live
  # version restore sends, so each socket gets its own audience egress. The
  # history list rides along unchanged, pointed at the newest version as a
  # fresh join would be. Nothing to send while the page is still being made.
  def broadcast_live_theme(build_id) do
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_raw_ast(build.raw_code)

    if ast != %{} do
      versions = Sandbox.list_app_versions_for_build(build.id)

      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:ast_swapped,
         %{
           build: build,
           ast: ast,
           versions:
             Enum.map(versions, fn v ->
               %{id: v.id, version_number: v.version_number, prompt: v.prompt, inserted_at: v.inserted_at, changes: Map.get(v, :changes)}
             end),
           latest_index: max(0, length(versions) - 1)
         }})
    end

    :ok
  end

  def draft_time_travel(dir, socket) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "draft_undo") do
      nil ->
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      result =
        case dir do
          :undo -> Autogenesis.Builds.Draft.undo(build.id)
          :redo -> Autogenesis.Builds.Draft.redo(build.id)
        end

      case result do
        {:ok, draft, kind} ->
          # TIME-SHAPE-PLAN §2: FACTS WIN ON EVERY WAY BACK. A step restores
          # the page as it was, not the event: a vote the event no longer owes
          # comes off, one it owes goes back — the same reconcile a version
          # restore runs, folded into this step rather than added as another.
          draft =
            with json when is_binary(json) <- Autogenesis.Builds.Draft.ast_json(draft),
                 reconciled when reconciled != json <- Autogenesis.GroupPicks.reconcile_json(build.id, json),
                 %{} = updated <- Autogenesis.Builds.Draft.reconcile_ast(build.id, reconciled) do
              AutogenesisWeb.BuildChannel.Components.track_restore(build, socket.assigns[:user_id], "draft_#{dir}", json, reconciled)
              updated
            else
              _ -> draft
            end

          # Undoing an evolve step is the acceptance "reverted" signal (the
          # same one the old version-undo button fired).
          if dir == :undo and kind == "evolve" do
            Builds.mark_latest_evolve_reverted(build.id)
          end

          # Effective view after the step: the staged AST, or the published
          # one when the step restored a pristine session.
          effective_ast =
            case Autogenesis.Builds.Draft.ast_json(draft) do
              json when is_binary(json) -> AutogenesisWeb.BuildChannel.Support.decode_raw_ast(json)
              _ -> AutogenesisWeb.BuildChannel.Support.decode_ast(build)
            end

          base =
            case AutogenesisWeb.BuildChannel.Writes.read_app_state(build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)) do
              m when is_map(m) and map_size(m) > 0 -> AutogenesisWeb.BuildChannel.Support.stringify_keys(m)
              _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))
            end

          state = AutogenesisWeb.BuildChannel.Support.draft_view_state(base, draft, effective_ast)
          can_undo = Autogenesis.Builds.Draft.can_undo?(draft)
          can_redo = Autogenesis.Builds.Draft.can_redo?(draft)
          # TIME-SHAPE-PLAN §1: a step may stage or un-stage a fact change.
          fact_lines = AutogenesisWeb.BuildChannel.StagedSettings.lines(build, draft)

          # Other owner devices step too.
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:draft_changed,
             %{
               build: build,
               ast: effective_ast,
               state: state,
               has_changes: Autogenesis.Builds.Draft.has_changes?(draft),
               can_undo: can_undo,
               can_redo: can_redo,
               fact_lines: fact_lines
             }})

          Autogenesis.EditEvent.record(%{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            kind: if(dir == :undo, do: "draft_undo", else: "draft_redo"),
            meta: %{"step_kind" => kind}
          })

          {:reply,
           {:ok,
            %{
              ast: effective_ast,
              state: state,
              has_changes: Autogenesis.Builds.Draft.has_changes?(draft),
              can_undo: can_undo,
              can_redo: can_redo,
              fact_lines: fact_lines,
              # A step may stage or un-stage artwork (WALK-LOG journey 7) –
              # the owner's view of the event after it.
              build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket),
              # …and the page background as the draft now has it (COVER-PLAN
              # §2): the build above is the saved event's.
              ground: draft_ground(build, effective_ast)
            }}, socket}

        :error ->
          {:reply, {:error, %{message: "Nothing to #{dir}."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can edit this event."}},
       socket}
    end

      locked ->
        locked
    end
  end

  @doc """
  COVER-PLAN §2 – the page background worked out from a DRAFT's page tree:
  the background's source and sliders live in the theme, and without this a
  staged change showed only after Save.
  """
  def draft_ground(build, ast) when is_map(ast) do
    Autogenesis.Ground.for_build(%{build | raw_code: Jason.encode!(ast)})
  rescue
    _ -> nil
  end

  def draft_ground(_build, _ast), do: nil

  def do_invite(socket, build, user_id, email, as_cohost, can_invite) do
    if can_invite do
      case Autogenesis.Invites.send(build.id, user_id, email, as_cohost: as_cohost) do
        # UX-AUDIT-3 M3: somebody without an account becomes a co-host once
        # they sign in with this address – the host is told exactly that.
        {:ok, %{"cohost_pending" => true}} ->
          {:reply, {:ok, %{"cohost_pending" => true}}, socket}

        {:ok, _invite} ->
          {:reply, {:ok, %{}}, socket}

        {:error, msg} ->
          {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply,
      {:error,
        %{
          message: "Only the owner or members can invite"
        }}, socket}
    end
  end

  def diagnose_throttled?(socket) do
    case socket.assigns[:last_diagnose_at] do
      t when is_integer(t) ->
        System.monotonic_time(:millisecond) - t < @diagnose_min_interval_ms

      _ ->
        false
    end
  end

  # The stamped subtrees under the owner's selection, so the model sees WHAT
  # the region is made of, not just how it looks. Depth-first; a matched
  # node's descendants aren't matched again (they're already inside it). The
  # platform's nids are stripped from what the model sees (the RUNG-3
  # contract: models never see node identity), and the total JSON payload is
  # budget-capped so a select-everything sweep can't blow the prompt.
  def collect_nid_subtrees(ast, nids) when is_map(ast) and is_list(nids) and nids != [] do
    want = MapSet.new(nids)

    roots =
      case Map.get(ast, "screens") do
        screens when is_map(screens) and map_size(screens) > 0 -> Map.values(screens)
        _ -> [Map.get(ast, "ui")]
      end

    {found, _} = Enum.reduce(roots, {[], want}, fn root, acc -> find_nid_nodes(root, acc) end)

    found
    |> Enum.reverse()
    |> Enum.map(&strip_nids_deep/1)
    |> Enum.reduce({[], 0}, fn node, {acc, size} ->
      json = Jason.encode!(node)

      if size + byte_size(json) > 6_000,
        do: {acc, size},
        else: {[json | acc], size + byte_size(json)}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  def collect_nid_subtrees(_ast, _nids), do: []

  defp find_nid_nodes(%{} = node, {found, want}) do
    nid = Map.get(node, "nid")

    if is_binary(nid) and MapSet.member?(want, nid) do
      {[node | found], MapSet.delete(want, nid)}
    else
      node
      |> Map.values()
      |> Enum.reduce({found, want}, &find_nid_nodes/2)
    end
  end

  defp find_nid_nodes(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &find_nid_nodes/2)

  defp find_nid_nodes(_other, acc), do: acc

  defp strip_nids_deep(%{} = node) do
    node |> Map.delete("nid") |> Map.new(fn {k, v} -> {k, strip_nids_deep(v)} end)
  end

  defp strip_nids_deep(list) when is_list(list), do: Enum.map(list, &strip_nids_deep/1)
  defp strip_nids_deep(other), do: other

  def ask_assistant_guarded(question, params, build, socket) do
    # The per-minute guard exempts the owner; the DAILY ceiling does not – each
    # question is a paid call, and "unlimited" was the one open tap left.
    with :ok <- AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :assistant),
         :ok <- Autogenesis.SpamGuard.check_generation_quota(:assistant, socket.assigns[:user_id]) do
      run_ask_assistant(question, params, build, socket)
    else
      {:error, msg} -> {:reply, {:ok, %{"error" => msg}}, socket}
    end
  end

  defp run_ask_assistant(question, params, build, socket) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    history = Map.get(params, "history", [])

    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    # SAME source of truth as dispatch_action / update_input: the durable
    # Sandbox.Store "app_state", falling back to the AST's initial state.
    #
    # …and the SAME egress chain as every other exit point. This read used to go
    # straight to the raw row: no scopes, no external narrowing, no sticker
    # anonymity. Since the answer is composed by an LLM over whatever it is
    # handed, an unprojected read here is a paraphrasing channel around the
    # projection everything else enforces — "summarise the signups" would return
    # fields the same viewer cannot see anywhere in the UI. project_for_socket/2
    # no-ops for owners and role-holders, so the owner's assistant is unchanged.
    state =
      (AutogenesisWeb.BuildChannel.Writes.read_app_state(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)) || Map.get(ast, "state", %{}))
      |> AutogenesisWeb.BuildChannel.Support.stringify_keys()
      |> AutogenesisWeb.BuildChannel.Writes.project_for_socket(socket)

    # WALK-LOG journey 4: the thread keeps only prose, so a few turns in the
    # model read its own earlier replies as promises with nothing under them
    # ("I'll watch RSVPs…") and answered the next alert the same way – in
    # words, with no card, so nothing was ever set up. Each earlier reply now
    # says which cards went with it, from the saved thread.
    offered = offered_cards(build_id, user_id)

    norm_history =
      history
      |> Enum.map(fn
        %{"role" => "assistant", "content" => c} -> %{role: "assistant", content: with_offered(c, offered)}
        %{"role" => r, "content" => c} -> %{role: r, content: c}
        _ -> nil
      end)
      |> Enum.reject(&is_nil/1)

    # Read-only call, async so the channel stays responsive while the model
    # thinks (mirrors the llm_prompt effect pattern already in this file).
    _parent = self()
    ref = socket_ref(socket)

    # The prompt, the cards this host may be offered and what a card is
    # checked against – one assembly (`ask_inputs/5`), which the desk's route
    # test dumps too (scripts/desk_test.exs).
    %{llm_opts: llm_opts, ctx: ask_ctx, blocks: ask_blocks} = ask_inputs(build, user_id, ast, state, norm_history)
    manager_actions = ask_ctx.allowed
    card_ctx = ask_ctx.card_ctx
    stream_id = params["stream"]

    # A PICTURE ON THE ASK (owner, Sep 22 2026): one of the host's own
    # uploads, which Mimi sees and can name — "save this as my logo" becomes a
    # brand card carrying its address. Read before the task, so a picture that
    # is not theirs is simply not there rather than an error mid-stream.
    picture = ask_picture(params, user_id)

    Task.start(fn ->
      started = System.monotonic_time(:millisecond)

      # ASSISTANT-BLUEPRINT §3.5: the agent – looks things up, proposes as many
      # cards as the request needs, and streams its words to the desk as it
      # writes them (`assistant_delta`, keyed by the client's `stream` id).
      on_delta = delta_pusher(socket, stream_id)

      result =
        case Autogenesis.AskMimi.run(
               # LLM-CALLS-PLAN C: two cached sections – the same for every
               # event, then this event's.
               ask_blocks,
               norm_history,
               ask_content(question, picture),
               ask_ctx,
               on_delta
             ) do
          {:ok, %{text: text, actions: actions, lookups: lookups} = run} ->
            flush_deltas(socket, stream_id)
            {:ok, text, actions, lookups, Map.get(run, :usage, %{})}

          # The single call is the fallback: an answer late beats none.
          {:error, reason} ->
            Logger.warning("Ask Mimi agent fell back: #{inspect(reason)}")

            case Autogenesis.RuntimeLLM.answer(question, ast, state, llm_opts) do
              {:ok, text} ->
                {clean, actions} = extract_assistant_actions(text, manager_actions, card_ctx)
                {:ok, clean, actions, 0, %{}}

              {:error, message} ->
                {:error, message}
            end
        end

      reply =
        case result do
          {:ok, text, actions, lookups, usage} ->
            # A stored thread keeps only the prose; markers are only ever read
            # from old threads now.
            # A {platform: …} note copied from the thread is not the host's to read.
            clean = text |> String.replace(@marker_re, "") |> String.replace(~r/\{platform:[^}]*\}/, "") |> String.trim()
            offered = Autogenesis.AskMimi.alert_backstop(actions, question, clean, manager_actions)
            backstop? = offered != actions
            actions = with_said(offered, question)
            append_assistant_history(build_id, user_id, question, clean, actions)

            # AI-DOOR-PLAN: the tokens a question cost and how many were read
            # from the prompt cache – the number the caching is judged by.
            Autogenesis.Funnel.track("ask_mimi_asked", %{
              user_id: user_id,
              build_id: build_id,
              props: %{
                "lookups" => lookups,
                "cards" => length(actions),
                "backstop" => backstop?,
                "ms" => System.monotonic_time(:millisecond) - started,
                "in" => usage["input_tokens"] || 0,
                "out" => usage["output_tokens"] || 0,
                "cache_read" => usage["cache_read_input_tokens"] || 0,
                "cache_write" => usage["cache_creation_input_tokens"] || 0
              }
            })

            %{"answer" => clean, "actions" => actions, "plan" => length(actions) > 1}

          {:error, message} ->
            %{"error" => if(is_binary(message), do: message, else: "Mimi couldn't answer just now – try again.")}
        end

      Phoenix.Channel.reply(ref, {:ok, reply})
    end)

    {:noreply, socket}
  end

  @doc """
  EVERYTHING THE DESK'S ASK MIMI IS GIVEN for one question, but the
  question: `%{blocks:, llm_opts:, ctx:}` – the two cached system sections,
  the options they were built from, and the agent's context (the build, the
  asker, whether they own it, the card kinds they may be offered, what a card
  is checked against). One assembly for the live desk and its route test
  (scripts/desk_test.exs), so the test reads the prompt the host's question
  gets, never a retyped copy (AI-DOOR audit, Sep 30 2026).
  """
  def ask_inputs(build, user_id, ast, state, norm_history) do
    build_id = build.id
    app_title = Map.get(build, :title) || "this app"

    # v2: topic-keyed fetch history. Resolve which {topic, params} series this
    # build depends on from its AST, then pull each series' recent history.
    series = Autogenesis.RuntimeLLM.extract_series(ast)
    data_history = Autogenesis.DataSnapshots.recent_for_series(series)

    # The app's in-app automations (scheduled + reminders, with pause/cadence
    # state) and this user's data/activity alerts — so the assistant can answer
    # "what runs automatically / what reminds me / what alerts are set".
    automations = Autogenesis.Automations.list(build_id)

    alerts =
      Autogenesis.Notifications.list_for_user(user_id)
      |> Enum.filter(&(&1.build_id == build_id))

    lifecycle_tuple =
      case Sandbox.get_build!(build.id) do
        %{lifecycle: l, lifecycle_param: p} when is_binary(l) and l != "" -> {l, p}
        _ -> nil
      end

    # HOST-PLAN §3: the manager — the brief (platform facts) and the vocabulary
    # of cards it may propose for THIS event's shape. The channel refuses a
    # non-host before this runs (CHECKBACK-PLAN §3), so everyone here is a
    # host: the guest branches this function used to carry could no longer
    # be reached and went (ASSISTANT-BLUEPRINT, Sep 21 2026).
    is_owner = AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build)
    manager_actions = manager_actions_for(build, is_owner)
    # SAVED LOOKS: this host's own look names, so "use my brand look" can
    # become a look card. Any host (UX-AUDIT-12: co-hosts change the page),
    # each from their own saved looks, and only taught when they have any.
    look_names = Enum.map(Autogenesis.SavedLooks.list(user_id), & &1.name)
    brief = Autogenesis.EventBrief.prompt_block(Autogenesis.EventBrief.build(build_id))

    # The facts a change card is checked against, and the day its dates are
    # written from — the organizer's day, as FactChange keeps it.
    today = Autogenesis.FactChange.owner_today(build)
    card_ctx = %{build: build, owner?: is_owner, today: today, user_id: user_id}

    llm_opts = [
      app_title: app_title,
      lifecycle: lifecycle_tuple,
      history: norm_history,
      data_history: data_history,
      automations: automations,
      alerts: alerts,
      is_owner: is_owner,
      is_host: true,
      brief: brief,
      manager_actions: manager_actions,
      look_names: look_names,
      fact_build: build,
      today: today
    ]

    ctx = %{build: build, user_id: user_id, owner?: is_owner, allowed: manager_actions, card_ctx: card_ctx}
    %{blocks: Autogenesis.RuntimeLLM.agent_blocks(ast, state, llm_opts), llm_opts: llm_opts, ctx: ctx}
  end

  # The picture a host attached to an ask, as the model's image block – or
  # nil. Only the asker's OWN upload (`Brand.own_upload?/2`), one picture,
  # fetched through the same checked door as a page's attachments.
  defp ask_picture(%{"attachments" => [first | _]}, user_id) when is_integer(user_id) do
    url =
      case first do
        %{"url" => u} when is_binary(u) -> u
        u when is_binary(u) -> u
        _ -> nil
      end

    with true <- Autogenesis.Brand.own_upload?(url, user_id),
         {:ok, %{bytes: bytes, media_type: mt}} <- Autogenesis.Uploads.fetch_attachment(url, "image") do
      %{url: url, media_type: mt, data: Base.encode64(bytes)}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp ask_picture(_params, _user_id), do: nil

  defp ask_content(question, nil), do: question

  defp ask_content(question, %{url: url, media_type: mt, data: data}) do
    [
      %{"type" => "image", "source" => %{"type" => "base64", "media_type" => mt, "data" => data}},
      %{
        "type" => "text",
        "text" =>
          question <>
            "\n\n(The host attached this picture. Its address, for a card that needs one such as [[brand: logo=…]]: #{url})"
      }
    ]
  end

  # STREAMING, COALESCED: the model hands over a few characters at a time, and
  # a push per token would be hundreds of socket frames for one answer. The
  # words are gathered and pushed every ~120 ms or 60 characters, whichever
  # comes first, and whatever is left goes when the answer is done.
  defp delta_pusher(socket, stream_id) when is_binary(stream_id) and stream_id != "" do
    Process.put(:ask_delta, {"", System.monotonic_time(:millisecond)})

    fn text ->
      {buf, at} = Process.get(:ask_delta) || {"", System.monotonic_time(:millisecond)}
      buf = buf <> text
      now = System.monotonic_time(:millisecond)

      if String.length(buf) >= 60 or now - at >= 120 do
        push(socket, "assistant_delta", %{"stream" => stream_id, "text" => buf})
        Process.put(:ask_delta, {"", now})
      else
        Process.put(:ask_delta, {buf, at})
      end
    end
  end

  defp delta_pusher(_socket, _stream_id), do: fn _ -> :ok end

  defp flush_deltas(socket, stream_id) when is_binary(stream_id) and stream_id != "" do
    case Process.get(:ask_delta) do
      {buf, _} when buf != "" -> push(socket, "assistant_delta", %{"stream" => stream_id, "text" => buf})
      _ -> :ok
    end

    Process.delete(:ask_delta)
  end

  defp flush_deltas(_socket, _stream_id), do: :ok

  # MANAGER-PLAN §2: the assistant's hands are the same closed verbs the
  # desk runs (Autogenesis.Manager) — details, when (approval-only, always),
  # admit_next (only while someone is waiting), chat (Mimi-voiced).
  #
  # The TWO-DOORS cards follow their static doors' gates: calling it off and
  # putting it back on are any host's (`cancel_event` / `restore_event`); the
  # co-hosts, the artwork, the custom address and running it again are the
  # owner's, so a co-host is never taught them. "Start it over" and deleting
  # the event are not cards at all (see `Autogenesis.HostCard`).
  defp manager_actions_for(build, is_owner) do
    waiting =
      case Autogenesis.Rsvps.waitlist_collection(AutogenesisWeb.BuildChannel.Support.decode_ast(build)) do
        nil -> 0
        coll -> length(Autogenesis.Rsvps.waitlist_rows(build.id, coll))
      end

    [
      # TIME-SHAPE-PLAN §1: every fact change, one card. Checked against the
      # build when it is parsed, so the shape decides what it may carry.
      "change",
      "blast",
      "remind",
      "details",
      "chat",
      if(build.rsvp_closed == true, do: "open_rsvp", else: "close_rsvp"),
      if(build.lifecycle == "tbd", do: "lock_date"),
      # UX-AUDIT-12: one of Mimi's messages – its words, on or off, when it
      # goes – any host, the second door beside the words sheet.
      "message",
      # UX-AUDIT-12 M3: the place vote's lock-in, while the group still picks it.
      if(Autogenesis.PlaceVote.open?(build), do: "lock_place"),
      if(build.lifecycle in ["dated", "recurring"], do: "when"),
      if(waiting > 0, do: "admit_next"),
      if(build.lifecycle == "recurring", do: "next_round"),
      if(is_nil(build.cancelled_at), do: "call_off", else: "back_on"),
      if(build.lifecycle == "recurring" and is_nil(build.cancelled_at), do: "round_off"),
      # UX-AUDIT M6: "send me the dietary list" – any host, the second door
      # beside People's Download the list.
      "guest_list",
      # UX-AUDIT-4 M4: "add the Jones party of 4" – any host, the second door
      # beside People's "Add someone by name".
      "add_guest",
      # Owner, Sep 25 2026: "don't allow red shirts in any photo" – any host,
      # the second door beside the moderation job's own rules box.
      if(Autogenesis.Screening.available?(build), do: "rules"),
      if(is_owner, do: "cohost"),
      # UX-AUDIT-12 (owner, Sep 26 2026): the page is every host's – its
      # artwork and a look from their own saved ones included.
      "artwork",
      if(is_owner, do: "custom_address"),
      if(is_owner, do: "again"),
      # CALLS-PLAN §3.2: "set up a zoom for this" – any host, while an online
      # event has no link.
      if(Autogenesis.Channel.online?(build) and not Autogenesis.Channel.has_link?(build), do: "zoom"),
      "look",
      # PUBLIC-PAGE-PLAN part 2: the owner's public page and website embed.
      if(is_owner, do: "page"),
      # BRAND (owner, Sep 22 2026): "our colours are navy and gold", "save
      # this as my logo" – the owner's account, like the page.
      if(is_owner, do: "brand"),
      # UX-AUDIT-5 M5: hand the event to a co-host – the owner's, taught only
      # while there is a co-host to hand it to, and only ever used when asked.
      if(is_owner and Autogenesis.HostOffers.candidates(build) != [], do: "hand_over"),
      # TEAMS-PLAN §2 – HOSTED BY: the owner's, once they are on a team (or
      # while a team hosts it), the second door beside Event settings › Who.
      if(is_owner and (is_integer(build.team_id) or Autogenesis.Teams.for_user(build.owner_id) != []), do: "team")
    ]
    |> Enum.reject(&is_nil/1)
  rescue
    _ -> ["change", "blast", "remind"]
  end

  # `ctx` is `%{build:, owner?:, today:}` — what a fact marker is checked
  # against. Without a build no fact card is offered at all.
  #
  # A fact change the server would refuse never becomes a card: its refusal
  # (FactChange's own product copy) is added to the answer instead, so the
  # host reads why rather than tapping into an error.
  @doc false
  def extract_assistant_actions(text, allowed, ctx)

  def extract_assistant_actions(text, allowed, ctx) when is_binary(text) do
    results =
      @marker_re
      |> Regex.scan(text)
      |> Enum.flat_map(fn
        [_, kind, arg] -> List.wrap(parse_marker(kind, String.trim(arg), allowed, ctx))
        [_, kind] -> List.wrap(parse_marker(kind, "", allowed, ctx))
      end)

    actions = results |> Enum.filter(&is_map/1) |> Enum.take(2)
    notes = for({:note, msg} <- results, do: msg) |> Enum.uniq()

    clean =
      text
      |> String.replace(@marker_re, "")
      |> String.trim()

    clean = if notes == [], do: clean, else: String.trim(clean <> "\n\n" <> Enum.join(notes, " "))

    {clean, actions}
  end

  def extract_assistant_actions(other, _allowed, _ctx), do: {to_string(other), []}

  @doc """
  ONE CARD from a kind and its argument – what a marker `[[kind: arg]]` would
  have become, through the SAME parser (so the checks against the build, the
  refusals in product words and the owner-only kinds are exactly the
  marker path's). Ask Mimi's `propose` tool calls this (ASSISTANT-BLUEPRINT
  §3.5). A card map, a list of them (`details` can be a fact card and a
  settings card), `{:note, msg}` for a refusal, or nil.
  """
  def card_for(kind, arg, allowed, ctx) when is_binary(kind) and is_binary(arg) do
    case parse_marker(kind, String.trim(arg), allowed, ctx) do
      list when is_list(list) ->
        case Enum.filter(list, &is_map/1) do
          [] -> Enum.find(list, &match?({:note, _}, &1))
          cards -> cards
        end

      other ->
        other
    end
  rescue
    _ -> nil
  end

  def card_for(_, _, _, _), do: nil

  defp parse_marker(kind, arg, allowed, ctx) when kind in @fact_marker_kinds do
    if kind in allowed, do: fact_marker(kind, arg, ctx), else: nil
  end

  defp parse_marker(kind, arg, allowed, ctx) when kind in @card_marker_kinds do
    if kind in allowed, do: card_marker(kind, arg, ctx), else: nil
  end

  # A page change is every HOST's (UX-AUDIT-12, owner Sep 26 2026: co-hosts
  # are trusted with the page). Everyone who reaches Ask Mimi is a host – the
  # channel refuses anybody else before the model runs.
  defp parse_marker("edit", arg, allowed, ctx) do
    if is_map(ctx), do: marker_action("edit", arg, allowed), else: nil
  end

  defp parse_marker(kind, arg, allowed, _ctx), do: marker_action(kind, arg, allowed)

  # Owner kinds are dropped for anyone else even if the model emits one it
  # was never taught – the same rule `set_cohost`, the artwork doors,
  # `set_slug` and `fork_event` enforce again on the tap.
  defp card_marker(kind, arg, %{build: %{} = build} = ctx) do
    if kind in Autogenesis.HostCard.owner_kinds() and Map.get(ctx, :owner?) != true do
      nil
    else
      # A look is the ASKING host's own saved one, not the owner's.
      if(kind == "look", do: Autogenesis.HostCard.saved_look_card(arg, ctx[:user_id] || build.owner_id), else: Autogenesis.HostCard.card(kind, arg, build))
      |> Autogenesis.HostCard.offered(build, ctx[:user_id], kind, [kind])
    end
  rescue
    e ->
      Logger.warning("assistant #{kind} marker dropped: #{Exception.message(e)}")
      nil
  end

  defp card_marker(_kind, _arg, _ctx), do: nil

  # [[change: date=2026-10-12; start_time=19:00; place=Rosa's; cost=15]] —
  # keys are exactly FactChange's vocabulary.
  defp fact_marker("change", arg, ctx), do: fact_change_action(marker_pairs(arg), ctx)

  # [[when: YYYY-MM-DD]] — no longer taught; read as the date change it meant.
  defp fact_marker("when", arg, ctx), do: fact_change_action(%{"date" => arg}, ctx)

  # [[details: …]] — the facts it carries become the change card; the settings
  # (which FactChange does not own: the RSVP rules, who sees the address and
  # the guest list, who can invite, the chat, photos, check-in…) become ONE
  # settings card, checked by `Autogenesis.HostCard` the way `set_event_details`
  # will write it. The key list is `HostCard.settings_keys/0`.
  defp fact_marker("details", arg, ctx) do
    {facts, rest} = arg |> marker_pairs() |> Map.split(~w(start_time end_time place address cost capacity))

    [fact_change_action(facts, ctx), settings_action(rest, ctx)]
  end

  defp marker_pairs(arg) do
    arg
    |> String.split(";")
    |> Enum.map(&String.split(&1, "=", parts: 2))
    |> Enum.flat_map(fn
      [k, v] -> [{k |> String.trim() |> String.downcase(), String.trim(v)}]
      _ -> []
    end)
    |> Map.new()
  end

  # Checked the way `preview_fact_change` checks it, so what the card shows is
  # what `apply_fact_change` will write. Visibility and shape are the owner's:
  # a co-host is never offered them.
  defp fact_change_action(raw, %{build: %{} = build} = ctx) do
    raw = Map.take(raw, Autogenesis.FactChange.keys())
    raw = if ctx[:owner?] == true, do: raw, else: Map.drop(raw, ["visibility", "shape"])
    today = ctx[:today] || Autogenesis.FactChange.owner_today(build)

    if raw == %{} do
      nil
    else
      track = fn event, change, props ->
        Autogenesis.FactChange.track(event, build, ctx[:user_id], change, Map.put(props, "door", "ask_mimi"))
      end

      case Autogenesis.FactChange.normalize(build, raw, today) do
        {:ok, change} when map_size(change) > 0 ->
          track.("fact_change_offered", change, %{})
          %{"kind" => "change", "change" => change, "confirm" => Autogenesis.FactChange.confirm(build, change, today)}

        {:ok, _} ->
          track.("fact_change_refused", raw, %{"code" => "same", "step" => "offer"})
          {:note, "That's already how it is."}

        {:clone, to} ->
          track.("fact_change_refused", raw, %{"code" => "clone", "clone_to" => to, "step" => "offer"})

          %{
            "kind" => "again",
            "shape" => to,
            "confirm" => %{
              "title" => "Run it again?",
              "body" => "That's a new occasion – a fresh copy starts as #{Autogenesis.ShapeChange.shape_word(to)}, and this one stays as it was.",
              "ok" => "Run it again"
            }
          }

        {:error, msg} when is_binary(msg) ->
          track.("fact_change_refused", raw, %{"code" => "invalid", "step" => "offer"})
          {:note, msg}

        _ ->
          nil
      end
    end
  rescue
    e ->
      Logger.warning("assistant change marker dropped: #{Exception.message(e)}")
      nil
  end

  defp fact_change_action(_raw, _ctx), do: nil

  # Any host: every settings key is a `set_event_details` column, and that
  # handler is host-gated.
  defp settings_action(raw, %{build: %{} = build} = ctx) do
    build
    # The owner's own handles ride the card when chip-in has nowhere to go.
    |> Autogenesis.HostCard.settings_card(raw, ctx[:today], owner?: Map.get(ctx, :owner?) == true)
    |> Autogenesis.HostCard.offered(build, ctx[:user_id], "details", raw |> Map.take(Autogenesis.HostCard.settings_keys()) |> Map.keys())
  rescue
    e ->
      Logger.warning("assistant details marker dropped: #{Exception.message(e)}")
      nil
  end

  defp settings_action(_raw, _ctx), do: nil

  defp marker_action(kind, arg, _allowed) when kind in ["edit", "automation"] do
    if arg == "", do: nil, else: %{"kind" => kind, "prompt" => String.slice(arg, 0, 300)}
  end

  defp marker_action(kind, arg, allowed) when kind in @manager_kinds do
    if kind in allowed do
      case kind do
        "blast" ->
          {audience, message} =
            case String.split(arg, "|", parts: 2) do
              [a, m] -> {a |> String.trim() |> String.downcase(), String.trim(m)}
              [m] -> {"everyone", String.trim(m)}
            end

          audience = if audience in ~w(everyone going maybe not_responded guests members), do: audience, else: "everyone"
          if message == "", do: nil, else: %{"kind" => "blast", "audience" => audience, "message" => String.slice(message, 0, 500)}

        "remind" ->
          if arg == "", do: nil, else: %{"kind" => "remind", "prompt" => String.slice(arg, 0, 300)}

        "lock_date" ->
          if AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(arg), do: %{"kind" => "lock_date", "date" => arg}, else: nil

        # (`when` and `details` are fact markers now — parse_marker/4 sends
        # them to fact_marker/3 and they never reach this clause.)

        "chat" ->
          if arg == "", do: nil, else: %{"kind" => "chat", "message" => String.slice(arg, 0, 500)}

        other ->
          %{"kind" => other}
      end
    else
      nil
    end
  end

  defp marker_action(_, _, _), do: nil

  def assistant_history_key(user_id), do: "assistant_chat:#{user_id}"

  def assistant_history(build_id, user_id) do
    case Sandbox.Store.get_raw(build_id, assistant_history_key(user_id), %{"messages" => []}) do
      %{"messages" => list} when is_list(list) -> list
      _ -> []
    end
  end

  defp append_assistant_history(build_id, user_id, question, answer, actions) do
    key = assistant_history_key(user_id)

    updated =
      assistant_history(build_id, user_id) ++
        [
          %{"role" => "user", "content" => question},
          %{"role" => "assistant", "content" => answer, "cards" => Enum.map(actions, &card_label/1)}
        ]

    # Keep the last ~50 turns so the blob stays bounded.
    trimmed = Enum.take(updated, -100)
    Sandbox.Store.put(build_id, key, %{"messages" => trimmed})
  rescue
    _ -> :ok
  end

  # The cards each saved reply carried, by its words. A reply saved before
  # cards were kept has no entry, and gets the one note true of every reply
  # – "none" would be a guess about a turn nobody recorded.
  defp offered_cards(build_id, user_id) do
    for %{"role" => "assistant", "content" => c, "cards" => cards} <- assistant_history(build_id, user_id),
        is_binary(c) and is_list(cards),
        into: %{},
        do: {c, cards}
  rescue
    _ -> %{}
  end

  @doc false
  # The platform's note on an earlier reply: which cards went with it. Told to
  # the model as the platform's (`AskMimi`'s agent section), never shown to the
  # host – the thread they read is the saved one, without it.
  def with_offered(content, offered) when is_binary(content) and is_map(offered) do
    case Map.fetch(offered, content) do
      {:ok, []} -> content <> "\n\n{platform: no card went with this reply, so nothing was set up}"
      {:ok, labels} -> content <> "\n\n{platform: cards offered with this reply, set up only if the host tapped them: " <> Enum.join(labels, "; ") <> "}"
      :error -> content <> "\n\n{platform: the cards that went with this reply were not kept; its words alone set nothing up}"
    end
  end

  def with_offered(content, _offered), do: content

  @doc false
  # "You said:" on an alert card quoted Mimi's rewording of the host
  # (WALK-LOG journey 4). When the message asked for exactly one alert, its
  # card carries the host's own words; with several, the card says what Mimi
  # read, and the desk labels it that way.
  def with_said(actions, question) when is_list(actions) and is_binary(question) do
    case Enum.count(actions, &match?(%{"kind" => "remind"}, &1)) do
      1 ->
        Enum.map(actions, fn
          %{"kind" => "remind"} = c -> Map.put(c, "said", String.slice(String.trim(question), 0, 500))
          c -> c
        end)

      _ ->
        actions
    end
  end

  def with_said(actions, _question), do: actions

  @doc false
  def card_label(%{"kind" => kind} = card) do
    confirm_title =
      case card["confirm"] do
        %{"title" => t} -> t
        _ -> nil
      end

    what = card["prompt"] || card["message"] || card["title"] || confirm_title || card["date"] || ""

    String.slice(String.trim("#{kind} #{what}"), 0, 120)
  end

  def card_label(_), do: "card"

  def contact_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      n -> String.slice(n, 0, 120)
    end
  end

  def contact_name(_), do: nil

  # ONE COMPOSITION, TWO DOORS — the card is the same object whether you
  # tapped a name on an event page or in your friends list, so it lives in
  # `Autogenesis.PersonCard` and each channel keeps only its own gate. Same
  # shape as `write_rsvp/6`, and for the same reason.
  def person_card(viewer, key), do: Autogenesis.PersonCard.compose(viewer, key)
end
