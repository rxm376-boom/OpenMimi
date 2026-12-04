defmodule AutogenesisWeb.BuildChannel.Inputs do
  @moduledoc """
  Declared input binds: the allowlist behind update_input, and owner/input state writes.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  alias Autogenesis.Builds
  alias Autogenesis.Sandbox
  alias Autogenesis.BuildMessages
  alias AutogenesisWeb.ChannelSerializers, as: S

  # Generic deep collect: every "bind" (and Tabs "active_tab") string anywhere
  # in the document. Deliberately broader than AstWalker's UI-slot walk —
  # binds legally live in non-node data lists (Form "fields"), and
  # over-collection only ever ADDS a key some part of the tree names, which is
  # precisely the declared set. Depth-capped like the walker.
  @input_bind_max_depth 200

  # ====================================================================
  # DECLARED INPUT BINDS — the allowlist behind update_input.
  # ====================================================================
  # update_input used to accept ANY bind string: put_bind_path would happily
  # write any (nested) $state path a member's socket named, whether or not any
  # input in the tree bound it — arbitrary key injection into shared state,
  # and a bypass of every key-scope opinion the app declared. The fix is the
  # declarative one: the AST already says exactly which keys its inputs bind,
  # so the server derives that set and refuses everything else. No new
  # authoring surface, nothing for the model to learn — the tree IS the grant.
  #
  # The set is every "bind" string in the document (walked generically, so
  # Form "fields" entries and audience forks are included), plus Tabs'
  # "active_tab" prop (the renderer feeds it into the same path) and the
  # renderer's own "$local.active_tab" fallback. Binds are normalized exactly
  # like the client's StateResolver.normalizeBind: bare key -> "$local." key.
  # Cached per build revision — an input fires per keystroke.
  def declared_input_bind?(build, ast, bind) when is_binary(bind) do
    cache_key = {build.id, Map.get(build, :updated_at)}

    allowed =
      case Autogenesis.BoundedCache.get(:declared_input_binds, cache_key) do
        {:ok, set} ->
          set

        _ ->
          set = AutogenesisWeb.BuildChannel.collect_input_binds(ast)
          Autogenesis.BoundedCache.put(:declared_input_binds, cache_key, set, 60_000)
          set
      end

    MapSet.member?(allowed, normalize_input_bind(bind))
  end

  def declared_input_bind?(_build, _ast, _bind), do: false

  def normalize_input_bind("$" <> _ = bind), do: bind
  def normalize_input_bind(bind), do: "$local." <> bind

  def collect_input_binds(_node, acc, depth) when depth > @input_bind_max_depth, do: acc

  def collect_input_binds(node, acc, depth) when is_map(node) do
    acc =
      case Map.get(node, "bind") do
        b when is_binary(b) and b != "" -> MapSet.put(acc, normalize_input_bind(b))
        _ -> acc
      end

    acc =
      case node do
        %{"type" => "Tabs", "active_tab" => t} when is_binary(t) and t != "" ->
          MapSet.put(acc, normalize_input_bind(t))

        _ ->
          acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_input_binds(v, a, depth + 1) end)
  end

  def collect_input_binds(list, acc, depth) when is_list(list) do
    Enum.reduce(list, acc, fn v, a -> collect_input_binds(v, a, depth + 1) end)
  end

  def collect_input_binds(_other, acc, _depth), do: acc

  def update_input_write(build_id, ast, bind, value, socket) do
    case Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
           base =
             if map_size(stored) > 0,
               do: stored,
               else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

           ns = put_input_bind(base, bind, value)
           {ns, ns}
         end) do
      {:ok, new_state} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

        {:reply, {:ok, %{state: new_state}}, socket}

      {:error, _} ->
        {:reply, {:error, %{message: "Could not save input"}}, socket}
    end
  end

  # An input's bind arrives fully namespaced: "$local.draft", "$state.rent_amount".
  #
  # $local.* is stored FLAT under that literal key — deliberately, and the same
  # convention ActionExecutor.put_target/3 uses, so actions and inputs agree on
  # where a draft lives.
  #
  # A $state.* bind was stored under its literal key TOO, and that was a silent
  # data bug: a collaborative shared input wrote a "$state.rent_amount" key while
  # every reader in the tree resolves "rent_amount". The write succeeded, the
  # broadcast went out, and nothing on screen changed — the failure mode the
  # renderer's write_action comment describes ("the value silently vanishes on
  # the next rebuild"). Strip the prefix so the value lands on the real key.
  #
  # $context.* is server-authoritative and re-injected every run; a write there
  # can only ever leave junk, so it is dropped rather than persisted. (The build
  # -time guard for that lives in ActionShapeValidator; this is the wire-level
  # twin, since an input bind never goes through action validation.)
  defp put_input_bind(base, "$context." <> _rest, _value), do: base

  defp put_input_bind(base, "$state." <> path, value) when path != "" do
    put_bind_path(base, String.split(path, "."), value)
  end

  defp put_input_bind(base, bind, value), do: Map.put(base, bind, value)

  def put_bind_path(base, [key], value), do: Map.put(base, key, value)

  def put_bind_path(base, [key | rest], value) do
    child =
      case Map.get(base, key) do
        m when is_map(m) -> m
        _ -> %{}
      end

    Map.put(base, key, put_bind_path(child, rest, value))
  end

  def put_bind_path(base, [], _value), do: base

  # If a Stream video is being replaced by a different value, delete the old one.
  def reclaim_replaced_video(old, new) when is_binary(old) do
    case Autogenesis.Uploads.Stream.uid_from_url(old) do
      uid when is_binary(uid) ->
        if to_string(new) != old,
          do: Task.start(fn -> Autogenesis.Uploads.Stream.delete_video(uid) end)

      _ ->
        :ok
    end
  end

  def reclaim_replaced_video(_old, _new), do: :ok

  def send_message_guarded(build_id, sender, body, socket) do
    build = Sandbox.get_build!(build_id)

    cond do
      # ALERTS-PLAN §2.6: a closed room keeps its FEED — the host's word and
      # Mimi's facts still land, and everyone still reads them. Only the
      # replies stop, which is why the column is named for the composer and
      # why a host is not stopped by it.
      Map.get(build, :chat_closed) == true and not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply,
         {:error,
          %{
            code: "chat_closed",
            message: "Replies are off for this event – you'll still see updates here."
          }}, socket}

      true ->
        case AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :message) do
          {:error, msg} ->
            {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

          :ok ->
            send_message_create(build_id, sender, body, socket)
        end
    end
  end

  defp send_message_create(build_id, sender, body, socket) do
    case post_chat(build_id, sender, body) do
      {:ok, message} ->
        {:reply, {:ok, %{id: message.id}}, socket}

      {:error, :empty} ->
        {:reply, {:error, %{message: "Message can't be empty"}}, socket}

      {:error, _reason} ->
        {:reply, {:error, %{message: "Couldn't send message"}}, socket}
    end
  end

  @doc """
  POST IN THE CHAT and everything a post sets going – the live broadcast, the
  unread badge, the push and the email, Mimi's answer from saved answers. The
  one path for a message typed in the box and for a host's message scheduled
  from it (`ScheduledMessages`), so a scheduled post reaches people exactly as
  a typed one would. No gate here: the callers decide who may post.
  `{:ok, message}` | `{:error, reason}`.
  """
  def post_chat(build_id, sender, body) do
    case BuildMessages.create(build_id, sender, body) do
      {:ok, message} ->
        # Preload sender so the serialized payload carries identity.
        message = BuildMessages.with_senders([message]) |> hd()
        payload = AutogenesisWeb.BuildChannel.Support.serialize_message(message)
 
        # Fan out to everyone joined to this build (including the sender's other
        # devices). The sender's CURRENT socket also gets it via this broadcast,
        # so we reply with just :ok and let the broadcast deliver the message —
        # one code path, no double-render.
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:new_message, payload})

        # Home-screen unread bump to the build's audience NOT currently in chat.
        # Skipped for public builds (too noisy) — see maybe_fan_out_unread.
        # (A participant sender is never in the account audience, so every
        # account gets the badge — which is right: a guest spoke.)
        AutogenesisWeb.BuildChannel.Support.maybe_fan_out_unread(build_id, if(is_integer(sender), do: sender, else: nil))

        # The people who are NOT looking: a push for anyone with the app, a
        # batched email for everyone else. After the reply's work, never in
        # its way — a delivery that fails costs a notification, not the post.
        #
        # SCREENING (Sep 18 2026): with Mimi checking this event, a guest's
        # push and email wait for her verdict; the chat above already has the
        # message. With the job off this is `ChatDelivery.posted/2` exactly.
        Task.start(fn -> Autogenesis.Screening.deliver_after_check(build_id, message) end)

        # ASSISTANT-BLUEPRINT §3.4: a guest's question Mimi can answer from the
        # host's saved answers, on an event whose questions job is Handle it.
        Autogenesis.Workers.AnswerMatch.chat_posted(
          Autogenesis.Sandbox.get_build!(build_id),
          message,
          is_integer(sender) and AutogenesisWeb.BuildChannel.Writes.host?(sender, Autogenesis.Sandbox.get_build!(build_id))
        )

        {:ok, message}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The co-hosts chat's refusals, in words (owner, Sep 25 2026).
  def host_chat_refusal(:forbidden), do: %{"code" => "forbidden", "message" => "This chat is for the event's hosts."}
  def host_chat_refusal(:empty), do: %{"code" => "invalid", "message" => "Message can't be empty"}
  def host_chat_refusal(:too_long), do: %{"code" => "invalid", "message" => "That's too long – keep it under 2,000 characters."}
  def host_chat_refusal(:not_found), do: %{"code" => "not_found", "message" => "That message isn't yours to change."}
  def host_chat_refusal(_), do: %{"code" => "failed", "message" => "Couldn't do that just now – try again."}

  # Per-build audio counter — observability only (raw SQL, no schema change).
  # Any DB hiccup degrades silently rather than blocking a recording.
  def bump_audio_count(build_id) do
    Autogenesis.Repo.query(
      "UPDATE builds SET audio_count = COALESCE(audio_count, 0) + 1 WHERE id = $1",
      [coerce_id(build_id)]
    )
  rescue
    _ -> :ok
  end

  defp coerce_id(id) when is_integer(id), do: id

  defp coerce_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, _} -> n
      _ -> id
    end
  end

  defp coerce_id(id), do: id

  def list_messages_reply(build_id, params, socket) do
 
    opts =
      []
      |> AutogenesisWeb.BuildChannel.Support.maybe_put(:limit, params["limit"])
      |> AutogenesisWeb.BuildChannel.Support.maybe_put(:before_id, params["before_id"])
      # A report hides the reported message for its reporter (ChatModeration).
      |> Keyword.put(:viewer, AutogenesisWeb.BuildChannel.ChatModeration.viewer(socket))

    result = BuildMessages.list(build_id, opts)
    messages = BuildMessages.with_senders(result.messages)

    # UX-AUDIT-2 M3: a viewer the guest-list gate does not admit reads the
    # words under "A guest" – the hosts, Mimi and their own stay named.
    build = Autogenesis.Sandbox.get_build(build_id)
    hosts = Autogenesis.GuestPrivacy.host_key_set(build)
    viewer = socket.assigns[:user_id] || socket.assigns[:guest_id]

    serialized =
      Enum.map(messages, fn m ->
        m
        |> AutogenesisWeb.BuildChannel.Support.serialize_message()
        |> Autogenesis.GuestPrivacy.gate_message(build, viewer, hosts)
      end)

    {:reply,
     {:ok,
      %{
        messages: serialized,
        has_more: result.has_more
      }}, socket}
  end

  # Keep every field the invite UIs read (status, participant?, build_*) and
  # blank only the two PII slots.
  def redact_invite_emails(invite) when is_map(invite) do
    invite
    |> Map.replace(:receiver_email, nil)
    |> Map.replace(:sender_email, nil)
    |> Map.replace("receiver_email", nil)
    |> Map.replace("sender_email", nil)
  end

  def redact_invite_emails(other), do: other

  def do_evolve(build, prompt, params, user_id, build_id, socket) do
    audience = sanitize_audience(params["audience"])

    cond do
      # AI-DOOR audit (owner, Sep 29 2026: "owners invite for a reason"): every
      # HOST asks, as every host already edits the page by hand (UX-AUDIT-12).
      # The words used to be the app builder's ("fork it to make changes").
      not AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) ->
        {:reply,
         {:error,
          %{
            code: "forbidden",
            message: "Only a host can change this event."
          }}, socket}

      # GUARD (no linked evolves): an external surface that isn't forked has no
      # tree of its own — editing it would fall back to the base (internal).
      # Refuse instead, so the surfaces stay independent. The base tree always
      # exists, so "internal" is never guarded.
      audience == "external" and
          not Autogenesis.Audiences.forked?(AutogenesisWeb.BuildChannel.Support.decode_ast(build), audience) ->
        {:reply,
         {:error, %{code: "not_set_up", message: "Set up the guest view first."}}, socket}

      true ->
        do_evolve_owner(build, prompt, params, user_id, build_id, socket)
    end
  end

  def do_evolve_owner(build, prompt, params, user_id, build_id, socket) do
    attachments = Autogenesis.Uploads.sanitize_descriptors(params["attachments"])
      # Edit Mode sends the last few things the owner asked for this session so
      # the model can resolve references like "bigger" / "warmer". History only —
      # already applied; sanitized to a bounded list of strings.
      recent = sanitize_recent(params["recent"])
      # Suggestion-origin telemetry: did this edit start from a tapped chip.
      edit_meta = %{
        from_suggestion: params["from_suggestion"] == true,
        suggestion_text:
          if(is_binary(params["suggestion_text"]),
            do: String.slice(params["suggestion_text"], 0, 200),
            else: nil
          ),
        # NODE-PINNED QUICK EDIT: the nid the owner long-pressed. Sanitized
        # to a short opaque token; the AI layer resolves it against the edit
        # surface and simply escalates to a full evolve if it doesn't exist —
        # a forged/stale nid can never do more than an ordinary evolve could.
        target_nid:
          if(is_binary(params["target_nid"]) and params["target_nid"] != "",
            do: String.slice(params["target_nid"], 0, 64),
            else: nil
          ),
        # NOTHING ON THE PAGE IS LIVE UNTIL SAVED (owner, Sep 24 2026 –
        # UX-AUDIT-11): an AI change always lands in the draft, opened below
        # when there is none, whichever door asked for it.
        draft: true,
        # AUDIENCE SCOPE (Phase 2): the editor tab this evolve addresses.
        # Anything but a known surface normalizes to "internal".
        audience: sanitize_audience(params["audience"]),
        # MANAGER-PLAN §3: an add the manager proposed (the desk's "Add it")
        # — careful backend, logged with an Undo. Only the literal marker
        # is honoured; anything else is an ordinary evolve.
        source: if(params["source"] == "manager", do: "manager"),
        card: if(is_binary(params["card"]), do: String.slice(params["card"], 0, 40)),
        # AI-DOOR-PLAN: the phase tab the host was standing on (before |
        # during | after), nil on the whole page. An add lands there and a
        # move reorders within it – the manual door's rule, for the AI door.
        phase_tab: Autogenesis.EventPages.tab(params["phase_tab"]),
        # AI-DOOR audit (Sep 29 2026): who asked (a co-host is a host), and
        # this ask's token – its one reply, and an Undo of exactly its landing.
        actor_id: user_id,
        ask: ask_token()
      }

      # Unified discovery funnel: chip-originated evolves land in
      # discovery_events alongside every other discovery surface.
      # (generation_costs.from_suggestion keeps the kept-vs-reverted view.)
      if edit_meta.from_suggestion and is_binary(edit_meta.suggestion_text) do
        st = edit_meta.suggestion_text

        {surface, edited} =
          cond do
            String.starts_with?(st, "idea:") ->
              # Ideas cards carry the card id, not the phrase — not comparable.
              {"idea_card", nil}

            String.starts_with?(st, "assistant:") ->
              base = String.replace_prefix(st, "assistant:", "")
              {"assistant_edit", String.trim(prompt) != String.trim(base)}

            true ->
              {"build_chip", String.trim(prompt) != String.trim(st)}
          end

        Autogenesis.DiscoveryEvent.record(%{
          user_id: user_id,
          build_id: build_id,
          surface: surface,
          suggestion: st,
          prompt: prompt,
          edited: edited
        })
      end

    # The evolve only stages into a draft that exists when it lands.
    Autogenesis.Builds.Draft.start(build_id)

    # Asked for outside the edit session, it waits for the host the way one
    # of Mimi's ideas does – named on the desk's waiting row.
    unless AutogenesisWeb.BuildChannel.Hosting.in_session?(socket),
      do: Autogenesis.Builds.Draft.note_waiting(build_id, "The change you asked for")

    case params["as_add"] do
      # AI-DOOR audit: a block from the catalogue that Mimi builds is already
      # an addition – there is nothing for intake to decide – so it goes
      # straight onto the add queue, as an idea's "Add it" does. The box frees
      # at once and the block lands when it is ready.
      label when is_binary(label) and label != "" ->
        started =
          Autogenesis.Workers.AdditionRunner.start_requests(
            build,
            [%{"request" => prompt, "label" => String.slice(String.trim(label), 0, 80)}],
            user_id,
            phase_tab: edit_meta.phase_tab
          )

        Autogenesis.Funnel.track("ask_answered", %{
          user_id: user_id,
          build_id: build_id,
          props: %{"rung" => "tile", "status" => if(started > 0, do: "done", else: "failed")}
        })

        {:reply, {:ok, %{status: "adding", ask: edit_meta.ask, started: started > 0}}, socket}

      _ ->
        :ok = Builds.evolve(build, prompt, %{}, attachments, recent, edit_meta)
        {:reply, {:ok, %{status: "evolving", ask: edit_meta.ask}}, socket}
    end
  end

  # One ask, one token: short, unguessable, and meaningless outside its reply.
  defp ask_token, do: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)

  def sanitize_audience(a) when a in ["internal", "external"], do: a
  def sanitize_audience(_), do: "internal"

  # Bound + clean the Edit Mode rolling context: at most 10 non-empty strings,
  # each length-capped so a pathological client can't bloat the prompt.
  defp sanitize_recent(list) when is_list(list) do
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&String.slice(&1, 0, 300))
    |> Enum.take(-10)
  end

  defp sanitize_recent(_), do: []

  # Shared full-state payload for a specific surface — get_state and
  # set_active_surface both mount the named surface and run the same egress
  # chain (audience → scopes → external narrowing → sticker anonymity → draft),
  # tagging the payload with its surface so the client applies it to the tab.
  def surface_state_payload(socket, build, tier, surface) do
    user_context = socket.assigns[:user_context] || %{}
    user_id = socket.assigns[:user_id]

    result =
      Builds.load_state(build, user_id, user_context,
        tier: tier,
        surface: surface
      )

    S.full_state(result)
    |> AutogenesisWeb.BuildChannel.Writes.audience_payload(build, tier, AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build), user_context)
    |> AutogenesisWeb.BuildChannel.Writes.project_full_state(
      socket.assigns[:scope_config] || %{},
      socket.assigns[:scope_viewer] || AutogenesisWeb.BuildChannel.Writes.scope_viewer(user_id || socket.assigns[:guest_id], build),
      socket.assigns[:screen_held] || []
    )
    |> AutogenesisWeb.BuildChannel.Writes.narrow_full_state(socket.assigns[:external_read_keys])
    # (This refresh used to strip sticker names only, so a question's asker
    # id reached every device on it. One cut now, both components.)
    |> AutogenesisWeb.BuildChannel.Writes.guest_names_full_state(
      socket.assigns[:guest_names] || Autogenesis.GuestNames.egress(result.ast),
      socket.assigns[:scope_viewer] || AutogenesisWeb.BuildChannel.Writes.scope_viewer(user_id || socket.assigns[:guest_id], build)
    )
    # :surface (atom, matching full_state's own key — a string "surface" here
    # would JSON-encode as a duplicate key) — the authoritative namespace tag.
    |> Map.put(:surface, surface)
    |> Map.put("show_my_activity", AutogenesisWeb.BuildChannel.Access.show_my_activity?(build.id, user_id))
    |> AutogenesisWeb.BuildChannel.Support.apply_draft_view(
      build,
      AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build),
      socket.assigns[:draft_session] == true
    )
  end
end
