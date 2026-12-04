defmodule AutogenesisWeb.BuildChannel.Writes do
  @moduledoc """
  Helpers behind writes: media links, action authorization (tiers, roles, write scopes), and server-authoritative game moves.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  require Logger
  import Phoenix.Socket, only: [assign: 3]
  alias Autogenesis.ActionExecutor
  alias Autogenesis.Builds
  alias Autogenesis.Sandbox
  alias Autogenesis.Social
  alias AutogenesisWeb.ChannelSerializers, as: S

  # %{normalized_bind => engine game} for every game component in the doc
  # (audience forks included). Cached per build revision, like the
  # declared-input-binds set. nil for a bind no game component declares.
  @game_component_types %{"TicTacToe" => "tictactoe", "ConnectFour" => "connect_four"}

  # Shared owner write: stage into the draft while THIS screen is in the edit
  # session, otherwise commit through the single-writer StateServer and
  # broadcast the full snapshot. Factored out of update_owner_field /
  # currently_add / media_link_resolve so a new owner-fill intent can't
  # quietly skip the draft branch (which is how an edit-session write ends up
  # published immediately).
  #
  # UX-AUDIT-11 H1 (owner, Sep 24 2026): outside edit mode these are the host
  # USING their event – the song, the open/closed sign, "currently", a video –
  # not editing it, so they go live. They used to stage whenever any draft
  # existed, so one of Mimi's ideas waiting on the desk quietly held back
  # everything the host did on their own event.
  def write_owner_value(build, socket, key, value, extra_reply) do
    # The draft is the OWNER's edit session: a co-host's write lands live
    # rather than inside somebody else's unpublished draft.
    if owner_session?(socket, build) do
      base =
        case read_app_state(build.id, socket_surface(socket)) do
          stored when is_map(stored) and map_size(stored) > 0 -> AutogenesisWeb.BuildChannel.Support.stringify_keys(stored)
          _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))
        end

      base =
        AutogenesisWeb.BuildChannel.Support.draft_view_state(
          base,
          Autogenesis.Builds.Draft.get(build.id)
        )

      Autogenesis.Builds.Draft.put_override(build.id, key, value)

      reply =
        Map.merge(extra_reply, %{
          state: Map.put(base, key, value),
          draft: %{"has_changes" => true}
        })

      {:reply, {:ok, reply}, socket}
    else
      result =
        Autogenesis.Builds.StateServer.update_on(build.id, socket_surface(socket), fn stored ->
          base =
            if map_size(stored) > 0,
              do: stored,
              else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))

          ns = Map.put(base, key, value)
          {ns, ns}
        end)

      case result do
        {:ok, new_state} ->
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, socket_surface(socket), new_state})

          {:reply, {:ok, Map.put(extra_reply, :state, new_state)}, socket}

        {:error, _} ->
          {:reply, {:error, %{message: "Could not save"}}, socket}
      end
    end
  end

  @doc """
  Is this the OWNER, with THIS screen in their edit session (edit mode, or
  the Make it yours dock) and a draft to write into? The one test every
  owner write asks before staging (UX-AUDIT-11 H1) – never "does a draft
  exist", which is true while the host is nowhere near edit mode.
  """
  def owner_session?(socket, build) do
    socket.assigns[:draft_session] == true and editor?(socket.assigns[:user_id], build) and
      Autogenesis.Builds.Draft.active?(build.id)
  end

  # The event as this socket should see it: the owner's edit session gets the
  # artwork staged in the draft laid over it, everyone else the saved row.
  # ONE-PANEL-PLAN §4: and the settings waiting for Save – the day, the
  # place, the RSVPs… – so the page, the countdown and every row in the panel
  # show what Save will write (`StagedSettings.preview/2`).
  defp staged_for(build, socket) do
    if socket.assigns[:draft_session] == true and editor?(socket.assigns[:user_id], build) do
      build
      |> AutogenesisWeb.BuildChannel.Hosting.with_staged_look()
      |> AutogenesisWeb.BuildChannel.StagedSettings.preview(Autogenesis.Builds.Draft.get(build.id))
    else
      build
    end
  end

  # Real art for real named things; generic stock only for game/other. A miss
  # returns "" and the client renders the designed gradient placeholder.
  def resolve_currently_art(kind, title) do
    img_kind =
      case kind do
        k when k in ~w(book movie tv music) -> k
        _ -> "photo"
      end

    case Autogenesis.DataResolver.fetch("images", %{"query" => title, "kind" => img_kind}) do
      {:ok, %{"url" => url}} when is_binary(url) -> url
      _ -> ""
    end
  rescue
    _ -> ""
  end

  # Every collection name a Guestbook (or StickerWall) node in this AST actually
  # declares (default "guestbook"/"stickers") — the allowlist for the open sign
  # path. Walks the WHOLE decoded document, not just screen roots, so a wall
  # living in an audience fork (the external surface) is signable
  # too — AstRoots.roots/1 does not descend into "audiences".
  def guestbook_collections(ast) when is_map(ast) do
    ast
    |> collect_guestbook_collections()
    |> Enum.uniq()
  end

  def guestbook_collections(_), do: []

  defp collect_guestbook_collections(%{"type" => "Guestbook"} = node) do
    [to_string(node["collection"] || "guestbook")] ++ collect_guestbook_children(node)
  end

  # StickerWall rides the SAME open sign path (a sticker is a one-emoji
  # guestbook entry: identity stamped, length capped, rate guarded).
  defp collect_guestbook_collections(%{"type" => "StickerWall"} = node) do
    [to_string(node["collection"] || "stickers")] ++ collect_guestbook_children(node)
  end

  defp collect_guestbook_collections(node) when is_map(node),
    do: collect_guestbook_children(node)

  defp collect_guestbook_collections(list) when is_list(list),
    do: Enum.flat_map(list, &collect_guestbook_collections/1)

  defp collect_guestbook_collections(_), do: []

  defp collect_guestbook_children(node) do
    Enum.flat_map(node, fn {_k, v} -> collect_guestbook_collections(v) end)
  end

  # ---- Shared plumbing for the platform-owned component write paths --------
  # (Guestbook / StickerWall predate this helper and keep their inline copies.)

  # The closed allowlist for an open component write path: only collections an
  # actual node of `type` declares (or its default name) are writable, so the
  # path can never be pointed at arbitrary app data.
  def reviews_collections(ast), do: component_collections(ast, "Reviews", "reviews")

  @doc """
  UX-AUDIT-6 M2: may a "report" name this list? Only one the page's own
  Guestbook (`kind` "guestbook") or Reviews ("review") declares. No name means
  the component's default, which must then be declared too.
  """
  def report_collection_allowed?(build, kind, collection) do
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    {allowed, default} =
      case kind do
        "guestbook" -> {guestbook_collections(ast), "guestbook"}
        "review" -> {reviews_collections(ast), "reviews"}
        _ -> {[], nil}
      end

    name = if is_binary(collection) and collection != "", do: collection, else: default
    is_binary(name) and name in allowed
  rescue
    _ -> false
  end
  def waitlist_collections(ast) do
    # Waitlist blocks, an Rsvp's named overflow, and — when the page has an
    # Rsvp but names none — the platform's reserved collection
    # (Rsvps.platform_waitlist/0): capacity is the organizer's declaration,
    # so its overflow can never depend on the page having built one.
    component_collections(ast, "Waitlist", "waitlist") ++
      List.wrap(Autogenesis.Rsvps.waitlist_collection(ast))
  end
  def date_poll_collections(ast), do: component_collections(ast, "DatePoll", "date_votes")

  # Every mirror target a component declares (base tree + audience forks, same
  # walk as the collection allowlists): DatePoll's "date_target" for the locked
  # date, AvailabilityGrid's "slot_target" for the locked slot. Only bare
  # top-level state keys that are SEEDED in the AST qualify — the mirror can
  # never mint a key the page did not declare, and never touches
  # $local/$context/nested paths.
  #
  # ONE WALK FOR BOTH, deliberately. The two locks are the same shape (a host
  # decides, the platform writes the lifecycle, the page is told where the
  # decision landed), and two copies of a "which keys may the platform write"
  # rule is the drift that ends with one of them accepting a nested path.
  # The weekday inside a grid slot ("Wed", "Wed | 19:30", "Wednesday | 7pm"),
  # as one of Cadence's own tokens, or nil when the column is not a weekday at
  # all (showcase-day's columns are times on one day, and nothing about them
  # repeats). Reads the DAY half only and matches on its first three letters,
  # which is every spelling a page is likely to render; the vocabulary comes
  # from Cadence so a new token there cannot leave this behind.
  def slot_weekday(slot) when is_binary(slot) do
    day =
      slot
      |> String.split("|", parts: 2)
      |> List.first()
      |> to_string()
      |> String.trim()
      |> String.downcase()

    Enum.find(Autogenesis.Cadence.dows(), fn dow -> String.starts_with?(day, dow) end)
  end

  def slot_weekday(_), do: nil

  defp mirror_targets(ast, type, prop) when is_map(ast) do
    seeded = ast |> Map.get("state", %{}) |> then(&if(is_map(&1), do: Map.keys(&1), else: []))

    ast
    |> collect_mirror_targets(type, prop)
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  defp mirror_targets(_ast, _type, _prop), do: []

  defp collect_mirror_targets(%{"type" => t} = node, type, prop) when t == type do
    own =
      case node[prop] do
        key when is_binary(key) ->
          key = key |> String.trim() |> String.replace_prefix("$state.", "")
          if key != "" and not String.contains?(key, "."), do: [key], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_mirror_targets(v, type, prop) end)
  end

  defp collect_mirror_targets(node, type, prop) when is_map(node),
    do: Enum.flat_map(node, fn {_k, v} -> collect_mirror_targets(v, type, prop) end)

  defp collect_mirror_targets(list, type, prop) when is_list(list),
    do: Enum.flat_map(list, &collect_mirror_targets(&1, type, prop))

  defp collect_mirror_targets(_node, _type, _prop), do: []

  def mirror_locked_date(socket, build, ast, date),
    do: mirror_locked(socket, build, ast, mirror_targets(ast, "DatePoll", "date_target"), date, "date_poll_lock")

  def mirror_locked_slot(socket, build, ast, slot),
    do:
      mirror_locked(
        socket,
        build,
        ast,
        mirror_targets(ast, "AvailabilityGrid", "slot_target"),
        slot,
        "slot_lock"
      )

  defp mirror_locked(socket, build, ast, targets, value, label) do
    case targets do
      [] ->
        :ok

      targets ->
        build_id = socket.assigns.build_id
        member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]

        context = %{
          "caller_id" => member_id,
          "caller_name" => socket.assigns[:caller_name],
          "caller_email" => socket.assigns[:caller_email] || "",
          "build_id" => build_id,
          "is_owner" => owner?(member_id, build),
          "role" => role_name(member_id, build),
          "roles" => role_ids(member_id, build),
          "ast" => ast,
          "local_state" => %{},
          "surface" => socket_surface(socket)
        }

        action = %{
          "type" => "sequence",
          "steps" =>
            Enum.map(targets, fn t ->
              %{"type" => "update_state", "target" => t, "value_source" => value}
            end)
        }

        result =
          Autogenesis.Builds.StateServer.update_on(build_id, socket_surface(socket), fn stored ->
            current =
              if map_size(stored) > 0,
                do: stored,
                else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

            {ns, _effects} = ActionExecutor.execute(action, current, context)
            {ns, ns}
          end)

        case result do
          {:ok, new_state} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, socket_surface(socket), new_state})

          {:error, reason} ->
            Logger.warning("#{label}: mirror failed for build #{build_id}: #{inspect(reason)}")
        end

        :ok
    end
  end

  def valid_iso_date?(s) when is_binary(s), do: match?({:ok, _}, Date.from_iso8601(s))
  def valid_iso_date?(_), do: false

  # MULTIDAY-PLAN §5 — a DatePoll candidate the platform can vote on and lock
  # in: one ISO day, or an ISO first/last range of at most
  # Build.max_span_days/0 days. ComponentReference.date_poll_option/1 is the
  # one reader, so the prompt, the validator and this channel cannot disagree
  # about what an option is.
  def valid_date_poll_option?(s), do: match?({:ok, _}, Autogenesis.ComponentReference.date_poll_option(s))

  @doc "Why a DatePoll candidate was refused, in words a person can read."
  def date_poll_option_error(s) do
    case Autogenesis.ComponentReference.date_poll_option(s) do
      {:error, why} -> why
      _ -> "That isn't a date."
    end
  end

  @doc """
  THE LOCK-IN WRITE: the host settles a DatePoll candidate and the event
  becomes `dated` — through `Sandbox.set_lifecycle/4`, still the ONE bridge
  from page interaction to the lifecycle. A range declares its last day in
  the same write (`last_day:`), so there is never a moment where the event is
  the first day alone; a single day passes no `last_day:` and leaves the
  stored end for the changeset to judge, exactly as before ranges existed.

  `{:ok, updated_build, first_iso, last_iso | nil}` or `{:error, reason}`.
  Logs the span on the funnel (`date_poll_locked`, `days`).
  """
  def lock_date_poll(build_id, option, user_id \\ nil) do
    build = Autogenesis.Sandbox.get_build!(build_id)

    case Autogenesis.ComponentReference.date_poll_option(option) do
      # ROUND-DAY-PLAN §3: on a series whose guests vote each round's day, the
      # lock sets THIS round's day – the host's `next_date`, through the same
      # writer the date picker uses, so the notice and the countdown follow –
      # and never the series' schedule.
      {:ok, {:day, first, _}} when build.lifecycle == "recurring" ->
        first_iso = Date.to_iso8601(first)

        case Autogenesis.Sandbox.set_when(build_id, %{"next_date" => first_iso}) do
          {:ok, updated} ->
            Autogenesis.RoundOff.track_day_set(updated, first, "vote", user_id)
            {:ok, updated, first_iso, nil}

          {:error, reason} ->
            {:error, reason}
        end

      {:ok, {_kind, _first, _last}} when build.lifecycle == "recurring" ->
        {:error, "Pick one day for this round."}

      {:ok, {kind, first, last}} ->
        first_iso = Date.to_iso8601(first)
        last_iso = if kind == :range, do: Date.to_iso8601(last)
        opts = if last_iso, do: [last_day: last_iso], else: []

        case Autogenesis.Sandbox.set_lifecycle(build_id, "dated", first_iso, opts) do
          {:ok, updated} ->
            Autogenesis.Funnel.track("date_poll_locked", %{
              user_id: user_id,
              build_id: build_id,
              props: %{
                "kind" => Atom.to_string(kind),
                "days" => if(last, do: Date.diff(last, first) + 1, else: 1)
              }
            })

            {:ok, updated, first_iso, last_iso}

          {:error, reason} ->
            {:error, reason}
        end

      {:error, why} ->
        {:error, why}
    end
  end

  defp component_collections(ast, type, default) when is_map(ast) do
    ast |> collect_component_collections(type, default) |> Enum.uniq()
  end

  defp component_collections(_, _, _), do: []

  defp collect_component_collections(%{"type" => type} = node, type, default) do
    [to_string(node["collection"] || default)] ++
      collect_component_children(node, type, default)
  end

  defp collect_component_collections(node, type, default) when is_map(node),
    do: collect_component_children(node, type, default)

  defp collect_component_collections(list, type, default) when is_list(list),
    do: Enum.flat_map(list, &collect_component_collections(&1, type, default))

  defp collect_component_collections(_, _, _), do: []

  defp collect_component_children(node, type, default) do
    Enum.flat_map(node, fn {_k, v} -> collect_component_collections(v, type, default) end)
  end

  # Stars arrive as whatever the wire gave us; the truth is an int in 1..5.
  def clamp_stars(s) when is_integer(s), do: min(max(s, 1), 5)
  def clamp_stars(s) when is_float(s), do: clamp_stars(round(s))

  def clamp_stars(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, _} -> clamp_stars(n)
      :error -> nil
    end
  end

  def clamp_stars(_), do: nil

  # Run a platform-authored action for a component write path: caller context
  # assembled server-side (never trusted from the client), executed under the
  # per-build single writer on the socket's surface, broadcast, and replied
  # with the caller's projected state — the same shape guestbook_sign uses.
  def run_component_write(socket, build, ast, action) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]

    context = %{
      "caller_id" => member_id,
      "caller_name" => socket.assigns[:caller_name],
      "caller_email" => socket.assigns[:caller_email] || "",
      "build_id" => build_id,
      "is_owner" => owner?(member_id, build),
      # own_only's bypass is the hosting team (ActionExecutor.own_guard/2); a
      # context without is_host treated a co-host as a guest here.
      "is_host" => host?(member_id, build),
      "role" => role_name(member_id, build),
      "roles" => role_ids(member_id, build),
      "ast" => ast,
      "local_state" => %{}
    }

    result =
      Autogenesis.Builds.StateServer.update_on(build_id, socket_surface(socket), fn stored ->
        current =
          if map_size(stored) > 0,
            do: stored,
            else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

        # SEAT-PLAN §2: some reserved writes can only choose their shape once
        # they can see the state (a claim list lives in $state on one page and
        # in a collection on the next), so `action` may be a builder.
        resolved = if is_function(action, 1), do: action.(current), else: action

        {ns, _effects} =
          ActionExecutor.execute(resolved, current, Map.put(context, "surface", socket_surface(socket)))

        # The platform's reserved waitlist never becomes page state: a
        # collection write mirrors its rows into state[<name>] for the UI to
        # rebind, but nothing on the page reads this one and every viewer
        # would see who's waiting (the RSVP payload gates that). Drop it.
        ns = Map.delete(ns, Autogenesis.Rsvps.platform_waitlist())
        # FACTS-HANDOFF §1, and the same argument: the platform's own media
        # home is not page state either. It is drawn by a platform block and
        # read through `Memories`, per viewer and through the approval gate —
        # mirroring it into `$state` would hand every socket the ungated list.
        ns = Map.delete(ns, Autogenesis.Memories.platform_source())

        {ns, ns}
      end)

    case result do
      {:ok, new_state} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, socket_surface(socket), new_state})

        {:reply, {:ok, %{state: project_for_socket(new_state, socket)}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{message: "That didn't go through: #{inspect(reason)}"}}, socket}
    end
  end

  # STICKERWALL COLLECTIONS — every collection a StickerWall node declares,
  # anywhere in the doc INCLUDING audience forks. A wall may live in the
  # external fork, which AstRoots.roots/1 does not descend into, so we walk the
  # whole decoded document rather than just the screen roots. This is the
  # allowlist for sticker_remove and the set of keys whose attribution
  # project_for_socket / anonymize_full_state strip for non-owner viewers.
  def stickerwall_collections(ast) when is_map(ast) do
    ast
    |> collect_stickerwall_collections()
    |> Enum.uniq()
  end

  def stickerwall_collections(_), do: []

  defp collect_stickerwall_collections(%{"type" => "StickerWall"} = node) do
    [to_string(node["collection"] || "stickers")] ++ collect_stickerwall_children(node)
  end

  defp collect_stickerwall_collections(node) when is_map(node),
    do: collect_stickerwall_children(node)

  defp collect_stickerwall_collections(list) when is_list(list),
    do: Enum.flat_map(list, &collect_stickerwall_collections/1)

  defp collect_stickerwall_collections(_), do: []

  defp collect_stickerwall_children(node) do
    Enum.flat_map(node, fn {_k, v} -> collect_stickerwall_collections(v) end)
  end

  # Build the executor action for an owner collection edit. Matches records by
  # "id" (every collection record carries one); insert value is a plain field map
  # (the executor auto-ids and stamps created_by/created_at).
  def owner_collection_action("set_field", collection, %{"id" => id, "field" => field, "value" => value})
       when is_binary(field) do
    %{
      "type" => "collection_set_field",
      "collection" => collection,
      "match_key" => "id",
      "match_value" => id,
      "field" => field,
      "value" => value
    }
  end

  # Multi-field row patch (e.g. answering a QABox question: answer +
  # answered + answered_at in one write). Same id-keyed collection_update the
  # executor already speaks; owner-gated by the caller above.
  def owner_collection_action("update", collection, %{"id" => id, "patch" => patch})
       when is_map(patch) do
    %{
      "type" => "collection_update",
      "collection" => collection,
      "match_key" => "id",
      "match_value" => id,
      "update_payload" => patch
    }
  end

  def owner_collection_action("delete", collection, %{"id" => id}) do
    %{"type" => "collection_delete", "collection" => collection, "match_key" => "id", "match_value" => id}
  end

  def owner_collection_action("insert", collection, params) do
    value = if is_map(params["value"]), do: params["value"], else: %{}
    %{"type" => "collection_insert", "collection" => collection, "value_source" => value}
  end

  def owner_collection_action(_, _, _), do: nil

  # ---- tier / role / owner-action authorization ----
  # TIER GATE — runs before the action's own gate on every dispatch:
  #   • external-tier viewers (anyone who came by the link and is not on the
  #     guest list yet) are DENIED by default; a page opens an action to them
  #     with "open_to": "everyone".
  # visible_when / surface selection is UX; this is the security.
  def authorize_tier(socket, action, build \\ nil) do
    cond do
      acting_tier(socket, build) != "external" -> :ok
      visitor_allowed?(action) -> :ok
      true -> {:error, :visitor_not_allowed}
    end
  end

  defp visitor_allowed?(%{"open_to" => "everyone"}), do: true

  # THE ACTING TIER – who this socket's person is NOW, for the write gates.
  #
  # `viewer_tier` is fixed when the socket joins, and it has to be: it also
  # picks the surface the page renders and the state namespace writes land in,
  # and the app only learns those from the join. But a signed-in guest who
  # takes part (an RSVP, a vote, a post) is put on the list at that moment
  # (`Sandbox.record_participation/2`), and until Sep 16 2026 they stayed
  # "external" for every gate until they happened to reopen the event: the
  # guest-list buttons they could now see still refused them. So the GATES
  # read the list live, while the surface stays what the join chose. A link
  # guest without an account is external on every join, so nothing changes
  # for them; one query, only for an external account, only on a write.
  def acting_tier(socket, build) do
    tier = socket.assigns[:viewer_tier]
    user_id = socket.assigns[:user_id]

    if tier == "external" and is_integer(user_id) and not is_nil(build) and
         Sandbox.admitted_member?(build, user_id),
       do: "internal",
       else: tier
  end

  defp visitor_allowed?(_), do: false

  @doc """
  A CALLED-OFF EVENT TAKES NO MORE ACTIONS FROM ITS GUESTS (UX-AUDIT-9 H2).

  The page used to carry on completely: a guest opening the link saw the
  called-off banner above a sign-up list that still signed them up, an order
  form that still took the order, and a Pay button that still sent the host
  money. The two worst outcomes this product has are somebody turning up to a
  cancelled event and somebody paying for one, and both were reachable from a
  page that was telling them, at the top, that it was off.

  THE HOSTING TEAM IS EXEMPT, because they may be the ones fixing it — the
  same standing they have on every other gate here.

  NARROW ON PURPOSE. This door is the GENERATED page's actions: sign-ups,
  claims, votes, orders, form submits, pay. Everything a guest might
  legitimately still want after a call-off has its own handler and is
  untouched — the chat (so "wait, is this really off?" still reaches people),
  the Q&A, the guestbook, the RSVP (which closes itself) and the memory
  surfaces. So the exception list is the shape of the codebase rather than an
  enumeration anybody has to maintain.
  """
  def authorize_called_off(build, member_id) do
    if Autogenesis.DataWindow.called_off?(build) and not host?(member_id, build),
      do: {:error, :called_off},
      else: :ok
  end

  # An action marked "owner_only": true may only run for the build owner; this is
  # the SERVER-SIDE enforcement that backs the client's visible_when gating (a
  # participant could otherwise craft the admin action over the wire).
  def authorize_action(action, member_id, build, tier \\ nil)

  def authorize_action(%{"owner_only" => true}, member_id, build, _tier) do
    if owner?(member_id, build), do: :ok, else: {:error, :forbidden_owner}
  end

  # "host_only": true — owner OR co-host. The $context vocabulary has always
  # published `is_host` and called it "the right gate for host controls", and
  # until this clause existed there was no write guard that meant it: the only
  # two were owner_only and a role list whose built-in ids were
  # owner/guest/participant/visitor with no "host" among them. So a page that
  # gated a control the way the doctrine told it to showed a co-host a button
  # the server then refused — the exact view/enforcement split that
  # check_privileged_role_gates exists to prevent, inverted. Every PLATFORM
  # host surface (the desk, a blast, rsvp_close, the date lock) already gates
  # on host?/2; this is the same line drawn for a generated action.
  def authorize_action(%{"host_only" => true}, member_id, build, _tier) do
    if host?(member_id, build), do: :ok, else: {:error, :forbidden_host}
  end

  # "open_to": "everyone" opens an action to people who came by the link; it
  # is read by authorize_tier above and restricts nobody here. Without it an
  # action is open to everyone on the guest list, and the hosting team (owner
  # AND co-hosts) may always run it. (This replaced "allowed_roles", Sep 16
  # 2026: with custom roles gone its only real meanings were "anyone with the
  # link" and "the guest list", and only the owner was exempt, so a
  # visitor-only button refused co-hosts.)
  def authorize_action(_action, _member_id, _build, _tier), do: :ok

  @doc """
  WHO RECORDS A WINNER (`Autogenesis.BracketGate`): an action a Bracket fires
  for a decided match runs only for whom that bracket says – the two sides
  playing and the hosts by default. The rows are read where the page keeps
  them: the collection, else the page's state.
  """
  def bracket_gate(ast, action_id, payload, member_id, build) do
    lists = fn
      # A bracket drawing the going answers (`from_rsvp`) reads the same list
      # the page gets, built the same way.
      "$rsvp.going" ->
        build
        |> Autogenesis.Rsvps.payload(AutogenesisWeb.BuildChannel.Access.roster_members(build), nil, Date.utc_today(), ast)
        |> Map.get("going", [])
        |> List.wrap()

      "$state." <> key when is_binary(key) ->
        case Autogenesis.Collections.list(build.id, key) do
          [_ | _] = rows ->
            rows

          _ ->
            case current_app_state(build, "internal") do
              %{} = st -> List.wrap(Map.get(st, key))
              _ -> []
            end
        end

      _ ->
        []
    end

    Autogenesis.BracketGate.check(ast, action_id, payload, member_id, host?(member_id, build), lists)
  rescue
    _ -> :ok
  end

  @doc """
  THE EVENT'S WORDS ARE A HOST'S TO FIX (CRUD-PLAN §7.1). The renderer shows
  an EditInline's pencil to every host outside edit mode, but the save behind
  it was synthesized `owner_only` (`AstRepair.Navigation`), so a co-host could
  type a correction and have it refused. New pages get `host_only` at the
  source; this is the same line for pages generated before that, read off the
  tree at dispatch rather than rewritten in place.

  Narrow on purpose: only a plain `update_state` marked owner-only, and only
  when an EditInline on this surface names it. Anything else keeps its gate.
  """
  def word_save_gate(ast, action_id, %{"owner_only" => true, "type" => "update_state"} = action)
      when is_binary(action_id) do
    if editinline_names?(ast, action_id),
      do: action |> Map.delete("owner_only") |> Map.put("host_only", true),
      else: action
  end

  def word_save_gate(_ast, _action_id, action), do: action

  @doc """
  ONE SUBMIT, ONE ROW (MANUAL-LIFECYCLE-AUDIT F75, Journey 73). A writing
  club's "Add it" sat under a plain text box; a double-click sent the same
  draft twice before the clear came back, and two identical rows landed.
  An action that adds a row from a draft it then clears (`clear_bind`) is a
  submit: the same person sending the same action with the same draft and
  payload again within a moment is the same tap, answered with the state as
  it is. Counters, votes and games clear no draft and are never held, and
  the same words typed again after the box cleared are a new submit.
  `:ok`, or the reply for the repeat.
  """
  def draft_submit_once(socket, build_id, member_id, action_id, action, params) do
    if draft_submit?(action) do
      intent = {build_id, member_id, action_id, :erlang.phash2({params["payload"], params["local_state"]})}

      if Autogenesis.SpamGuard.first_within?(intent),
        do: :ok,
        else: AutogenesisWeb.BuildChannel.Components.reply_current_state(socket, build_id)
    else
      :ok
    end
  end

  @draft_adders ~w(collection_insert collection_upsert array_push array_add array_upsert)

  defp draft_submit?(%{"type" => type, "clear_bind" => clear} = _step)
       when type in @draft_adders and clear not in [nil, "", []],
       do: true

  defp draft_submit?(%{} = action), do: Enum.any?(Map.values(action), &draft_submit?/1)
  defp draft_submit?(list) when is_list(list), do: Enum.any?(list, &draft_submit?/1)
  defp draft_submit?(_), do: false

  @doc """
  THE HOST'S TYPED WORDS WAIT FOR SAVE (owner, Oct 2 2026; walk Journeys 12
  and 13). Plain text typed on the page staged as a `_c` override, but a bound
  inline editor (`"value": "$state.pitch"` – the intro, the name, the meet
  line) saves through its own `update_state`, and a dispatched action is
  page DATA that stays live mid-session (`Builds.Draft`). Half of what a
  host typed went public before Save, under one Save bar.

  So in the owner's edit session, the save behind an inline editor is staged
  into the draft exactly as `update_owner_field` stages it: `:live` for
  everything else, else the reply.
  """
  def stage_host_words(socket, build, ast, action_id, %{"type" => "update_state", "target" => target}, payload)
      when is_binary(action_id) and is_binary(target) do
    key = normalize_owner_state_key(target)

    if key != "" and not String.contains?(key, ".") and owner_session?(socket, build) and editinline_names?(ast, action_id) do
      value =
        case payload do
          %{"value" => v} -> v
          v -> v
        end

      draft = Autogenesis.Builds.Draft.put_override(build.id, key, value)

      base =
        case read_app_state(build.id, socket_surface(socket)) do
          stored when is_map(stored) and map_size(stored) > 0 -> AutogenesisWeb.BuildChannel.Support.stringify_keys(stored)
          _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))
        end

      new_state = AutogenesisWeb.BuildChannel.Support.draft_view_state(base, draft)

      {:reply,
       {:ok, %{state: project_for_socket(new_state, socket), local_updates: %{}, effects: [], draft: %{"has_changes" => true}}},
       socket}
    else
      # Outside edit mode a host's headline goes live at once – and a headline
      # that was the event's name takes the name with it (`Headline`), as the
      # same words do at Save.
      if key == Autogenesis.Headline.key() and editinline_names?(ast, action_id) and host?(socket.assigns[:user_id], build) do
        value = if is_map(payload), do: payload["value"], else: payload
        Autogenesis.Headline.name_follows(build.id, Autogenesis.Headline.live(build.id), %{key => value})
      end

      :live
    end
  end

  def stage_host_words(_socket, _build, _ast, _action_id, _action, _payload), do: :live

  defp editinline_names?(%{"type" => "EditInline", "action_id" => id}, id), do: true

  defp editinline_names?(node, id) when is_map(node),
    do: Enum.any?(node, fn {k, v} -> k != "actions" and editinline_names?(v, id) end)

  defp editinline_names?(list, id) when is_list(list), do: Enum.any?(list, &editinline_names?(&1, id))
  defp editinline_names?(_, _), do: false

  # Owner check tolerates a unified member_id: an integer account id matches the
  # owner; a participant/guest token (string) never can.
  # A durable owner write (currently_add / update_owner_field) always lands in
  # SHARED app_state under the raw key. Generated ASTs occasionally bind these
  # components to "$local.<key>" or "$state.<key>" — without normalization the
  # write lands in app_state under the LITERAL string "$local.<key>" while the
  # renderer reads per-client $local, so the pair splits silently (the
  # "$local.currently" ghost-rows bug: server logs HANDLED, wall stays empty).
  # The renderer normalizes identically (_videoBindPaths); doing it here too
  # protects against older clients, and AstRepair.Navigation.normalize_durable_binds
  # rewrites the bind at generation time so new ASTs never ship the mistake.
  def normalize_owner_state_key("$state." <> key), do: key
  def normalize_owner_state_key("$local." <> key), do: key
  def normalize_owner_state_key(key), do: key

  def owner?(member_id, build), do: is_integer(member_id) and build.owner_id == member_id

  # Run a platform-owned notification action (notify_all / notify / notify_contact)
  # through the executor with an OWNER context so privileged_notify_allowed? passes.
  # State is empty (owner-typed messages are literal, not $state-interpolated) and
  # triggers are suppressed — this path only fires the notification side effects.
  def run_platform_notify(action, build, user_id, surface) do
    context = %{
      "caller_id" => user_id,
      "build_id" => build.id,
      "is_owner" => true,
      "ast" => %{},
      "surface" => surface,
      "suppress_triggers" => true
    }

    ActionExecutor.execute(action, %{}, context)
    :ok
  rescue
    err ->
      require Logger
      Logger.error("platform notify failed: #{inspect(err)}")
      :error
  end

  # Mirrors role_name/2: a claimed, named participant is a first-class app
  # member even without an account; an anonymous public-link token is not.
  def app_member?(build_id, member_id) when is_integer(member_id),
    do: Sandbox.member?(build_id, member_id)

  def app_member?(build_id, member_id) when is_binary(member_id),
    do: Autogenesis.Participants.exists?(build_id, member_id)

  def app_member?(_build_id, _member_id), do: false

  # EVENTS PIVOT: an account's identity-bearing act puts it on the event's list
  # as somebody who TOOK PART (Sandbox.record_participation/2, source "link") —
  # never a member. Guests are handled by set_participant. Idempotent.
  #
  # CALL IT ONLY AFTER THE ACT SUCCEEDED (Sep 17 2026). It used to run before
  # validation in four handlers, so a vote on a date that isn't one, or a
  # guestbook line into a collection that doesn't exist, joined the event.
  # The name stays for its callers; what it records is participation.
  def ensure_account_member(socket, build) do
    user_id = socket.assigns[:user_id]

    if is_integer(user_id) do
      new? = is_nil(Sandbox.member_source(build.id, user_id)) and build.owner_id != user_id

      # FIRST TIME ON THE LIST: they may now invite people (when the host lets
      # guests invite), and the app only learned `may_invite` at join. Tell
      # this socket, so Invite lights up without reopening the event.
      # (`socket.joined`: a push is only legal on a joined socket, and a write
      # must never fail over a courtesy message.)
      if Sandbox.record_participation(build, user_id) == :ok and new? and socket.joined and
           Autogenesis.Invites.may_invite?(build, user_id) do
        Phoenix.Channel.push(socket, "may_invite", %{"may_invite" => true})
      end
    end

    :ok
  end

  # The same, only when a reserved write's reply says it landed.
  def record_if_ok({:reply, {:ok, _}, _} = reply, socket, build) do
    ensure_account_member(socket, build)
    reply
  end

  def record_if_ok(reply, _socket, _build), do: reply

  # Best-effort signature identity {name, font} for a member id. Signatures are
  # the premier way to identify people on the platform surfaces.
  # Roster identity for one account: the signature the app renders, plus the
  # profile icon so a member list can show a face instead of a wall of names.
  # Participants have no account and therefore no icon — the client falls back
  # to an initial for them.
  def member_identity(uid) do
    try do
      u = Autogenesis.Accounts.get_user!(uid)

      {Autogenesis.Accounts.User.signature_name(u), u.signature_font, u.profile_icon_emoji,
       u.profile_icon_url}
    rescue
      _ -> {"Member", nil, nil, nil}
    end
  end

  # Override a caller's display {name, font} with their PARTICIPANT identity (the
  # name/signature they chose when onboarding). No-op for accounts (integer id)
  # or anonymous guests (no participant record).
  def participant_identity({name, font}, build_id, member_id) when is_binary(member_id) do
    case Autogenesis.Participants.get(build_id, member_id) do
      %{name: n} when is_binary(n) and n != "" -> {n, nil}
      _ -> {name, font}
    end
  end

  def participant_identity(name_font, _build_id, _member_id), do: name_font

  # The caller's role, resolved from the unified member_id (account id OR a
  # participant/guest token). Built-ins only – "owner", "guest" (anonymous: no
  # account AND no participant record) and "participant" (anyone else who has
  # joined). Pages do not declare roles of their own (Sep 16 2026: owner,
  # co-host and guest are the platform's, and custom roles were removed).
  def role_name(member_id, build) do
    cond do
      owner?(member_id, build) -> "owner"
      is_nil(member_id) -> "guest"
      is_integer(member_id) -> "participant"
      Autogenesis.Participants.exists?(build.id, member_id) -> "participant"
      true -> "guest"
    end
  end

  # The caller's role ids, as the `visible_roles` gate and the scope
  # `read_roles` read them: just the one built-in role.
  def role_ids(member_id, build), do: [role_name(member_id, build)]

  # HOST-PLAN §2: owner OR co-host (platform elevation on the collaborator
  # row). The gate for everything a host does to RUN the event — Blast,
  # RSVP switches, lock-in, next round, event details. Never for the owner-
  # only surfaces (delete, edit mode, slug, exports).
  def host?(member_id, build), do: Sandbox.host?(build, member_id)

  @doc """
  May this person change the event's PAGE – edit mode and its draft, the look,
  the artwork and the cover picture, the ideas and Mimi's page changes? Every
  host (owner, Sep 26 2026, UX-AUDIT-12: "cohosts are basically cohost because
  the owner trusts them with that responsibility"). What stays the OWNER's is
  the event itself: who its co-hosts are, handing it over, running it again,
  starting over and deleting it, the owner's own email on guest replies, and
  "let Mimi shape the page" ("let Mimi act" has been any host's since Sep 16).
  One draft per event, so hosts editing at once share it: either one's Save
  publishes it.
  """
  def editor?(member_id, build), do: host?(member_id, build)

  # A signed-in claim is a JOIN only when it retired a pending invitation.
  # `already` is a code redeemed twice; `absorbed` folds a guest identity that
  # had already joined into the account — neither is somebody arriving.
  def maybe_tell_joined(build_id, user_id, %{absorbed: false}),
    do: Autogenesis.HostNews.joined(build_id, user_id)

  def maybe_tell_joined(_build_id, _user_id, _result), do: :ok

  # WORDS-PLAN's four handlers share the gate `running_set` applies.
  def with_host_build(socket, fun) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if host?(socket.assigns[:user_id], build),
      do: fun.(build),
      else: {:reply, {:error, %{code: "forbidden", message: "Only a host can change what Mimi says."}}, socket}
  end

  def words_reply({:ok, message}, _build, socket), do: {:reply, {:ok, %{"message" => message}}, socket}
  def words_reply({:error, msg}, _build, socket) when is_binary(msg), do: {:reply, {:error, %{message: msg}}, socket}
  def words_reply(_, _build, socket), do: {:reply, {:error, %{message: "Couldn't change those words."}}, socket}

  def guest_open_action?(%{"open_to" => "everyone"}), do: true
  def guest_open_action?(_), do: false

  # CAPABILITY LAYER (Phase 6): the eager permission + relationship booleans in
  # $context. Gate UI on THESE, never a role-NAME string. (The four role
  # capabilities – can_edit, can_invite, can_manage_members, can_moderate –
  # went with custom roles; each only ever repeated is_owner or is_host.)
  def capability_context(member_id, build) do
    owner = owner?(member_id, build)

    %{
      # HOST-PLAN §2: owner or co-host — the Rsvp component shows its host
      # controls (close/open, answer for someone) on this, never on a role.
      "is_host" => host?(member_id, build),
      # Relationship facets: is the caller an accepted connection of the owner,
      # and do they share this build (a member of it)?
      # The owner is not their own connection, and always shares their own
      # build — answered without the two lookups (the first of which asked
      # the friends table whether somebody is friends with themselves).
      "is_connection" => not owner and connection_of_owner?(member_id, build),
      "shares_build" => owner or app_member?(build.id, member_id)
    }
    |> Map.merge(media_context(build))
  end

  # SPOTIFY, AS CONTEXT — never as a capability the AST can invoke.
  #
  # `connected_spotify` is about the OWNER, not the caller: it answers "does
  # this page have a live music feed", which is what a `visible_when` gate on a
  # now_playing MediaCard needs. Every viewer sees the same value.
  #
  # `now_playing` is only computed when the tree actually asks for it. The
  # substring test on raw_code is deliberately crude and deliberately cheap:
  # this function runs on every dispatch, and the alternative — walking the AST
  # per button press — costs more than the false positives do. A false positive
  # is one cached read; a false negative is impossible, since a now_playing
  # MediaCard cannot exist without that string in the document.
  defp media_context(build) do
    owner_id = Map.get(build, :owner_id)

    base = %{"connected_spotify" => Autogenesis.Integrations.Spotify.connected_cached?(owner_id)}

    if String.contains?(to_string(Map.get(build, :raw_code) || ""), "now_playing") do
      Map.put(
        base,
        "now_playing",
        Autogenesis.Integrations.Spotify.now_playing_cached(owner_id)
      )
    else
      base
    end
  end

  defp connection_of_owner?(member_id, build) do
    is_integer(member_id) and is_integer(build.owner_id) and
      Social.connected?(member_id, build.owner_id)
  end

  # ---- audience egress (Phase 2 — SPEC_audience_tiers.md) ----

  # Shape a full_state payload for the viewer's audience. The OWNER receives
  # the complete document (base + audiences), localized like any session ast —
  # the editor's tabs switch surfaces client-side. Everyone else keeps the
  # surface `load_state` already resolved, and build_detail's raw_code is
  # scrubbed down to that same surface so no fork travels outside its tier.
  def audience_payload(payload, build, _tier, true = _owner?, user_context) do
    full = AutogenesisWeb.BuildChannel.Support.decode_ast(build) |> Builds.localize_for_session(user_context)
    Map.put(payload, :ast, full)
  end

  def audience_payload(payload, _build, _tier, _owner?, _user_context) do
    scrub_detail_raw_code(payload, Map.get(payload, :ast))
  end

  defp scrub_detail_raw_code(%{build: detail} = payload, surface) when is_map(detail) do
    case detail["raw_code"] do
      rc when is_binary(rc) and rc not in ["", "bad_code"] ->
        %{payload | build: Map.put(detail, "raw_code", Jason.encode!(surface || %{}))}

      _ ->
        payload
    end
  end

  defp scrub_detail_raw_code(payload, _surface), do: payload

  # build_detail through the guest-privacy gate for this socket's viewer
  # (address + who's-going). Every push of a detail goes through here.
  def gated_detail(build, socket) do
    # The owner's copy carries the artwork staged in their open draft
    # (WALK-LOG journey 7), on every reply and push – otherwise the next
    # unrelated update would put the saved picture back on their screen. Only
    # while THIS screen is in the edit session (UX-AUDIT-11 H1): outside it
    # the owner sees the event exactly as guests do.
    shown = staged_for(build, socket)

    AutogenesisWeb.ChannelSerializers.build_detail(shown)
    |> Autogenesis.GuestPrivacy.gate_detail(build, AutogenesisWeb.BuildChannel.Components.socket_identity(socket))
    |> with_setup_facts(shown, socket)
  end

  # ONE-PANEL-PLAN §2: the panel's Details chips ("What Mimi read") drawn from
  # the event as the host's unsaved changes leave it, on every copy an editing
  # screen is sent – the desk's own table (`SetupFacts.facts/1`), read off the
  # staged event rather than the saved one. Map reads over a row in hand.
  defp with_setup_facts(detail, shown, socket) do
    if socket.assigns[:draft_session] == true and editor?(socket.assigns[:user_id], shown),
      do: with_setup_facts(detail, shown),
      else: detail
  end

  def with_setup_facts(detail, shown) do
    Map.put(detail, "setup_facts", Autogenesis.SetupFacts.facts(shown))
  rescue
    _ -> detail
  end

  # Per-socket build_detail for pushes: non-owners get raw_code scrubbed to
  # their resolved surface (raw_code otherwise carries every fork verbatim).
  def detail_for_socket(build, socket) do
    owner? = owner?(socket.assigns[:user_id], build)
    # The owner's edit session sees the artwork staged in their draft
    # (WALK-LOG journey 7); everyone else sees the event as saved.
    shown = staged_for(build, socket)

    detail =
      S.build_detail(shown)
      |> Autogenesis.GuestPrivacy.gate_detail(build, AutogenesisWeb.BuildChannel.Components.socket_identity(socket))
      |> with_setup_facts(shown, socket)

    if owner? do
      detail
    else
      tier = socket.assigns[:viewer_tier] || "internal"

      case detail["raw_code"] do
        rc when is_binary(rc) and rc not in ["", "bad_code"] ->
          surface = viewer_doc(AutogenesisWeb.BuildChannel.Support.decode_ast(build), build, tier, socket)
          Map.put(detail, "raw_code", Jason.encode!(surface))

        _ ->
          detail
      end
    end
  end

  # The doc a NON-OWNER viewer receives: the tier surface.
  def viewer_doc(full_ast, _build, tier, _socket) do
    Autogenesis.Audiences.resolve(full_ast, tier)
  end

  # External read narrowing over a full_state payload (nil keys = no-op).
  def narrow_full_state(payload, nil), do: payload

  def narrow_full_state(%{state: st} = payload, keys),
    do: Map.put(payload, :state, Autogenesis.Audiences.narrow_state(st, keys))

  def narrow_full_state(payload, _keys), do: payload

  # The surface a DISPATCH resolves actions against: normally the socket's
  # tier (linked chain included). The OWNER may address a specific surface
  # (the editor tab they're interacting with) via the "audience" param —
  # owner-only, so a viewer can't reach another surface's actions.
  def dispatch_surface(ast, params, build, socket) do
    audience = params["audience"]

    cond do
      is_binary(audience) and owner?(socket.assigns[:user_id], build) ->
        Autogenesis.Audiences.resolve(ast, audience)

      true ->
        Autogenesis.Audiences.resolve(ast, socket.assigns[:viewer_tier] || "internal")
    end
  end

  # The state-NAMESPACE half of dispatch_surface's rule, and it must stay in
  # lockstep with it. dispatch_surface picks which TREE an action resolves
  # against and is owner-gated; set_active_surface picks which app_state ROW the
  # socket reads and writes — and used to resolve the requested tab against the
  # FULL document with no gate at all. Audiences.state_namespace/2 answers "is
  # this tab forked?", not "may YOU see it", so a non-owner naming a surface
  # they cannot see was handed that surface's row by surface_state_payload and
  # then wrote to it on every later dispatch (the socket stays parked on it).
  # Reachable by anyone who joins at the internal tier.
  #
  # A refused tab falls back to the viewer's own namespace instead of erroring:
  # the client names tabs during ordinary browsing, so a hard error would break
  # a legitimate UI on a surface the viewer simply doesn't have.
  def permitted_namespace(ast, tab, build, socket) do
    cond do
      owner?(socket.assigns[:user_id], build) ->
        Autogenesis.Audiences.state_namespace(ast, tab)

      true ->
        Autogenesis.Audiences.state_namespace(ast, socket.assigns[:viewer_tier] || "internal")
    end
  end

  # ---- read-scoping (server-side state projection) ----

  # The projecting identity for a caller, from the unified member_id (account id
  # OR participant/guest token): owner flag + effective role set + caller id.
  # Passed to Autogenesis.StateProjection.
  def scope_viewer(member_id, build, user_context \\ %{}) do
    owner? = owner?(member_id, build)
    # "host" is a SCOPE role, minted here and nowhere else: role_ids answers
    # "which built-in role is this", and the hosting team is a platform
    # fact no AST may claim. This map reaches only StateProjection, so a page
    # cannot write read_roles:["host"] into an action gate — host_only
    # is that gate and it is enforced elsewhere. The owner short-circuits the
    # co-host lookup, and a guest's non-integer id is refused by Sandbox.host?/2
    # before any query, so this costs a row read only for a signed-in non-owner.
    hosting? = owner? or host?(member_id, build)
    role = role_name(member_id, build)

    %{
      owner?: owner?,
      roles: [role | if(hosting?, do: ["host"], else: [])],
      caller_id: member_id,
      role: role,
      # WHO VOTED FOR WHICH DAY rides the guest-list gate (GuestNames). Read
      # here, once, so every egress cut stays DB-free; refreshed when an
      # answer or the gate itself changes (`refresh_list_gate/2`).
      list_allowed?: hosting? or Autogenesis.GuestPrivacy.list_allowed?(build, member_id),
      # The people-list cut hands a viewer the level does not admit a
      # stand-in for each id; keyed per event so one means nothing elsewhere.
      build_id: Map.get(build, :id),
      # Only StateProjection.personalize reads this: a per-viewer derivation
      # chained into a date window has to anchor on the VIEWER's day, and the
      # egress path has no $context to take it from. Absent = 0 = UTC.
      tz_offset: AutogenesisWeb.BuildChannel.Access.tz_offset_from_context(user_context || %{})
    }
  end

  @doc """
  Re-read the guest-list gate for this socket's viewer. When it moved (an
  answer, an approval, the host changing the gate) the socket's cached viewer
  is updated and the state is pushed again, so names appear — or go — without
  a rejoin. Only a page with a date poll or a people list that follows the
  guest list pays the read, and a host never does.
  """
  def refresh_list_gate(socket, build) do
    viewer = socket.assigns[:scope_viewer]

    gated? =
      Enum.any?(socket.assigns[:guest_names] || %{}, fn
        {_path, {:date_poll, level}} -> level in ["guest_list", "list"]
        {_path, {:people, "guest_list", _}} -> true
        _ -> false
      end)

    cond do
      not is_map(viewer) or not gated? or Autogenesis.GuestNames.host_viewer?(viewer) ->
        socket

      true ->
        now = Autogenesis.GuestPrivacy.list_allowed?(build, viewer[:caller_id])

        if now == (viewer[:list_allowed?] == true) do
          socket
        else
          socket = Phoenix.Socket.assign(socket, :scope_viewer, Map.put(viewer, :list_allowed?, now))
          surface = socket_surface(socket)

          Phoenix.Channel.push(socket, "state_updated", %{
            surface: surface,
            state: project_for_socket(current_app_state(build, surface), socket)
          })

          socket
        end
    end
  rescue
    _ -> socket
  end

  @doc """
  PRIVACY TELEMETRY, once per join: what the egress cut took from this viewer
  — voter names on a date poll, names on a people list, contact fields under
  the default redaction, questions reached through a target other than the
  box's own collection. One row per kind, only when something was actually
  taken.
  """
  def track_redactions(state, scopes, guest_names, viewer, build, ast) when is_map(state) do
    report = Autogenesis.GuestNames.redaction_report(state, guest_names || %{}, viewer, Map.keys(Autogenesis.GuestNames.map(ast)))
    pii = Autogenesis.StateProjection.pii_redactions(state, scopes || %{}, viewer)
    user_id = if is_integer(viewer[:caller_id]), do: viewer[:caller_id]

    if report.date_poll_rows > 0 do
      Autogenesis.Funnel.track("date_poll_names_hidden", %{
        user_id: user_id,
        build_id: build.id,
        props: %{
          "rows" => report.date_poll_rows,
          "level" => Autogenesis.GuestPrivacy.list_level(build),
          # The poll's own `identity` in force (guest_list unless the host set it).
          "identity" => Enum.join(report.date_poll_levels, ",")
        }
      })
    end

    if report.people_rows > 0 do
      Autogenesis.Funnel.track("list_names_hidden", %{
        user_id: user_id,
        build_id: build.id,
        props: %{
          "rows" => report.people_rows,
          "lists" => report.people_lists,
          "identity" => Enum.join(report.people_levels, ","),
          "level" => Autogenesis.GuestPrivacy.list_level(build)
        }
      })
    end

    if pii != [] do
      Autogenesis.Funnel.track("pii_fields_redacted", %{
        user_id: user_id,
        build_id: build.id,
        props: %{
          "fields" => length(pii),
          "keys" => pii |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length(),
          "role" => to_string(viewer[:role] || "")
        }
      })
    end

    if report.qa_alias_rows > 0 do
      Autogenesis.Funnel.track("questions_alias_filtered", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"rows" => report.qa_alias_rows}
      })
    end

    :ok
  rescue
    _ -> :ok
  end

  def track_redactions(_state, _scopes, _names, _viewer, _build, _ast), do: :ok

  # MODERATION-PLAN telemetry: where a photograph stood before a host showed
  # or hid it – "waiting" (no decision), "approved" or "hidden".
  def photo_state(build, ref) do
    {approved, hidden} = Autogenesis.MemoryApprovals.decisions(build.id)

    cond do
      MapSet.member?(approved, ref) -> "approved"
      MapSet.member?(hidden, ref) -> "hidden"
      true -> "waiting"
    end
  end

  def track_photo(event, build, socket, from) do
    Autogenesis.Funnel.track(event, %{
      user_id: socket.assigns[:user_id],
      build_id: build.id,
      props: %{"from" => from, "by" => if(socket.assigns[:user_id] == build.owner_id, do: "owner", else: "cohost")}
    })
  end

  # The app's declared read-scopes (top-level "scopes"), or %{} if none.
  # Seal rules (sealed_until) are expanded across the derivation graph here —
  # a tally derived from a sealed collection inherits the seal, otherwise the
  # leak the seal closes reopens one derived_key away. The expansion is static
  # per AST, so it caches in :scope_config with the rest; the seal FLAG is
  # read live from state on every projection.
  def with_media_gate(socket, act) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if host?(socket.assigns[:user_id], build) do
      case act.(build) do
        :ok ->
          socket = assign(socket, :scope_config, scopes_for(build, socket_surface(socket)))
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:media_gate_changed, build})

          # THE PLATFORM'S OWN DROP IS NOT PAGE STATE, so the re-projection
          # above never reaches it: `Access.memories_payload/2` is rebuilt only
          # on `memories_changed`. Without this a photograph a host took back
          # stayed on every guest's drop until something else was added —
          # and one they approved never appeared. Only when the platform holds
          # the media, because every socket recomposes its own payload.
          if AutogenesisWeb.BuildChannel.Access.platform_memories?(
               AutogenesisWeb.BuildChannel.Support.decode_ast(build),
               build
             ) do
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:memories_changed, build.id})
          end

          {:reply, {:ok, pending_payload(build)}, socket}

        _ ->
          {:reply, {:error, %{message: "Couldn't change that photo just now – try again."}}, socket}
      end
    else
      {:reply, {:error, %{message: "Only a host can do that"}}, socket}
    end
  end

  # What the host's markers need: what is WAITING (full items, for the desk),
  # what is HIDDEN, and the refs already APPROVED — the last only while the
  # gate is on, because "Hide from everyone" means nothing on an event where
  # everybody sees everything anyway. Ungated, both lists are empty.
  def pending_payload(build) do
    {approved, pending, hidden} = Autogenesis.Memories.decided(build)
    gated? = Autogenesis.MemoryApprovals.gated?(build)

    %{
      "photo_approval" => build.photo_approval == true,
      # FACTS-HANDOFF §1: the host's switch on the platform's photo drop.
      "photo_drop" => build.photo_drop != false,
      "pending" => pending,
      "hidden" => hidden,
      "approved_refs" =>
        if(gated?, do: approved |> Enum.map(&Map.get(&1, "id")) |> Enum.filter(&(is_binary(&1) and &1 != "")), else: []),
      "approved_count" => length(approved)
    }
  end

  def scopes_for(build, surface \\ "internal") do
    doc = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    if Autogenesis.Audiences.forked?(doc, surface) do
      base = surface_scopes(Autogenesis.Audiences.base(doc), build, %{})
      surface_scopes(Autogenesis.Audiences.resolve(doc, surface), build, base)
    else
      surface_scopes(Autogenesis.Audiences.base(doc), build, %{})
    end
  end

  defp surface_scopes(ast, build, inherited) do
    base =
      case get_in(ast, ["scopes"]) do
        m when is_map(m) -> for {k, rule} <- m, is_map(rule), into: %{},
          do: {k, Map.drop(rule, ~w(view_derivation view_target_rule view_joins))}
        _ -> %{}
      end

    # NOTE the expansions run even when the app declares NO scopes:
    # expand_viewer_derived marks the `mine` keys, which every page may have
    # and which project/3 must recompute per viewer. Same reason
    # project_for_socket always projects — the default PII redaction.
    Map.merge(inherited, base, fn _, a, b -> Autogenesis.CollectionViews.intersect_rules(a, b) end)
    # PHOTO APPROVAL first, so the platform's own rule over the declared
    # memories source rides the derived-key cascade below exactly as a
    # page-declared row scope does. No query at all when the gate is off.
    |> Autogenesis.Memories.expand_gate(ast, build)
    |> waiting_party_private(ast)
    |> Autogenesis.CollectionViews.protect(ast)
    |> Autogenesis.StateProjection.expand_seals(ast)
    |> Autogenesis.StateProjection.expand_row_scopes(ast)
    |> Autogenesis.StateProjection.expand_viewer_derived(ast)
    |> Autogenesis.StateProjection.expand_hidden_fields(ast)
    |> Autogenesis.CollectionViews.protect_derived(ast)
  end

  # THE PARTY THAT WAITS IS THE HOSTS' TO READ (MANUAL-LIFECYCLE-AUDIT F14,
  # Journey 72). A waiting row carries who the guest brings and the answers
  # their refused Going gave – a main each, dietary and access needs – and
  # the note they left the host ("Which times could you do?", F102, Journey
  # 76). A page that names its own waitlist, or holds a Waitlist block,
  # mirrors those rows into page state, so `party` and `note` are hidden
  # from everyone but the hosting team and the person waiting, unless the
  # page scoped them itself. The platform's own waitlist never reaches state.
  defp waiting_party_private(scopes, ast) do
    ast
    |> waitlist_collections()
    |> Enum.uniq()
    |> Enum.reduce(scopes, fn coll, acc ->
      rule = if is_map(acc[coll]), do: acc[coll], else: %{}
      hides = if is_map(rule["hide_fields"]), do: rule["hide_fields"], else: %{}

      rule =
        rule
        |> Map.put("hide_fields", hides |> Map.put_new("party", %{}) |> Map.put_new("note", %{}))
        |> Map.put_new("author_field", "customer_token")

      Map.put(acc, coll, rule)
    end)
  rescue
    _ -> scopes
  end

  # PER-SURFACE STATE (Phase 2): the runtime state namespace this socket is
  # currently reading/writing — the active surface, tracked by
  # set_active_surface. "internal" for every unforked build and every linked
  # surface, so nothing changes for them. This is the key StateServer.update_on /
  # Collections / the surface broadcast all route on.
  def socket_surface(socket), do: socket.assigns[:state_surface] || "internal"

  # PER-SURFACE STATE: read a surface's stored app_state row (nil when unset).
  # internal → the legacy "app_state" row; each other surface its own row.
  def read_app_state(build_id, surface) do
    key = if surface == "internal", do: "app_state", else: "app_state:#{surface}"
    Sandbox.Store.get_raw(build_id, key, nil)
  end

  # Project a raw app-state map for the socket's cached viewer. No-op when the
  # app declares no scopes, so unscoped apps pay nothing.
  def project_for_socket(state, socket) do
    # Always project — even with NO scope config — so the default PII redaction
    # (StateProjection) runs for untrusted viewers. It no-ops for owner/
    # role-holders, so trusted paths are unaffected.
    scopes = socket.assigns[:scope_config] || %{}

    viewer =
      socket.assigns[:scope_viewer] ||
        %{owner?: false, roles: [], caller_id: socket.assigns[:user_id]}

    state
    |> overlay_draft_for_socket(socket)
    # External sockets only receive keys their surface references (Phase 2).
    |> Autogenesis.Audiences.narrow_state(socket.assigns[:external_read_keys])
    |> Autogenesis.StateProjection.project(scopes, viewer)
    # WHO SEES WHO DID IT (Autogenesis.GuestNames): names on questions,
    # stickers, date polls and the page's people lists leave the server only
    # for the viewers the block's `identity` (and a row's own promise) allow.
    |> Autogenesis.GuestNames.scrub_state(socket.assigns[:guest_names] || %{}, viewer)
    # MODERATION: a page upload Mimi is holding leaves for nobody but a host.
    |> Autogenesis.Screening.scrub_for(socket.assigns[:screen_held], viewer)
  end

  @doc "The same cut over a full_state payload (join, refresh)."
  def guest_names_full_state(payload, guest_names, viewer),
    do: Autogenesis.GuestNames.scrub_full_state(payload, guest_names || %{}, viewer)

  # DRAFT SESSION: an owner socket with an open edit session sees every
  # shared-state push/reply with their staged inline edits overlaid —
  # otherwise any viewer action broadcasting state_updated would visually
  # revert the owner's staged edits until the next rejoin. No-op for everyone
  # else (the flag is set at join / draft_start, cleared on publish/discard),
  # and overlay_state(_, nil) is a no-op if the flag ever goes stale.
  defp overlay_draft_for_socket(state, socket) do
    if socket.assigns[:draft_session] do
      AutogenesisWeb.BuildChannel.Support.draft_view_state(
        state,
        Autogenesis.Builds.Draft.get(socket.assigns.build_id)
      )
    else
      state
    end
  end

  # Project the `:state` inside a channel_serializer full_state map.
  def project_full_state(full, scopes, viewer, held \\ []) when is_map(full) do
    # Always project (see project_for_socket) so the default PII redaction runs
    # even when the app declared no scope config.
    projected =
      (Map.get(full, :state) || %{})
      |> Autogenesis.StateProjection.project(scopes || %{}, viewer)
      # MODERATION: held page uploads, as in project_for_socket.
      |> Autogenesis.Screening.scrub_for(held, viewer)

    Map.put(full, :state, projected)
  end

  # WRITE-side complement to read scoping (owner-exempt, runs after
  # authorize_action). Two rules:
  #   1. Key-level — you may not WRITE a key you may not READ (read_roles).
  #   2. Row-level — in a row_scope:"author" collection you may not mutate a row
  #      that belongs to someone else (enforced for match values we can resolve,
  #      i.e. literals and $action_payload — the payload-driven common case).
  def authorize_write_scope(action, payload, socket, build, ast \\ nil) do
    scopes = socket.assigns[:scope_config] || scopes_for(build, socket_surface(socket))

    if map_size(scopes) == 0 do
      :ok
    else
      viewer =
        socket.assigns[:scope_viewer] ||
          scope_viewer(socket.assigns[:user_id] || socket.assigns[:guest_id], build)

      muts = AutogenesisWeb.BuildChannel.mutations(action, scope_actions_map(ast, build))
      keys = muts |> Enum.map(&mutation_key/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

      cond do
        Enum.any?(keys, fn k -> not Autogenesis.StateProjection.can_read_key?(scopes, k, viewer) end) ->
          {:error, :forbidden_role}

        viewer.owner? ->
          :ok

        author_row_violation?(muts, scopes, viewer, payload, build, socket_surface(socket)) ->
          {:error, :forbidden_role}

        true ->
          :ok
      end
    end
  end

  # The AST's named-actions map, for resolving string branches during the
  # mutation walk. Prefers the surface-resolved ast the dispatch pipeline
  # already built (dispatch cases name THAT surface's actions); falls back to
  # decoding the build for any caller that has no ast in hand.
  defp scope_actions_map(ast, _build) when is_map(ast), do: Map.get(ast, "actions") || %{}
  defp scope_actions_map(_ast, build), do: Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "actions") || %{}

  def mutations(action, actions_map, visited) when is_map(action) do
    self_m =
      if is_binary(action["target"]) or is_binary(action["collection"]), do: [action], else: []

    nested =
      case action do
        %{"type" => "sequence", "steps" => steps} when is_list(steps) ->
          Enum.flat_map(steps, &mutations(&1, actions_map, visited))

        %{"type" => "conditional"} = a ->
          (List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]))
          |> Enum.flat_map(&mutations(&1, actions_map, visited))

        %{"type" => "dispatch"} = a ->
          branches = Map.values(if(is_map(a["cases"]), do: a["cases"], else: %{}))
          branches = if a["default"], do: [a["default"] | branches], else: branches

          Enum.flat_map(branches, fn
            steps when is_list(steps) -> Enum.flat_map(steps, &mutations(&1, actions_map, visited))
            branch -> mutations(branch, actions_map, visited)
          end)

        _ ->
          []
      end

    self_m ++ nested
  end

  # A bare string names another action in the AST's actions map — resolve and
  # descend, once per name (cycle guard).
  def mutations(name, actions_map, visited) when is_binary(name) do
    if MapSet.member?(visited, name) do
      []
    else
      case Map.get(actions_map, name) do
        resolved when is_map(resolved) ->
          mutations(resolved, actions_map, MapSet.put(visited, name))

        _ ->
          []
      end
    end
  end

  def mutations(_, _actions_map, _visited), do: []

  defp mutation_key(m), do: root_key(to_string(m["target"] || m["collection"] || ""))

  # The root state key a target path writes: "$state.notes.x" / "notes.x" -> "notes".
  defp root_key(t) do
    t
    |> String.replace_prefix("$state.", "")
    |> String.split(".", parts: 2)
    |> hd()
  end

  defp author_row_violation?(muts, scopes, viewer, payload, build, surface \\ "internal") do
    author_keys =
      for {k, r} <- scopes, is_map(r), r["row_scope"] == "author", into: MapSet.new(), do: k

    relevant =
      Enum.filter(muts, fn m ->
        mutation_key(m) in author_keys and identity_clauses(m) != []
      end)

    if relevant == [] do
      false
    else
      state = current_app_state(build, surface)
      cid = to_string(viewer.caller_id)

      Enum.any?(relevant, fn m ->
        key = mutation_key(m)
        rule = Map.get(scopes, key)
        field = (is_map(rule) and rule["author_field"]) || "caller_id"

        rows =
          case Map.get(state, key) do
            l when is_list(l) -> l
            _ -> []
          end

        clauses =
          Enum.map(identity_clauses(m), fn {f, src} -> {f, resolve_match(src, payload)} end)

        # A clause we cannot resolve server-side ($state / $local / $context
        # refs) makes the whole identity unknowable — skip, exactly as a single
        # unresolvable match_value has always been skipped. The executor's
        # own_only guard is the second line of defence here.
        if Enum.any?(clauses, fn {_f, v} -> is_nil(v) end) do
          false
        else
          matched =
            Enum.find(rows, fn r ->
              is_map(r) and
                Enum.all?(clauses, fn {f, v} -> to_string(Map.get(r, f)) == to_string(v) end)
            end)

          case matched do
            row when is_map(row) -> to_string(Map.get(row, field)) != cid
            # Row not present -> mutation is a no-op; nothing to protect.
            _ -> false
          end
        end
      end)
    end
  end

  # The field/value pairs identifying the row a collection op targets, in either
  # spelling: {"match_key","match_value"} or a compound {"match" => %{…}}.
  # Returns [] when the step names no row at all (an insert, a query), which is
  # what keeps those out of the author check.
  #
  # The compound form MUST be read here. It is the spelling per-(person, thing)
  # writes use, and looking only at match_value would have let a
  # row_scope:"author" collection be written on someone ELSE's row through the
  # newer spelling — a gate that silently stops running is worse than no gate.
  defp identity_clauses(%{"match" => m}) when is_map(m) and map_size(m) > 0,
    do: Enum.map(m, fn {field, src} -> {field, src} end)

  defp identity_clauses(%{"match_value" => mv} = m) when not is_nil(mv),
    do: [{m["match_key"] || "id", mv}]

  defp identity_clauses(_), do: []

  # Resolve a match_value we can know server-side: a literal, or the client's
  # action payload ($action_payload[.field]). Other $-refs return nil (skip).
  defp resolve_match("$action_payload", payload), do: payload
  defp resolve_match("$action_payload." <> field, payload) when is_map(payload), do: Map.get(payload, field)

  defp resolve_match(mv, _payload) when is_binary(mv) do
    if String.starts_with?(mv, "$"), do: nil, else: mv
  end

  defp resolve_match(mv, _payload), do: mv

  # Current persisted app-state (same source dispatch writes through), for the
  # row-ownership check. Falls back to the AST's seed state.
  def current_app_state(build, surface \\ "internal") do
    case read_app_state(build.id, surface) do
      m when is_map(m) -> m
      _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))
    end
  end

  def game_move_write(build_id, ast, "$state." <> path, game, move, caller, socket)
       when path != "" do
    segs = String.split(path, ".")

    result =
      Autogenesis.Builds.StateServer.update_on(build_id, socket_surface(socket), fn stored ->
        base =
          if map_size(stored) > 0,
            do: stored,
            else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

        current = read_bind_path(base, segs)

        # StateServer's updater contract is {new_state, reply}.
        case Autogenesis.GameEngine.apply_move(game, current, move, caller) do
          {:ok, board} ->
            ns = AutogenesisWeb.BuildChannel.Inputs.put_bind_path(base, segs, board)
            {ns, {:ok, board, ns}}

          {:error, reason} ->
            {base, {:error, reason}}
        end
      end)

    case result do
      {:ok, {:ok, board, new_state}} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, socket_surface(socket), new_state})

        {:reply, {:ok, %{state: new_state, winner: to_string(board["winner"] || "")}}, socket}

      {:ok, {:error, reason}} ->
        {:reply, {:error, %{code: to_string(reason), message: game_move_message(reason)}}, socket}

      {:error, _} ->
        {:reply, {:error, %{message: "Could not play that move"}}, socket}
    end
  end

  # Shared boards live in $state by contract; a $local/bare bind is a
  # pass-and-play board that never needed the server.
  def game_move_write(_build_id, _ast, _bind, _game, _move, _caller, socket) do
    {:reply, {:error, %{code: "forbidden", message: "Shared boards live in $state."}}, socket}
  end

  defp game_move_message(:finished), do: "The game is over – hit rematch."
  defp game_move_message(:not_your_turn), do: "Not your turn."
  defp game_move_message(:occupied), do: "That spot is taken."
  defp game_move_message(:cannot_reset), do: "Only a player can restart this board."
  defp game_move_message(_), do: "Could not play that move."

  defp read_bind_path(base, [key]), do: Map.get(base, key)

  defp read_bind_path(base, [key | rest]) do
    case Map.get(base, key) do
      m when is_map(m) -> read_bind_path(m, rest)
      _ -> nil
    end
  end

  def game_bind_for(build, ast, bind) do
    cache_key = {build.id, Map.get(build, :updated_at)}

    binds =
      case Autogenesis.BoundedCache.get(:game_binds, cache_key) do
        {:ok, map} ->
          map

        _ ->
          map = collect_game_binds(ast, %{}, 0)
          Autogenesis.BoundedCache.put(:game_binds, cache_key, map, 60_000)
          map
      end

    Map.get(binds, bind)
  end

  defp collect_game_binds(_node, acc, depth) when depth > 200, do: acc

  defp collect_game_binds(node, acc, depth) when is_map(node) do
    acc =
      with game when is_binary(game) <- Map.get(@game_component_types, node["type"]),
           b when is_binary(b) and b != "" <- node["bind"] do
        Map.put(acc, AutogenesisWeb.BuildChannel.Inputs.normalize_input_bind(b), game)
      else
        _ -> acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_game_binds(v, a, depth + 1) end)
  end

  defp collect_game_binds(list, acc, depth) when is_list(list),
    do: Enum.reduce(list, acc, fn v, a -> collect_game_binds(v, a, depth + 1) end)

  defp collect_game_binds(_other, acc, _depth), do: acc
end
