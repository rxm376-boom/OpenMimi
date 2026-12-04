defmodule AutogenesisWeb.BuildChannel.Support do
  @moduledoc """
  Shared helpers: re-projecting state and events for this socket on PubSub pushes, the live-data bridge and the collection-fetch live bridge.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  require Logger
  import Phoenix.Socket, only: [assign: 3]
  alias Autogenesis.ActionExecutor
  alias Autogenesis.Builds
  alias Autogenesis.Sandbox
  alias Autogenesis.BuildMessages

  def maybe_take(payload, msg, key) do
    case Map.fetch(msg, key) do
      {:ok, v} -> Map.put(payload, key, v)
      :error -> payload
    end
  end

  # =====================================================================
  # HELPERS
  # =====================================================================

  def maybe_fan_out_unread(build_id, sender_id) do
    # Owner + all collaborators on this build (see Sandbox.audience_user_ids/1).
    # (Public builds used to be skipped as unbounded audiences; the rung is
    # gone, and an event's roster is bounded.)
    audience = Sandbox.audience_user_ids(build_id)

    Enum.each(audience, fn uid ->
      # Don't badge the sender's own home screen for their own message.
      if uid != sender_id do
        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "user_builds_#{uid}",
          {:build_message_unread, build_id}
        )
      end
    end)
  end

  def serialize_message(%{actor_token: token, actor_name: name} = message)
       when is_binary(token) and is_binary(name) do
    # MIMI IS NOT A GUEST CALLED MIMI. This clause used to swallow the
    # platform's own posts, so the very same message arrived live as Mimi (the
    # broadcast built its own map) and came back on the next load as an
    # ordinary participant. One shape now, owned by `BuildMessages`.
    if token == BuildMessages.mimi_token() do
      BuildMessages.payload(message)
    else
      # A participant's message: no account, the name they gave, and the
      # roster's unified id so a client can tell "mine" apart without an
      # account id. `guest: true` lets a client mark it (no profile to open).
      %{
        id: message.id,
        body: message.body,
        inserted_at: BuildMessages.wire_time(message.inserted_at),
        user_id: nil,
        sender_key: token,
        kind: message.kind,
        meta: message.meta || %{},
        edited_at: BuildMessages.wire_time(Map.get(message, :edited_at)),
        sender: %{
          id: nil,
          guest: true,
          username: name,
          signature_name: name,
          signature_font: nil
        }
      }
    end
  end

  def serialize_message(message) do
    %{
      id: message.id,
      body: message.body,
      inserted_at: BuildMessages.wire_time(message.inserted_at),
      user_id: message.user_id,
      sender_key: BuildMessages.Message.sender_key(message),
      kind: message.kind,
      meta: message.meta || %{},
      edited_at: BuildMessages.wire_time(Map.get(message, :edited_at)),
      sender: %{
        id: message.user_id,
        username: sender_username(message.user),
        signature_name: sender_signature_name(message.user),
        signature_font: sender_field(message.user, :signature_font)
      }
    }
  end
 
  defp sender_username(%{username: u}) when is_binary(u) and u != "", do: u
  defp sender_username(_), do: "Member"
  defp sender_signature_name(%Autogenesis.Accounts.User{} = user), do: Autogenesis.Accounts.User.signature_name(user)
  defp sender_signature_name(user) when is_map(user), do: sender_username(user)
  defp sender_signature_name(_), do: "Member"
 
  defp sender_field(user, key) when is_map(user) do
    case Map.get(user, key) do
      v when is_binary(v) and v != "" -> v
      _ -> nil
    end
  end
 
  defp sender_field(_, _), do: nil
 
  def maybe_put(opts, _key, nil), do: opts
  def maybe_put(opts, key, value) when is_integer(value), do: Keyword.put(opts, key, value)
  def maybe_put(opts, _key, _value), do: opts
 

  # (ensure_sharable_on_invite is gone with the ladder: private supports an
  # allowlist natively, so inviting never flips visibility anymore.)

  @doc false
  def listed_relationship(build, user_id) do
    cond do
      build.owner_id == user_id -> :owner
      Sandbox.admitted_member?(build, user_id) -> :member
      true -> nil
    end
  end

  # Authed-user authorization against the tier table. Returns
  # {:ok, build, relationship} or {:error, :denied | :not_found}.
  def fetch_authorized(build_id, user_id, share_token \\ nil) do
    try do
      build = Sandbox.get_build!(build_id)

      cond do
        relationship = listed_relationship(build, user_id) ->
          {:ok, build, relationship}

        # ANYONE WITH THE LINK: on the "link" rung, presenting the share
        # token admits an authed non-member at the external tier. Every
        # address the event has hands the token over (Autogenesis.Addresses),
        # so this admits anyone who has an address and nobody walking ids.
        # Owners who want allowlist semantics use "private" (invite-only).
        #
        # PUBLIC-MEMORIES-PLAN: once the event has happened, the link alone
        # follows the MEMORY for somebody who was not there — the public memory
        # or a calm line, never the page (`PublicMemories.door_closed?/1`).
        # Somebody released from it after it happened was there.
        Autogenesis.Visibility.token_admits?(build.visibility) and
            Autogenesis.Visibility.token_matches?(build, share_token) ->
          if Autogenesis.PublicMemories.door_closed?(build) and
               not Autogenesis.PublicMemories.was_there?(build.id, user_id),
             do: Autogenesis.PublicMemories.closed_door(build, user_id),
             else: {:ok, build, :authed}

        # TEAMS-PLAN §1 – ANYONE AT LINCOLN.EDU: the event's address AND an
        # address at the domain this account has proven. Somebody at the
        # domain lands where a link guest does; the memory rule is the link's.
        build.visibility == "domain" and Autogenesis.Visibility.token_matches?(build, share_token) and
            Autogenesis.Visibility.door_admits_account?(build, user_id) ->
          if Autogenesis.PublicMemories.door_closed?(build) and
               not Autogenesis.PublicMemories.was_there?(build.id, user_id),
             do: Autogenesis.PublicMemories.closed_door(build, user_id),
             else: {:ok, build, :authed}

        # Everything else — invite-only without membership, hidden, a link
        # build with no/wrong token — is denied. A denied authed caller lands
        # on the ask-to-join CTA (denial_payload → request_join), which
        # notifies the owner.
        true ->
          {:error, :denied}
      end
    rescue
      Ecto.NoResultsError -> {:error, :not_found}
    end
  end

  # (History: valid_share_token?/2 lived here, was retired when link went
  # allowlist-only, and its semantics returned with the events pivot as
  # Visibility.token_matches?/2 — the single constant-time compare both the
  # authed and guest admission paths consult.)

  def decode_ast(build) do
    case build.raw_code do
      nil -> %{}
      "" -> %{}
      "bad_code" -> %{}
      code -> Jason.decode!(code)
    end
  end

  # DRAFT SESSION action resolution: the owner's staged UI can wire actions
  # that exist only in the draft AST (added or changed by a draft evolve /
  # quick op). Resolve those for the OWNER's draft sockets so they can test
  # what they built — the draft definition wins for them. Effects and state
  # writes stay LIVE (the data-vs-design carve-out), and the executor context
  # keeps the PUBLISHED ast, so trigger/derived recomputes never leak draft
  # semantics into shared state that viewers' published UI reads. (Draft-only
  # derived keys still render for the owner via the client-side recompute.)
  # Per-dispatch session localization, gated on need. Peeks at the PUBLISHED
  # action for the cheap in-memory check; a draft session skips the peek and
  # just localizes (owner-only path, the draft action may differ from the
  # published one and isn't worth decoding twice to inspect).
  def maybe_localize_for_dispatch(ast, action_id, socket) do
    action = get_in(ast, ["actions", action_id])

    needs? =
      socket.assigns[:draft_session] != nil or
        Builds.dispatch_needs_localization?(action, ast)

    if needs? do
      Builds.localize_for_session(ast, socket.assigns[:user_context] || %{})
    else
      ast
    end
  end

  def resolve_dispatch_action(published_ast, action_id, build, socket, params \\ %{}) do
    draft_action =
      if socket.assigns[:draft_session] && AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
        build.id
        |> Autogenesis.Builds.Draft.get()
        |> Autogenesis.Builds.Draft.ast_json()
        |> case do
          json when is_binary(json) ->
            # Resolve the SAME audience surface the dispatch addresses, so a
            # just-drafted fork action is testable mid-session (Phase 2).
            json
            |> decode_raw_ast()
            |> AutogenesisWeb.BuildChannel.Writes.dispatch_surface(params, build, socket)
            |> get_in(["actions", action_id])

          _ ->
            nil
        end
      end

    draft_action || get_in(published_ast, ["actions", action_id])
  end

  # Decode a raw AST JSON string (draft / version code), degrading to %{}.
  def decode_raw_ast(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, ast} when is_map(ast) -> ast
      _ -> %{}
    end
  end

  def decode_raw_ast(_), do: %{}

  # DRAFT VIEW (Edit Mode publish gate): overlay the owner's staged session —
  # AST swap + inline-edit overrides — onto a full_state payload, and report
  # draft status so the client can gate edit-mode exit and show the
  # "unpublished changes" banner. Non-owners get the payload untouched (and no
  # draft key, so nothing about an in-progress session leaks to viewers).
  #
  # "added_on_mount" lists on_mount action ids present ONLY in the draft AST:
  # the join-time mount ran against the PUBLISHED ast (its results persist to
  # shared state, and a draft fetch's params must not overwrite live data
  # viewers see), so the client dispatches these after joining — a drafted
  # live-data section fills in for the owner instead of sitting empty until
  # publish. New targets land as new shared-state keys, invisible to the
  # published UI.
  #
  # UX-AUDIT-11 H1 (owner, Sep 24 2026): the page is swapped for the draft
  # only when `editing?` – this screen is in the edit session. Outside it the
  # owner sees the live event, the same one guests see; the status map still
  # rides along so the app knows edits are waiting.
  def apply_draft_view(payload, build, owner?, editing?)

  def apply_draft_view(payload, build, true = _owner?, editing?) do
    draft = Autogenesis.Builds.Draft.get(build.id)
    has_changes = Autogenesis.Builds.Draft.has_changes?(draft)

    # A full state refresh replaces the editor's entire build. Keep the same
    # private setup facts it received on the preceding title or draft update.
    payload =
      case {editing?, payload} do
        {true, %{build: detail}} ->
          shown = AutogenesisWeb.BuildChannel.StagedSettings.preview(build, draft)
          %{payload | build: AutogenesisWeb.BuildChannel.Writes.with_setup_facts(detail, shown)}

        _ ->
          payload
      end

    {payload, added_on_mount} =
      if has_changes and editing? == true do
        draft_ast = decode_raw_ast(Autogenesis.Builds.Draft.ast_json(draft))

        payload =
          payload
          |> swap_draft_ast(draft_ast)
          |> Map.update(:state, %{}, &draft_view_state(&1, draft, draft_ast))

        {payload, draft_added_on_mount(draft_ast, build)}
      else
        {payload, []}
      end

    Map.put(payload, :draft, %{
      "active" => draft != nil,
      "has_changes" => has_changes,
      "added_on_mount" => added_on_mount,
      "can_undo" => Autogenesis.Builds.Draft.can_undo?(draft),
      "can_redo" => Autogenesis.Builds.Draft.can_redo?(draft),
      # Last mutation time — the resume banner's "from N ago".
      "touched_at" => Autogenesis.Builds.Draft.touched_at(draft),
      # TIME-SHAPE-PLAN §1: staged fact changes, as the Publish step lists
      # them ("Date: Sat, Nov 30 → Thu, Dec 12").
      # ONE-PANEL-PLAN §4: and the settings the panel is holding.
      "fact_lines" => AutogenesisWeb.BuildChannel.StagedSettings.lines(build, draft),
      # AI-DOOR-PLAN: the accepted ideas waiting in this draft (guests have the
      # event, so they landed here rather than on the page).
      "waiting" => Autogenesis.Builds.Draft.waiting(draft),
      # AI-DOOR audit (owner, Sep 29 2026): a whole-page rewrite is running,
      # so hand edits to the page wait for it (`Draft.rewriting?/1`). An app
      # that opens mid-rewrite greys them from its first frame.
      "rewriting" => Autogenesis.Builds.Draft.rewriting?(build.id)
    })
    # A NEW EVENT'S NOTE (owner, Sep 30 2026): the builder's lines to the host,
    # shown as the Ask box's reply until they put it away or ask something.
    |> then(fn p ->
      case Autogenesis.Builds.build_note(build.id) do
        %{} = note -> Map.put(p, :build_note, note)
        _ -> p
      end
    end)
  end

  def apply_draft_view(payload, _build, _owner?, _editing?), do: payload

  @doc """
  The owner's state over the draft: the draft's new keys where the live event
  has none, then its words and inline edits (`Draft.overlay_state/2`). One
  function for the join and the push after a draft evolve, so the two cannot
  draw the same draft differently.
  """
  def draft_view_state(state, draft, draft_ast \\ nil) do
    draft_ast = draft_ast || decode_raw_ast(Autogenesis.Builds.Draft.ast_json(draft))

    state
    |> draft_defaults(draft_ast)
    |> Autogenesis.Builds.Draft.overlay_state(draft)
  end

  # The draft's own starting values for state keys the live event does not
  # have yet – its new words above all. The state comes from the PUBLISHED
  # event, so a section the draft added drew with no title and a blank
  # button (WALK-LOG journey 6: Taco Night's waiting day-of schedule).
  # Live values always win: they are what people wrote.
  defp draft_defaults(state, %{"state" => declared}) when is_map(state) and is_map(declared),
    do: Map.merge(declared, state)

  defp draft_defaults(state, _), do: state

  defp swap_draft_ast(payload, ast) when is_map(ast) and map_size(ast) > 0,
    do: Map.put(payload, :ast, ast)

  defp swap_draft_ast(payload, _), do: payload

  # on_mount ids in the draft AST that the published AST doesn't have.
  defp draft_added_on_mount(draft_ast, build) when is_map(draft_ast) do
    published = decode_ast(build) |> Map.get("on_mount") |> List.wrap()

    draft_ast
    |> Map.get("on_mount")
    |> List.wrap()
    |> Enum.filter(&(is_binary(&1) and &1 not in published))
  end

  defp draft_added_on_mount(_, _), do: []

  # =====================================================================
  # LIVE-DATA BRIDGE HELPERS
  # =====================================================================

  # Walk the AST's actions for fetch_data on TopicServer-managed topics with
  # fully-literal params (no $local/$state references — those depend on
  # per-client state we can't resolve here; the action-driven fetch still
  # covers them). Subscribe this process to each distinct {topic, params} and
  # return %{{topic, normalized_params} => [target_state_keys]} for routing
  # incoming {:topic_update, ...} messages.
  def subscribe_live_topics(ast, preview \\ nil)
  def subscribe_live_topics(ast, preview) when is_map(ast) do
    # AUDIENCE FORKS: the doc may carry an external fork — collect fetches
    # from every tree it ships so its topics refresh live too. Resolved single
    # surfaces have no forks, so this is Phase-2 behavior for everyone else.
    fork_actions =
      ast
      |> Autogenesis.Audiences.forks()
      |> Map.values()
      |> Enum.flat_map(fn tree -> Map.values(Map.get(tree, "actions") || %{}) end)

    targets_map =
      ((Map.get(ast, "actions") || %{}) |> Map.values() |> Kernel.++(fork_actions))
      |> Enum.flat_map(&collect_fetch_specs/1)
      |> Enum.reduce(%{}, fn {topic, params, target}, acc ->
        with false <- topic == "web_extract" and !!preview,
             false <- String.starts_with?(target, "$local."),
             false <- params["history"] in [true, "true"],
             true <- literal_params?(params),
             key_params when is_map(key_params) <-
               Autogenesis.DataResolver.topic_key_params(topic, params),
             true <- Autogenesis.Providers.managed?(topic, key_params) do
          Map.update(acc, {topic, key_params}, [target], fn ts ->
            if target in ts, do: ts, else: [target | ts]
          end)
        else
          _ -> acc
        end
      end)

    Enum.each(Map.keys(targets_map), fn {topic, key_params} ->
      Autogenesis.Topics.subscribe(topic, key_params, self())
    end)

    targets_map
  end

  def subscribe_live_topics(_, _), do: %{}

  # =====================================================================
  # COLLECTION-FETCH LIVE BRIDGE (row-driven topics)
  # =====================================================================
  # Every collection_fetch action in the AST, including ones nested in
  # sequences/conditionals. (A sequence step naming the action as a STRING
  # is covered too — the named action itself is in the actions map.)
  def collection_fetch_specs(ast) when is_map(ast) do
    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&collect_cf_actions/1)
    |> Enum.uniq()
  end

  def collection_fetch_specs(_), do: []

  defp collect_cf_actions(%{"type" => "collection_fetch"} = a), do: [a]

  defp collect_cf_actions(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.flat_map(steps, &collect_cf_actions/1)

  defp collect_cf_actions(%{"type" => "conditional"} = a),
    do:
      Enum.flat_map(
        List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]),
        &collect_cf_actions/1
      )

  defp collect_cf_actions(_), do: []

  # Resolve each row's params, subscribe the NEW topic keys, unsubscribe the
  # stale ones (unless the static bridge also holds that key), and store the
  # key → actions routing map. `state` carries the materialized rows when the
  # caller has fresh state in hand; nil falls back to a DB read (join time).
  def subscribe_cf_topics(socket, cf_specs, state) do
    build_id = socket.assigns.build_id
    prev = socket.assigns[:cf_topic_actions] || %{}

    new_map =
      Enum.reduce(cf_specs, %{}, fn %{"collection" => name, "topic" => topic, "params" => params} =
                                      action,
                                    acc ->
        cf_rows(build_id, to_string(name), state)
        |> Enum.reduce(acc, fn row, acc2 ->
          case cf_row_key_params(topic, params, row) do
            nil ->
              acc2

            key_params ->
              Map.update(acc2, {topic, key_params}, [action], fn as ->
                if action in as, do: as, else: [action | as]
              end)
          end
        end)
      end)

    new_keys = new_map |> Map.keys() |> MapSet.new()
    old_keys = prev |> Map.keys() |> MapSet.new()
    static_keys = socket.assigns[:live_topic_targets] || %{}

    Enum.each(MapSet.difference(new_keys, old_keys), fn {t, kp} ->
      Autogenesis.Topics.subscribe(t, kp, self())
    end)

    # A key can be shared with the static bridge (a fetch_data with the same
    # literal params) — unsubscribing would drop this pid from the server's
    # subscriber map entirely and silently kill the static half too.
    Enum.each(MapSet.difference(old_keys, new_keys), fn {t, kp} = key ->
      unless Map.has_key?(static_keys, key) or
               Map.has_key?(socket.assigns[:live_resolved] || %{}, key) do
        Autogenesis.Topics.unsubscribe(t, kp, self())
      end
    end)

    assign(socket, :cf_topic_actions, new_map)
  end

  defp cf_rows(build_id, name, state) do
    case is_map(state) && Map.get(state, name) do
      rows when is_list(rows) -> Enum.filter(rows, &is_map/1)
      _ -> build_id |> Autogenesis.Collections.list(name) |> Enum.filter(&is_map/1)
    end
  end

  # A row's normalized topic key: "$row.<field>" tokens (whole-value or
  # inline) resolve against the row; a blank $row value or any OTHER
  # $-reference (which this bridge can't resolve statically) skips the row —
  # the action-driven fetch still covers it, exactly like the static bridge's
  # literal-params rule. nil for unmanaged topics.
  defp cf_row_key_params(topic, params, row) do
    resolved = cf_resolve_params(params, row)
    Autogenesis.DataResolver.topic_key_params(topic, resolved)
  catch
    :cf_unresolvable -> nil
  end

  defp cf_resolve_params(%{} = m, row),
    do: Map.new(m, fn {k, v} -> {k, cf_resolve_params(v, row)} end)

  defp cf_resolve_params(l, row) when is_list(l),
    do: Enum.map(l, &cf_resolve_params(&1, row))

  defp cf_resolve_params("$row." <> path, row) do
    case cf_row_get(row, String.split(path, ".")) do
      v when v in [nil, ""] -> throw(:cf_unresolvable)
      v -> v
    end
  end

  defp cf_resolve_params(v, row) when is_binary(v) do
    cond do
      String.contains?(v, "$row.") ->
        Regex.replace(~r/\$row\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, v, fn _full, p ->
          to_string(cf_row_get(row, String.split(p, ".")) || "")
        end)

      String.contains?(v, "$") ->
        throw(:cf_unresolvable)

      true ->
        v
    end
  end

  defp cf_resolve_params(v, _row), do: v

  defp cf_row_get(row, [key | rest]) when is_map(row) do
    case Map.get(row, key) do
      nil -> nil
      v when rest == [] -> v
      v -> cf_row_get(v, rest)
    end
  end

  defp cf_row_get(_row, _path), do: nil

  # Re-run collection_fetch actions after their topic broadcast fresh data.
  # Mirrors the ScheduleRunner's execute block: base tree, internal surface,
  # owner-attributed context, triggers LIVE (a landing price must be able to
  # fire the at-target alert). Broadcasts only when something changed.
  def rerun_collection_fetch(socket, actions) do
    build_id = socket.assigns.build_id
    build = Sandbox.get_build!(build_id)
    ast = Autogenesis.Audiences.base(decode_ast(build))

    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build_id,
      "ast" => ast,
      "surface" => "internal",
      "caller_tz_offset" => AutogenesisWeb.BuildChannel.Access.tz_offset_from_context(socket.assigns[:user_context] || %{})
    }

    result =
      Autogenesis.Builds.StateServer.update_on(build_id, "internal", fn stored ->
        base =
          if map_size(stored) > 0,
            do: stored,
            else: stringify_keys(Map.get(ast, "state", %{}))

        ns =
          Enum.reduce(actions, base, fn action, st ->
            {ns, _effects} = ActionExecutor.execute(action, st, context)
            {ns2, _locals} = ActionExecutor.split_local_writes(ns)
            ns2
          end)

        # {state to store, reply} — same contract as the static bridge above.
        {ns, {ns, ns != base}}
      end)

    case result do
      {:ok, {new_state, true}} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, "internal", new_state})

      _ ->
        :noop
    end
  rescue
    e ->
      Logger.warning("collection_fetch live-bridge rerun failed: #{Exception.message(e)}")
      :noop
  end

  def collect_fetch_specs(%{"type" => "fetch_data", "topic" => t, "target" => tgt} = a)
       when is_binary(t) and is_binary(tgt) do
    [{t, Map.get(a, "params") || %{}, tgt}]
  end

  # A bundle is the other door into the same resolver (`game-day` fetches its
  # games and its table in one), so its sources are fetches like any other.
  def collect_fetch_specs(%{"type" => "fetch_bundle", "sources" => sources}) when is_list(sources) do
    for %{"topic" => t, "target" => tgt} = src <- sources, is_binary(t) and is_binary(tgt),
        do: {t, Map.get(src, "params") || %{}, tgt}
  end

  def collect_fetch_specs(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.flat_map(steps, &collect_fetch_specs/1)

  def collect_fetch_specs(%{"type" => "conditional"} = a),
    do:
      Enum.flat_map(
        List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]),
        &collect_fetch_specs/1
      )

  def collect_fetch_specs(_), do: []

  # ── LIVE-DATA-PLAN §2: the resolved bridge ─────────────────────────────

  # The fetches whose params are not literal but reference only what the
  # server can see: `$state.*` and `$context.event.*`, as whole values. Base
  # tree only — the bridge writes the internal state row.
  def resolved_live_specs(ast) when is_map(ast) do
    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&collect_fetch_specs/1)
    |> Enum.filter(fn {_topic, params, target} ->
      is_map(params) and not String.starts_with?(target, "$local.") and
        params["history"] not in [true, "true"] and not literal_params?(params) and
        server_resolvable?(params)
    end)
    |> Enum.uniq()
  end

  def resolved_live_specs(_), do: []

  defp server_resolvable?(v) when is_map(v), do: v |> Map.values() |> Enum.all?(&server_resolvable?/1)
  defp server_resolvable?(v) when is_list(v), do: Enum.all?(v, &server_resolvable?/1)

  defp server_resolvable?(v) when is_binary(v) do
    not String.contains?(v, "$") or
      (Regex.match?(~r/^\$(state|context\.event)\.[A-Za-z0-9_.]+$/, v))
  end

  defp server_resolvable?(_), do: true

  # Resolve every spec against `state` + this viewer's `$context.event`,
  # subscribe the new keys, unsubscribe the ones no spec resolves to any more
  # (unless the static or row-driven bridge also holds that key — an
  # unsubscribe drops this pid from the server outright), and store the
  # key → [{target, fetch_params}] routing map.
  def subscribe_resolved_topics(socket, state) do
    specs = socket.assigns[:live_specs] || []
    prev = socket.assigns[:live_resolved] || %{}

    if specs == [] and prev == %{} do
      socket
    else
      ctx_state =
        (if is_map(state), do: state, else: %{})
        |> Map.put("$context", %{"event" => socket.assigns[:live_event_ctx] || %{}})

      new_map =
        Enum.reduce(specs, %{}, fn {topic, raw, target}, acc ->
          fetch_params = ActionExecutor.live_fetch_params(topic, raw, ctx_state)

          with key when is_map(key) <- Autogenesis.DataResolver.live_key_params(topic, fetch_params),
               true <- Autogenesis.Providers.managed?(topic, key) do
            Map.update(acc, {topic, key}, [{target, fetch_params}], fn ws ->
              if {target, fetch_params} in ws, do: ws, else: [{target, fetch_params} | ws]
            end)
          else
            _ -> acc
          end
        end)

      new_keys = new_map |> Map.keys() |> MapSet.new()
      old_keys = prev |> Map.keys() |> MapSet.new()
      static_keys = socket.assigns[:live_topic_targets] || %{}
      cf_keys = socket.assigns[:cf_topic_actions] || %{}

      Enum.each(MapSet.difference(new_keys, old_keys), fn {t, kp} ->
        Autogenesis.Topics.subscribe(t, kp, self())
      end)

      Enum.each(MapSet.difference(old_keys, new_keys), fn {t, kp} = key ->
        unless Map.has_key?(static_keys, key) or Map.has_key?(cf_keys, key) do
          Autogenesis.Topics.unsubscribe(t, kp, self())
        end
      end)

      assign(socket, :live_resolved, new_map)
    end
  rescue
    e ->
      Logger.warning("resolved live bridge failed: #{Exception.message(e)}")
      socket
  end

  def safe_resolve(topic, params) do
    Autogenesis.DataResolver.fetch(topic, params)
  rescue
    _ -> {:error, :resolve_failed}
  catch
    :exit, _ -> {:error, :resolve_failed}
  end

  # TWO VIEWERS, ONE STATE ROW. Units are localized per viewer, so an °F
  # viewer's channel and a °C viewer's channel hold different keys for the
  # same page, and each would rewrite the other's forecast on every poll —
  # a flip and a broadcast every five minutes for as long as both are open.
  # A refresh never changes the unit the page already shows; whoever opened
  # it first set it.
  def unit_clash?(%{"temperature" => a}, %{"temperature" => b}) when is_binary(a) and is_binary(b) do
    case {Regex.run(~r/°[CF]$/, a), Regex.run(~r/°[CF]$/, b)} do
      {[ua], [ub]} -> ua != ub
      _ -> false
    end
  end

  def unit_clash?(_, _), do: false

  # True when no string value anywhere in params references a $-path.
  defp literal_params?(params) when is_map(params),
    do: params |> Map.values() |> Enum.all?(&literal_value?/1)

  defp literal_params?(_), do: false

  defp literal_value?(v) when is_binary(v), do: not String.contains?(v, "$")
  defp literal_value?(v) when is_map(v), do: literal_params?(v)
  defp literal_value?(v) when is_list(v), do: Enum.all?(v, &literal_value?/1)
  defp literal_value?(_), do: true

  # The database job owns the response. The socket remembers only its cooldown.
  def dispatch_effects(socket, effects) do
    signals = Autogenesis.LlmResult.run_effects(socket.assigns.build_id,
      AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), effects, socket.assigns[:last_llm_call] || 0)
    if :page_ai_queued in signals, do: assign(socket, :last_llm_call, System.system_time(:second)), else: socket
  end

  def stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), stringify_keys(v)} end)
  end

  def stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)
  def stringify_keys(value), do: value

  # Pull device coordinates out of the join payload. Accepts numbers or numeric
  # strings; returns %{"lat"=>_, "lon"=>_} (the shape Builds.localize_for_session
  # expects) or %{} when absent/invalid (degrade to baked params).
  def coords_from_join(params) when is_map(params) do
    coords =
      with lat when is_float(lat) <- parse_coord(params["lat"] || params["latitude"]),
           lon when is_float(lon) <- parse_coord(params["lon"] || params["longitude"]) do
        # ~1 km, the precision every reader uses (the geocode cache keys on
        # exactly this). Current clients round before sending; this holds the
        # line for builds already installed on devices.
        %{"lat" => Float.round(lat, 2), "lon" => Float.round(lon, 2)}
      else
        _ -> %{}
      end

    # CAPABILITY LAYER (Phase 2): the client's live device locale (BCP-47) and
    # IANA timezone, carried in user_context for the caller's own display facets.
    # Both optional; kept only when well-formed so a device abbreviation can't
    # reach the timezone facet.
    coords
    |> put_present("locale", device_locale_param(params["locale"]))
    |> put_present("timezone", device_timezone_param(params["timezone"]))
    |> put_present("tz_offset", tz_offset_param(params["tz_offset"]))
  end

  def coords_from_join(_), do: %{}

  defp put_present(map, _k, nil), do: map
  defp put_present(map, k, v), do: Map.put(map, k, v)

  defp device_locale_param(l) when is_binary(l) and l != "", do: l
  defp device_locale_param(_), do: nil

  defp device_timezone_param(tz) when is_binary(tz) and tz != "" do
    if String.contains?(tz, "/"), do: tz, else: nil
  end

  defp device_timezone_param(_), do: nil

  # CALLER-LOCAL DATES: the device's UTC offset in minutes (e.g. -300 for
  # Chicago in summer). Integer or numeric string; clamped to real zones,
  # anything else dropped so a hostile client can't skew date math.
  defp tz_offset_param(n) when is_integer(n) and n >= -840 and n <= 840, do: n
  defp tz_offset_param(n) when is_float(n), do: tz_offset_param(trunc(n))

  defp tz_offset_param(s) when is_binary(s) and s != "" do
    case Integer.parse(s) do
      {i, _} -> tz_offset_param(i)
      _ -> nil
    end
  end

  defp tz_offset_param(_), do: nil

  defp parse_coord(n) when is_number(n), do: n / 1.0

  defp parse_coord(s) when is_binary(s) do
    case Float.parse(s) do
      {f, _} -> f
      :error -> nil
    end
  end

  defp parse_coord(_), do: nil
end
