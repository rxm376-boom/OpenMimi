defmodule AutogenesisWeb.BuildChannel do
  @moduledoc """
  Per-build channel for actions and real-time collaboration.
  Topic: "build:<build_id>".

  ## Who may join (the visibility ladder — see Autogenesis.Visibility)

  Join admission is the tier table in `authorize_join/6` / `fetch_authorized/3`,
  NOT an owner/collaborator allowlist:

    * owner and collaborators (`:owner` / `:member`)
    * any authed user when visibility is `public` (`:authed`)
    * on `link` builds, ANYONE presenting the share token — authed (`:authed`)
      or account-less guest (`:guest`) — at the external tier: guest-by-
      possession, the events pivot's ten-second join. No token → denied →
      ask-to-join CTA. `private` stays allowlist-only (locked)
    * account-less guests on `public` builds, or holding an invite claim code

  The socket then carries `viewer_tier` ("private" | "internal" | "external"),
  fixed for the socket's life — a relationship change takes effect on
  reconnect, not mid-session.

  ## Protocol shape (the ground truth is the code, deliberately)

  The event surface is large (~50 `handle_in/3` clauses: action dispatch,
  input/owner writes, membership, invites, uploads, drafts/edit mode, audience
  surfaces, export grants, messaging, assistant, capability cards, …) and
  changes often. A hand-maintained list here rotted badly once already, so:
  grep `def handle_in(` for the client→server surface and `push(socket,` /
  `broadcast` for the server→client pushes instead of trusting prose.

  Invariants that DON'T rot:

    * Join reply is the full projected state payload — opening an app is one
      round trip.
    * Every shared-state change converges on a `{:state_updated, full_state}`
      broadcast; each socket independently re-projects it (draft overlay →
      `Audiences.narrow_state` for external tiers → `StateProjection.project`)
      before pushing. Full snapshots, never diffs.
    * Writes are gated in order: dispatch_id dedup → `authorize_tier` →
      `authorize_action` (owner_only / host_only) →
      `authorize_write_scope` (key- and row-level) → spam guard; execution
      runs inside `StateServer.update/2` (per-build single writer).
    * `$context` (identity, role, tier, capabilities) is assembled server-side
      at join and re-merged on every dispatch — never trusted from the client.

  PubSub topic for this build: "build_<id>" (underscore, not colon — the
  colon form is the Phoenix.Channel topic, the underscore form is the
  internal PubSub topic for server-side broadcasts).
  """

  require Logger

  # SPLIT: lib/autogenesis_web/channels/build_channel/*.ex
  # Every handle_in/3 and handle_info/2 clause lives here, in order (clause
  # order is load-bearing: the catch-alls). The private
  # helpers they call live in the AutogenesisWeb.BuildChannel.* modules.
  use Phoenix.Channel

  alias Autogenesis.{ActionExecutor, Builds, Sandbox, Social, Accounts}
  alias AutogenesisWeb.ChannelSerializers, as: S

  @impl true
  def join("build:" <> build_id, params, socket) do
    # The join assembles its reply from a dozen helpers, and six of them loaded
    # the caller's (or owner's) account for themselves. ACCOUNTS (and geocode
    # hits) ONLY until the mount: the join mounts state through the StateServer — another process,
    # whose writes a wider snapshot could not see — and widens to everything
    # once that mount is behind it (see ReadScope.widen/1 in join_build).
    # :warehouse (hits only) is safe from the start: the venue geocode is read
    # in this process before the mount and again after it, and the mount does
    # not write that cache.
    Autogenesis.ReadScope.run(fn -> join_build(build_id, params, socket) end,
      only: [:user, :warehouse]
    )
  end

  defp join_build(build_id, params, socket) do
    Autogenesis.Obs.channel_meta(socket, "build:" <> build_id)
    # Authed users have :user_id; public-link guests have :guest_id (no account).
    user_id = socket.assigns[:user_id]

    # UX-AUDIT-6 M5 – "AS A GUEST": a host's own app, on a throwaway guest
    # socket, carrying a pass its channel signed. The viewer is a stand-in
    # (`preview:new` / `preview:going`), nothing it does is written, and it is
    # gated exactly as a guest is (`BuildChannel.Preview`).
    preview =
      case {user_id, Integer.parse(build_id)} do
        {nil, {id, ""}} -> AutogenesisWeb.BuildChannel.Preview.mode_for(id, params)
        _ -> nil
      end

    socket =
      if preview,
        do: socket |> assign(:guest_id, AutogenesisWeb.BuildChannel.Preview.viewer_key(preview)) |> assign(:preview, preview),
        else: socket

    guest_id = socket.assigns[:guest_id]
    identity = user_id || guest_id

    # The client sends its live device coordinates in the join payload (when
    # location is available) so weather/local apps localize to where the user is
    # RIGHT NOW — they relocate, switch devices, or turn location on after the
    # app was made. Absent/garbage coords degrade to the baked params.
    user_context = AutogenesisWeb.BuildChannel.Support.coords_from_join(params)
    # An invite link carries a claim code so an account-less invitee can join a
    # (closed) private build without signing up.
    invite_code = params["invite"]
    # The join key. Every address resolves to it (Autogenesis.Addresses and
    # the resolve doors); on a "link" build presenting it admits authed users
    # and account-less guests at the external tier. On other rungs it is inert.
    # Addresses are built from the build (public_url_for), never this param.
    share_token = params["share_token"]

    with {build_id_int, ""} <- Integer.parse(build_id),
         {:ok, build, rel} <-
           (if preview,
              # ONE-PANEL-PLAN §5: a Guest view opened from the panel sees the
              # settings and look the host has not saved yet (the page follows
              # below, laid over the saved one this join mounts).
              do: {:ok, AutogenesisWeb.BuildChannel.Preview.event_for(build_id_int, params), :guest},
              else: AutogenesisWeb.BuildChannel.Access.authorize_join(build_id_int, user_id, guest_id, invite_code, share_token)) do
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build_id_int}")
      # A cover photo with no point yet gets one found in the background – the
      # covers set before this existed, on their first open (Sep 27 2026).
      Autogenesis.CoverFocus.ensure(build)
      # MEDIA-AUDIT S2: a host opening their event is the moment before a share
      # (and a new day's countdown), so its preview and poster are drawn now.
      if is_nil(preview) and is_integer(user_id) and user_id == Map.get(build, :owner_id),
        do: Autogenesis.ShareArt.warm_later(build.id)

      # Arrived via an invite? Attach the pending participant identity to THIS
      # device so they're a first-class member (before state loads, so their role
      # and role→home landing are correct on first paint). What happened rides
      # the reply as "invite" (UX-AUDIT-3 H1): "bound" shows "You're invited as
      # Ana · Not Ana?", "held" asks "I'm Ana / I'm someone else".
      invite_outcome =
        # (Never for a host's "As a guest" stand-in: it is nobody's invitation.)
        if is_nil(preview) and is_binary(guest_id) and is_binary(invite_code) and invite_code != "" do
          AutogenesisWeb.BuildChannel.Access.maybe_claim_invite(build_id_int, guest_id, invite_code)
        end

      # The SAME arrival, signed in: it redeems only an invitation sent to an
      # address this account already holds (`Participants.claim_for_user/3`),
      # and otherwise they are here as themselves.
      if is_integer(user_id) and is_binary(invite_code) and invite_code != "" do
        AutogenesisWeb.BuildChannel.Access.maybe_claim_invite_as_user(build_id_int, user_id, invite_code)
        # Redeeming can change the account; the join's snapshot of it must not
        # predate that.
        Autogenesis.ReadScope.forget({:user, user_id})
      end

      # A guest who just claimed an invite is now a member — recompute the
      # relationship so their tier reflects it on first paint.
      # So is an account that just redeemed one (admitted as :authed only
      # because its code opened a private event).
      rel =
        if rel in [:guest, :authed] and AutogenesisWeb.BuildChannel.Writes.app_member?(build_id_int, identity), do: :member, else: rel

      # GAP-PLAN D1: the server-side "a guest got in" row of the guest
      # funnel. Account-less joins only (a member's open is `build_opened`).
      if is_nil(user_id) and is_binary(guest_id) and is_nil(preview) do
        Autogenesis.Funnel.track("guest_joined", %{
          build_id: build_id_int,
          props: %{
            "via" =>
              cond do
                is_binary(invite_code) and invite_code != "" -> "invite"
                is_binary(share_token) and share_token != "" -> "token"
                true -> "other"
              end,
            "rel" => to_string(rel),
            "visibility" => build.visibility || "private"
          }
        })
      end

      # UX-AUDIT-7 H3: WHEN DID THIS PERSON LAST OPEN THIS EVENT. One
      # single-row upsert, keyed on the roster's unified member key, so the
      # reading covers link guests and account holders with one rule. Every way
      # into an event lands here, including the rejoin link every countdown
      # email carries, so this is the one signal that covers every channel.
      #
      # READ BY ONE THING, ON PURPOSE (owner, Sep 19 2026): the standing-yes
      # review, which decides whether the platform may keep WRITING a Going on
      # somebody's behalf. No host surface reads it – what a guest did with a
      # message is not the host's (SEND-PLAN §1), and the two desk rows that
      # used to read it are gone.
      #
      # NEVER for a host's "As a guest" stand-in: it is nobody's open, and a
      # stamp against `preview:going` would be a reading of a person who does
      # not exist. Best-effort — `touch/2` swallows its own failures.
      if is_nil(preview) and not is_nil(identity) do
        Autogenesis.LastSeen.touch(build_id_int, to_string(identity))

        # AI-DOOR-PLAN: the first open by somebody outside the hosting team –
        # from here on, what Mimi writes onto the page waits for the host.
        # Never the "As a guest" stand-in (excluded above); `mark/3` excludes
        # the hosts, and a link preview never joins a channel at all.
        Autogenesis.GuestsHaveIt.mark(build, user_id, if(is_integer(user_id), do: "account", else: "link"))
      end

      # Persist the OWNER's last-seen device UTC offset (minutes). Clock-aligned
      # schedules declared in the AST ("remind at 4pm" → at_minute) carry no
      # tz_offset — the model cannot know the owner's zone and sync_schedules
      # has no client context — so the ScheduleRunner falls back to this key to
      # anchor the wall-clock time to the owner's day. A panel retime stamps
      # tz_offset on the entry itself and wins. put_quiet: metadata, no
      # broadcast. Written only when it actually changed.
      # Returns the row as it now stands ({:ok, value}), or nil when this join
      # did not look — so the scope can be seeded with it below.
      owner_tz_row =
        if rel == :owner do
          case user_context["tz_offset"] do
            n when is_integer(n) ->
              prev = Autogenesis.Sandbox.Store.get_raw(build_id_int, "owner_tz", nil)

              if (prev || %{})["minutes"] != n do
                Autogenesis.Sandbox.Store.put_quiet(build_id_int, "owner_tz", %{"minutes" => n})
                {:ok, %{"minutes" => n}}
              else
                {:ok, prev}
              end

            _ ->
              nil
          end
        end

      # AUDIENCE TIER (spec: SPEC_audience_tiers.md).
      viewer_tier = Autogenesis.Visibility.viewer_tier(build.visibility, rel) || "external"

      # Load the owner BEFORE load_state (Phase 3): on_mount's context carries
      # the owner-fill socials, so the account must be in hand when it runs.
      # Still a single query — every owner_* projection below reuses it.
      owner = AutogenesisWeb.BuildChannel.Access.load_owner(build)
      # TEAMS-PLAN §2: who guests see as the host – the team, on a team event
      # (its name, its logo); the owner otherwise. The owner's own facts
      # (payments, language, zone) still come from the owner.
      host = AutogenesisWeb.BuildChannel.Access.load_host(build, owner)

      # on_mount runs with the caller's identity (user_id, or the guest token),
      # against THIS viewer's audience surface (Phase 2): an external viewer
      # mounts the external tree's on_mount, a member the internal one. Linked
      # surfaces resolve to the internal tree, so fork-less builds behave
      # exactly as before.
      # A preview mounts as nobody in particular – the page's on_mount must
      # never write a row keyed to a stand-in.
      result =
        Builds.load_state(build, if(preview, do: nil, else: identity), user_context,
          tier: viewer_tier,
          preview: preview,
          owner_socials: owner |> AutogenesisWeb.BuildChannel.Access.owner_primitives() |> AutogenesisWeb.BuildChannel.Access.host_facets(host, owner)
        )

      # THE MOUNT IS THE LAST WRITE THIS JOIN WAITS ON. load_state persists the
      # surface's state (and the pulse it resolves) inside the StateServer, a
      # process this scope cannot see — which is why the scope held accounts
      # only until here. Everything from here to the reply READS, and it read
      # the roster, the RSVPs, the pulse, share_text, the draft and the venue
      # geocode twice each, from the directory, the detail, the capability
      # context and the RSVP payload. (after_join_effects run later, outside
      # the scope, in handle_info.)
      Autogenesis.ReadScope.widen(:all)

      # And SEED it with what this join already read before the mount, which
      # the narrow scope could not keep: the event row (authorize read it;
      # nothing in the mount writes it — the reply is built from this same
      # struct) and the owner_tz row as the block above left it. Each was read
      # a second time by the reply's helpers.
      Autogenesis.ReadScope.prime({:build, build_id_int}, build)
      if owner_tz_row, do: Autogenesis.ReadScope.prime({:store, build_id_int, "owner_tz"}, owner_tz_row)

      # EXTERNAL READ NARROWING: an external socket only ever receives state
      # keys its surface references (the read-side complement of the visitor
      # write gate). Computed once per join from the resolved surface; nil for
      # internal/private viewers (no narrowing).
      external_read_keys =
        if viewer_tier == "external",
          do: Autogenesis.Audiences.referenced_state_keys(result.ast)

      # StickerWall / QABox collection keys (write allowlists and host news).
      sticker_keys = AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(result.ast)
      qa_keys = qa_collections(result.ast)
      # WHO SEES WHO DID IT: each attributed collection and the level its
      # block declares (Autogenesis.GuestNames), computed once per join from
      # the full document, forks included; every egress reads it off the socket.
      # `egress/1`, not `map/1`: the cut must reach every query target, bound
      # data_source and derived key the rows are copied into, and date-poll
      # voters ride it too (their names follow the guest-list gate).
      guest_names = Autogenesis.GuestNames.egress(result.ast)

      # If this caller is a NAMED PARTICIPANT (a guest who onboarded), use the name
      # and signature they chose instead of the generic "Guest".
      {cname, cfont} =
        AutogenesisWeb.BuildChannel.Access.caller_display(user_id, guest_id)
        |> AutogenesisWeb.BuildChannel.Writes.participant_identity(build_id_int, identity)

      # (The owner account was loaded once above, before load_state.)
      {oname, ofont} = AutogenesisWeb.BuildChannel.Access.owner_display(host)
      cavatar = AutogenesisWeb.BuildChannel.Access.caller_avatar(user_id, owner)
      cemail = AutogenesisWeb.BuildChannel.Access.caller_email(user_id, owner)

      # PROFILE PRIMITIVES (Phase 3): the owner's + caller's socials registry,
      # cached for the socket's life. Owner-fill ($profile.owner.<field>)
      # resolves from owner_socials; caller-stamp ($context.caller_<field>)
      # from caller_socials. Guests have neither (empty maps → "" stamps).
      owner_socials = owner |> AutogenesisWeb.BuildChannel.Access.owner_primitives() |> AutogenesisWeb.BuildChannel.Access.host_facets(host, owner)
      caller_socials = AutogenesisWeb.BuildChannel.Access.caller_socials(user_id, owner)
      caller_language = AutogenesisWeb.BuildChannel.Access.caller_content_language(user_id)
      # CAPABILITY LAYER (Phase 2): the caller's locale/timezone + derived display
      # facets ($context.caller_locale / caller_timezone / caller_currency / …),
      # cached for the socket like caller_language. Feeds dispatch + join reply.
      caller_locale_ctx = AutogenesisWeb.BuildChannel.Access.caller_locale_ctx(user_id, user_context)
      # CAPABILITY LAYER (Phase 3): the caller's pronouns ($context.caller_pronouns,
      # "" for guests/unset), for attribution display and stamping.
      caller_pronouns = AutogenesisWeb.BuildChannel.Access.caller_pronouns(user_id)
      # CAPABILITY LAYER (Phase 4): the projected member directory this viewer may
      # see ($members), so the client resolves $member.<idField>.<facet> for
      # display. Authorized per facet (never a mediated value; empty for a
      # non-member viewer). Shipped at join; a reconnect refreshes it.
      members_directory =
        AutogenesisWeb.BuildChannel.Access.build_members_directory(identity, build_id_int)
        |> Autogenesis.GuestPrivacy.gate_directory(build, identity)

      # READ-SCOPING viewer + scope config, cached for the life of the socket so
      # the per-update projection in handle_info stays a pure, DB-free transform.
      # (Role changes take effect on reconnect, like role→home routing.)
      viewer = AutogenesisWeb.BuildChannel.Writes.scope_viewer(identity, build, user_context)
      scope_config = AutogenesisWeb.BuildChannel.Writes.scopes_for(build, result.surface)
      # MODERATION: the page uploads Mimi is holding, cut from every state
      # this socket is sent (refreshed by `{:screen_held_changed, _}`).
      screen_held = Autogenesis.Screening.held_needles(build_id_int)

      socket =
        socket
        |> assign(:build_id, build_id_int)
        |> assign(:screen_held, screen_held)
        |> assign(:caller_name, cname)
        |> assign(:caller_avatar, cavatar)
        |> assign(:caller_email, cemail)
        |> assign(:caller_signature_font, cfont)
        |> assign(:user_context, user_context)
        |> assign(:scope_viewer, viewer)
        |> assign(:scope_config, scope_config)
        # Audience tier, fixed for the socket's life (like roles, a relationship
        # change takes effect on reconnect). The external-tier write gate reads
        # it on every mutating event.
        |> assign(:viewer_tier, viewer_tier)
        # External read-narrowing key set (nil = no narrowing). Refreshed on
        # :build_evolved so a published external redesign re-scopes reads.
        |> assign(:external_read_keys, external_read_keys)
        # StickerWall collection keys for the per-egress attribution strip.
        |> assign(:sticker_keys, sticker_keys)
        |> assign(:qa_keys, qa_keys)
        |> assign(:guest_names, guest_names)
        # PER-SURFACE STATE (Phase 2) — the surface namespace this socket is
        # currently viewing (the tab load_state mounted at join). State reads,
        # writes, and the surface broadcast all route on it; the client updates
        # it on every tab switch via set_active_surface.
        |> assign(:state_surface, result.surface)
        # Socials registry snapshots (Phase 3) — refreshed on reconnect, like
        # roles. Feed the dispatch context's owner-fill/caller-stamp fields.
        |> assign(:owner_socials, owner_socials)
        |> assign(:caller_socials, caller_socials)
        |> assign(:caller_language, caller_language)
        |> assign(:caller_locale_ctx, caller_locale_ctx)
        |> assign(:caller_pronouns, caller_pronouns)
        # Cached multi-user predicate (replaces the old `visibility in
        # ~w(sharable public)` checks): link/public, or private with members.
        |> assign(:shared_build, Autogenesis.Visibility.shared?(build))
        # DRAFT SESSION flag: THIS screen is in the owner's edit session. Off
        # at a plain join – an open draft is not an open editor (UX-AUDIT-11
        # H1): outside edit mode the owner sees the event as guests do. A
        # screen still in Make it yours says so in its join (`edit_session`),
        # and the library's own rejoins resend that – a dropped connection or
        # a restarted channel mid-edit used to come back OUTSIDE the session,
        # and the next setting the host touched went straight to guests
        # (walk, Journey 33). The app also sends `draft_start` again for the
        # draft's view.
        |> assign(:draft_session, rejoins_edit_session?(params, user_id, build))

      # LIVE-DATA BRIDGE: subscribe this channel process to every TopicServer
      # the build's fetch_data actions reference (static params only). The
      # TopicServer monitors us, so leaving the app auto-unsubscribes; while
      # we're joined, {:topic_update, ...} messages arrive on data changes and
      # are written through to app_state + pushed as state_updated. This is
      # what makes markets/sports/weather/news refresh INSIDE an open miniapp
      # without the user doing anything.
      #
      # LIVE-DATA-PLAN §3: a past event subscribes to nothing. Its values have
      # settled (see Autogenesis.DataWindow) and nothing about them changes.
      # UX-AUDIT-9 H2: nor does a CALLED-OFF one — a cancelled watch party has
      # no reason to keep a vendor polled for Friday's fixture.
      socket =
        assign(
          socket,
          :live_topic_targets,
          if(Autogenesis.DataWindow.stood_down?(build), do: %{}, else: AutogenesisWeb.BuildChannel.Support.subscribe_live_topics(result.ast, preview))
        )

      # LIVE-DATA-PLAN §2 — THE RESOLVED BRIDGE. The static bridge above only
      # ever covered literal params, so every page reading the venue's weather
      # ($context.event.lat) or the host's league ($state.league) refreshed on
      # open and never while open — `game-day` said "refreshes on its own" and
      # did not. The server knows both: `$context.event` is this viewer's gated
      # projection and `$state` is the page's shared state. So those params are
      # resolved here, by the executor's own resolution (the privacy flag and
      # the event's day included), and re-resolved when the shared state
      # changes. `$local` and `$action_payload` stay out — the server truly
      # cannot see them. Internal surface only: the bridge writes the internal
      # state row. A viewer the privacy gate holds back resolves no pin, so
      # subscribes to no weather (§0).
      socket =
        socket
        |> assign(
          :live_specs,
          if(Autogenesis.DataWindow.stood_down?(build) or result.surface != "internal",
            do: [],
            else: AutogenesisWeb.BuildChannel.Support.resolved_live_specs(result.ast)
          )
        )
        |> assign(:live_event_ctx, Autogenesis.EventContext.for_build(build, identity))
        |> AutogenesisWeb.BuildChannel.Support.subscribe_resolved_topics(result.state)

      # COLLECTION-FETCH LIVE BRIDGE: the static bridge above only covers
      # literal-params fetches; collection_fetch params are ROW-driven
      # ("$row.url"), so its topics are resolved per-row against the current
      # collection rows and subscribed here. When a TopicServer broadcasts —
      # typically the first cold extraction completing seconds after a row
      # was saved — the declaring action re-runs warm and the result lands on
      # the row immediately, instead of waiting for the next scheduled check.
      socket =
        socket
        |> assign(:cf_specs, AutogenesisWeb.BuildChannel.Support.collection_fetch_specs(result.ast))
        |> then(&AutogenesisWeb.BuildChannel.Support.subscribe_cf_topics(&1, &1.assigns.cf_specs, nil))

      # NEW: Defer the effects until the socket has officially joined
      if result.effects != [] do
        send(self(), {:after_join_effects, result.effects})
      end

      # PRIVACY TELEMETRY, per join and never per push: what the egress cut
      # below takes from this viewer (voter names, people-list names, contact
      # fields, questions through an alternate target). No row when nothing
      # was taken.
      AutogenesisWeb.BuildChannel.Writes.track_redactions(result.state, scope_config, guest_names, viewer, build, result.ast)

      {:ok,
       S.full_state(result)
       # AUDIENCE EGRESS: the owner receives the FULL document (base +
       # audiences — the editor tabs switch surfaces client-side); everyone
       # else keeps their resolved surface and a raw_code scrubbed down to it,
       # so a fork never reaches a socket outside its tier.
       |> AutogenesisWeb.BuildChannel.Writes.audience_payload(build, viewer_tier, AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build), user_context)
       # Guest privacy: the address / who's-going gate for THIS viewer.
       |> Map.update(:build, %{}, &Autogenesis.GuestPrivacy.gate_detail(&1, build, identity))
       # Project the initial state for this viewer before it leaves the server.
       |> AutogenesisWeb.BuildChannel.Writes.project_full_state(scope_config, viewer, screen_held)
       |> AutogenesisWeb.BuildChannel.Writes.narrow_full_state(external_read_keys)
       |> AutogenesisWeb.BuildChannel.Writes.guest_names_full_state(guest_names, viewer)
       |> Map.put("show_my_activity", AutogenesisWeb.BuildChannel.Access.show_my_activity?(build_id_int, user_id))
       # WHO WILL SEE A NAME on each people list and date poll, and on each
       # action that writes one ($context.names_seen_by): the words the app
       # shows beside the list and under the button a guest adds themselves
       # with, and what tells the host's sheet a block shows a people list.
       |> Map.put("names_seen_by", Autogenesis.GuestNames.audiences(result.ast, Autogenesis.GuestPrivacy.list_level(build)))
       |> Map.put("caller_name", cname)
       |> Map.put("caller_avatar", cavatar)
       |> Map.put("caller_email", cemail)
       |> Map.put("caller_signature_font", cfont)
       |> Map.put("caller_id", identity)
       |> Map.put("is_owner", AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build))
       |> Map.put("is_member", AutogenesisWeb.BuildChannel.Writes.app_member?(build_id_int, identity))
       # May this viewer send EMAIL invitations (Invites.may_invite?/2): hosts,
       # and members unless the host limited it — never somebody who only came
       # by the link. Everyone can still share the link itself.
       |> Map.put("may_invite", Autogenesis.Invites.may_invite?(build, user_id))
       # CAPABILITY LAYER (Phase 6): permission + relationship booleans in
       # $context (is_host / is_connection / shares_build). Gate UI on these,
       # never a role name.
       |> Map.merge(AutogenesisWeb.BuildChannel.Writes.capability_context(identity, build))
       # Audience tier for the renderer (surface selection). Mirrored into
       # $context on every dispatch.
       |> Map.put("viewer_tier", viewer_tier)
       # Role resolves from the unified member id (account OR participant token),
       # so a named participant gets their real role, not "guest". External-tier
       # viewers hold the built-in "visitor" pseudo-role instead (what the
       # renderer's visible_roles gate and scope read_roles see).
       |> Map.put("role", AutogenesisWeb.BuildChannel.Access.tier_role_name(viewer_tier, identity, build))
       # Effective role set: the caller's role + everything it inherits. The
       # renderer's visible_roles gate is satisfied by ANY of these.
       |> Map.put("roles", AutogenesisWeb.BuildChannel.Access.tier_roles(viewer_tier, identity, build))
       # Who owns/shared this app (so collaborators can see who shared it).
       |> Map.put("owner_signature_name", oname)
       |> Map.put("owner_signature_font", ofont)
       # Owner identity for page chrome (ProfileHeader, host cards): the platform
       # avatar/emoji, so a page header never shows a stale hand-baked name.
       |> Map.put("owner_avatar", AutogenesisWeb.BuildChannel.Access.owner_avatar(host))
       |> Map.put("owner_icon", AutogenesisWeb.BuildChannel.Access.owner_icon(host))
       # TEAMS-PLAN §2: the team hosting it (id, name, handle) – nil on a
       # person's event. Hosts read it for "Hosted by"; guests see the name.
       |> Map.put("team", AutogenesisWeb.BuildChannel.Access.team_card(build, host))
       # PROFILE PRIMITIVES (Phase 3): owner-fill map (the client mounts it as
       # the $profile.owner namespace) + the caller's own handles (mirrored
       # into $context as caller_<field>, "" when unset — apps gate UX on it).
       |> Map.put("owner_socials", owner_socials)
       |> Map.put("caller_socials", caller_socials)
       # Viewer's platform language, mirrored into $context as caller_language
       # for the renderer (owner-side rides owner_socials["language"]).
       |> Map.put("caller_language", caller_language)
       # CAPABILITY LAYER (Phase 2): caller locale/timezone + derived display
       # facets in $context, so the renderer can format currency/dates/units and
       # bind $context.caller_timezone. Owner-side rides owner_socials.
       |> Map.merge(caller_locale_ctx)
       # CAPABILITY LAYER (Phase 3): caller pronouns for attribution display.
       |> Map.put("caller_pronouns", caller_pronouns)
       # CAPABILITY LAYER (Phase 4): the projected member directory for $member.*.
       |> Map.put("$members", members_directory)
       # HOST-PLAN §1: the RSVP fact — counts, who's going, the viewer's own
       # answer, open/closed. The Rsvp component reads ONLY this; every
       # rsvp_* write re-pushes it ("rsvp_changed").
       |> Map.put("rsvp", AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, identity))
       # FACTS-HANDOFF §1: the platform's own leave-behind home, when this
       # event has one. `{"on" => false}` for every page that declares its own
       # gallery and for every occasion the archetype says leaves nothing
       # behind, and the block simply is not drawn.
       #
       # `$`-PREFIXED like `$members`, and it has to be: this map shares a
       # namespace with the page's own state keys, and three exemplars keep a
       # gallery in a key called exactly `memories`. A bare name here would
       # have silently replaced their rows with a platform payload.
       |> Map.put("$memories", AutogenesisWeb.BuildChannel.Access.memories_payload(build, socket))
       # Event details (HOST-PLAN §2) for the hub card + the .ics/share
       # readers are already in build_detail; the join carries the same.
       |> Map.put("public_url", AutogenesisWeb.BuildChannel.Access.public_url_for(build))
       # Server wall-clock at join. The client derives clock skew from it so
       # renderer-owned tickers (Timer since:, relative ages) measure elapsed
       # time against the SERVER clock — the same clock that stamped "$now"
       # and that date_diff records with. Without this, a device clock a few
       # seconds off shows a walk timer that disagrees with the saved history.
       |> Map.put("server_now_ms", System.os_time(:millisecond))
       # Fresh server-signed guest identity for the client to persist and reuse
       # on reconnect. Present ONLY when this connection minted one (a first-time
       # or migrating guest); nil otherwise, and the client leaves its stored
       # token untouched.
       |> Map.put("guest_token", socket.assigns[:issued_guest_token])
       # UX-AUDIT-3 H1: what the invitation link did, when there is something
       # to ask (nil otherwise). The address is masked.
       |> Map.put("invite", AutogenesisWeb.BuildChannel.Access.invite_reply(invite_outcome))
       # UX-AUDIT-4 M2: the address THIS guest gave bounced – their event says
       # "We couldn't reach … – fix it?" (nil otherwise, and for accounts).
       |> Map.put("contact_bounced", AutogenesisWeb.BuildChannel.People.bounce_notice(build, socket.assigns[:guest_id]))
       # UX-AUDIT-5 M5: an offer to hand the event on, for the owner who made
       # it and the co-host it went to (nil for everyone else).
       |> Map.put("host_offer", Autogenesis.HostOffers.for_viewer(build, user_id))
       # THE CO-HOSTS CHAT (owner, Sep 25 2026): the hosts' room for a member
       # of a team of two or more – open, unread, team size – and nil for
       # everyone else, so a guest's payload never says the room exists.
       |> Map.put("host_chat", Autogenesis.HostChat.summary(build, user_id))
       # MESSAGES-PLAN: how many guests are waiting on an answer in Messages →
       # Guests – a host's badge. nil for everyone else.
       |> Map.put(
         "guest_lines",
         if(is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build),
           do: %{"waiting" => Autogenesis.HostMessages.waiting_count(build.id)}
         )
       )
       # Refresh the owner's suggestion chips with candidates computed NOW —
       # the stored ones froze at last generation (a page never learns about
       # apps built after it; an app never learns it's still missing export/
       # reminders/roles until the next evolve).
       |> AutogenesisWeb.BuildChannel.Access.merge_fresh_suggestions(build, user_id)
       # DRAFT STATUS: the owner learns a draft is waiting; the page itself is
       # the live one until they open edit mode (`draft_start` swaps it in).
       # Everyone else gets the published payload untouched.
       |> AutogenesisWeb.BuildChannel.Support.apply_draft_view(build, AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build), false)
       |> AutogenesisWeb.BuildChannel.Preview.with_edited_page(build, preview && params), socket}
    else
      # Distinct denial UX per spec: authed → platform snackbar, guest → the
      # branded sorry page. The client switches on "viewer".
      {:error, :denied} ->
        {:error,
         %{reason: "denied", viewer: if(user_id, do: "authed", else: "guest")}
         |> Map.merge(AutogenesisWeb.BuildChannel.Access.door_of(build_id, params["share_token"]))}

      # Not allowed back (Autogenesis.EventBans). The same calm line a removed
      # page is shown — never "banned" — and no ask-to-join door.
      {:error, :removed} ->
        {:error, %{reason: "removed", message: Autogenesis.EventBans.refusal()}}

      # WALKS-37-40-PLAN §5: the person the event is a surprise for – the
      # app's own closed door, with no ask-to-join and no word of a surprise.
      {:error, :surprise} ->
        {:error, %{reason: "removed", message: Autogenesis.Surprise.door_line()}}

      # PUBLIC-MEMORIES-PLAN: the event has happened and this caller was not
      # there. `public_memory` says whether the client has a memory to show
      # instead (fetched by the share token it already holds); otherwise it
      # says the memory is kept for the people who were there.
      {:error, :memory_only} ->
        public? =
          case Integer.parse(to_string(build_id)) do
            {id, ""} -> Autogenesis.PublicMemories.listed?(Sandbox.get_build(id))
            _ -> false
          end

        {:error, %{reason: "memory_only", public_memory: public?, viewer: if(user_id, do: "authed", else: "guest")}}

      _ ->
        {:error, %{reason: "forbidden_or_not_found"}}
    end
  end

  # A join that says it is still in Make it yours, from somebody who may edit
  # the event, comes back INSIDE the edit session (the draft opened if it is
  # not) – the same as the `draft_start` the app sends after, minus the view.
  @doc false
  def rejoins_edit_session?(params, user_id, build) do
    with true <- is_map(params) and params["edit_session"] == true,
         true <- AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      Autogenesis.Builds.Draft.start(build.id)
      true
    else
      _ -> false
    end
  end

  # HOW MANY CONTACT ROWS THE SERVER WILL EVEN LOOK AT. `Invites.send_many/3`
  # caps what goes OUT (Invites.import_cap/0); this caps what comes IN, so a
  # client cannot make the server normalize an entire address book to have
  # a list sent. Generous against any real device's selection and small against
  # a script's – and never below what one file may carry (UX-AUDIT M7).
  @contact_import_max 500

  # FACTS-HANDOFF §1. The one refusal in the drop that is a PRODUCT decision
  # rather than a failure, so it reads as an invitation: the photograph is
  # worth an account because the account is what makes it findable again.
  @memory_sign_in "Sign in to add photos – they stay yours, and they follow you into your own memories."

  # ALERTS & NOTIFICATIONS (platform-owned owner tooling). Broadcasting to the
  # audience is a PLATFORM capability, not a generated-AST action: the member +
  # guest roster is server-owned, so the owner composes and sends from the
  # built-in Alerts screen, never from app logic. These two handlers reuse the
  # existing notify_all / notify / notify_contact executor logic (caps, opt-out,
  # participant email, unsubscribe all intact) under a strict owner gate; the
  # generated-AST vocabulary no longer exposes notify_all (notify_contact is
  # still generatable — it reaches ONE known recipient, not the roster).
  #
  # Fire-and-forget: fan-out (esp. participant emails) can be slow, so the send
  # runs in a Task and the socket reply returns immediately (best-effort, exactly
  # like the executor's own notification path).
  # UX-AUDIT-6 M5: a guest preview reads and never writes – every message but
  # the reads a page paints with is refused, before any handler sees it.
  def handle_in(event, params, %Phoenix.Socket{assigns: %{preview: mode}} = socket) when is_binary(mode) do
    if AutogenesisWeb.BuildChannel.Preview.blocked?(event) do
      {:reply, {:error, %{code: "preview", message: "This is a preview – nothing here is saved."}}, socket}
    else
      # A read: the ordinary handler, with the flag set aside for the one call.
      case handle_in(event, params, assign(socket, :preview, nil)) do
        {:reply, reply, s} -> {:reply, reply, assign(s, :preview, mode)}
        {:noreply, s} -> {:noreply, assign(s, :preview, mode)}
        other -> other
      end
    end
  end

  def handle_in("broadcast_notification", %{"message" => message} = params, socket)
      when is_binary(message) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      # HOST gate (HOST-PLAN §2): the owner or a co-host.
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden"}}, socket}

      String.trim(message) == "" ->
        {:reply, {:error, %{code: "empty", message: "Message can't be empty."}}, socket}

      # An audience off the list is refused, never widened to everyone – the
      # desk's "coming" once was, and the plan for tomorrow reached people who
      # had not answered.
      Autogenesis.Rsvps.blast_audience(params["audience"]) == :unknown ->
        {:reply, {:error, %{code: "unknown_audience", message: "Mimi doesn't know who that's for."}}, socket}

      true ->
        # GAP-PLAN B1 (the Blast): one tap from the page, to everyone /
        # members / guests. Rides notify_all unchanged apart from the
        # platform-only audience filter.
        # HOST-PLAN §1d: the RSVP fact adds going | maybe | coming |
        # not_responded — still platform-only (notify_all is never generatable).
        # One list: Rsvps.blast_audiences/0.
        {:ok, audience} = Autogenesis.Rsvps.blast_audience(params["audience"])
        # One id for this send, on the Sent row and on every in-app copy, so
        # the host can correct it later without sending it again.
        broadcast_id = Autogenesis.SentMessages.new_id()

        action = %{
          "type" => "notify_all",
          "broadcast_id" => broadcast_id,
          "message" => message,
          "channels" => params["channels"],
          "audience" => audience,
          # DECLARED BY THE CLIENT, because only it knows: this composer opens
          # empty (the host's own words) or seeded with a draft Mimi wrote. The
          # server assuming either way would put Mimi's name on a sentence a
          # person typed, or leave the host wearing the nagger's role on one
          # she did not. Absent = untagged, which is what it has always been.
          "written_by" => params["written_by"],
          # Guests on a broadcast are reached by email, so a subject line is
          # just as meaningful here as it is when picking people by hand — it
          # was only ever plumbed through the selected-recipients path.
          "subject" => params["subject"],
          # RUN-IT-PLAN part 2, §B: the sender is left out unless they ask to
          # be included. A host got their own message back as a push and an
          # in-app row, on top of the chat or Sent where they already see it.
          "exclude_caller" => params["exclude_self"] != false
        }

        surface = AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)
        Task.start(fn -> AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, build, user_id, surface) end)
        AutogenesisWeb.BuildChannel.Access.log_broadcast(build.id, user_id, message, audience, nil, params["channels"],
          broadcast_id: broadcast_id,
          written_by: params["written_by"]
        )

        Autogenesis.Funnel.track("blast_sent", %{
          user_id: user_id,
          build_id: build.id,
          props: %{
            "audience" => audience,
            "channels" => Enum.join(AutogenesisWeb.BuildChannel.Access.normalize_broadcast_channels(params["channels"]), ","),
            "suggested" => params["suggested"] == true,
            "lifecycle" => build.lifecycle || ""
          }
        })

        {:reply, {:ok, %{"sent" => true}}, socket}
    end
  end

  # EMAILCONSENT (owner, Sep 29 2026): what a blast to this audience would
  # reach – in Mimi, by email where Mimi may email, and nobody yet – for the
  # composer to say before it is sent. Hosts only, like the send.
  def handle_in("blast_reach", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden"}}, socket}

      Autogenesis.Rsvps.blast_audience(params["audience"]) == :unknown ->
        {:reply, {:error, %{code: "unknown_audience"}}, socket}

      true ->
        {:ok, audience} = Autogenesis.Rsvps.blast_audience(params["audience"])
        {:reply, {:ok, Autogenesis.EmailConsent.reach(build, audience, user_id)}, socket}
    end
  end

  # (The composer's "What you've sent" list and its edit – `list_sent_messages`
  # and `edit_sent_message` – went with MESSAGES-PLAN, Sep 25 2026: a host's
  # sends are rows on the desk's Done, marked with who sent them, and the
  # sender corrects one there through `mimi_fix` ("sent:<broadcast id>",
  # `BuildChannel.Mimi.fix/4` → `SentMessages.edit/4`).)

  # UX-AUDIT-3 M9 — SEND LATER. The composer's "Send later": the same
  # message, audience and subject, held until "the morning of", "an hour
  # before", "the day after" or a time the host picked. It becomes a row in
  # "Runs by itself" (switch it off there) and goes through the same door as
  # Send (`ScheduledMessages`). Hosts only, like Send.
  def handle_in("schedule_message", %{"message" => message} = params, socket) when is_binary(message) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case Autogenesis.ScheduledMessages.create(build, user_id, params) do
        {:ok, row} ->
          Autogenesis.Funnel.track("scheduled_message_set", %{
            user_id: user_id,
            build_id: build.id,
            props: %{"anchor" => row.anchor, "audience" => row.audience, "channel" => row.channel, "door" => to_string(params["door"] || "composer")}
          })

          {:reply, {:ok, %{"id" => row.id, "when" => Autogenesis.ScheduledMessages.when_label(row)}}, socket}

        {:error, reason} ->
          message =
            case reason do
              :empty -> "Message can't be empty."
              :no_date -> "This event has no date yet – pick a time instead."
              :in_the_past -> "That time has already passed."
              :unknown_audience -> "Mimi doesn't know who that's for."
              _ -> "Couldn't schedule that – try again."
            end

          # `reason` can be a changeset (a subject over the column's length,
          # say), and `to_string/1` on a struct raises – inside the handler,
          # which takes the socket down with it.
          code = if is_atom(reason), do: to_string(reason), else: "invalid"

          {:reply, {:error, %{code: code, message: message}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # THE CHAT'S SCHEDULED MESSAGES (owner, Sep 25 2026): what the hosts have
  # set to post in the chat later, drawn inline at the foot of the chat for
  # hosts only – a guest never sees a message before it goes. The controls
  # are Coming up's own (`mimi_intent` on key "send:<id>").
  def handle_in("scheduled_chat", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"scheduled" => Autogenesis.ScheduledMessages.chat_json(build)}}, socket}
    else
      {:reply, {:ok, %{"scheduled" => []}}, socket}
    end
  end

  # NO SEND TO HAND-PICKED PEOPLE (owner, Sep 25 2026 – MESSAGES-PLAN). A host
  # reaches people by AUDIENCE, never by name – "that's how we keep this an
  # events platform and not a CRM". `notify_members` took a list of people and
  # went with the composer's "Specific people" and the chat's "Pick people…";
  # Mimi's own sends narrow by FACTS (`only_keys`), never by a host's pick.

  # Remove a member from the app's roster – a host's call (owner or co-host).
  # The unified id is an ACCOUNT id (collaborator row) or a PARTICIPANT token.
  # The owner can never be removed.
  #
  # `"ban": true` is "Remove and don't let back in" (Autogenesis.EventBans):
  # the same removal plus a door that stays shut. Both acts now close the
  # person's open pages on this event at once ({:access_ended, key} below) —
  # a removed person used to keep a live socket until their next join. The
  # body is AutogenesisWeb.BuildChannel.Members.remove/3.
  def handle_in("remove_member", %{"user_id" => uid} = params, socket) when is_binary(uid) do
    # UX-AUDIT-6 L1: "tell": true is the host's "Remove and tell them".
    AutogenesisWeb.BuildChannel.Members.remove(socket, uid, params["ban"] == true, params["tell"] == true)
  end

  # "N PEOPLE CAME BY THE LINK – KEEP THEM?" (Sep 17 2026). Going invite-only
  # stops opening the door for people who only took part through the link;
  # this is the host's read of who they are (key, kind, name), hosts only.
  # `"context": "private_switch"` is the app about to show the sheet right
  # after the switch, and counts the offer (`link_review_offered`). `"door"`
  # says which way the host got there — every door that can make the event
  # invite-only offers the same sheet, and the desk row catches the rest
  # (Members.link_review_door/1). A read with no door (People's own list)
  # counts nothing.
  def handle_in("link_participants", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      people = Sandbox.link_participants(build.id)
      door = AutogenesisWeb.BuildChannel.Members.link_review_door(params)

      if people != [] and door != "unknown" do
        Autogenesis.Funnel.track("link_review_offered", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"count" => length(people), "visibility" => build.visibility, "door" => door}
        })
      end

      {:reply, {:ok, %{"people" => people, "count" => length(people), "visibility" => build.visibility}}, socket}
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "Hosts only"}}, socket}
    end
  end

  # The answer: `"all": "keep" | "remove"`, or `"keep": [keys], "remove":
  # [keys]` from the review list. Body: Members.resolve_link/2.
  def handle_in("resolve_link_participants", params, socket) when is_map(params) do
    AutogenesisWeb.BuildChannel.Members.resolve_link(socket, params)
  end

  # Let somebody a host banned back in. Same host gate; the id is the row
  # id from list_members' "banned" list.
  def handle_in("unban_member", %{"ban_id" => ban_id}, socket)
      when is_integer(ban_id) or is_binary(ban_id) do
    AutogenesisWeb.BuildChannel.Members.unban(socket, ban_id)
  end

  # PLACE SEARCH — typed text -> ranked place suggestions, for a PlaceInput.
  #
  # A synchronous {:reply, ...} and NOT a fetch_data action, deliberately.
  # Routing this through dispatch_action would make every keystroke a
  # serialized StateServer write plus a broadcast to every viewer of the build,
  # capped at 60/min for non-owners -- i.e. a visitor typing "driftwood coffee"
  # would trip the spam guard mid-word while owners saw it work fine. A lookup
  # that mutates nothing has no business in the state pipeline. Same shape as
  # list_members: ask, get an answer, write nothing.
  def handle_in("place_search", %{"query" => query}, socket) when is_binary(query) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :place_search) do
      :ok ->
        # Bias toward the viewer when the client sent coords at join, so
        # "driftwood" ranks the cafe two blocks away above the one overseas.
        # Absent coords the search is simply global -- never a hard filter, or a
        # user searching a trip destination would get nothing.
        ctx = socket.assigns[:user_context] || %{}

        bias =
          case {ctx["lat"], ctx["lon"]} do
            {lat, lon} when is_number(lat) and is_number(lon) -> {lat, lon}
            _ -> nil
          end

        case Autogenesis.Geoapify.autocomplete(query, bias) do
          {:ok, results} ->
            {:reply, {:ok, %{"results" => results, "ok" => true}}, socket}

          # A failure is NOT "no matches", and collapsing the two was a real
          # bug: the client shows only the newest response, the newest response
          # is the longest and slowest query, so one upstream timeout on the
          # final keystroke wiped a good list and the field read as broken --
          # while every earlier prefix had returned results fine.
          #
          # Still no toast (an error banner on keystroke four of a search is
          # its own kind of broken); "ok" => false just lets the field keep
          # what it already had.
          {:error, _reason} ->
            {:reply, {:ok, %{"results" => [], "ok" => false}}, socket}
        end

      {:error, message} ->
        {:reply, {:error, %{"message" => message}}, socket}
    end
  end

  def handle_in("place_search", _params, socket),
    do: {:reply, {:error, %{"code" => "bad_request", "message" => "query required"}}, socket}

  # The event's people directory – visible to EVERYONE (a "who's here" roster
  # with each person's signature identity). Includes the owner, flagged.
  def handle_in("list_members", _params, socket) do
    build_id = socket.assigns.build_id
    build = Sandbox.get_build!(build_id)

    {:reply,
     {:ok,
      %{
        # Guest privacy: a viewer the gate doesn't admit sees the hosts and
        # themselves, not who's coming.
        # HOSTS see the contact a guest left at RSVP ("Leave an email so the
        # host can reach you") — that is who it was given to. Nobody else,
        # and never account members' (those go through contact_member).
        "members" =>
          Autogenesis.GuestPrivacy.gate_roster(AutogenesisWeb.BuildChannel.Access.roster_members(build), build, AutogenesisWeb.BuildChannel.Components.socket_identity(socket), & &1["user_id"])
          |> AutogenesisWeb.BuildChannel.Access.with_participant_contact(build, socket.assigns[:user_id])
          # Hosts only: "via": "link" on the people who came by the link.
          |> AutogenesisWeb.BuildChannel.Access.with_member_source(build, socket.assigns[:user_id])
          |> AutogenesisWeb.BuildChannel.Access.with_rsvp_status(build, AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build))
          # WALKS-37-40-PLAN §3: the people helping who never answered.
          |> AutogenesisWeb.BuildChannel.Access.with_helping(build)
          |> AutogenesisWeb.BuildChannel.Access.with_waiting(build)
          |> AutogenesisWeb.BuildChannel.Access.with_can_message(socket.assigns[:user_id])
          # UX-AUDIT-4 M2/M4, hosts only: a bounced address, somebody the
          # host added by name, and the record id the fix names.
          |> AutogenesisWeb.BuildChannel.People.with_reach(build, socket.assigns[:user_id]),
        # UX-AUDIT-4 M2: every bounced address, each with a field in People –
        # hosts only, [] for everyone else.
        "bounced" => AutogenesisWeb.BuildChannel.People.bounced_for(build, socket.assigns[:user_id]),
        "roster_locked" => not Autogenesis.GuestPrivacy.list_allowed?(build, AutogenesisWeb.BuildChannel.Components.socket_identity(socket)),
        # The guest list's own reveal, while it is pending: the People roster
        # says when the names come rather than that they never will.
        "list_reveal_at" =>
          if(Autogenesis.GuestPrivacy.list_revealed?(build), do: nil, else: Map.get(build, :list_reveal_at)),
        # Whether THIS caller is a host (owner or co-host) – the client shows
        # Remove and the "Not allowed back" list only when true.
        "can_manage" => AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build),
        # HOST-PLAN §2: only the owner hands out / revokes the co-host elevation.
        "can_set_cohost" => AutogenesisWeb.BuildChannel.Writes.owner?(socket.assigns[:user_id], build),
        # "Not allowed back" — managers only, [] for everyone else.
        "banned" => AutogenesisWeb.BuildChannel.Members.banned_for(build, socket)
      }}, socket}
  end

  # ONBOARDING — a guest names themselves (+ optional contact for reach), becoming
  # a first-class, role-assignable, notifiable MEMBER with no account. This is the
  # long-tail entry point: scan a link, type your name, you're in. Keyed by the
  # guest's stable caller token, so roles/scoping/roster all resolve to it. Only a
  # guest connection can set a participant (accounts already have an identity).
  def handle_in("set_participant", %{"name" => name} = params, socket)
      when is_binary(name) do
    build_id = socket.assigns.build_id
    guest_id = socket.assigns[:guest_id]

    cond do
      is_nil(guest_id) ->
        {:reply, {:error, %{"code" => "not_guest", "message" => "You already have an identity."}},
         socket}

      String.trim(name) == "" ->
        {:reply, {:error, %{"code" => "invalid", "message" => "A name is required."}}, socket}

      true ->
        build = Sandbox.get_build!(build_id)

        attrs = %{
          "name" => name,
          "email" => params["email"],
          "phone" => params["phone"]
          # (A guest signature name/font rode here; no client ever sent one and
          # the columns went – CLEANUP-PLAN §9 row 16. A guest is their name.)
        }

        # WALKS-37-40-PLAN §5: naming yourself with the address the event is
        # a surprise for closes the page – "This event is private.", never
        # the removal line and never the word surprise.
        upserted =
          if Autogenesis.Surprise.kept_off?(build_id, {:email, attrs["email"]}),
            do: {:error, :surprise},
            else: Autogenesis.Participants.upsert(build_id, guest_id, attrs)

        case upserted do
          {:error, :surprise} ->
            AutogenesisWeb.BuildChannel.Access.track_surprise_refused(build_id, "named")
            Phoenix.Channel.push(socket, "removed", %{"message" => Autogenesis.Surprise.door_line()})
            {:stop, :normal, {:error, %{"code" => "removed", "message" => Autogenesis.Surprise.door_line()}}, socket}

          {:ok, p} ->
            # Refresh cached identity so this session immediately reflects the new
            # name + resolved role (default role, until an owner assigns another).
            socket =
              socket
              |> assign(:caller_name, p.name)
              |> assign(:caller_email, p.email || "")
              |> assign(:caller_signature_font, nil)
              |> assign(:scope_viewer, AutogenesisWeb.BuildChannel.Writes.scope_viewer(guest_id, build))

            # THE WAY BACK IN BY EMAIL (events pivot), and never AHEAD of the
            # answer (UX-AUDIT M1). This used to email "You're in! 🎉" right
            # here, before the answer that follows had even been sent – so it
            # reached people who went onto a waitlist, waited on the host, or
            # were refused as full. Now:
            #   * a guest who has ALREADY answered (the email-only ask) gets
            #     the confirmation of that answer, now;
            #   * anyone else gets theirs when the answer settles
            #     (`write_rsvp/6`, the waitlist, the host's approval), and a
            #     link-back a few minutes on if no answer ever comes
            #     (`Workers.GuestLink`, which stands down once one went).
            # `code_emailed` still tells the client the code WILL reach the
            # inbox, which is what lets it skip the screenshot-this screen.
            code_emailed =
              is_binary(p.email) and p.email != "" and is_binary(p.claim_code)

            if code_emailed do
              # An answer that earns no confirmation (a "no", a cleared answer)
              # still needs the way back in: `kind_for/2` is nil for those, and
              # the link-back used to sit in the OTHER arm of this case – so
              # that guest got no email at all, having already skipped the
              # screenshot-this-code screen on the strength of `code_emailed`.
              # And the confirmation is sent ONCE: this door is re-enterable
              # (they re-save a name or an address), `deliver/4` marks sent but
              # never reads it, and `write_rsvp` guards the same send with
              # "only when the answer MOVED".
              kind =
                case Autogenesis.Rsvps.get(build.id, guest_id) do
                  %{status: status, approval: approval} -> Autogenesis.GuestConfirm.kind_for(status, approval)
                  _ -> nil
                end

              cond do
                is_nil(kind) -> Autogenesis.Workers.GuestLink.schedule(build.id, guest_id)
                Autogenesis.GuestConfirm.sent?(build.id, guest_id) -> :ok
                true -> Autogenesis.GuestConfirm.send(build, guest_id, kind)
              end
            end

            {:reply,
             {:ok,
              %{
                "caller_name" => p.name,
                "caller_email" => p.email || "",
                "caller_signature_font" => nil,
                "role" => AutogenesisWeb.BuildChannel.Writes.role_name(guest_id, build),
                "roles" => AutogenesisWeb.BuildChannel.Writes.role_ids(guest_id, build),
                "claim_code" => p.claim_code,
                "code_emailed" => code_emailed
              }}, socket}

          # Not allowed back (Autogenesis.EventBans): this device or the
          # address they just gave. The calm line, and the page closes.
          {:error, :removed} ->
            AutogenesisWeb.BuildChannel.Members.refuse(socket)

          # UX-AUDIT-7 M2: somebody is already on this event under this
          # address. Almost always it is them, on a second device or after a
          # browser forgot – so ASK rather than write a second Ana onto the
          # guest list and the cap. The address is not proof of anything, so
          # the only answer that binds is an email to the address on record
          # ("request_rejoin_by_email"); "anyway" carries on as before.
          #
          # An ERROR reply rather than an ok one on purpose: a client that
          # predates this does not know the word "claimable", and an {:ok}
          # without `caller_name` would have set their identity to nobody.
          {:error, {:claimable, other}} ->
            {:reply,
             {:error,
              %{
                "code" => "claimable",
                "message" => "Someone's already on this event with that address.",
                "name" => other.name,
                "email_hint" => AutogenesisWeb.BuildChannel.Access.mask_email(other.email),
                "invited" => other.invited == true
              }}, socket}

          {:error, %Ecto.Changeset{errors: errors}} ->
            # A bad email is the one changeset error a guest can fix; say so.
            if Keyword.has_key?(errors, :email) do
              {:reply,
               {:error,
                %{"code" => "invalid_email", "message" => "That doesn't look like an email."}},
               socket}
            else
              {:reply, {:error, %{"code" => "save_failed", "message" => "Could not save."}}, socket}
            end
        end
    end
  end

  def handle_in("set_participant", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "A name is required."}}, socket}
  end

  # CROSS-DEVICE CLAIM — the same person opens the app on a new device and enters
  # the claim code they were given at signup. We re-point their participant record
  # to THIS device's token and migrate their role assignment along with it, so
  # their name, role, and scoped data follow them to the new device.
  def handle_in("claim_participant", _, %{assigns: %{agent_browser: _}} = socket),
    do: {:reply, {:error, %{code: "account_verification_required", message: "Sign in directly to link an identity."}}, socket}

  def handle_in("claim_participant", %{"code" => code}, socket) when is_binary(code) do
    build_id = socket.assigns.build_id
    guest_id = socket.assigns[:guest_id]
    normalized = code |> String.trim() |> String.upcase()

    cond do
      # IDENTITY-PLAN §4: a signed-in caller redeeming a code is not a mistake,
      # it is the person whose invitation went to another address they own. The
      # code proves the inbox, so the address is verified and whatever that
      # invite's identity has already done becomes theirs.
      is_nil(guest_id) and is_integer(socket.assigns[:user_id]) ->
        if AutogenesisWeb.BuildChannel.Access.claim_attempt_allowed?(build_id) do
          case Autogenesis.Participants.claim_for_user(
                 build_id,
                 normalized,
                 socket.assigns.user_id
               ) do
            {:ok, result} ->
              Autogenesis.Funnel.track("invite_accepted", %{build_id: build_id})
              AutogenesisWeb.BuildChannel.Writes.maybe_tell_joined(build_id, socket.assigns.user_id, result)
              {:reply, {:ok, %{"claimed" => true}}, socket}

            {:error, :removed} ->
              AutogenesisWeb.BuildChannel.Members.refuse(socket)

            # UX-AUDIT-3 H1: a code is a key, not proof of an inbox – it only
            # redeems an invitation sent to an address this account holds.
            {:error, :not_yours} ->
              AutogenesisWeb.BuildChannel.Access.admit_as_self(build_id, socket.assigns.user_id)

              {:reply,
               {:error,
                %{
                  "code" => "not_yours",
                  "message" => "That invitation was sent to a different address – you're here as yourself."
                }}, socket}

            _ ->
              {:reply,
               {:error, %{"code" => "invalid_code", "message" => "That code didn't match."}},
               socket}
          end
        else
          {:reply,
           {:error,
            %{"code" => "rate_limited", "message" => "Too many attempts – try again shortly."}},
           socket}
        end

      is_nil(guest_id) ->
        {:reply, {:error, %{"code" => "not_guest", "message" => "You already have an identity."}},
         socket}

      # Claim codes are short and guessable by brute force, and claiming one
      # hands over that participant's name, role and scoped data. The JOIN path
      # already throttles this ({10,60},{60,3600}); an open socket calling the
      # handler directly bypassed it entirely. Same budget, keyed per build.
      not AutogenesisWeb.BuildChannel.Access.claim_attempt_allowed?(build_id) ->
        {:reply,
         {:error,
          %{"code" => "rate_limited", "message" => "Too many attempts – try again shortly."}},
         socket}

      true ->
        build = Sandbox.get_build!(build_id)

        case Autogenesis.Participants.get_by_claim_code(build_id, normalized) do
          %{token: old_token} ->
            case Autogenesis.Participants.claim(build_id, normalized, guest_id) do
              {:ok, p} ->
                # Role, RSVP and the joined news follow the person – the same
                # step the emailed link runs (Access.reclaim_guest/3).
                AutogenesisWeb.BuildChannel.Access.reclaim_guest(build_id, old_token, guest_id)
                # A fresh "I'm Ana" code, typed rather than tapped, is spent too.
                Autogenesis.Participants.clear_reclaim(build_id, normalized)

                socket =
                  socket
                  |> assign(:caller_name, p.name)
                  |> assign(:caller_email, p.email || "")
                  |> assign(:caller_signature_font, nil)
                  |> assign(:scope_viewer, AutogenesisWeb.BuildChannel.Writes.scope_viewer(guest_id, build))

                {:reply,
                 {:ok,
                  %{
                    "caller_name" => p.name,
                    "caller_email" => p.email || "",
                    "caller_signature_font" => nil,
                    "role" => AutogenesisWeb.BuildChannel.Writes.role_name(guest_id, build),
                    "roles" => AutogenesisWeb.BuildChannel.Writes.role_ids(guest_id, build)
                  }}, socket}

              {:error, :removed} ->
                AutogenesisWeb.BuildChannel.Members.refuse(socket)

              {:error, _} ->
                {:reply, {:error, %{"code" => "claim_failed", "message" => "Could not claim."}},
                 socket}
            end

          _ ->
            {:reply, {:error, %{"code" => "not_found", "message" => "That code didn't match."}},
             socket}
        end
    end
  end

  # UX-AUDIT-3 H1 – "I'M ANA". The invitation this link carries is held by
  # another device, and the person here says it is theirs. A fresh code goes to
  # the address it was sent to (the one proof a forwarded link cannot carry),
  # replacing the old one, so every forwarded copy stops working. The reply
  # names only the masked address. Throttled per invitation as well as per
  # event: this sends an email, and a stranger must not be able to fill Ana's
  # inbox by tapping.
  def handle_in("request_rejoin_code", %{"code" => code}, socket) when is_binary(code) do
    build_id = socket.assigns.build_id

    cond do
      not is_binary(socket.assigns[:guest_id]) ->
        {:reply, {:error, %{"code" => "not_guest", "message" => "You already have an identity."}}, socket}

      not AutogenesisWeb.BuildChannel.Access.claim_attempt_allowed?(build_id) or
          not Autogenesis.SpamGuard.allow?({:rejoin_code, build_id, String.upcase(String.trim(code))}, [{1, 120}, {4, 86_400}]) ->
        {:reply, {:error, %{"code" => "rate_limited", "message" => "A code is already on its way – check your inbox."}}, socket}

      true ->
        case Autogenesis.Participants.start_reclaim(build_id, code) do
          {:ok, p} ->
            build = Sandbox.get_build!(build_id)
            Autogenesis.GuestConfirm.send(build, p.token, "link")
            Autogenesis.Funnel.track("invite_reclaim_requested", %{build_id: build_id})

            {:reply, {:ok, %{"email_hint" => AutogenesisWeb.BuildChannel.Access.mask_email(p.email)}}, socket}

          {:error, :no_email} ->
            {:reply,
             {:error,
              %{"code" => "no_email", "message" => "This invitation has no email to send a code to – ask the host to invite you again."}},
             socket}

          _ ->
            {:reply, {:error, %{"code" => "not_found", "message" => "That invitation isn't here any more."}}, socket}
        end
    end
  end

  # UX-AUDIT-7 M2 – "THAT'S ME, ON MY OTHER DEVICE". The same act as
  # "request_rejoin_code" above, reached by ADDRESS rather than by code,
  # because a guest whose browser forgot them has no code to present: it is in
  # an email they may not have to hand, and the thing they reach for is the
  # link that was shared with everyone.
  #
  # The address is not proof and is never treated as any – it only decides
  # where the email goes. Typing a stranger's address gets you nothing except
  # an email they will read, which is why this can sit on a public link.
  # Throttled per address as well as per event, for exactly that reason.
  def handle_in("request_rejoin_by_email", %{"email" => email}, socket) when is_binary(email) do
    build_id = socket.assigns.build_id
    normalized = email |> String.trim() |> String.downcase()

    cond do
      not is_binary(socket.assigns[:guest_id]) ->
        {:reply, {:error, %{"code" => "not_guest", "message" => "You already have an identity."}}, socket}

      not AutogenesisWeb.BuildChannel.Access.claim_attempt_allowed?(build_id) or
          not Autogenesis.SpamGuard.allow?({:rejoin_email, build_id, normalized}, [{1, 120}, {4, 86_400}]) ->
        {:reply, {:error, %{"code" => "rate_limited", "message" => "A link is already on its way – check your inbox."}}, socket}

      true ->
        case Autogenesis.Participants.start_reclaim_by_email(build_id, normalized) do
          {:ok, p} ->
            build = Sandbox.get_build!(build_id)
            Autogenesis.GuestConfirm.send(build, p.token, "link")
            Autogenesis.Funnel.track("guest_rejoin_requested", %{build_id: build_id, props: %{"door" => "email"}})

            {:reply, {:ok, %{"email_hint" => AutogenesisWeb.BuildChannel.Access.mask_email(p.email)}}, socket}

          {:error, :has_account} ->
            {:reply,
             {:error, %{"code" => "has_account", "message" => "That address has a Mimi account – sign in and you'll find this event waiting."}},
             socket}

          _ ->
            # DELIBERATELY THE SAME ANSWER a real address gets. Saying "nobody
            # here uses that address" turns a public link into a way to test
            # whether somebody is on an event.
            {:reply, {:ok, %{"email_hint" => AutogenesisWeb.BuildChannel.Access.mask_email(normalized)}}, socket}
        end
    end
  end

  # THE CO-HOST'S SIGN-IN, WITHOUT TYPING THE ADDRESS (walk, Journey 14).
  # Theo opened the co-host invitation, tapped Sign in, and had to type the
  # address Mimi had just emailed him. The address stays off the device – a
  # forwarded link must not learn it (`Access.invite_reply/1` masks it) – so
  # the server sends the sign-in code to it and the app opens at the code.
  # Only for the invitation this device holds, and only a co-host ask; the
  # same limits as any sign-in email.
  def handle_in("cohost_sign_in", _params, socket) do
    build_id = socket.assigns.build_id

    with token when is_binary(token) <- socket.assigns[:guest_id],
         %{email: email} = p when is_binary(email) and email != "" <- Autogenesis.Participants.get(build_id, token),
         email = email |> String.trim() |> String.downcase(),
         true <- Autogenesis.Participants.cohost_intent?(build_id, email),
         true <- Autogenesis.SpamGuard.allow?({:magic_link_email, email}, [{3, 300}, {10, 3600}]),
         {:ok, user} <-
           (case Accounts.get_user_by_email(email) do
              nil -> Accounts.register_user(%{"email" => email})
              existing -> {:ok, existing}
            end),
         {:ok, attempt} <- Accounts.start_login_attempt(user, &AutogenesisWeb.AuthController.verify_url/1, %{}) do
      Autogenesis.Funnel.track("cohost_sign_in_sent", %{build_id: build_id, user_id: user.id})
      {:reply, {:ok, %{"attempt_id" => attempt.id, "email_hint" => AutogenesisWeb.BuildChannel.Access.mask_email(p.email)}}, socket}
    else
      _ -> {:reply, {:error, %{"code" => "unavailable", "message" => "Sign in with the address the invitation came to."}}, socket}
    end
  end

  # UX-AUDIT-3 H1 – "NOT ANA?". This device just opened an invitation that was
  # forwarded to it. It hands the invitation back (pending again, the invitee's
  # own email still works) and stays here as a guest of its own.
  def handle_in("release_invite", _params, socket) do
    build_id = socket.assigns.build_id
    guest_id = socket.assigns[:guest_id]

    case is_binary(guest_id) && Autogenesis.Participants.release_invite(build_id, guest_id) do
      {:ok, _pending} ->
        build = Sandbox.get_build!(build_id)
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:rsvp_changed, build_id})
        Autogenesis.Funnel.track("invite_released", %{build_id: build_id})

        socket =
          socket
          |> assign(:caller_name, "Guest")
          |> assign(:caller_email, "")
          |> assign(:scope_viewer, AutogenesisWeb.BuildChannel.Writes.scope_viewer(guest_id, build))

        {:reply,
         {:ok,
          %{
            "caller_name" => "Guest",
            "caller_email" => "",
            "role" => AutogenesisWeb.BuildChannel.Writes.role_name(guest_id, build),
            "roles" => AutogenesisWeb.BuildChannel.Writes.role_ids(guest_id, build),
            "rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, guest_id)
          }}, socket}

      _ ->
        {:reply, {:error, %{"code" => "not_found", "message" => "There's no invitation to hand back."}}, socket}
    end
  end

  # PUBLIC-PAGE-PLAN: the code that puts THIS event on a website – a club's
  # own site wants that club and nothing else. Any host (co-hosts run the
  # event). Works on any anyone-with-the-link event; "everyone" is only what
  # the host's public page and all-events embed read. `public` false tells
  # the sheet the embed would say "This event isn't public" until it is.
  def handle_in("event_embed", _params, socket) do
    build = Sandbox.get_build(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if build && AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      {:reply,
       {:ok,
        %{
          "embed_code" => Autogenesis.PublicPage.embed_code(:one, build),
          "embed_preview" => Autogenesis.PublicPage.embed_one_src(build),
          "public" => build.visibility == "link"
        }}, socket}
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can do that."}}, socket}
    end
  end

  # THE SWITCH (Sep 27 2026): is the OWNER's public page on? The event's
  # "Where it's shown" offers "Everyone – on my public page" only while it is
  # – the page is the owner's, so a co-host is answered about theirs. Asked
  # when the settings open rather than carried on every event payload, which
  # goes to guests too.
  def handle_in("public_page_on", _params, socket) do
    build = Sandbox.get_build(socket.assigns.build_id)

    if build && AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      # TEAMS-PLAN §2: a team event is on the TEAM's page, which any of its
      # organizers may switch on.
      host = Autogenesis.Teams.host_id(build)

      page_owner? =
        if is_integer(build.team_id),
          do: Autogenesis.Teams.organizer?(build.team_id, socket.assigns[:user_id]),
          else: build.owner_id == socket.assigns[:user_id]

      {:reply, {:ok, %{"on" => Autogenesis.PublicPages.on?(host), "owner" => page_owner?}}, socket}
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can do that."}}, socket}
    end
  end

  # PUBLIC-PAGE-PLAN part 2: Ask Mimi's [[page:]] card taps this – the same
  # write Profile settings makes (`PublicPages.update/3`). The page is the
  # owner's account, so only the owner; a co-host never gets the card.
  def handle_in("set_public_page", params, socket) when is_map(params) do
    build = Sandbox.get_build(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if build && build.owner_id == user_id do
      case Autogenesis.PublicPages.update(user_id, Map.drop(params, ["door"]), "ask_mimi") do
        {:ok, _settings, _what} -> {:reply, {:ok, %{"ok" => true}}, socket}
        {:error, words} -> {:reply, {:error, %{"message" => words}}, socket}
      end
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "Only the owner can change their page."}}, socket}
    end
  end

  # BRAND (owner, Sep 22 2026): Ask Mimi's [[brand:]] card taps this – the
  # owner's account, like the page above. The patch is checked again here (a
  # logo must be the owner's own upload), merged into the brand
  # (`Brand.merge/2`) and saved through the same changeset Profile settings
  # writes. The first colours a brand gets start new events in them, as they
  # do from the Brand card.
  def handle_in("set_brand", params, socket) when is_map(params) do
    build = Sandbox.get_build(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    reply =
      with %{} <- build,
           true <- build.owner_id == user_id,
           %Autogenesis.Accounts.User{} = user <- Autogenesis.Accounts.get_user(user_id) do
        now = Autogenesis.Brand.get(user)
        colors = params["colors"]
        logo = params["logo"]

        cond do
          is_binary(logo) and logo != "" and not Autogenesis.Brand.own_upload?(logo, user_id) ->
            {:reply, {:error, %{"message" => "That picture can't be your logo – attach it again."}}, socket}

          true ->
            patch =
              %{}
              |> then(&if(is_list(colors) and colors != [], do: Map.put(&1, "colors", colors), else: &1))
              |> then(&if(is_list(colors) and colors != [] and is_nil(now["colors"]), do: Map.put(&1, "new_events", true), else: &1))
              |> then(&if(is_binary(logo) and logo != "", do: Map.put(&1, "logo", logo), else: &1))

            case Autogenesis.Brand.merge(user, patch) do
              {:ok, updated} ->
                if Map.has_key?(patch, "colors") do
                  Autogenesis.Funnel.track("brand_colors_saved", %{
                    user_id: user_id,
                    build_id: build.id,
                    props: %{"source" => "ask_mimi", "door" => "ask_mimi", "count" => length(colors)}
                  })
                end

                if Map.has_key?(patch, "logo") do
                  Autogenesis.Funnel.track("brand_logo_saved", %{
                    user_id: user_id,
                    build_id: build.id,
                    props: %{"slot" => "light", "door" => "ask_mimi", "moved" => false}
                  })
                end

                {:reply, {:ok, %{"brand" => Autogenesis.Brand.get(updated)}}, socket}

              {:error, _} ->
                {:reply, {:error, %{"message" => "Couldn't save that to your brand."}}, socket}
            end
        end
      else
        _ -> {:reply, {:error, %{"code" => "forbidden", "message" => "Only the owner can change their brand."}}, socket}
      end

    Autogenesis.HostCard.track_reply(reply, %{id: socket.assigns.build_id}, user_id, "brand", ["brand"], params)
  end

  # TEAMS-PLAN §2 – HOSTED BY: the event's owner puts it on a team they
  # organize for (its organizers become its co-hosts, it wears the team's name
  # to guests, its address moves under the team's handle and the old one keeps
  # opening it), or takes it back as their own (`team_id` null). Every open
  # page repaints with the new host.
  def handle_in("set_event_team", %{"team_id" => team_id}, socket) when is_integer(team_id) or is_nil(team_id) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case Autogenesis.Teams.set_event_team(build, socket.assigns[:user_id], team_id) do
      {:ok, fresh} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(fresh.id, {:visibility_changed, fresh})

        {:reply,
         {:ok,
          %{
            "team" => AutogenesisWeb.BuildChannel.Access.team_card(fresh, AutogenesisWeb.BuildChannel.Access.load_host(fresh, nil)),
            "public_url" => AutogenesisWeb.BuildChannel.Access.public_url_for(fresh)
          }}, socket}

      {:error, words} ->
        {:reply, {:error, %{"code" => "forbidden", "message" => words}}, socket}
    end
  end

  # WALKS-37-40-PLAN §5 – "IT'S A SURPRISE FOR…": any host sets who it is a
  # surprise for (a name, optionally their email) or takes it off (an empty
  # name). Written at once, like Who can get in: it is a guard, and the line
  # it puts above the page is the platform's, not the page's. Every open page
  # repaints. The reply says when that address is already on the event, so
  # the host can take them off in People – nothing is removed for them.
  def handle_in("set_surprise", params, socket) when is_map(params) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    name = params["name"] |> to_string() |> String.trim()

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can change this."}}, socket}

      name == "" ->
        Autogenesis.Surprise.clear(build)
        Autogenesis.Funnel.track("surprise_set", %{user_id: user_id, build_id: build.id, props: %{"action" => "cleared"}})
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:visibility_changed, build})
        {:reply, {:ok, %{"surprise" => nil, "already_on" => false}}, socket}

      true ->
        case Autogenesis.Surprise.put(build, name, params["email"]) do
          {:ok, row} ->
            Autogenesis.Funnel.track("surprise_set", %{
              user_id: user_id,
              build_id: build.id,
              props: %{"action" => "set", "email" => is_binary(row["email"])}
            })

            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:visibility_changed, build})
            on? = is_binary(row["email"]) and Autogenesis.Surprise.already_on?(build, row["email"])
            {:reply, {:ok, %{"surprise" => row, "already_on" => on?}}, socket}

          {:error, message} ->
            {:reply, {:error, %{"code" => "invalid", "message" => message}}, socket}
        end
    end
  end

  # The surprise as the hosts see it – with the address, which never leaves
  # the server for anybody else (`ChannelSerializers.build_detail/1` carries
  # the name alone).
  def handle_in("get_surprise", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build),
      do: {:reply, {:ok, %{"surprise" => Autogenesis.Surprise.get(build.id)}}, socket},
      else: {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can see this."}}, socket}
  end

  # Owner claims, changes or ("" ) removes the event's CUSTOM ADDRESS
  # (<slug>.mimi.example) – an option on any rung (ADDRESS-PLAN).
  # Uniqueness/format/reserved are enforced in the changeset; a taken/invalid
  # slug comes back as a friendly error. Every open socket gets the new
  # address, because it is the one Share now sends.
  def handle_in("set_slug", %{"slug" => slug} = params, socket) when is_binary(slug) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    before = Sandbox.get_build(build_id)
    had = before && is_binary(before.slug) && before.slug != ""

    # An Ask Mimi custom-address card taps this same handler.
    reply =
    case Autogenesis.Sandbox.set_slug(build_id, slug, user_id) do
      {:ok, build} ->
        has = is_binary(build.slug) and build.slug != ""

        Autogenesis.Funnel.track("custom_address_set", %{
          user_id: user_id,
          build_id: build_id,
          props: %{
            "action" =>
              cond do
                has and had -> "changed"
                has -> "claimed"
                true -> "removed"
              end,
            "visibility" => build.visibility
          }
        })

        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:visibility_changed, build})

        {:reply,
         {:ok,
          %{
            "slug" => build.slug,
            "url" => if(has, do: AutogenesisWeb.BuildChannel.Access.slug_url(build.slug), else: ""),
            "public_url" => AutogenesisWeb.BuildChannel.Access.public_url_for(build)
          }}, socket}

      {:error, message} ->
        Autogenesis.Funnel.track("custom_address_set", %{
          user_id: user_id,
          build_id: build_id,
          props: %{"action" => "refused", "reason" => to_string(message) |> String.slice(0, 60)}
        })

        {:reply, {:error, %{"code" => "invalid", "message" => message}}, socket}
    end

    Autogenesis.HostCard.track_reply(reply, before || %{id: build_id}, user_id, "custom_address", ["slug"], params)
  end

  # GAP-PLAN D1 — client funnel events over the BUILD channel, for guests
  # (who have no user channel to batch through). Whitelisted to the guest
  # vocabulary (Funnel.guest_events/0) so an anonymous socket can't forge
  # auth-funnel rows; identity is the socket's guest/user id for the rate
  # limit only — never stored. Members may use it too (the guest screen is
  # the only caller today).
  @track_events_max_batch 25
  @track_events_str_keys ~w(install_id client_session_id platform app_version os_version device_model dist_channel)

  def handle_in("track_events", %{"events" => events}, socket) when is_list(events) do
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id] || "anon"

    if Autogenesis.SpamGuard.allow?({:track_events, identity}, [{30, 60}]) do
      # A host also reports what the desk showed them (Funnel.host_events/0);
      # asked of the build once per batch, never per event.
      allowed =
        if is_integer(socket.assigns[:user_id]) and
             AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], Sandbox.get_build!(socket.assigns.build_id)),
           do: Autogenesis.Funnel.guest_events() ++ Autogenesis.Funnel.host_events(),
           else: Autogenesis.Funnel.guest_events()

      events
      |> Enum.take(@track_events_max_batch)
      |> Enum.each(fn
        %{"event" => event} = e when is_binary(event) ->
          if event in allowed do
            base = %{build_id: socket.assigns.build_id, props: Map.get(e, "props")}

            base =
              case socket.assigns[:user_id] do
                uid when is_integer(uid) -> Map.put(base, :user_id, uid)
                _ -> base
              end

            attrs =
              Enum.reduce(@track_events_str_keys, base, fn k, acc ->
                case Map.get(e, k) do
                  v when is_binary(v) and v != "" -> Map.put(acc, String.to_atom(k), v)
                  _ -> acc
                end
              end)

            Autogenesis.Funnel.track(event, attrs)
          end

        _ ->
          :ok
      end)
    end

    {:reply, :ok, socket}
  end

  def handle_in("track_events", _params, socket), do: {:reply, :ok, socket}

  # GAP-PLAN C2 — the owner's client reports a first-paint capture of a
  # sampled fresh build (see Autogenesis.GenerationFloor). Owner-only; the
  # URL must come from the platform's own upload host (the same presign flow
  # prompt attachments use), never an arbitrary link.
  def handle_in("floor_capture", %{"image_url" => url} = params, socket) when is_binary(url) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.owner?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{"code" => "forbidden"}}, socket}

      not Autogenesis.Uploads.our_url?(url) ->
        {:reply, {:error, %{"code" => "invalid"}}, socket}

      true ->
        case params do
          %{"revision" => revision} ->
            case Autogenesis.GenerationFloor.record_capture(build.id, socket.assigns.user_id, revision, url) do
              {:ok, :ok} -> {:reply, :ok, socket}
              {:error, reason} -> {:reply, {:error, %{"code" => to_string(reason)}}, socket}
            end

          _ ->
            Autogenesis.GenerationFloor.record_capture(build.id, url)
            {:reply, :ok, socket}
        end
    end
  end

  # GAP-PLAN A4 — owner-authored invite text. The share sheet sends this
  # line with the link instead of a URL dump; empty clears the override so
  # the per-lifecycle platform default (ShareCopy.invite_text) returns.
  # Owner-only: the words go out under the host's name.
  def handle_in("set_share_text", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    text = params["text"] |> to_string() |> String.trim() |> String.slice(0, 280)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{"code" => "forbidden"}}, socket}

      text == "" ->
        Autogenesis.Sandbox.Store.delete(build.id, "share_text")

        {:reply, {:ok, %{"share_text" => S.share_text(build), "share_text_custom" => false}},
         socket}

      true ->
        Autogenesis.Sandbox.Store.put_quiet(build.id, "share_text", %{"text" => text})
        {:reply, {:ok, %{"share_text" => text, "share_text_custom" => true}}, socket}
    end
  end

  # =====================================================================
  # CLIENT → SERVER
  # =====================================================================

  # Re-upload / append a CSV into one of this build's collections — the
  # follow-up to a prompt-time dataset upload ("add this month's rows").
  # Owner-only: data changes affect every viewer. The URL goes through the
  # same SSRF/size/magic-byte validation as prompt attachments.
  def handle_in("ingest_csv", %{"url" => url, "collection" => collection} = params, socket)
      when is_binary(url) and is_binary(collection) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)

    safe_collection =
      collection |> String.downcase() |> String.replace(~r/[^a-z0-9_]/, "") |> String.slice(0, 40)

    cond do
      build.owner_id != user_id ->
        {:reply, {:error, %{"code" => "forbidden", "message" => "Only the owner can upload data"}}, socket}

      safe_collection == "" ->
        {:reply, {:error, %{"code" => "bad_request", "message" => "Invalid collection name"}}, socket}

      true ->
        with {:ok, %{bytes: bytes}} <- Autogenesis.Uploads.fetch_attachment(url, "csv"),
             {:ok, parsed} <- Autogenesis.CsvIngest.parse(bytes) do
          # Row-per-record storage (no array rewrites, no low cap).
          if params["mode"] == "replace" do
            Autogenesis.Collections.replace_all(build_id, safe_collection, parsed.rows)
          else
            Autogenesis.Collections.append_rows(build_id, safe_collection, parsed.rows)
          end

          items = Autogenesis.Collections.list(build_id, safe_collection)

          # Refresh the in-state copy so open clients re-render immediately —
          # through the per-build writer so a concurrent user action can't be
          # lost under this write.
          case Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
                 ns = Map.put(stored, safe_collection, items)
                 {ns, ns}
               end) do
            {:ok, new_state} ->
              AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

            {:error, _} ->
              :noop
          end

          {:reply,
           {:ok, %{"rows_added" => length(parsed.rows), "total_rows" => length(items)}}, socket}
        else
          {:error, msg} ->
            {:reply, {:error, %{"code" => "invalid", "message" => to_string(msg)}}, socket}
        end
    end
  end

  # INVITE-IMPORT §3: a guest list the host keeps somewhere else — the CSV a
  # real planner already has — turned into invitations.
  #
  # It rides the pipeline `ingest_csv` proved: the same presign, the same
  # private bucket, the same `fetch_attachment/2` re-validation of size, type
  # and origin. What is new is only where it TERMINATES — in Invites rather
  # than in a collection.
  def handle_in("invite_csv", %{"url" => url}, socket) when is_binary(url) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)

    cond do
      not Autogenesis.Invites.may_invite?(build, user_id) ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner or members can invite"}}, socket}

      # Tighter than a single invite, and counted in FILES – for guests who
      # may invite. A HOST is exempt, as they are from every other limit
      # (UX-AUDIT M7): the send rate and the daily ceiling in `Invites` are
      # what protect the mail, whoever pressed the button.
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) and
          not Autogenesis.SpamGuard.allow?({:invite_import, build_id, user_id}, [{3, 300}, {10, 3600}]) ->
        {:reply,
         {:error, %{code: "rate_limited", message: "Give the last list a minute to go out."}}, socket}

      true ->
        with {:ok, %{bytes: bytes}} <- Autogenesis.Uploads.fetch_attachment(url, "csv"),
             {:ok, parsed} <- Autogenesis.CsvIngest.contacts(bytes),
             {:ok, result} <- Autogenesis.Invites.send_many(build, user_id, parsed.contacts) do
          {:reply,
           {:ok,
            %{
              "sent" => result.sent,
              "skipped" => result.skipped,
              "invalid" => result.invalid + length(parsed.invalid),
              "over_cap" => result.over_cap,
              "cap" => Autogenesis.Invites.import_cap(),
              # UX-AUDIT M7: the rest go out in the background, and the host
              # watches them go (`invite_import` pushes).
              "queued" => result.queued,
              "already" => result.already,
              "not_ours" => Map.get(result, :not_ours, 0),
              "daily_limit" => result.daily_limit,
              "rate" => Autogenesis.Invites.send_rate(),
              "found" => length(parsed.contacts),
              # What could not be read, so the host can fix those by hand
              # rather than wondering which of their forty made it.
              "unreadable" => Enum.take(parsed.invalid, 5)
            }}, socket}
        else
          {:error, msg} ->
            {:reply, {:error, %{code: "invalid", message: to_string(msg)}}, socket}
        end
    end
  end

  def handle_in("invite_csv", _params, socket) do
    {:reply, {:error, %{code: "bad_request", message: "A file is required."}}, socket}
  end

  # UX-AUDIT M6: THE GUEST LIST, OUT. Any host (they run the door and talk to
  # the caterer); built by `Autogenesis.GuestList` from the platform's own
  # records. Two doors: People's "Download the list" and Ask Mimi's card.
  def handle_in("export_guest_list", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      {filename, csv} = Autogenesis.GuestList.csv(build, AutogenesisWeb.BuildChannel.Support.decode_ast(build))

      Autogenesis.Funnel.track("guest_list_exported", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"door" => to_string(params["door"] || "people")}
      })

      {:reply, {:ok, %{"filename" => filename, "content" => csv, "mime" => "text/csv"}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can download the guest list."}}, socket}
    end
  end

  # THE SAME IMPORT, FROM THE DEVICE'S OWN ADDRESS BOOK.
  #
  # A CSV is what a planner has; a phone's contacts are what everybody else
  # has. The only difference is where the rows come from, so this terminates
  # in exactly the same place — `Invites.send_many/3`, which owns the cap, the
  # de-duplication, the "already invited" skip and the tally.
  #
  # THE SAME SPAM BUDGET AS THE FILE DOOR, deliberately keyed on
  # `:invite_import` rather than a key of its own: one import is up to
  # `Invites.import_cap/0` pieces of mail whichever door it came through, and
  # a second key would be a way to spend the budget twice.
  #
  # ADDRESSES ONLY. The client sends the contacts that HAVE one and shows the
  # rest greyed out where it found them — there is no SMS anywhere in this
  # platform, so a number is not something the server can be handed and asked
  # to do anything with. When that changes this handler is not what changes.
  def handle_in("invite_contacts", %{"contacts" => contacts}, socket)
      when is_list(contacts) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)

    cond do
      not Autogenesis.Invites.may_invite?(build, user_id) ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner or members can invite"}}, socket}

      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) and
          not Autogenesis.SpamGuard.allow?({:invite_import, build_id, user_id}, [{3, 300}, {10, 3600}]) ->
        {:reply,
         {:error, %{code: "rate_limited", message: "Give the last list a minute to go out."}}, socket}

      true ->
        # BOUNDED BEFORE ANYTHING ELSE TOUCHES IT. `send_many/3` caps what it
        # SENDS; this caps what it READS, so a client cannot make the server
        # normalize ten thousand rows to have twenty go out.
        rows =
          contacts
          |> Enum.take(@contact_import_max)
          |> Enum.flat_map(&contact_row/1)

        case Autogenesis.Invites.send_many(build, user_id, rows) do
          {:ok, result} ->
            {:reply,
             {:ok,
              %{
                "sent" => result.sent,
                "skipped" => result.skipped,
                "invalid" => result.invalid,
                "over_cap" => result.over_cap,
                "cap" => Autogenesis.Invites.import_cap(),
                "queued" => result.queued,
                "already" => result.already,
                "not_ours" => Map.get(result, :not_ours, 0),
                "daily_limit" => result.daily_limit,
                "rate" => Autogenesis.Invites.send_rate(),
                "found" => length(rows)
              }}, socket}

          {:error, msg} ->
            {:reply, {:error, %{code: "invalid", message: to_string(msg)}}, socket}
        end
    end
  end

  def handle_in("invite_contacts", _params, socket) do
    {:reply, {:error, %{code: "bad_request", message: "A list of contacts is required."}}, socket}
  end

  # SEND-PLAN §1 — HOW THIS EVENT'S INVITATION GOES OUT.
  #
  # The host's own gate, and only theirs: what each guest ACCEPTS is read at
  # send time from their own preferences and always wins. Nothing here reports
  # a guest's choices, or who has the app, back to anybody.
  def handle_in("send_channels", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    {:reply,
     {:ok,
      %{
        "invite" => Autogenesis.SendChannels.invite_channels(build),
        "host_default" => Autogenesis.SendChannels.host_default(socket.assigns[:user_id]),
        "destinations" => Autogenesis.SendChannels.destinations()
      }}, socket}
  end

  # `invite` absent clears this event's own answer and lets the host's default
  # speak again; `[]` is LINK ONLY and is an answer, not an absence.
  def handle_in("set_send_channels", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      picked = if is_list(params["invite"]), do: params["invite"], else: nil
      Autogenesis.SendChannels.set_invite_channels(build, picked)

      # "…and do this on my events from now on" – the same tap, one flag, so a
      # host who always texts their run club says it once (UX-AUDIT-7 M3).
      if params["remember"] == true and is_integer(socket.assigns[:user_id]),
        do: Autogenesis.SendChannels.set_host_default(socket.assigns.user_id, picked)

      {:reply, {:ok, %{"invite" => Autogenesis.SendChannels.invite_channels(build)}}, socket}
    else
      {:reply, {:error, %{code: "not_host", message: "Only a host can change this."}}, socket}
    end
  end

  # SEND-PLAN §1 — THE ONE INVITE DOOR, ROUTED BY DESTINATION.
  #
  # `invite_contacts` (platform email) and `invite_by_text` (the host's own
  # device) were two doors the CLIENT chose between by looking at what it had
  # on each contact – an address meant email, a bare number meant a text, and
  # the host was never asked. This is the same two halves with the host's
  # choice in front of them.
  #
  # The routing, once the host has picked:
  #
  #   * email ON and an address  -> the platform sends it (tracked, free);
  #   * phone ON and a number    -> handed back for the host to text, UNLESS
  #     email already took them. Which is what makes "text them anyway" work:
  #     turn email off and somebody with both gets the text.
  #   * neither picked           -> nothing goes anywhere. Link only is an
  #     answer, and answering it with an error would be telling a host they
  #     may not do the thing they just chose.
  def handle_in("invite_send", %{"contacts" => contacts}, socket) when is_list(contacts) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    picked = Autogenesis.SendChannels.invite_channels(build)

    rows = Enum.take(contacts, @contact_import_max)

    mailed = if "email" in picked, do: Enum.flat_map(rows, &contact_row/1), else: []
    # `contact_row/1` trims but does not downcase, and the comparison below
    # does both – so the set is built the same way the lookup asks for it, or
    # "Sam@x.com" gets an email AND a text.
    taken = MapSet.new(mailed, &String.downcase(&1.email))

    texted =
      if "phone" in picked do
        Enum.flat_map(rows, fn c ->
          phone = c["phone"]
          email = c["email"]
          already = is_binary(email) and MapSet.member?(taken, String.downcase(String.trim(email)))

          if is_binary(phone) and phone != "" and not already,
            do: [%{phone: phone, name: c["name"]}],
            else: []
        end)
      else
        []
      end

    sent =
      case mailed do
        [] -> %{sent: 0, skipped: 0, invalid: 0, over_cap: 0, queued: 0, already: 0, daily_limit: false}
        _ -> case Autogenesis.Invites.send_many(build, user_id, mailed) do
               {:ok, result} -> result
               _ -> %{sent: 0, skipped: length(mailed), invalid: 0, over_cap: 0, queued: 0, already: 0, daily_limit: false}
             end
      end

    texts =
      case texted do
        [] -> []
        _ -> case Autogenesis.Invites.invite_by_text(build, user_id, texted) do
               {:ok, out} -> out
               _ -> []
             end
      end

    {:reply,
     {:ok,
      %{
        "channels" => picked,
        "sent" => sent.sent,
        "skipped" => sent.skipped,
        "invalid" => sent.invalid,
        "over_cap" => sent.over_cap,
        "queued" => sent.queued,
        "already" => sent.already,
        "not_ours" => Map.get(sent, :not_ours, 0),
        "daily_limit" => sent.daily_limit,
        "cap" => Autogenesis.Invites.import_cap(),
        "rate" => Autogenesis.Invites.send_rate(),
        # Handed back for the host to send from their own device. The client
        # says what that costs them – no delivery row, so nothing can report
        # who read it (SEND-PLAN §4).
        "texts" => texts,
        # SEND-PLAN §7: the ceiling is real and was invisible. A host who has
        # just been stopped by it should be told the number, not left with a
        # send that quietly did less than they asked.
        "left_today" => Autogenesis.Invites.daily_left(user_id)
      }}, socket}
  end

  def handle_in("invite_send", _params, socket) do
    {:reply, {:error, %{code: "bad_request", message: "A list of contacts is required."}}, socket}
  end

  # UX-AUDIT-2 M6: contacts with only a number. Nothing is sent from here –
  # the reply is each person's text with their own link, which the app opens
  # in the device's Messages for the host to send.
  def handle_in("invite_by_text", %{"contacts" => contacts}, socket) when is_list(contacts) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    rows =
      contacts
      |> Enum.take(@contact_import_max)
      |> Enum.flat_map(fn
        %{"phone" => p} = c when is_binary(p) -> [%{phone: p, name: c["name"]}]
        _ -> []
      end)

    case Autogenesis.Invites.invite_by_text(build, user_id, rows) do
      {:ok, texts} -> {:reply, {:ok, %{"texts" => texts}}, socket}
      {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
    end
  end

  # SEND-PLAN §4: the same hand-off, by email. Nothing is sent from here – the
  # reply is each person's subject and body with their own link, which the app
  # opens in whatever mail client the host already uses. Their own address is
  # on the From line, which is the point: it works with a custom domain, needs
  # no mailbox connection, and costs the platform no deliverability.
  def handle_in("invite_by_mail", %{"contacts" => contacts}, socket) when is_list(contacts) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    rows =
      contacts
      |> Enum.take(@contact_import_max)
      |> Enum.flat_map(fn
        %{"email" => e} = c when is_binary(e) -> [%{email: e, name: c["name"]}]
        _ -> []
      end)

    case Autogenesis.Invites.invite_by_mail(build, user_id, rows) do
      {:ok, mails} -> {:reply, {:ok, %{"mails" => mails}}, socket}
      {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
    end
  end

  def handle_in("invite_by_mail", _params, socket) do
    {:reply, {:error, %{code: "bad_request", message: "A list of contacts is required."}}, socket}
  end

  # UX-AUDIT-6 H1 – a host's people across their events
  # (AutogenesisWeb.BuildChannel.Audience): Invite's "People from your events"
  # and "People who follow you" for the owner; "Hear about <host>'s next
  # events" for anybody on the event with an address.
  def handle_in("past_guests", _params, socket) do
    case AutogenesisWeb.BuildChannel.Audience.sources(socket) do
      {:ok, body} -> {:reply, {:ok, body}, socket}
      {:error, err} -> {:reply, {:error, err}, socket}
    end
  end

  def handle_in("invite_past_guests", %{"emails" => emails}, socket) when is_list(emails) do
    case AutogenesisWeb.BuildChannel.Audience.invite_past(socket, emails) do
      {:ok, body} -> {:reply, {:ok, body}, socket}
      {:error, err} -> {:reply, {:error, err}, socket}
    end
  end

  def handle_in("invite_followers", _params, socket) do
    case AutogenesisWeb.BuildChannel.Audience.invite_followers(socket) do
      {:ok, body} -> {:reply, {:ok, body}, socket}
      {:error, err} -> {:reply, {:error, err}, socket}
    end
  end

  def handle_in("host_follow", _params, socket) do
    {:reply, {:ok, AutogenesisWeb.BuildChannel.Audience.follow_state(socket)}, socket}
  end

  def handle_in("set_host_follow", %{"on" => on} = params, socket) when is_boolean(on) do
    case AutogenesisWeb.BuildChannel.Audience.set_follow(socket, on, params["door"]) do
      {:ok, body} -> {:reply, {:ok, body}, socket}
      {:error, err} -> {:reply, {:error, err}, socket}
    end
  end
  def handle_in("ingest_csv", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "url and collection required"}}, socket}
  end

  @impl true
  def handle_in("dispatch_action", %{"action_id" => action_id} = params, socket) do
    build_id = socket.assigns.build_id
    # nil for guests (public-link visitors); they're never the owner.
    user_id = socket.assigns[:user_id]
    # Unified caller id: account id OR participant/guest token. Role checks,
    # scoping, and $context all key off this so a named participant is a
    # first-class actor.
    member_id = user_id || socket.assigns[:guest_id]
    local_state = Map.get(params, "local_state", %{})
    dispatch_id = params["dispatch_id"]

    # IDEMPOTENCY: a retry carrying the same client-minted dispatch_id (a dropped
    # ack or a re-sent buffered push) must NOT re-execute — hand back the caller's
    # current projected state so a double-tap / socket-drop can't create a
    # duplicate booking/order. The id is marked seen only AFTER a successful run.
    if is_binary(dispatch_id) and
         Autogenesis.SpamGuard.dedup_seen?({build_id, member_id, dispatch_id}) do
      AutogenesisWeb.BuildChannel.Components.reply_current_state(socket, build_id)
    else
      with build <- Sandbox.get_build!(build_id),
           # A delegated interaction addresses the published control it inspected.
           # Check the revision of THIS read before resolving its action.
           :ok <- Autogenesis.AgentEvents.check_dispatch_revision(socket, build),
           # CALLED OFF (UX-AUDIT-9 H2) — first, before any work is done on an
           # event that is not happening, and before the tier/role gates so the
           # guest gets the true reason rather than a generic refusal.
           :ok <- AutogenesisWeb.BuildChannel.Writes.authorize_called_off(build, member_id),
           # Localize like the join path does: the persisted AST deliberately
           # carries NO device coordinates (only follow_device markers), so a
           # DISPATCHED action containing a follow_device weather/air fetch (a
           # "refresh my weather" button) must get the same per-session coord
           # injection on_mount gets — otherwise it fetches coordless and
           # serves the placeholder forever. GATED: localization costs a
           # (cached) reverse-geocode lookup, so it only runs when this
           # dispatch can actually reach a location/locale-dependent fetch.
           # AUDIENCE SURFACE: resolve actions/triggers/derived against the
           # DISPATCHING viewer's surface (the owner may address the surface
           # of the editor tab they're on via the "audience" param).
           ast <-
             AutogenesisWeb.BuildChannel.Support.decode_ast(build)
             |> AutogenesisWeb.BuildChannel.Writes.dispatch_surface(params, build, socket)
             |> AutogenesisWeb.BuildChannel.Support.maybe_localize_for_dispatch(action_id, socket),
           action when is_map(action) <-
             AutogenesisWeb.BuildChannel.Support.resolve_dispatch_action(ast, action_id, build, socket, params),
           # TIER GATE (before role checks): previews never write; external-tier
           # viewers only run actions the owner whitelisted for "visitor".
           :ok <- AutogenesisWeb.BuildChannel.Writes.authorize_tier(socket, action, build),
           :ok <- AutogenesisWeb.BuildChannel.Access.draw_gate(socket, ast, action),
           action = AutogenesisWeb.BuildChannel.Writes.word_save_gate(ast, action_id, action),
           :ok <- AutogenesisWeb.BuildChannel.Writes.authorize_action(action, member_id, build, AutogenesisWeb.BuildChannel.Writes.acting_tier(socket, build)),
           :ok <- AutogenesisWeb.BuildChannel.Writes.bracket_gate(ast, action_id, params["payload"], member_id, build),
         :ok <- AutogenesisWeb.BuildChannel.Writes.authorize_write_scope(action, params["payload"], socket, build, ast),
         # The host's own words, typed in edit mode, wait for Save (walk,
         # Journeys 12–13): staged into the draft like every other edit.
         :live <- AutogenesisWeb.BuildChannel.Writes.stage_host_words(socket, build, ast, action_id, action, params["payload"]),
         :ok <- AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :dispatch),
         :ok <- AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket, build_id, member_id, action_id, action, params) do
      action_with_payload =
        action
        |> Autogenesis.AgentEvents.DeclaredControls.stamp(socket.assigns[:agent_record_request])
        |> Map.put("payload", params["payload"])

      # Execution context. Includes build_id so subscribe_notification can
      # identify which build a created rule belongs to, alongside the
      # existing caller_id and local_state.
      context = %{
        "caller_id" => member_id,
        "caller_name" => socket.assigns[:caller_name],
        "caller_avatar" => socket.assigns[:caller_avatar],
        "caller_email" => socket.assigns[:caller_email] || "",
        # WALKS-37-40-PLAN §2: how many their going answer brings – a seat
        # for each head, read here and never sent by the device.
        "caller_party" => Autogenesis.Rsvps.party_of(build_id, member_id),
        "is_member" => AutogenesisWeb.BuildChannel.Writes.app_member?(build_id, member_id),
        "caller_signature_font" => socket.assigns[:caller_signature_font],
        "build_id" => build_id,
        "is_owner" => AutogenesisWeb.BuildChannel.Writes.owner?(member_id, build),
        # The role is who they are NOW (Writes.acting_tier/2); viewer_tier stays
        # the surface the join chose, which is what the page is showing.
        "role" => AutogenesisWeb.BuildChannel.Access.tier_role_name(AutogenesisWeb.BuildChannel.Writes.acting_tier(socket, build), member_id, build),
        "roles" => AutogenesisWeb.BuildChannel.Access.tier_roles(AutogenesisWeb.BuildChannel.Writes.acting_tier(socket, build), member_id, build),
        # Audience tier for tier-aware conditionals ($context.viewer_tier).
        "viewer_tier" => socket.assigns[:viewer_tier] || "internal",
        # So a Share action (copy_to_clipboard "$context.public_url") resolves the
        # link server-side: the event's address (Autogenesis.Addresses).
        "public_url" => AutogenesisWeb.BuildChannel.Access.public_url_for(build),
        "local_state" => local_state,
        "ast" => ast,
        # The event's own facts, gated for this viewer — the same projection
        # on_mount gets (Builds.run_on_mount) and the same one the renderer
        # binds. A dispatched fetch ("refresh the forecast") must resolve
        # $context.event.lat exactly as the mount-time one does.
        "event" => Autogenesis.EventContext.for_build(build, member_id),
        # LIVE-DATA-PLAN §3: a past event's world reads keep what they settled
        # on. UX-AUDIT-9 H2: so does a called-off one.
        "data_frozen" => Autogenesis.DataWindow.stood_down?(build)
      }

      # PROFILE PRIMITIVES (Phase 3): owner-fill source + caller-stamp fields.
      context = Map.merge(context, AutogenesisWeb.BuildChannel.Access.social_context(socket))
      # CAPABILITY LAYER (Phase 6): capability + relationship booleans, so a
      # dispatched conditional/visible_when gates on the same $context.can_* the
      # join reply exposed.
      context = Map.merge(context, AutogenesisWeb.BuildChannel.Writes.capability_context(member_id, build))
      # CRUD-PLAN §4A: this dispatch came through an action opened to guests,
      # so the executor lets it change or remove only the caller's own rows
      # (ActionExecutor.own_guard/2). The hosting team is exempt there.
      context = Map.put(context, "guest_open", AutogenesisWeb.BuildChannel.Writes.guest_open_action?(action))

      # SERIALIZED through the per-build StateServer: the read-execute-write
      # runs in the build's single writer process, so concurrent users can't
      # lose each other's updates. Falls back to baked state inside the
      # updater when the store is empty (first ever dispatch).
      update_result =
        Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
          current_state =
            if map_size(stored) > 0 do
              stored
            else
              AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))
            end

          {ns, effects} =
            case socket.assigns[:agent_control_guard] do
              check when is_function(check, 1) ->
                if check.(current_state),
                  do: ActionExecutor.execute(action_with_payload, current_state, Map.put(context, "surface", AutogenesisWeb.BuildChannel.Writes.socket_surface(socket))),
                  else: {current_state, [{:toast, "This control is no longer available.", "error"}]}
              _ ->
                ActionExecutor.execute(action_with_payload, current_state, Map.put(context, "surface", AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)))
            end

          # $local writes from server-executed steps (e.g. inside sequences)
          # are per-client: strip from shared state, return to the actor only.
          {ns, local_updates} = ActionExecutor.split_local_writes(ns)

          # The executor now SEEDS the caller's local_state into the execute state
          # (so $local array/object mutations — carts, multi-select drafts — read
          # the current value), which makes split return the FULL $local. Send back
          # only the keys this action actually CHANGED, so the reply can't revert
          # the client's in-flight $local edits.
          local_updates =
            Map.reject(local_updates, fn {k, v} -> Map.get(local_state, k) == v end)

          Autogenesis.LlmResult.stage(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket),
            ns, effects, fn saved, signals -> {saved, local_updates, signals} end, socket.assigns[:last_llm_call] || 0)
        end)

      # Mark the intent CONSUMED whatever happened — this must not live in the
      # success branch alone.
      #
      # A dispatch_id is one TAP. The client reuses it only for a transport-level
      # retry (dropped ack, reconnect mid-flight); a user tapping again mints a
      # fresh one, so marking here never costs anybody a deliberate second try.
      #
      # Marking only on success left the id unclaimed on the failure path — and
      # failure is exactly when the action may ALREADY have written durable rows.
      # The collection_* clauses hit Postgres the moment they run, while app state
      # is persisted only after the updater returns, so an updater raise (or, with
      # no bug at all, a GenServer.call timeout, where the server runs to
      # completion and persists while the caller is told it failed) replied
      # "Action failed", left the id free, and the client's retry inserted a
      # SECOND row. The idempotency check a hundred lines up defended against
      # dropped acks and was inert against the one failure that actually
      # duplicates data.
      if is_binary(dispatch_id) do
        Autogenesis.SpamGuard.dedup_mark({build_id, member_id, dispatch_id})
      end

      case update_result do
        {:error, reason} ->
          {:reply, {:error, %{message: "Action failed: #{inspect(reason)}"}}, socket}

        {:ok, {new_state, local_updates, effects}} ->
          # MODERATION (Sep 18 2026): a picture a guest just put on the page
          # is held at the file until Mimi has looked — BEFORE the broadcast
          # below sends anybody a page that asks for it. A no-op unless she is
          # checking this event.
          socket =
            case Autogenesis.Screening.hold_new_uploads(build, user_id, [params["payload"], local_state]) do
              {:held, needles} -> assign(socket, :screen_held, needles)
              _ -> socket
            end

          # Log the event for the user_activity topic. EVENTS PIVOT: named
          # guests (participants) are actors too — "tell me when Sam RSVPs"
          # has to work on the link rung, which is every event's default.
          # A guest who hasn't given a name yet is not recorded.
          cond do
            is_integer(user_id) ->
              Sandbox.log_dispatch_event(build.id, user_id, action_id, params["payload"])

            is_binary(socket.assigns[:guest_id]) and is_binary(socket.assigns[:caller_name]) ->
              Sandbox.log_dispatch_event(
                build.id,
                {:guest, socket.assigns[:guest_id], socket.assigns[:caller_name]},
                action_id,
                params["payload"]
              )

            true ->
              :ok
          end

          # Broadcast to OTHER clients on this build — they get the reply via
          # PubSub, this client gets it via the {:reply, ...} below.
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

          # Broadcast to the user_activity PushServer (if running). This is the
          # push trigger that gives shared apps sub-100ms activity notifications.
          # Skipped for solo builds — no activity feed semantics without other
          # members. (:shared_build = link/public, or private with allowlist.)
          if socket.assigns[:shared_build] do
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              Autogenesis.Providers.UserActivity.pubsub_topic_for(build.id),
              {:topic_data_changed, %{action_id: action_id, user_id: user_id}}
            )
          end

          # UNDO stash: collection deletes carry their dropped rows as a
          # server-side effect (never sent over the wire). Hold them on this
          # channel process so undo_last_delete can restore them, and flag
          # the reply so the client offers an Undo snackbar.
          {deleted_effects, effects} =
            Enum.split_with(effects, &match?({:deleted_records, _, _}, &1))

          # CAPABILITY LAYER (Phase 5): resolve mediated capability effects
          # (pay/contact/…) HERE, where the socket's viewer context authorizes:
          # read the member's handle (shared-build membership = consent), build
          # the client target. Raw handles never entered the AST/state; they
          # reach the actor only through this authorized effect. Others untouched.
          effects = AutogenesisWeb.BuildChannel.Access.resolve_capability_effects(effects, context)

          socket =
            if deleted_effects == [] do
              socket
            else
              assign(socket, :last_delete, %{
                items:
                  Enum.map(deleted_effects, fn {:deleted_records, coll, rows} ->
                    {coll, rows}
                  end),
                at: System.monotonic_time(:millisecond)
              })
            end

          socket = AutogenesisWeb.BuildChannel.Support.dispatch_effects(socket, effects)

          # Project the actor's own reply too — even the person who triggered the
          # action only sees the slice they're scoped to. (The broadcast above
          # carries full state; each recipient projects in handle_info.)
          {:reply,
           {:ok,
            %{
              state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket),
              local_updates: local_updates,
              effects: S.effects(effects),
              undoable: deleted_effects != []
            }}, socket}
      end
    else
      {:error, :stale_agent_interaction} ->
        {:reply, {:error, %{code: "interaction_changed", message: "The published control changed. Read its interactions again."}}, socket}

      {:error, :forbidden_owner} ->
        {:reply,
         {:error, %{code: "forbidden", message: "Only the owner can do that."}}, socket}

      {:error, :forbidden_host} ->
        {:reply,
         {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}

      {:error, :forbidden_role} ->
        {:reply,
         {:error, %{code: "forbidden", message: "You don't have permission to do that."}}, socket}

      {:error, :visitor_not_allowed} ->
        {:reply,
         {:error,
          %{code: "forbidden", message: "This action isn't available to visitors."}}, socket}

      # WHO RECORDS A WINNER (Autogenesis.BracketGate).
      {:error, {:bracket, mode}} ->
        message =
          if mode == "hosts",
            do: "The hosts record the winners.",
            else: "The two sides playing – or a host – record this one."

        {:reply, {:error, %{code: "forbidden", message: message}}, socket}

      # In the server's own words, because the page cannot be trusted to have
      # hidden the control — an older client, a stale tree, a crafted frame.
      {:error, :called_off} ->
        {:reply,
         {:error, %{code: "called_off", message: "This event was called off."}}, socket}

      # A guest gate (Access.draw_gate): already the reply, sign-in code and all.
      {:reply, _, _} = gated ->
        gated

      nil ->
        {:reply,
         {:error, %{code: "action_not_found", message: "Action #{action_id} is not defined"}},
         socket}

      {:error, msg} when is_binary(msg) ->
        # Spam guard on a public build.
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      _ ->
        {:reply, {:error, %{message: "Could not dispatch action"}}, socket}
      end
    end
  end

  def handle_in("dispatch_action", _params, socket) do
    {:reply, {:error, %{message: "Missing action_id"}}, socket}
  end

  # HOST collection edits (Tier 2.5): the renderer edits a collection-backed
  # list row directly (no declared action) — edit-mode List rows, and the
  # moderation on Guestbook / QABox. The HOSTING TEAM, not the owner alone
  # (CRUD-PLAN §4B): answering a question or removing a guestbook entry is
  # running the event, which is what a co-host is for. Runs
  # the matching collection mutation through the SAME executor + StateServer path
  # as a dispatch, so the auto-refresh keeps the list in sync.
  def handle_in("owner_collection_op", %{"op" => op, "collection" => collection} = params, socket)
      when is_binary(op) and is_binary(collection) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)
    action = AutogenesisWeb.BuildChannel.Writes.owner_collection_action(op, collection, params)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can edit this."}}, socket}

      action == nil ->
        {:reply, {:error, %{message: "Unsupported collection edit"}}, socket}

      true ->
        ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

        context = %{
          "caller_id" => user_id,
          "build_id" => build_id,
          "is_owner" => AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build),
          "is_host" => true,
          "role" => AutogenesisWeb.BuildChannel.Writes.role_name(user_id, build),
          "roles" => AutogenesisWeb.BuildChannel.Writes.role_ids(user_id, build),
          "ast" => ast,
          "local_state" => %{}
        }

        result =
          Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
            current =
              if map_size(stored) > 0,
                do: stored,
                else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

            {ns, effects} = ActionExecutor.execute(action, current, Map.put(context, "surface", AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)))
            {ns, {ns, effects}}
          end)

        case result do
          {:ok, {new_state, effects}} ->
            # UNDO stash: a row delete carries its dropped rows server-side
            # (see dispatch_action's twin block).
            deleted =
              for {:deleted_records, coll, rows} <- effects, do: {coll, rows}

            socket =
              if deleted == [] do
                socket
              else
                assign(socket, :last_delete, %{
                  items: deleted,
                  at: System.monotonic_time(:millisecond)
                })
              end

            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

            # Answering a Q&A question from the box itself tells the asker,
            # as the desk's answer does.
            if op == "update" and is_map(params["patch"]) and is_binary(params["patch"]["answer"]) and
                 collection in Autogenesis.Questions.collections(ast) do
              Autogenesis.Questions.tell_asker(build, new_state, collection, params["id"])
            end

            {:reply,
             {:ok,
              %{state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket), undoable: deleted != []}},
             socket}

          {:error, reason} ->
            {:reply, {:error, %{message: "Collection edit failed: #{inspect(reason)}"}}, socket}
        end
    end
  end

  def handle_in("owner_collection_op", _params, socket) do
    {:reply, {:error, %{message: "Missing op or collection"}}, socket}
  end

  # ====================================================================
  # UNDO — restore the channel's last stashed delete.
  # ====================================================================
  # The dropped rows live in THIS socket's assigns, put there by the server
  # when it executed the delete — the client sends nothing but the intent,
  # so this cannot be used to insert arbitrary data. One level, short window:
  # this is an "oops" catcher, not a history system.
  @undo_window_ms 30_000

  def handle_in("undo_last_delete", _params, socket) do
    case socket.assigns[:last_delete] do
      %{items: items, at: at} when is_list(items) and items != [] ->
        socket = assign(socket, :last_delete, nil)

        if System.monotonic_time(:millisecond) - at <= @undo_window_ms do
          build_id = socket.assigns.build_id

          result =
            Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
              ns =
                Enum.reduce(items, stored, fn {coll, rows}, acc ->
                  ActionExecutor.restore_records(build_id, coll, rows, acc)
                end)

              {ns, ns}
            end)

          case result do
            {:ok, new_state} ->
              # A restored row brings its picture back: lift any removal mark
              # on the uploads it carries (Autogenesis.Uploads, REMOVAL) before
              # the reclaimer deletes the file out from under it.
              items
              |> Enum.flat_map(fn {_coll, rows} -> Autogenesis.Uploads.keys_in(rows) end)
              |> Autogenesis.Uploads.unmark_removed()

              AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

              {:reply, {:ok, %{state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket)}}, socket}

            {:error, reason} ->
              {:reply, {:error, %{message: "Couldn't undo: #{inspect(reason)}"}}, socket}
          end
        else
          {:reply, {:error, %{code: "expired", message: "Too late to undo that one."}}, socket}
        end

      _ ->
        {:reply, {:error, %{code: "nothing", message: "Nothing to undo."}}, socket}
    end
  end

  # ====================================================================
  # GUESTBOOK — the platform half of the one-node Guestbook component.
  # ====================================================================
  # Any joined member/participant may sign (that's the point of a guestbook);
  # identity is SERVER-stamped — created_by via the executor's auto-stamp,
  # display name from the socket — so an entry can't be forged or ghost-signed.
  # Text is trimmed and length-capped. Rendering, empty states, and the input
  # all live in the renderer's Guestbook node; the AST never wires this event.
  @guestbook_max_chars 500

  def handle_in("guestbook_sign", %{"collection" => collection, "text" => text}, socket)
      when is_binary(collection) and is_binary(text) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    text = String.trim(text)
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :guestbook)

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Sign in to sign the guestbook."}},
         socket}

      # A sticker is not words, and the wall already carries its own name
      # promise (GuestNames), so only a guestbook entry is gated – and it
      # takes an ACCOUNT (owner, Sep 25 2026): after-event words that stay on
      # the Memories page, like photos.
      String.trim(collection) not in AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(ast) and
          AutogenesisWeb.BuildChannel.Access.link_guest?(socket) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "guestbook", "account", "Sign in to sign the guestbook.")

      text == "" ->
        {:reply, {:error, %{message: "Write something first."}}, socket}

      not (is_binary(collection) and String.trim(collection) != "") ->
        {:reply, {:error, %{message: "Missing guestbook collection"}}, socket}

      # The named collection must be one an actual Guestbook node declares —
      # otherwise a hostile client could inject signed rows into ANY of the
      # app's collections through this open write path.
      String.trim(collection) not in AutogenesisWeb.BuildChannel.Writes.guestbook_collections(ast) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event has no guestbook with that name."}},
         socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        # A STICKER carries the promise it was left under (GuestNames): who
        # the wall said would see the name at the moment of placing. A later
        # change to the wall can make that stricter, never looser.
        sticker_level =
          if String.trim(collection) in AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(ast),
            do: Autogenesis.GuestNames.level_for(ast, String.trim(collection))

        value =
          %{
            "text" => String.slice(text, 0, @guestbook_max_chars),
            "name" => AutogenesisWeb.BuildChannel.Access.current_caller_name(socket)
          }
          |> then(&if(sticker_level, do: Map.put(&1, "identity", sticker_level), else: &1))

        if sticker_level do
          Autogenesis.Funnel.track("sticker_left", %{
            user_id: socket.assigns[:user_id],
            build_id: build_id,
            props: %{"identity" => sticker_level}
          })
        end

        action = %{
          "type" => "collection_insert",
          "collection" => String.trim(collection),
          "value_source" => value
        }

        context = %{
          "caller_id" => member_id,
          "caller_name" => socket.assigns[:caller_name],
          "caller_email" => socket.assigns[:caller_email] || "",
          "build_id" => build_id,
          "is_owner" => AutogenesisWeb.BuildChannel.Writes.owner?(member_id, build),
          "role" => AutogenesisWeb.BuildChannel.Writes.role_name(member_id, build),
          "roles" => AutogenesisWeb.BuildChannel.Writes.role_ids(member_id, build),
          "ast" => ast,
          "local_state" => %{}
        }

        result =
          Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
            current =
              if map_size(stored) > 0,
                do: stored,
                else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

            {ns, _effects} = ActionExecutor.execute(action, current, Map.put(context, "surface", AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)))
            {ns, ns}
          end)

        case result do
          {:ok, new_state} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})
            # Signed: that is taking part (after the write, never before it).
            AutogenesisWeb.BuildChannel.Writes.ensure_account_member(socket, build)

            # The host hears it. A sticker rides this same door and is counted
            # and told without a name (a digest of emoji, not of people); a
            # guestbook signature is told with its words.
            if String.trim(collection) in AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(ast),
              do: Autogenesis.HostNews.sticker_added(build, member_id, text),
              else: Autogenesis.HostNews.signed(build, member_id, value["name"], text)

            # MODERATION (Sep 18 2026): with Mimi checking this event she reads
            # the entry just written. Not a sticker – one-tap emoji.
            unless sticker_level do
              Autogenesis.Screening.screen_entry_async(build, %{
                "collection" => String.trim(collection),
                "surface" => AutogenesisWeb.BuildChannel.Writes.socket_surface(socket),
                "kind" => "guestbook",
                "member_key" => to_string(member_id),
                "name" => value["name"],
                "text" => String.slice(text, 0, @guestbook_max_chars)
              })
            end

            {:reply, {:ok, %{state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket)}}, socket}

          {:error, reason} ->
            {:reply, {:error, %{message: "Couldn't sign: #{inspect(reason)}"}}, socket}
        end
    end
  end

  def handle_in("guestbook_sign", _params, socket) do
    {:reply, {:error, %{message: "collection and text required"}}, socket}
  end

  # STICKER REMOVE — delete one sticker from a StickerWall. Open to any joined
  # member/guest, but the AUTHORIZATION is server-enforced by the executor's
  # own_only guard on collection_delete: the app OWNER may remove any sticker;
  # anyone else may remove ONLY their own (created_by == caller, server-stamped
  # and unforgeable). The collection must be one an actual StickerWall node
  # declares (same closed allowlist idea as the sign path), so this open write
  # path can never be pointed at arbitrary app data.
  def handle_in("sticker_remove", %{"collection" => collection, "id" => id}, socket)
      when is_binary(collection) and is_binary(id) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Sign in to manage stickers."}}, socket}

      # CRUD-PLAN §4C: the same own-row delete serves every one-node
      # contribution wall — a sticker, a guestbook entry, a question you
      # asked. Everyone removes their own; a host removes any.
      String.trim(collection) not in (AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(ast) ++ AutogenesisWeb.BuildChannel.Writes.guestbook_collections(ast) ++ qa_collections(ast)) ->
        {:reply,
         {:error, %{code: "invalid", message: "There is nothing with that name to remove from."}},
         socket}

      true ->
        action = %{
          "type" => "collection_delete",
          "collection" => String.trim(collection),
          "match_key" => "id",
          "match_value" => id,
          # A HOST deletes any; everyone else only their own — enforced server-side.
          "own_only" => true
        }

        context = %{
          "caller_id" => member_id,
          "build_id" => build_id,
          "is_owner" => AutogenesisWeb.BuildChannel.Writes.owner?(member_id, build),
          "is_host" => AutogenesisWeb.BuildChannel.Writes.host?(member_id, build),
          "role" => AutogenesisWeb.BuildChannel.Writes.role_name(member_id, build),
          "roles" => AutogenesisWeb.BuildChannel.Writes.role_ids(member_id, build),
          "ast" => ast,
          "local_state" => %{}
        }

        result =
          Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
            current =
              if map_size(stored) > 0,
                do: stored,
                else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

            {ns, effects} = ActionExecutor.execute(action, current, Map.put(context, "surface", AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)))
            {ns, {ns, effects}}
          end)

        case result do
          {:ok, {new_state, effects}} ->
            # UNDO stash: mirror owner_collection_op — dropped rows are held
            # server-side (never round-tripped through the client) for a one-tap
            # restore.
            deleted = for {:deleted_records, coll, rows} <- effects, do: {coll, rows}

            socket =
              if deleted == [] do
                socket
              else
                assign(socket, :last_delete, %{
                  items: deleted,
                  at: System.monotonic_time(:millisecond)
                })
              end

            AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

            {:reply,
             {:ok, %{state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket), undoable: deleted != []}},
             socket}

          {:error, reason} ->
            {:reply, {:error, %{message: "Couldn't remove: #{inspect(reason)}"}}, socket}
        end
    end
  end

  # CRUD-PLAN §4D — THE HOST EDITOR. Add, change or remove one row of a
  # host-decided list (an Agenda's schedule, a Checklist, a SlotBoard's slots,
  # a DatePoll's candidate dates) on the normal page, with nothing authored by
  # the page. The block is addressed by its stamped nid; which list it writes
  # and which columns it may touch come from `Autogenesis.HostEditors`, never
  # from the client. Hosting team only. Writes land live — this is running the
  # event, not editing its structure, so it never stages into a draft.
  # IN MAKE IT YOURS the same edit waits for Save (`Draft.put_list_op/2`):
  # planned against the page as the host is editing it – a schedule they just
  # added exists only in the draft – and checked against the rows as they
  # see them, so "that one is gone" still says so at the tap.
  def handle_in("host_list_op", %{"nid" => nid, "op" => op} = params, socket)
      when is_binary(nid) and is_binary(op) and socket.assigns.draft_session == true do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    draft = Autogenesis.Builds.Draft.get(build.id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_raw_ast(Autogenesis.Builds.Draft.ast_json(draft) || build.raw_code)
    surface = AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)
    live = Autogenesis.Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state") || %{}
    seen = Autogenesis.Builds.Draft.overlay_state(live, draft)

    with {:host, true} <- {:host, AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)},
         {:node, %{} = node} <- {:node, Autogenesis.HostEditors.find_node(ast, nid)},
         {:ok, plan} <- Autogenesis.HostEditors.plan(ast, node, op, params),
         {:ok, _} <- Autogenesis.HostEditors.apply_to_list(List.wrap(Map.get(seen, plan.key)), plan) do
      Autogenesis.Builds.Draft.start(build.id)
      Autogenesis.Builds.Draft.put_list_op(build.id, Autogenesis.Builds.Draft.plan_op(plan))
      Autogenesis.Funnel.track("rows_staged", %{user_id: user_id, build_id: build.id, props: %{"op" => op, "type" => node["type"]}})

      # Every open editing screen of the host's redraws over the live rows.
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, surface, live})
      {:reply, {:ok, %{state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(live, socket), staged: true}}, socket}
    else
      {:host, _} -> {:reply, {:error, %{code: "forbidden", message: "Only a host can change this."}}, socket}
      {:node, _} -> {:reply, {:error, %{message: "That block has changed – refresh and try again."}}, socket}
      {:error, msg} when is_binary(msg) -> {:reply, {:error, %{message: msg}}, socket}
      _ -> {:reply, {:error, %{message: "Couldn't save that."}}, socket}
    end
  end

  def handle_in("host_list_op", %{"nid" => nid, "op" => op} = params, socket)
      when is_binary(nid) and is_binary(op) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    surface = AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)

    with {:host, true} <- {:host, AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)},
         {:node, %{} = node} <- {:node, Autogenesis.HostEditors.find_node(ast, nid)},
         {:ok, plan} <- Autogenesis.HostEditors.plan(ast, node, op, params),
         {:ok, new_state} <- Autogenesis.HostEditors.write(build.id, ast, surface, plan, user_id) do
      # DAYS-AND-SLOTS-PLAN §E: a host giving a slot its own time.
      if node["type"] == "SlotBoard" and match?(%{"fields" => %{} = f} when is_map_key(f, "at"), params),
        do: Autogenesis.Funnel.track("slot_time_set", %{user_id: user_id, build_id: build.id, props: %{"op" => op}})

      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, surface, new_state})
      {:reply, {:ok, %{state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket)}}, socket}
    else
      {:host, _} ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can change this."}}, socket}

      {:node, _} ->
        {:reply, {:error, %{message: "That block has changed – refresh and try again."}}, socket}

      {:error, msg} when is_binary(msg) ->
        {:reply, {:error, %{message: msg}}, socket}

      _ ->
        {:reply, {:error, %{message: "Couldn't save that."}}, socket}
    end
  end

  def handle_in("host_list_op", _params, socket) do
    {:reply, {:error, %{message: "nid and op required"}}, socket}
  end

  def handle_in("sticker_remove", _params, socket) do
    {:reply, {:error, %{message: "collection and id required"}}, socket}
  end

  # ====================================================================
  # REVIEWS — the platform half of the one-node Reviews component.
  # ====================================================================
  # Any joined member/participant may leave a review; identity is SERVER-
  # stamped (created_by via the executor's auto-stamp, display name from the
  # socket) so a review can't be forged or ghost-written. Stars are clamped to
  # 1..5 server-side, text is trimmed and length-capped, and the write is
  # rate-guarded. The composer, average header, and owner moderation all live
  # in the renderer's Reviews node; the AST never wires this event. A
  # successful submit notifies the owner — social proof they'll want to see.
  @review_max_chars 1_000

  def handle_in("review_submit", %{"collection" => collection} = params, socket)
      when is_binary(collection) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    text = String.trim(to_string(params["text"] || ""))
    stars = AutogenesisWeb.BuildChannel.Writes.clamp_stars(params["stars"])
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :review)

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Sign in to leave a review."}}, socket}

      # Reviews are the guests' verdict; a host rating their own event is not
      # one (owner ruling, Sep 16 2026).
      AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "host", message: "Reviews are for your guests."}}, socket}

      # An ACCOUNT (owner, Sep 25 2026), like the guestbook.
      AutogenesisWeb.BuildChannel.Access.link_guest?(socket) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "review", "account", "Sign in to leave a review.")

      stars == nil ->
        {:reply, {:error, %{message: "Pick a star rating first."}}, socket}

      text == "" ->
        {:reply, {:error, %{message: "Write a few words with your rating."}}, socket}

      # The named collection must be one an actual Reviews node declares —
      # otherwise a hostile client could inject signed rows into ANY of the
      # app's collections through this open write path.
      String.trim(collection) not in AutogenesisWeb.BuildChannel.Writes.reviews_collections(ast) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event has no reviews section with that name."}},
         socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        caller_name = socket.assigns[:caller_name] || "Guest"

        action = %{
          "type" => "sequence",
          "steps" => [
            %{
              "type" => "collection_insert",
              "collection" => String.trim(collection),
              "value_source" => %{
                "stars" => stars,
                "text" => String.slice(text, 0, @review_max_chars),
                "name" => caller_name
              }
            },
            %{
              "type" => "notify",
              "to" => "$owner",
              "message" => "#{caller_name} left a #{stars}★ review"
            }
          ]
        }

        reply = AutogenesisWeb.BuildChannel.Writes.run_component_write(socket, build, ast, action)

        # MODERATION (Sep 18 2026): Mimi reads the review just written.
        if match?({:reply, {:ok, _}, _}, reply) do
          Autogenesis.Screening.screen_entry_async(build, %{
            "collection" => String.trim(collection),
            "surface" => AutogenesisWeb.BuildChannel.Writes.socket_surface(socket),
            "kind" => "review",
            "member_key" => to_string(member_id),
            "name" => caller_name,
            "text" => String.slice(text, 0, @review_max_chars)
          })
        end

        reply
    end
  end

  def handle_in("review_submit", _params, socket) do
    {:reply, {:error, %{message: "collection, stars and text required"}}, socket}
  end

  # ====================================================================
  # Q&A BOX — the platform half of the one-node QABox component.
  # ====================================================================
  # Visitors ask; questions land PENDING (answer "" / approved false) and
  # reach only the hosts until answered — the public feed is answered rows
  # only (GuestNames enforces it at egress), so the composer/moderation queue
  # live in the renderer and the AST wires nothing. Identity is server-stamped;
  # the named collection must belong to a real QABox node (same allowlist
  # discipline as Guestbook / Reviews); rate-guarded per caller. Who sees who
  # asked is the box's `identity` (anonymous | hosts | everyone), stamped on
  # the row as the promise the asker was given.
  @qa_max_chars 500

  def handle_in("qa_submit", %{"collection" => collection} = params, socket)
      when is_binary(collection) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    question = String.trim(to_string(params["question"] || ""))
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :qa)
    level = Autogenesis.GuestNames.level_for(ast, String.trim(collection)) || "hosts"

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Sign in to ask a question."}}, socket}

      question == "" ->
        {:reply, {:error, %{message: "Type a question first."}}, socket}

      String.trim(collection) not in qa_collections(ast) ->
        {:reply,
         {:error, %{code: "invalid", message: "This page has no Q&A box with that name."}},
         socket}

      # A NAME (owner, Sep 25 2026) – except on an anonymous box, which exists
      # so people can ask without being known and stores no name at all.
      level != "anonymous" and AutogenesisWeb.BuildChannel.Access.unnamed_guest?(socket, build_id) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "question", "name", "Add your name so the host knows who's asking.")

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        # WHO SEES WHO ASKED is the box's `identity`, and the level is stamped
        # on the row: that is the promise the asker was shown. An ANONYMOUS
        # question stores no name at all; created_by (the server's own stamp,
        # needed for rate limits and "mine") never leaves to anyone but a host
        # the level lets see the name.
        name = socket.assigns[:caller_name]
        named? = level != "anonymous" and is_binary(name) and String.trim(name) != ""

        row =
          %{
            "question" => String.slice(question, 0, @qa_max_chars),
            "answer" => "",
            "answered" => false,
            "identity" => level
          }
          |> then(&if(named?, do: Map.put(&1, "name", name), else: &1))

        Autogenesis.Funnel.track("question_asked", %{
          user_id: socket.assigns[:user_id],
          build_id: build_id,
          props: %{"identity" => level, "named" => named?}
        })

        action = %{
          "type" => "sequence",
          "steps" => [
            %{
              "type" => "collection_insert",
              "collection" => String.trim(collection),
              "value_source" => row
            },
            %{
              "type" => "notify",
              "to" => "$owner",
              "message" =>
                # The words themselves, so the email or push says what was
                # asked (WALK-LOG Journey 37, Found broken 8).
                if(named?, do: "#{name} asked: “#{String.slice(question, 0, 160)}”", else: "Someone asked: “#{String.slice(question, 0, 160)}”")
            }
          ]
        }

        AutogenesisWeb.BuildChannel.Writes.run_component_write(socket, build, ast, action)
    end
  end

  def handle_in("qa_submit", _params, socket) do
    {:reply, {:error, %{message: "collection and question required"}}, socket}
  end

  # ====================================================================
  # THE LEAVE-BEHIND HOME (FACTS-HANDOFF §1) — the platform's own media
  # drop, for an occasion whose page never built a gallery.
  # ====================================================================
  # Three handlers and no AST anywhere: the rows live in the reserved
  # collection `Memories.platform_source/0`, exactly as the RSVP overflow
  # lives in `Rsvps.platform_waitlist/0`, and for the same reason — the
  # platform is the one ASKING for these (the wrap line and the archive
  # nudge), so receiving them is its job rather than the builder's.
  #
  # ACCOUNTS ONLY, and it is a product decision rather than a technical one:
  # a link-only guest can look but not add, because being asked to sign in at
  # the moment you want to put your photograph somewhere is the one prompt
  # with a reason behind it. The refusal says so in words the client shows.
  # It also means every row has a real `created_by`, which is what makes the
  # archive's contributor read and "your own pending photo is still yours"
  # true rather than approximate.
  #
  # THE PRESIGN IS `Uploads.presign/5`, not this channel's own
  # `request_upload_url`: it is user-scoped, validates the content type
  # against the extension, refuses a declared `size` over the image cap and
  # SIGNS that size and the type into the link (S3 refuses any other body),
  # and hands back a `/files/<key>` URL that `Uploads.our_url?/1` recognises —
  # which, with the HEAD `memory_add` makes, is what lets `memory_add` refuse
  # a URL the platform did not mint or an upload that never landed.
  def handle_in("request_memory_upload_url", %{"filename" => filename, "content_type" => ct} = params, socket)
      when is_binary(filename) and is_binary(ct) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    # ONCE. `spam_guard/3` COUNTS THE HIT as a side effect, so asking it twice
    # (once in the condition, once for the message) spends two of the caller's
    # budget for one request and halves the ceiling. Bound like `qa_submit`
    # binds it.
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :upload)
    guest? = not is_integer(user_id) and AutogenesisWeb.BuildChannel.Access.guest_adds?(build, socket)

    cond do
      not is_integer(user_id) and not guest? ->
        {:reply, {:error, %{code: "sign_in", message: @memory_sign_in}}, socket}

      match?({:error, _}, guard) ->
        Autogenesis.Uploads.track_refusal("rate_limited", "image", user_id, door: "memory", build_id: build.id)
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      # A guest with no account, where the host said so: photos only, into
      # their own folder for this event.
      guest? ->
        case Autogenesis.Uploads.presign_guest(build.id, socket.assigns[:guest_id], filename, ct, size: params["size"]) do
          {:ok, urls} -> {:reply, {:ok, urls}, socket}
          {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
        end

      # AFTER-PLAN §4: a document is signed as one only where the occasion's
      # drop takes files. Everywhere else the request falls through to the
      # image kind below, which refuses a PDF on its own type check — so the
      # answer comes from `presign/5`'s allowlist rather than a second copy of
      # it here.
      ct == "application/pdf" and Autogenesis.Memories.takes_files?(build) ->
        case Autogenesis.Uploads.presign(user_id, filename, ct, "pdf", size: params["size"], door: "memory", build_id: build.id) do
          {:ok, urls} -> {:reply, {:ok, urls}, socket}
          {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
        end

      true ->
        case Autogenesis.Uploads.presign(user_id, filename, ct, "image", size: params["size"], door: "memory", build_id: build.id) do
          {:ok, urls} -> {:reply, {:ok, urls}, socket}
          {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
        end
    end
  end

  def handle_in("request_memory_upload_url", _params, socket) do
    {:reply, {:error, %{message: "filename and content_type required"}}, socket}
  end

  # VIDEOS IN THE DROP (owner, Sep 16 2026). A clip goes where every other
  # video in the product goes — Cloudflare Stream, resumable, straight from the
  # device — because a phone's .mov will not play in a browser raw and Stream
  # transcodes it for every device. Same door as a photo: an account, and the
  # upload guard. The registry row Stream writes for this uid is what lets
  # `memory_add` accept the clip as this person's own.
  def handle_in("request_memory_video_upload", %{"size" => size}, socket)
      when is_integer(size) and size > 0 do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :upload)
    refused = fn reason -> AutogenesisWeb.BuildChannel.CheckInDoor.track_media("memory_video_refused", build, user_id, %{"reason" => reason}) end

    cond do
      not is_integer(user_id) ->
        refused.("sign_in")
        {:reply, {:error, %{code: "sign_in", message: @memory_sign_in}}, socket}

      match?({:error, _}, guard) ->
        refused.("rate_limited")
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        case Autogenesis.Uploads.Stream.create_tus_upload(user_id, size) do
          {:ok, %{tus_url: tus, uid: uid, playback_url: playback, thumbnail_url: thumb}} ->
            {:reply,
             {:ok, %{"tus_url" => tus, "uid" => uid, "playback_url" => playback, "thumbnail_url" => thumb}},
             socket}

          {:error, msg} ->
            refused.("stream")
            {:reply, {:error, %{code: "invalid", message: msg}}, socket}
        end
    end
  end

  def handle_in("request_memory_video_upload", _params, socket) do
    {:reply, {:error, %{message: "size required"}}, socket}
  end

  def handle_in("memory_add", %{"url" => url} = params, socket) when is_binary(url) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    caption = String.trim(to_string(params["caption"] || ""))
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :memory)
    video? = params["kind"] == "video"
    # AFTER-PLAN §4: a document, on an occasion whose drop takes them. Owned
    # and verified exactly like a photo — the same `our_url?` / owner check
    # below — and only the HEAD's type test differs.
    file? = params["kind"] == "file"
    video_uid = if video?, do: Autogenesis.Uploads.Stream.uid_from_url(url)
    ours? = not video? and Autogenesis.Uploads.our_url?(url)

    # THE PICTURE MUST BE THEIRS TO ADD (Sep 2026). `our_url?/1` only proves the
    # file sits under the platform's prefix — any account's upload does — so a
    # guest could paste somebody else's photo link, from another event's album
    # or a DM, and have it appear in this drop credited to them. The key names
    # the account it was minted for (`prompt-uploads/<id>/`, written only by
    # `presign/5` for the signed-in caller; a link guest with no account cannot
    # reach this door at all). One exception, for the host: a picture THIS
    # event already shows (its page, cover, state or album) may be added again.
    # Asked before the HEAD below, so a foreign key is never probed.
    # A guest with no account, where the host said so (`guest_adds?/2`):
    # their own photo, from their own folder for THIS event.
    guest? = not is_integer(user_id) and AutogenesisWeb.BuildChannel.Access.guest_adds?(build, socket)

    yours? =
      (ours? and is_integer(user_id) and
         (Autogenesis.Uploads.upload_owner(url) == user_id or
            (Sandbox.host?(build, user_id) and Autogenesis.Uploads.used_by_build?(url, build_id)))) or
        (ours? and guest? and not video? and not file? and
           Autogenesis.Uploads.guest_owner(url) == Autogenesis.Uploads.guest_segment(build_id, socket.assigns[:guest_id]))

    # THE PICTURE MUST HAVE LANDED, and be what the link allowed (a HEAD, no
    # download): an upload that never finished, one past the image cap, a
    # stored type that is not an image, or a photo already taken down is not
    # added. Only asked of a signed-in account's own URL.
    image_check =
      cond do
        not yours? -> :ok
        file? -> Autogenesis.Uploads.verify_pdf_url(url)
        true -> Autogenesis.Uploads.verify_image_url(url)
      end

    cond do
      not is_integer(user_id) and not guest? ->
        {:reply, {:error, %{code: "sign_in", message: @memory_sign_in}}, socket}

      # Videos and documents still take an account.
      guest? and (video? or file?) ->
        {:reply, {:error, %{code: "sign_in", message: "Photos only without an account – sign in to add a video or a file."}}, socket}

      not AutogenesisWeb.BuildChannel.Access.platform_drop_open_for_adds?(ast, build) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event isn't taking photos."}}, socket}

      # A document only where the occasion takes them. Asked here as well as at
      # the upload link, because a client that skipped the link could still
      # hand this door a URL it minted some other way.
      file? and not Autogenesis.Memories.takes_files?(build) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event takes photos and videos."}}, socket}

      # A clip is accepted only as a Stream video minted for THIS account — the
      # video equivalent of `our_url?/1`, and stricter: a playback URL is
      # public, so owning the uid is the only proof it was theirs to add.
      video? and not Autogenesis.Uploads.Stream.owned_by?(video_uid, user_id) ->
        AutogenesisWeb.BuildChannel.CheckInDoor.track_media("memory_video_refused", build, user_id, %{"reason" => "not_ours"})
        {:reply, {:error, %{code: "invalid", message: "That video didn't come from here."}}, socket}

      not video? and not ours? ->
        {:reply, {:error, %{code: "invalid", message: if(file?, do: "That file didn't come from here.", else: "That picture didn't come from here.")}}, socket}

      not video? and not yours? ->
        Autogenesis.Uploads.track_refusal("not_yours", "image", user_id, door: "memory_add", build_id: build_id)
        {:reply, {:error, %{code: "upload_refused", reason: "not_yours", message: if(file?, do: "Add a file from your own device – that one isn't yours to add.", else: "Add a photo from your own device – that one isn't yours to add.")}}, socket}

      image_check != :ok ->
        {:error, why} = image_check
        Autogenesis.Uploads.track_refusal(to_string(why), if(file?, do: "pdf", else: "image"), user_id, door: "memory_add", build_id: build_id)

        # The same four reasons, in the words for what was actually being added.
        what = if file?, do: "file", else: "photo"

        message =
          case why do
            :too_large -> "That #{what} is too big to add."
            :removed -> "That #{what} was taken down."
            :bad_type -> if(file?, do: "That file isn't a PDF.", else: "That file isn't a photo.")
            _ -> "That #{what} didn't finish uploading – try adding it again."
          end

        {:reply, {:error, %{code: "invalid", message: message}}, socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        # PAST-PLAN §3: ADDING A PHOTOGRAPH IS AN IDENTITY-BEARING ACT, so it
        # joins the event like every other one (rsvp_set, a chat post,
        # date_poll_vote, pay_member_intent, waitlist_join). This was the one
        # reserved write that skipped it, and the consequence was invisible:
        # `created_by` is stamped on the row, so the contributor was named ON
        # the picture and absent from the roster, the name chips and the
        # headcount. It matters most on a retro event, where the guest list IS
        # the attendance record — somebody who opens the link and drops a photo
        # is saying they were there, and the act is a better answer than a
        # "Were you there?" prompt would be.
        #
        # NOT qa_submit, which is the deliberate opposite: page questions are
        # anonymous end to end and store no asker.
        AutogenesisWeb.BuildChannel.Writes.ensure_account_member(socket, build)

        action = %{
          "type" => "collection_insert",
          "collection" => Autogenesis.Memories.platform_source(),
          "value_source" =>
            %{"image_url" => String.trim(url)}
            # A Stream URL has no extension to read a kind off, so a clip says
            # so; and a document says so too rather than leaving
            # `Memories.kind_of` to guess from the extension, because the
            # platform verified exactly what it is a line above.
            |> then(fn row ->
              cond do
                video? -> Map.put(row, "kind", "video")
                file? -> Map.put(row, "kind", "file")
                true -> row
              end
            end)
            |> AutogenesisWeb.BuildChannel.Access.maybe_put_caption(caption)
        }

        reply = AutogenesisWeb.BuildChannel.Writes.run_component_write(socket, build, ast, action)
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:memories_changed, build_id})
        # Ask Stream for the clip's MP4 now, so Save works the first time
        # somebody taps it rather than saying "still getting it ready".
        if video?, do: Autogenesis.Uploads.Stream.prepare_download(video_uid)

        media_kind =
          cond do
            video? -> "video"
            file? -> "file"
            true -> "image"
          end

        if match?({:reply, {:ok, _}, _}, reply) do
          AutogenesisWeb.BuildChannel.CheckInDoor.track_media("memory_media_added", build, user_id, %{"kind" => media_kind})

          # SCREENING (Sep 18 2026): with Mimi checking this event, the new
          # row waits under the gate until her verdict (Screening). Found by
          # its URL and its adder — the insert stamps the id we key on.
          # UX-AUDIT-4 M6: and with the job off it is still described, when
          # the event has the feature (`Screening.screen_media_async/2`
          # decides which).
          if Autogenesis.Screening.mode(build) != :off or Autogenesis.Screening.available?(build) do
            added_url = String.trim(url)
            by = to_string(user_id || socket.assigns[:guest_id])

            case build |> Autogenesis.Memories.items() |> Enum.filter(&(&1["url"] == added_url and to_string(&1["by"]) == by)) |> List.last() do
              %{} = item -> Autogenesis.Screening.screen_media_async(build, item)
              _ -> :ok
            end
          end
        end

        reply
    end
  end

  def handle_in("memory_add", _params, socket) do
    {:reply, {:error, %{message: "url required"}}, socket}
  end

  # Take one back down. The person who added it, or a host — a host moderating
  # their own event's album is the same authority the approval gate already
  # gives them, and `own_only` is what makes the first half unforgeable
  # (`created_by` is stamped server-side and never read off the client).
  def handle_in("memory_remove", %{"id" => id}, socket) when is_binary(id) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    if is_integer(user_id) do
      action = %{
        "type" => "collection_delete",
        "collection" => Autogenesis.Memories.platform_source(),
        "match_key" => "id",
        "match_value" => id,
        "own_only" => not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)
      }

      # TAKING IT DOWN TAKES THE FILE DOWN (Sep 17 2026). The row is read
      # before the write so its upload key is known, and marked only if the
      # write actually dropped it — a refused `own_only` delete marks nothing.
      source = Autogenesis.Memories.platform_source()
      surface = AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)
      before = Autogenesis.Collections.fetch_by_ids(build_id, source, [id], surface)

      reply = AutogenesisWeb.BuildChannel.Writes.run_component_write(socket, build, ast, action)

      if before != [] and match?({:reply, {:ok, _}, _}, reply) and
           Autogenesis.Collections.fetch_by_ids(build_id, source, [id], surface) == [] do
        keys = Autogenesis.Uploads.keys_in(before)
        # The event's own cover is the one place a drop photo is commonly
        # reused and cheap to see here; it keeps serving, and the reclaimer's
        # full reference check decides the file.
        cover_keys = Autogenesis.Uploads.keys_in(build.cover_image)
        {shared, alone} = Enum.split_with(keys, &(&1 in cover_keys))

        Autogenesis.Uploads.mark_removed(alone, build_id: build_id, reason: "memory_removed")
        Autogenesis.Uploads.mark_removed(shared, build_id: build_id, reason: "memory_removed", blocks_serving: false)
      end

      AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:memories_changed, build_id})
      reply
    else
      {:reply, {:error, %{code: "sign_in", message: @memory_sign_in}}, socket}
    end
  end

  def handle_in("memory_remove", _params, socket) do
    {:reply, {:error, %{message: "id required"}}, socket}
  end

  # A HEART ON THE EVENT'S OWN PHOTOS (owner, Sep 16 2026: "i thought we had
  # that"). The memory view had one and the drop — where people actually are
  # during and the morning after — did not. Same side table and the same rule
  # as the memory's (`MemoryLikes`: keyed by who, so a second tap withdraws),
  # reached through this socket because the drop lives on the event.
  #
  # ONLY THE PLATFORM'S OWN DROP, and only a row this viewer can see. A page's
  # own gallery keeps its own reactions (the doctrine forbids a second count on
  # one picture), and a photo the approval gate keeps from you is not there.
  def handle_in(event, %{"media" => ref}, socket)
      when event in ~w(memory_like memory_unlike) and is_binary(ref) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not is_integer(user_id) ->
        {:reply, {:error, %{code: "sign_in", message: "Sign in to like photos."}}, socket}

      not Autogenesis.SpamGuard.allow?({:memory_like, user_id}, [{60, 60}, {400, 3600}]) ->
        {:reply, {:error, %{code: "rate_limited", message: "Slow down a moment."}}, socket}

      not AutogenesisWeb.BuildChannel.Access.drop_ref?(build, ref, to_string(user_id)) ->
        {:reply, {:error, %{code: "not_found", message: "That photo isn't here any more."}}, socket}

      true ->
        key = to_string(user_id)

        if event == "memory_like",
          do: Autogenesis.MemoryLikes.like(build.id, ref, key),
          else: Autogenesis.MemoryLikes.unlike(build.id, ref, key)

        AutogenesisWeb.BuildChannel.CheckInDoor.track_media("media_liked", build, user_id, %{"surface" => "drop", "liked" => event == "memory_like"})

        {:reply,
         {:ok,
          %{
            "media" => ref,
            "likes" => Map.get(Autogenesis.MemoryLikes.counts(build.id), ref, 0),
            "liked" => event == "memory_like"
          }}, socket}
    end
  end

  # THE COVER, chosen where the pictures are. Hosts only, checked here and not
  # only drawn from `can_pin`; `media: nil` unpins. Everyone's drop hears it,
  # because the pinned picture is marked there.
  def handle_in("memory_pin", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    ref = if is_binary(params["media"]) and params["media"] != "", do: params["media"]

    cond do
      not (is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can set the cover."}}, socket}

      is_binary(ref) and not AutogenesisWeb.BuildChannel.Access.drop_ref?(build, ref, to_string(user_id)) ->
        {:reply, {:error, %{code: "not_found", message: "That photo isn't here any more."}}, socket}

      true ->
        case build
             |> Sandbox.Build.memory_pin_changeset(%{memory_pin: ref})
             |> Autogenesis.Repo.update() do
          {:ok, updated} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:memories_changed, build.id})
            AutogenesisWeb.BuildChannel.CheckInDoor.track_media("memory_cover_set", build, user_id, %{"surface" => "drop", "cleared" => is_nil(ref)})
            {:reply, {:ok, %{"pin" => updated.memory_pin}}, socket}

          _ ->
            {:reply, {:error, %{code: "failed", message: "That didn't stick."}}, socket}
        end
    end
  end

  # SAVING ONE PICTURE OR CLIP (Autogenesis.MediaExport). Anyone who can see
  # the event can keep what it shows them — link guests too; keeping a photo
  # of a night you were at is not an act that needs an account.
  def handle_in("media_download_url", %{"url" => url}, socket) when is_binary(url) do
    member = socket.assigns[:user_id] || socket.assigns[:guest_id]

    if Autogenesis.SpamGuard.allow?({:media_download, member}, [{120, 60}]) do
      answer = Autogenesis.MediaExport.download_for(url)
      Autogenesis.MediaExport.track_download(answer, url, "event", socket.assigns[:user_id], socket.assigns.build_id)

      case answer do
        {:ok, link} -> {:reply, {:ok, %{"url" => link}}, socket}
        :pending -> {:reply, {:ok, %{"pending" => true}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "rate_limited", message: "Slow down a moment."}}, socket}
    end
  end

  # THE WHOLE DROP AS ONE ZIP, for a browser. The link carries this socket's
  # viewer, so the zip holds exactly what this person's drop shows them.
  def handle_in("memory_zip_url", _params, socket) do
    viewer = to_string(socket.assigns[:user_id] || socket.assigns[:guest_id] || "")

    if viewer == "" do
      {:reply, {:error, %{message: "Join the event to save its photos."}}, socket}
    else
      Autogenesis.Funnel.track("media_zip_requested", %{
        user_id: socket.assigns[:user_id],
        build_id: socket.assigns.build_id,
        props: %{"surface" => "event"}
      })

      {:reply, {:ok, %{"url" => Autogenesis.MediaExport.zip_url(socket.assigns.build_id, viewer)}}, socket}
    end
  end

  # ====================================================================
  # CHECK-IN (Sep 17 2026) — the host's record of who actually arrived.
  # ====================================================================
  # Hosts and co-hosts only, every one of these. Guests never write here: a
  # guest's part is showing their own code, which rides their RSVP payload.
  # It is a record, not a gate — nothing refuses entry, and a code nobody
  # scans costs its holder nothing. See Autogenesis.CheckIns.
  # DAYS-AND-SLOTS-PLAN §A1: every one of these takes an optional "day" – the
  # door the host is looking at on an event that counts days on their own.
  def handle_in("check_in_list", params, socket) do
    AutogenesisWeb.BuildChannel.CheckInDoor.with_check_in_host(socket, fn build, _by ->
      {:reply, {:ok, Autogenesis.CheckIns.host_payload(build, params["day"])}, socket}
    end)
  end

  # A SCAN, or a code typed at the door. Idempotent: the same code twice says
  # "already here" with the first time, never a second arrival.
  def handle_in("check_in_scan", %{"code" => raw} = params, socket) when is_binary(raw) do
    method = if params["method"] == "code", do: "code", else: "scan"

    AutogenesisWeb.BuildChannel.CheckInDoor.with_check_in_host(socket, fn build, by ->
      refused = fn reason, message ->
        AutogenesisWeb.BuildChannel.CheckInDoor.track_check_in("check_in_refused", build, socket, %{"reason" => reason, "method" => method})
        {:reply, {:error, %{code: reason, message: message}}, socket}
      end

      case Autogenesis.CheckIns.parse(raw, build.id) do
        {:error, :other_event} ->
          refused.("other_event", "That code is for a different event.")

        {:error, _} ->
          refused.("unreadable", "That isn't a check-in code.")

        {:ok, code} ->
          case {Autogenesis.CheckIns.resolve(build, code), AutogenesisWeb.BuildChannel.CheckInDoor.day(build, params)} do
            {_, :refused} -> AutogenesisWeb.BuildChannel.CheckInDoor.day_refused(socket)
            {nil, _} -> refused.("not_found", "Nobody on this event has that code.")
            {person, {:ok, day}} -> AutogenesisWeb.BuildChannel.CheckInDoor.record_check_in(socket, build, person, method, by, nil, day)
          end
      end
    end)
  end

  # Ticked off the list — for a guest with no screen to show.
  def handle_in("check_in_member", %{"member_key" => key} = params, socket) when is_binary(key) do
    AutogenesisWeb.BuildChannel.CheckInDoor.with_check_in_host(socket, fn build, by ->
      case {Map.get(Autogenesis.CheckIns.candidates(build), key), AutogenesisWeb.BuildChannel.CheckInDoor.day(build, params)} do
        {_, :refused} -> AutogenesisWeb.BuildChannel.CheckInDoor.day_refused(socket)
        {nil, _} -> {:reply, {:error, %{code: "not_found", message: "They aren't on this event."}}, socket}
        {person, {:ok, day}} -> AutogenesisWeb.BuildChannel.CheckInDoor.record_check_in(socket, build, person, "list", by, params["party"], day)
      end
    end)
  end

  # Somebody at the door who was never on the list.
  def handle_in("check_in_walk_in", %{"name" => name} = params, socket) when is_binary(name) do
    AutogenesisWeb.BuildChannel.CheckInDoor.with_check_in_host(socket, fn build, by ->
      case AutogenesisWeb.BuildChannel.CheckInDoor.day(build, params) do
        :refused ->
          AutogenesisWeb.BuildChannel.CheckInDoor.day_refused(socket)

        {:ok, day} ->
          if String.trim(name) == "" do
            {:reply, {:error, %{code: "invalid", message: "Add their name."}}, socket}
          else
            # UX-AUDIT-6 M1: an email makes them a guest of their own.
            case Autogenesis.CheckIns.walk_in(build, name, params["party"], by, params["email"], day) do
              {:ok, row} ->
                AutogenesisWeb.BuildChannel.CheckInDoor.track_check_in("check_in_recorded", build, socket, %{"method" => "walk_in", "result" => "new", "party" => row.party, "day" => row.day})
                AutogenesisWeb.BuildChannel.CheckInDoor.check_in_changed(build, nil)
                {:reply, {:ok, %{"result" => "new", "check_in" => Autogenesis.CheckIns.host_payload(build, day)}}, socket}

              _ ->
                {:reply, {:error, %{code: "invalid", message: "That didn't save."}}, socket}
            end
          end
      end
    end)
  end

  # How many came on one check-in (the guest brought two, not the one they said).
  def handle_in("check_in_party", %{"id" => id, "party" => party} = params, socket) do
    AutogenesisWeb.BuildChannel.CheckInDoor.with_check_in_host(socket, fn build, _by ->
      case Autogenesis.CheckIns.set_party(build.id, id, party) do
        {:ok, row} ->
          AutogenesisWeb.BuildChannel.CheckInDoor.check_in_changed(build, row.member_key)
          {:reply, {:ok, %{"check_in" => Autogenesis.CheckIns.host_payload(build, params["day"] || row.day)}}, socket}

        _ ->
          {:reply, {:error, %{code: "not_found", message: "That check-in isn't there any more."}}, socket}
      end
    end)
  end

  # A wrong tap at the door, taken back.
  def handle_in("check_in_undo", %{"id" => id} = params, socket) do
    AutogenesisWeb.BuildChannel.CheckInDoor.with_check_in_host(socket, fn build, _by ->
      case Autogenesis.CheckIns.undo(build.id, id) do
        {:ok, row} ->
          AutogenesisWeb.BuildChannel.CheckInDoor.track_check_in("check_in_undone", build, socket, %{"method" => row.method, "day" => row.day})
          AutogenesisWeb.BuildChannel.CheckInDoor.check_in_changed(build, row.member_key)
          {:reply, {:ok, %{"check_in" => Autogenesis.CheckIns.host_payload(build, params["day"] || row.day)}}, socket}

        _ ->
          {:reply, {:error, %{code: "not_found", message: "That check-in isn't there any more."}}, socket}
      end
    end)
  end

  def handle_in(event, _params, socket)
      when event in ~w(check_in_scan check_in_member check_in_walk_in check_in_party check_in_undo) do
    {:reply, {:error, %{code: "bad_request", message: "That didn't come through."}}, socket}
  end

  # ====================================================================
  # DATE POLL — the platform half of the one-node DatePoll component
  # (events pivot, "tbd" pages: the date is still being picked).
  # ====================================================================
  # Voting is open to any joined member/guest: one row per (voter, date),
  # enforced with unique_by on a server-built voter_key so a double-tap or a
  # hostile client can never stack votes; retracting deletes the caller's own
  # row only (own_only + the same voter_key match). The named collection must
  # belong to an actual DatePoll node — the standard closed allowlist for an
  # open component write path. The AST never wires any of this.
  #
  # LOCK-IN is the bridge that upgrades a "tbd" page to "dated": owner-only,
  # and it goes through Sandbox.set_lifecycle — the ONE sanctioned path from
  # page interaction to the platform lifecycle field. The poll only ever
  # PROPOSES; the owner's explicit tap DECIDES. Generated logic never touches
  # schedule truth (doctrine).

  def handle_in("date_poll_vote", %{"collection" => collection, "date" => date} = params, socket)
      when is_binary(collection) and is_binary(date) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :dispatch)
    on? = params["on"] != false

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Join the event to vote on a date."}},
         socket}

      # A NAME AND AN EMAIL (owner, Sep 25 2026), like Going: "haven't voted"
      # needs real people, and a voter hears the day that is picked. Taking a
      # vote back asks nothing.
      on? and AutogenesisWeb.BuildChannel.Access.unnamed_guest?(socket, build_id) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "date_vote", "name", "Add your name so the host knows who voted.")

      on? and AutogenesisWeb.BuildChannel.Access.link_guest?(socket) and
          not AutogenesisWeb.BuildChannel.Access.reachable_guest?(socket, build_id) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "date_vote", "email", "Leave an email so you hear which day is picked.")

      # MULTIDAY-PLAN §5: a day or a first/last range – the one table in
      # ComponentReference says which, and why not when it is neither.
      not AutogenesisWeb.BuildChannel.Writes.valid_date_poll_option?(date) ->
        {:reply, {:error, %{message: AutogenesisWeb.BuildChannel.Writes.date_poll_option_error(date)}}, socket}

      # WALK-LOG Journey 30: the day is decided – a guest voted on a weekend
      # after the host had locked another in. Once the event has its day (a
      # lock-in makes it dated) the vote is closed, as the place vote's own
      # door closes (`PlaceVote.open?`); a series' round votes again each
      # round, and an event with no time shape yet is left as it was.
      on? and build.lifecycle in ["dated", "multiple-day"] ->
        {:reply, {:error, %{code: "closed", message: "The date is set – the vote is closed."}}, socket}

      String.trim(collection) not in AutogenesisWeb.BuildChannel.Writes.date_poll_collections(ast) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event has no date poll with that name."}},
         socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        voter_key = "#{member_id}:#{date}"

        action =
          if on? do
            %{
              "type" => "collection_insert",
              "collection" => String.trim(collection),
              "unique_by" => "voter_key",
              "value_source" => %{
                "date" => date,
                "voter_key" => voter_key,
                "name" => socket.assigns[:caller_name] || "Guest"
              }
            }
          else
            %{
              "type" => "collection_delete",
              "collection" => String.trim(collection),
              "match" => %{"voter_key" => voter_key},
              "own_only" => true
            }
          end

        # A vote that LANDED is taking part; a junk date or a poll that isn't
        # there never reaches this line (Writes.record_if_ok/3).
        socket
        |> AutogenesisWeb.BuildChannel.Writes.run_component_write(build, ast, action)
        |> AutogenesisWeb.BuildChannel.Writes.record_if_ok(socket, build)
    end
  end

  # ── PEER-TO-PEER: paying the person you owe ───────────────────────────────
  #
  # P2P-PLAN §1. `Settlement` works out the fewest payments that square everyone
  # up, and then stopped: the debtor left the event to pay, came back, and
  # tapped "Mark paid". Every half of the handoff already existed —
  # `pay_capability/5` resolves the payee's handles, `capability_allowed?` makes
  # shared membership the consent, and the client's `_payMember` opens the deep
  # link or offers the picker — and nothing ever reached them, because the only
  # door was a `pay_member` ACTION a page had to declare, and not one template
  # in the corpus ever did.
  #
  # A RESERVED EVENT rather than a synthesized action, for the same reason
  # claim_assign is one: the component already knows both parties and the
  # amount, this is platform behaviour on a platform component, and THE PAYER IS
  # THE SERVER'S TO DECIDE. The client names only who is being paid; who is
  # paying is this socket, always.
  def handle_in("pay_member_intent", %{"member" => member} = params, socket)
      when is_binary(member) and member != "" do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    build = Sandbox.get_build!(build_id)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :dispatch)
    mode = if params["mode"] == "request", do: "request", else: "pay"

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Join the event first."}}, socket}

      to_string(member_id) == member ->
        {:reply, {:error, %{message: "That one is yours already."}}, socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        # MemberProfile.resolve_payment/2 does the authorizing inside
        # pay_capability: no handles at all unless the payee is in a settle-up
        # transfer with this caller (or, on a page without one, both are
        # members and the guest list shows them), within a rate limit. So this
        # handler cannot widen the policy, only reach it.
        viewer = %{"caller_id" => member_id, "build_id" => build_id}
        effect = AutogenesisWeb.BuildChannel.Access.pay_capability(viewer, member, params["amount"], params["memo"], mode)

        # Reaching somebody to pay is taking part — once it actually reached them.
        if effect["available"], do: AutogenesisWeb.BuildChannel.Writes.ensure_account_member(socket, build)

        # IN THE REPLY, not pushed (CLEANUP-PLAN §9 live bug "the Pay chip does
        # nothing"): the app never listened for a pushed `pay_member`, and a
        # tapped action's effects already come back this way – the one path
        # `_payMember` was written for.
        {:reply, {:ok, %{"effects" => AutogenesisWeb.ChannelSerializers.effects([{:capability, effect}])}}, socket}
    end
  end

  def handle_in("pay_member_intent", _params, socket),
    do: {:reply, {:error, %{message: "Who are you paying?"}}, socket}

  def handle_in("date_poll_vote", _params, socket) do
    {:reply, {:error, %{message: "collection and date required"}}, socket}
  end

  def handle_in("date_poll_lock", %{"date" => date}, socket) when is_binary(date) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply,
         {:error, %{code: "forbidden", message: "Only a host can lock in the date."}}, socket}

      not AutogenesisWeb.BuildChannel.Writes.valid_date_poll_option?(date) ->
        {:reply, {:error, %{message: AutogenesisWeb.BuildChannel.Writes.date_poll_option_error(date)}}, socket}

      true ->
        # Who voted, read while the date is still open (`Scheduling.voters/1`
        # reads a `tbd` event only) – the people the lock-in tells.
        {_instrument, voters} = Autogenesis.Scheduling.voters(build)

        # MULTIDAY-PLAN §5: a range locks in a several-day event – dated, the
        # first day AND the last, in the one set_lifecycle write. `date` is the
        # first day from here on: the room line, the date_target mirror and
        # the reply all speak of the day it starts.
        case AutogenesisWeb.BuildChannel.Writes.lock_date_poll(build_id, date, user_id) do
          {:ok, updated, date, last_day} ->
            # Every open socket repaints the page's platform shape (the
            # countdown arc arms, the rail moves it into the river) without a
            # rejoin — same push visibility changes use.
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:lifecycle_changed, updated})

            # ALERTS-PLAN §2: the one bridge from page interaction to the
            # lifecycle field is also the room's clearest fact — everyone who
            # voted wants to know which day won, and the page alone only tells
            # whoever opens it next.
            Autogenesis.Room.say(updated, "poll", %{date: date})

            # DATE MIRROR (template sweep, Sep 2026): the platform lifecycle is
            # not readable from generated logic ($context carries no lifecycle),
            # so a "tbd" page could never light up its date-dependent sections
            # after lock-in — the doctrine promised it, nothing delivered it. A
            # DatePoll may name ONE seeded state key in "date_target"; the same
            # owner tap that decides the lifecycle also writes the locked ISO
            # date there, through the ordinary owner-context executor path.
            # Still exactly one bridge (the lock), still platform-authored:
            # the AST declares WHERE the date lands, never writes it itself.
            AutogenesisWeb.BuildChannel.Writes.mirror_locked_date(socket, build, ast, date)

            if updated.lifecycle == "recurring" do
              # ROUND-DAY-PLAN §3: this ROUND's day. The vote stays on the page
              # (hidden while the round has its day) and opens again with the
              # next round's days, so nothing comes off here.
              {:reply,
               {:ok, %{"lifecycle" => "recurring", "lifecycle_param" => updated.lifecycle_param, "next_date" => date}},
               socket}
            else
              # GROUP-PICKS: the day is decided, so the platform's "Still open"
              # vote comes off (a model-written poll stays). The lock-in IS the
              # host's answer to those votes, so it does not ask about them.
              Autogenesis.GroupPicks.sync(build_id, user_id, confirm_retract: true)
              AutogenesisWeb.BuildChannel.Components.push_draft_if_open(build_id)

              # WALK-LOG Journey 30: a voter left an email "so you hear which
              # day is picked" – this is that day, once, to each of them (their
              # own address only: GuestConfirm's consent rule; the host, who
              # just tapped it, is never told).
              told = Enum.reject(voters, &(&1 == to_string(user_id)))
              Enum.each(told, &Autogenesis.GuestConfirm.send(updated, &1, "picked"))
              Autogenesis.Funnel.track("date_lock_voters_told", %{build_id: build_id, user_id: user_id, props: %{"voters" => length(told)}})

              # ...and it is on the desk's Done, which says everything that
              # goes out shows there: three lock-in emails went and Done said
              # "Nothing yet" (walk, Journey 34). The host's own send – the tap
              # was theirs – in the words the voters got.
              if told != [] do
                AutogenesisWeb.BuildChannel.Access.log_broadcast(
                  build_id,
                  user_id,
                  Autogenesis.Words.text(updated, "rsvp.email.picked", Autogenesis.GuestConfirm.fact_vars(updated)),
                  "voters",
                  length(told),
                  ["email"]
                )
              end

              {:reply,
               {:ok,
                %{
                  "lifecycle" => "dated",
                  "lifecycle_param" => date,
                  # nil when a single day was locked in.
                  "last_day" => last_day,
                  # A tbd event's schedule was seeded with no date to anchor on,
                  # so it sits on whatever day the page was first opened. Locking
                  # one in is exactly when to offer to drag it across — and it is
                  # the case a host would otherwise never think to check.
                  "plan" => Autogenesis.Agenda.plan_shift(build, updated)
                }
                # …and "Tell everyone?", as the place's lock-in asks
                # (WALK-LOG Journey 30): the day is the news.
                |> Map.merge(AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, updated))}, socket}
            end

          {:error, message} when is_binary(message) ->
            {:reply, {:error, %{message: message}}, socket}

          {:error, _} ->
            {:reply, {:error, %{message: "Couldn't lock the date in – try again."}}, socket}
        end
    end
  end

  def handle_in("date_poll_lock", _params, socket) do
    {:reply, {:error, %{message: "date required"}}, socket}
  end

  # ====================================================================
  # SLOT LOCK — DatePoll's lock-in, for the OTHER scheduling question.
  # ====================================================================
  # DatePoll answers "which DATE shall we meet on" and its lock upgrades the
  # page to `dated`. AvailabilityGrid answers "which repeating SLOT works for
  # all of us", and until now it could only ever COMPUTE the answer: the grid
  # showed four of four on a Wednesday and the page's copy had to ask a human
  # to go and set the cadence somewhere else. A page that finds the answer and
  # cannot apply it is the fair description of that gap, and a band-practice
  # exemplar made it impossible to miss.
  #
  # So this is the SECOND bridge from page interaction to the lifecycle field,
  # and it is deliberately the same shape as the first: host-gated, one tap,
  # the platform writes the lifecycle and the AST only declares WHERE the
  # decision lands. The slot's DAY is the whole payload the platform reads —
  # time-of-day is page content, exactly as Cadence's moduledoc says ("the
  # platform schedules days, the page describes hours").
  def handle_in("slot_lock", %{"slot" => slot}, socket) when is_binary(slot) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can settle the slot."}},
         socket}

      is_nil(AutogenesisWeb.BuildChannel.Writes.slot_weekday(slot)) ->
        {:reply,
         {:error,
          %{
            message:
              "That slot has no weekday in it, so there is no repeat to settle. " <>
                "A grid whose columns are days of the week can be locked in; one whose " <>
                "columns are times on a single day cannot."
          }}, socket}

      true ->
        cadence = "weekly:" <> AutogenesisWeb.BuildChannel.Writes.slot_weekday(slot)

        case Autogenesis.Sandbox.set_lifecycle(build_id, "recurring", cadence) do
          {:ok, updated} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:lifecycle_changed, updated})
            AutogenesisWeb.BuildChannel.Writes.mirror_locked_slot(socket, build, ast, slot)
            # GROUP-PICKS: the night is decided; our vote comes off, as on date_poll_lock.
            Autogenesis.GroupPicks.sync(build_id, user_id, confirm_retract: true)
            AutogenesisWeb.BuildChannel.Components.push_draft_if_open(build_id)
            {:reply, {:ok, %{"lifecycle" => "recurring", "lifecycle_param" => cadence}}, socket}

          {:error, _} ->
            {:reply, {:error, %{message: "Couldn't settle the slot – try again."}}, socket}
        end
    end
  end

  def handle_in("slot_lock", _params, socket) do
    {:reply, {:error, %{message: "slot required"}}, socket}
  end

  # ====================================================================
  # POLL LOCK — the THIRD bridge from page interaction to a platform field.
  # ====================================================================
  # DatePoll's lock-in settles the date and AvailabilityGrid's settles the
  # cadence; a vote over PLACES settles the venue, which is the same kind of
  # fact and was the one the platform could not see. A page could decide
  # "we're going to Brighton" only into a $state key of its own, while the
  # map, the address gate, the .ics, the day-before push and the calendar all
  # read $context.event — so the host retyped it in Event details, which is
  # the double-entry the doctrine bans everywhere else.
  #
  # THE TAP NAMES A ROW; THE SERVER READS WHAT IS IN IT. The option id is all
  # the client sends — the venue, street and coordinates are resolved from the
  # rows the pointer declares, exactly as claim_assign resolves a name from
  # the roster rather than accepting one. And the write goes through
  # Sandbox.set_event_details/2, the SAME writer the details sheet uses, so
  # the announce watermark, the RFC 5545 revision bump, the desk row and the
  # .ics update all come for free rather than being reimplemented here.
  #
  # THE TAP SAYS WHICH VOTE (COMPONENT-CONTRACT-PLAN §3b). An event may carry
  # several votes, so the lock names its vote by the options list ("poll"),
  # and only the one vote that settles the place can be locked in here – a
  # lock fired from the film poll must never make a film the venue.
  def handle_in("poll_lock", %{"option" => option, "poll" => poll}, socket)
      when is_binary(option) and is_binary(poll) do
    build_id = socket.assigns.build_id
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can settle the place."}},
         socket}

      not match?(%{settles: :place}, Autogenesis.Poll.find(ast, poll)) ->
        {:reply,
         {:error,
          %{
            message:
              "This vote doesn't settle the place. A poll that decides where it happens " <>
                ~s|declares "settles": "place" in its pointer.|
          }}, socket}

      true ->
        case Autogenesis.Poll.place_for(build, poll, option) do
          {:ok, place} ->
            # The event's place is ONE column — a location map of
            # {name, address, lat, lon} — so this is a whole replacement, and
            # that is the right semantics: a new venue has a new address, and
            # keeping the old street beside a new name would be worse than
            # losing it. Build.clean_location trims, caps and drops the blanks,
            # and Sandbox's own geocoder fills lat/lon from an address when the
            # row carried none.
            attrs = %{
              "location" => %{
                "name" => place.venue,
                "address" => place.address,
                "lat" => place.lat,
                "lon" => place.lon
              }
            }

            case Sandbox.set_event_details(build_id, attrs) do
              {:ok, updated} ->
                AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:details_changed, updated})

                # GROUP-PICKS: the place is decided; our vote comes off, as on
                # date_poll_lock (its `hidden_when` still covers the moment
                # between the write and the swap).
                Autogenesis.GroupPicks.sync(build_id, socket.assigns[:user_id], confirm_retract: true)
                AutogenesisWeb.BuildChannel.Components.push_draft_if_open(build_id)

                {:reply,
                 {:ok, Map.merge(%{"venue" => place.venue}, AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, updated))}, socket}

              _ ->
                {:reply, {:error, %{message: "Couldn't settle the place – try again."}}, socket}
            end

          :error ->
            {:reply,
             {:error, %{message: "That option has no place on it to settle."}}, socket}
        end
    end
  end

  def handle_in("poll_lock", _params, socket) do
    {:reply, {:error, %{message: "option and poll required"}}, socket}
  end

  # ====================================================================
  # THE PLACE VOTE — a platform primitive (owner, Sep 25 2026).
  # ====================================================================
  # `PlaceVote` is the place's DatePoll: the page declares where the rows go
  # and the platform writes every one of them – a place put up, a vote cast
  # or taken back, a suggestion taken down, and the host's lock-in, which is
  # the THIRD bridge from page interaction to a platform field (the venue),
  # through the details sheet's own writer. `poll_lock` above stays for pages
  # whose place vote predates this. Bodies: BuildChannel.PlaceVotes.
  def handle_in("place_vote_suggest", %{"collection" => collection} = params, socket) when is_binary(collection),
    do: AutogenesisWeb.BuildChannel.PlaceVotes.suggest(socket, collection, params["place"])

  def handle_in("place_vote_suggest", _params, socket),
    do: {:reply, {:error, %{message: "collection and place required"}}, socket}

  def handle_in("place_vote_vote", %{"collection" => collection, "option" => option} = params, socket)
      when is_binary(collection) and is_binary(option),
      do: AutogenesisWeb.BuildChannel.PlaceVotes.vote(socket, collection, option, params["on"] != false)

  def handle_in("place_vote_vote", _params, socket),
    do: {:reply, {:error, %{message: "collection and option required"}}, socket}

  def handle_in("place_vote_remove", %{"collection" => collection, "option" => option}, socket)
      when is_binary(collection) and is_binary(option),
      do: AutogenesisWeb.BuildChannel.PlaceVotes.remove(socket, collection, option)

  def handle_in("place_vote_remove", _params, socket),
    do: {:reply, {:error, %{message: "collection and option required"}}, socket}

  def handle_in("place_vote_lock", %{"collection" => collection, "option" => option}, socket)
      when is_binary(collection) and is_binary(option),
      do: AutogenesisWeb.BuildChannel.PlaceVotes.lock(socket, collection, option)

  def handle_in("place_vote_lock", _params, socket),
    do: {:reply, {:error, %{message: "collection and option required"}}, socket}

  # ====================================================================
  # WHEN — the host's edit of the platform's time fact (ROUNDS-PLAN §1).
  # ====================================================================
  # Platform chrome (the Event details sheet, the NextUp block's host
  # editor), not page interaction: lock-in stays the one bridge from the
  # page. A dated event moves its date; a recurring one changes its cadence
  # and/or declares the NEXT occurrence when it differs from the cadence
  # ("this month we meet on the 12th"). Every consumer re-projects from
  # Autogenesis.Occurrence, so the rail, the countdown, the reminders, the
  # .ics and the rollover all follow the one write.
  def handle_in("set_when", params, socket) when is_map(params) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)
    attrs = Map.take(params, ["date", "cadence", "next_date", "ends_on", "deadline"])
    staging? = AutogenesisWeb.BuildChannel.StagedSettings.staging?(socket, build, params)

    # In the panel a new first day waits for Save, so the last day is judged
    # against the event as the waiting changes leave it (WALK-LOG Journey 31:
    # "Pick the first day before the last one" was measured against the SAVED
    # first day, refusing a Fri–Sun trip whose Friday was picked a moment
    # before).
    basis =
      if staging?,
        do: AutogenesisWeb.BuildChannel.StagedSettings.preview(build, Autogenesis.Builds.Draft.get(build_id)),
        else: build

    # MULTIDAY-PLAN §1: on a DATED event "ends_on" is its last day – a real
    # date, not before the first day (the one this edit moves to, if it moves
    # it), not past, and inside Build.max_span_days/0. The one rule Ask Mimi's
    # card and the desk ask too (FactChange.last_day_refusal/3).
    last_day_refusal =
      if basis.lifecycle == "dated" and is_binary(attrs["ends_on"]) and attrs["ends_on"] != "" do
        if AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(attrs["ends_on"]),
          do: Autogenesis.FactChange.last_day_refusal(basis, attrs, Autogenesis.FactChange.owner_today(build)),
          else: "That isn't a date."
      end

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can change when it happens."}}, socket}

      is_binary(attrs["date"]) and attrs["date"] != "" and not AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(String.slice(attrs["date"], 0, 10)) ->
        {:reply, {:error, %{message: "That isn't a date."}}, socket}

      # A DRIVE IS TWO-FOLD. The deadline is the goal shape's param, and it is
      # OPTIONAL — "" clears it and the drive runs on to its target with no
      # day. Shape only, like "date" and unlike "next_date"/"ends_on": a day
      # already past is a fact about a drive that missed its cutoff, not an
      # accident to refuse.
      is_binary(attrs["deadline"]) and attrs["deadline"] != "" and
          not AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(String.slice(attrs["deadline"], 0, 10)) ->
        {:reply, {:error, %{message: "That isn't a date."}}, socket}

      is_binary(attrs["next_date"]) and attrs["next_date"] != "" and
          (not AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(attrs["next_date"]) or AutogenesisWeb.BuildChannel.Components.past_date?(attrs["next_date"], socket)) ->
        {:reply, {:error, %{message: "Pick a date that hasn't passed."}}, socket}

      is_binary(attrs["cadence"]) and attrs["cadence"] != "" and not Autogenesis.Cadence.valid?(attrs["cadence"]) ->
        {:reply, {:error, %{message: "That isn't a cadence Mimi knows."}}, socket}

      is_binary(last_day_refusal) ->
        {:reply, {:error, %{message: last_day_refusal}}, socket}

      # SERIES-END §1. A last day in the past would end the series the moment
      # it was set, which is a way to delete an event by accident rather than
      # a way to plan one.
      is_binary(attrs["ends_on"]) and attrs["ends_on"] != "" and
          (not AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(attrs["ends_on"]) or AutogenesisWeb.BuildChannel.Components.past_date?(attrs["ends_on"], socket)) ->
        {:reply, {:error, %{message: "Pick a last day that hasn't passed."}}, socket}

      # ONE-PANEL-PLAN §4: in the panel it waits for Save – checked against
      # the event as the host's other waiting changes would leave it.
      staging? ->
        shown = basis

        if Sandbox.when_changes(shown, attrs) == %{},
          do: {:reply, {:error, %{message: "Nothing to change for this kind of event."}}, socket},
          else: AutogenesisWeb.BuildChannel.StagedSettings.stage(socket, build, "set_when", attrs)

      true ->
        case Sandbox.set_when(build_id, attrs) do
          {:ok, updated} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:lifecycle_changed, updated})
            # MULTIDAY-PLAN §8: a dated last day set, moved or cleared rides
            # this row with the span it now has.
            Autogenesis.FactChange.track(
              "fact_change_applied",
              build,
              user_id,
              attrs,
              Map.merge(%{"door" => "settings_form"}, Autogenesis.FactChange.last_day_props(build, updated, attrs))
            )

            # GROUP-PICKS: a day set here ends "the group picks the day". Our
            # vote comes off only while nobody has answered it.
            Autogenesis.GroupPicks.sync(build_id, user_id)

            # ROUND-DAY-PLAN §5: a floating round's day, set by hand.
            with d when is_binary(d) and d != "" <- attrs["next_date"],
                 %Date{} = day <- Autogenesis.Occurrence.date_of(d) do
              Autogenesis.RoundOff.track_day_set(updated, day, "host", user_id)
            end

            {:reply,
             {:ok,
              %{
                "build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket),
                # THE PLAN STAYED BEHIND. Seed macros expand once, so moving
                # the date leaves the run of show on the old day — two answers
                # to "when is this" on one page. Computed HERE because this is
                # the one place both dates exist; the host is asked, and taps.
                "plan" => Autogenesis.Agenda.plan_shift(build, updated)
              }
              |> Map.merge(AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, updated))}, socket}

          {:error, :nothing_to_change} ->
            {:reply, {:error, %{message: "Nothing to change for this kind of event."}}, socket}

          {:error, _} ->
            {:reply, {:error, %{message: "Couldn't save when it happens – try again."}}, socket}
        end
    end
  end

  # GROUP-PICKS (2026-09-13) — "THE GROUP PICKS", AS AN EVENT FACT.
  #
  # The one door Event details and edit mode's catalog share for switching
  # the day or the place between "decided" and "the group picks". It writes
  # the FACT — the lifecycle, or the place-vote column — and the platform
  # follows with the page's vote block (`GroupPicks.sync/3`). A vote block on
  # a page whose event still has a fixed day would contradict the rail, the
  # .ics and the reminders, which is why the catalog no longer inserts one
  # directly.
  #
  #   "day"   => true   dated/unset → tbd; a repeat → tbd deciding the night
  #   "day"   => false  back to decided, with the "date" or "cadence" to use
  #   "place" => true   the place is the group's (a named place is cleared —
  #                     it is exactly what the host just said is not decided)
  #   "place" => false  the host will name it
  #
  # Host-gated (owner or co-host), like `set_when`. Taking away a vote that
  # people have answered comes back as `votes_cast` with the count, and runs
  # only with "confirm_retract" => true.
  def handle_in("set_group_picks", params, socket) when is_map(params) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)

    # ONE-PANEL-PLAN §4: in the panel the switch waits for Save – read
    # against the event as the host's other waiting changes would leave it,
    # and answered votes asked about now, while the host is looking.
    staging? = AutogenesisWeb.BuildChannel.StagedSettings.staging?(socket, build, params)

    shown =
      if staging?,
        do: AutogenesisWeb.BuildChannel.StagedSettings.preview(build, Autogenesis.Builds.Draft.get(build_id)),
        else: build

    with true <- AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) || {:error, :forbidden},
         {:ok, next} <- AutogenesisWeb.BuildChannel.Components.group_picks_next(shown, params),
         nil <-
           if(params["confirm_retract"] == true,
             do: nil,
             else: Autogenesis.GroupPicks.votes_at_stake(shown, next)
           ),
         false <- staging? && :stage do
      cond do
        Map.has_key?(next, :lifecycle) ->
          Sandbox.set_lifecycle(build_id, next.lifecycle, next.lifecycle_param, Enum.filter([day_by: next[:day_by]], &elem(&1, 1)))

          # ROUND-DAY-PLAN §5: the date a host said they would announce, set.
          if build.lifecycle == "tbd" and Sandbox.Build.host_announces?(build) and next.lifecycle == "dated" do
            Autogenesis.FactChange.track("date_announced", build, user_id, nil, %{"door" => params["door"] || "details"})
          end

        # ROUND-DAY-PLAN: only who picks the day changed.
        Map.has_key?(next, :day_by) ->
          Sandbox.set_day_by(build_id, next.day_by)

          Autogenesis.Funnel.track("day_by_set", %{
            user_id: user_id,
            build_id: build_id,
            props: %{"to" => next.day_by, "lifecycle" => build.lifecycle || "", "door" => params["door"] || "details"}
          })

        true ->
          :ok
      end

      if Map.has_key?(next, :place_vote) do
        if next.place_vote and match?(%{"name" => n} when is_binary(n) and n != "", build.location) do
          Sandbox.set_event_details(build_id, %{"location" => nil})
        end

        Autogenesis.GroupPicks.declare_place_vote(build_id, next.place_vote)
      end

      Autogenesis.GroupPicks.sync(build_id, user_id, confirm_retract: true)

      updated = Sandbox.get_build!(build_id)
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:lifecycle_changed, updated})
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:details_changed, updated})

      # From edit mode's catalog the host is looking at their DRAFT, which
      # `sync/3` grafted the vote into — so the draft view is told, the same
      # push a draft_theme tap sends.
      with true <- Autogenesis.Builds.Draft.active?(build_id),
           json when is_binary(json) <-
             Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build_id)),
           {:ok, ast} when is_map(ast) <- Jason.decode(json) do
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:draft_changed, %{build: updated, ast: ast, can_undo: true, can_redo: false}})
      end

      {:reply, {:ok, %{"build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket)}}, socket}
    else
      :stage ->
        AutogenesisWeb.BuildChannel.StagedSettings.stage(socket, build, "set_group_picks", params)

      {:error, :forbidden} ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can change this."}}, socket}

      {:error, message} when is_binary(message) ->
        {:reply, {:error, %{message: message}}, socket}

      {kind, n} when is_binary(kind) and is_integer(n) ->
        {:reply, {:error, %{code: "votes_cast", kind: kind, votes: n, message: "votes_cast"}}, socket}
    end
  end

  # ====================================================================
  # FACT CHANGES FROM WORDS (TIME-SHAPE-PLAN §1).
  # ====================================================================
  # A host asked for a change to the event's platform facts in words — Ask
  # Mimi's card, or the edit box outside a draft — and is looking at the card
  # before tapping. `preview_fact_change` checks it and returns the words the
  # card shows; `apply_fact_change` writes it through `Autogenesis.FactChange`,
  # the same writers Settings uses. A shape change that needs the page rebuilt
  # starts that rebuild here — live, or into the draft when one is open, which
  # is the door deciding and not the change.
  #
  # Host-gated; `visibility` and `shape` are the owner's, like every existing
  # writer of those two columns. A shape that is a different occasion comes
  # back as `code: "clone"` with the shape, and the client offers Run it again.
  def handle_in("preview_fact_change", %{"change" => raw} = params, socket) when is_map(raw) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    door = AutogenesisWeb.BuildChannel.Hosting.fact_door(params)
    user_id = socket.assigns[:user_id]

    with :ok <- AutogenesisWeb.BuildChannel.Hosting.fact_change_gate(socket, build, raw),
         {:ok, change} <- Autogenesis.FactChange.normalize(build, raw) do
      if Autogenesis.FactChange.empty?(change) do
        Autogenesis.FactChange.track("fact_change_refused", build, user_id, raw, %{"door" => door, "code" => "same", "step" => "preview"})
        {:reply, {:error, %{code: "same", message: "That's already how it is."}}, socket}
      else
        Autogenesis.FactChange.track("fact_change_offered", build, user_id, change, %{"door" => door})
        {:reply, {:ok, %{"change" => change, "confirm" => Autogenesis.FactChange.confirm(build, change)}}, socket}
      end
    else
      reply ->
        AutogenesisWeb.BuildChannel.Hosting.track_fact_refusal(reply, build, user_id, raw, door, "preview")
        AutogenesisWeb.BuildChannel.Hosting.fact_change_refusal(reply, socket)
    end
  end

  def handle_in("preview_fact_change", _params, socket) do
    {:reply, {:error, %{message: "change required"}}, socket}
  end

  def handle_in("apply_fact_change", %{"change" => raw} = params, socket) when is_map(raw) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    door = AutogenesisWeb.BuildChannel.Hosting.fact_door(params)

    opts =
      [confirm_retract: params["confirm_retract"] == true, door: door] ++
        if(build.owner_id == user_id,
          do: [owner_locale: (socket.assigns[:caller_locale_ctx] || %{})["caller_locale"]],
          else: []
        )

    with :ok <- AutogenesisWeb.BuildChannel.Hosting.fact_change_gate(socket, build, raw),
         false <- AutogenesisWeb.BuildChannel.StagedSettings.staging?(socket, build, params) && :stage,
         {:ok, change} when map_size(change) > 0 <- Autogenesis.FactChange.normalize(build, raw),
         {:ok, updated, info} <- Autogenesis.FactChange.apply(build, change, user_id, opts) do
      AutogenesisWeb.BuildChannel.Components.push_draft_if_open(build.id)
      rebuilding =AutogenesisWeb.BuildChannel.Hosting.rebuild_for_shape(updated, info["page"])

      {:reply,
       {:ok,
        %{
          "build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket),
          "lines" => Autogenesis.FactChange.describe(build, change),
          "plan" => if(Map.has_key?(change, "date"), do: Autogenesis.Agenda.plan_shift(build, updated)),
          "round_closed" => info["round_closed"],
          "rebuilding" => rebuilding,
          # Made it invite-only: how many came by the link, so this door asks
          # the People sheet's "keep them?" too (FactChange.link_review_count/3).
          "link_participants" => info["link_participants"] || 0
        }
        |> Map.merge(AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, updated))}, socket}
    else
      # ONE-PANEL-PLAN §4: in the panel a fact change waits for Save in the
      # draft's facts – the edit box's own staging, which already carries a
      # shape change's page rebuild and holds a change Save cannot write.
      :stage ->
        AutogenesisWeb.BuildChannel.StagedSettings.stage_fact_change(socket, build, raw)

      {:ok, %{}} = same ->
        AutogenesisWeb.BuildChannel.Hosting.track_fact_refusal(same, build, user_id, raw, door, "apply")
        {:reply, {:error, %{code: "same", message: "That's already how it is."}}, socket}

      reply ->
        AutogenesisWeb.BuildChannel.Hosting.track_fact_refusal(reply, build, user_id, raw, door, "apply")
        AutogenesisWeb.BuildChannel.Hosting.fact_change_refusal(reply, socket)
    end
  end

  def handle_in("apply_fact_change", _params, socket) do
    {:reply, {:error, %{message: "change required"}}, socket}
  end

  # What the event's shape can become, and how (TIME-SHAPE-PLAN §3): each
  # shape classified as in place, via the group's vote, still free while the
  # event is fresh, or a copy — plus the cadences that keep the event's own
  # day as a meeting. Settings draws its "what kind of event" choices from
  # this, so the picker never offers a move the server would refuse.
  def handle_in("shape_options", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      today = Autogenesis.FactChange.owner_today(build)

      {:reply,
       {:ok,
        %{
          "shape" => build.lifecycle,
          "fresh" => Autogenesis.ShapeChange.fresh?(build),
          "over" => Autogenesis.ShapeChange.over?(build, today),
          # An event added as a past one keeps its date editable (FactChange's
          # date check exempts it), so Settings needs to know which it is.
          "retro" => Map.get(build, :retro) == true,
          "moves" =>
            Map.new(Autogenesis.ShapeChange.shapes(), fn to ->
              {to, to |> then(&Autogenesis.ShapeChange.classify(build, &1, today)) |> Atom.to_string()}
            end),
          "cadences" => Autogenesis.ShapeChange.cadences_for(build)
        }}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the event."}}, socket}
    end
  end

  # ====================================================================
  # RSVP — the platform half of the Rsvp component (HOST-PLAN §1).
  # ====================================================================
  # The response is an AUDIENCE fact: it lives on an `rsvps` row keyed by the
  # unified member id, never in generated $state. Any joined member or NAMED
  # guest answers for themselves (a nameless guest is asked for a name
  # first — the lazy-identity rule from PIVOT-PLAN P1: the ask comes at the
  # first identity-bearing act, and an RSVP is one). Hosts (owner / co-host)
  # can close/open answers and answer for someone else ("the aunt who
  # texted"). Every write broadcasts rsvp_changed so open clients repaint.
  # Spam-guarded like dispatch. The AST wires none of this.

  # SEAT-PLAN §2 — THE HOST PUTS SOMEONE IN A SEAT.
  #
  # A claim list is the page's own data and a guest claims through the page's
  # own action, stamped with their identity by the executor. The one thing
  # that cannot work that way is the host assigning SOMEBODY ELSE: the name
  # would have to come from the client, and a claim you can write under
  # another person's name is not a claim. So it is a reserved, host-gated
  # event that resolves the name from the roster server-side.
  #
  # It writes through the DECLARED `claims` pointer — never a collection the
  # client names — which is the same rule `date_poll_vote` follows, and the
  # reason the pointer had to exist before seating could.
  def handle_in("claim_assign", %{"item" => item} = params, socket)
      when is_binary(item) or is_integer(item) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    # DAYS-AND-SLOTS-PLAN §B7: a page may have several lists; "list" names
    # which (its source), and an older client that sends none gets the first.
    spec =
      (is_binary(params["list"]) && Autogenesis.Claims.spec_for(ast, params["list"])) ||
        Autogenesis.Claims.spec(ast)

    member_key = AutogenesisWeb.BuildChannel.Components.presence(params["member_key"])

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can seat someone."}}, socket}

      is_nil(spec) ->
        {:reply, {:error, %{code: "no_claims", message: "This event has no list to assign from."}}, socket}

      is_nil(member_key) and is_nil(AutogenesisWeb.BuildChannel.Components.presence(params["claim_id"])) ->
        {:reply, {:error, %{message: "member_key or claim_id required"}}, socket}

      true ->
        name = member_key && AutogenesisWeb.BuildChannel.Components.member_display_name(build, member_key)

        AutogenesisWeb.BuildChannel.Writes.run_component_write(socket, build, ast, fn current ->
          AutogenesisWeb.BuildChannel.Components.claim_assign_action(spec, ast, build.id, current, to_string(item), member_key, name, AutogenesisWeb.BuildChannel.Components.presence(params["claim_id"]))
        end)
    end
  end

  def handle_in("claim_assign", _params, socket) do
    {:reply, {:error, %{message: "item required"}}, socket}
  end

  def handle_in("rsvp_set", params, socket) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    build = Sandbox.get_build!(build_id)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :dispatch)

    participant =
      if is_binary(member_id), do: Autogenesis.Participants.get(build_id, member_id), else: nil

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Join the event to RSVP."}}, socket}

      # A page still open after a ban (the {:access_ended, _} close raced, or
      # missed this node): the answer is the door, not a seat.
      Autogenesis.EventBans.banned?(build_id, member_id) ->
        AutogenesisWeb.BuildChannel.Members.refuse(socket)

      # A guest must be NAMED: an anonymous token can't hold a seat.
      is_binary(member_id) and is_nil(participant) ->
        {:reply,
         {:error, %{code: "name_required", message: "Add your name so the host knows who's coming."}},
         socket}

      # A GOING IS A GOING (owner, Oct 2 2026; walk Journey 14). A going or
      # maybe from a guest with no email used to be REFUSED until they left
      # one, and "Not now" dropped the answer without a word – a guest
      # bringing the pie counted as not answering on the desk, the home card
      # and Run it again. The answer is written; the reply says `ask_email`
      # and the app asks once, optionally. Without an address they simply get
      # what the event page and the chat give them (DELIVERY-MATRIX).

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        # An account's RSVP is taking part (Sandbox.record_participation/2):
        # on the list as "link" unless they were already a member.
        AutogenesisWeb.BuildChannel.Writes.ensure_account_member(socket, build)

        case Autogenesis.Rsvps.item_key_of(params) do
          "" ->
            key = to_string(member_id)
            result = write_rsvp(rsvp_ctx(socket), build, key, params, key, false)

            # UX-AUDIT-3 M6: "every week", the guest's own, before the reply
            # so the payload it carries already says so.
            result = AutogenesisWeb.BuildChannel.Components.apply_every(build, key, params, result)

            socket
            |> AutogenesisWeb.BuildChannel.Components.reply_rsvp(build, key, result)
            |> AutogenesisWeb.BuildChannel.Components.ask_email(participant, params["status"])

          item ->
            AutogenesisWeb.BuildChannel.Components.write_item_rsvp(socket, build, to_string(member_id), item, params, to_string(member_id))
        end
    end
  end

  # A host answers on someone's behalf. `member_key` is a roster unified id.
  def handle_in("rsvp_set_for", %{"member_key" => key} = params, socket) when is_binary(key) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can answer for someone else."}}, socket}

      not AutogenesisWeb.BuildChannel.Components.roster_member?(build, key) ->
        {:reply, {:error, %{code: "not_found", message: "That person isn't on the guest list."}}, socket}

      true ->
        case Autogenesis.Rsvps.item_key_of(params) do
          "" ->
            AutogenesisWeb.BuildChannel.Components.reply_rsvp(
              socket,
              build,
              key,
              write_rsvp(rsvp_ctx(socket), build, key, params, to_string(user_id), true)
            )

          item ->
            AutogenesisWeb.BuildChannel.Components.write_item_rsvp(socket, build, key, item, params, to_string(user_id))
        end
    end
  end

  def handle_in("rsvp_set_for", _params, socket) do
    {:reply, {:error, %{message: "member_key required"}}, socket}
  end

  # UX-AUDIT-4 M4 — "ADD SOMEONE BY NAME". A phoned-in booking or a yes at the
  # school gate goes on the list with the host's answer, through the one RSVP
  # write path, and receives nothing unless a contact rides along. People's
  # form and Ask Mimi's card ("door" => "ask_mimi") both land here. Any host.
  def handle_in("add_by_name", params, socket) when is_map(params) do
    AutogenesisWeb.BuildChannel.People.add_by_name(socket, params)
  end

  # UX-AUDIT-4 M4: a contact, later, for somebody added by name – they become
  # an ordinary invitee and the invitation goes out then.
  def handle_in("add_guest_contact", params, socket) do
    AutogenesisWeb.BuildChannel.People.add_contact(socket, params)
  end

  # UX-AUDIT-4 M2: a host's corrected address for a bounced guest record –
  # it re-sends what never arrived and clears the bounce.
  def handle_in("fix_guest_email", params, socket) do
    AutogenesisWeb.BuildChannel.People.fix_email(socket, params)
  end

  # UX-AUDIT-4 M2: a guest fixes the address THEY gave, from the notice on
  # their event.
  def handle_in("fix_my_email", params, socket) do
    AutogenesisWeb.BuildChannel.People.fix_my_email(socket, params)
  end

  # UX-AUDIT-3 M7 — "PAID". On an event with a price, a host ticks who has
  # paid – in People, or at the door. Mimi never handles the money; this is
  # the host's own record, kept where the answers are, read by the download,
  # the door and the desk's "haven't paid" row. Hosts only.
  def handle_in("rsvp_paid", %{"member_key" => key, "paid" => paid} = _params, socket)
      when is_binary(key) and is_boolean(paid) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can mark who has paid."}}, socket}

      not Autogenesis.Rsvps.priced?(build) ->
        {:reply, {:error, %{code: "no_price", message: "This event has no price."}}, socket}

      true ->
        before = Autogenesis.Rsvps.get(build.id, key)

        case Autogenesis.Rsvps.set_paid(build.id, key, paid) do
          {:ok, _} ->
            # UX-AUDIT-6 M3: unticking starts over – nobody is owed back what
            # they never paid.
            if not paid, do: Autogenesis.PaidBack.forget(build.id, key)

            # SETTINGS-PLAN §5: under the chip-in gate, the money arriving IS
            # the host letting them in – one tap, not a tick and an Approve.
            # Only where chip-in was all that held them (the approval gate is
            # still a host's decision about who comes), and only into a seat.
            let_in =
              paid and Autogenesis.Payment.waiting_on_it?(build, before) and
                not Autogenesis.GuestPrivacy.approval?(build)

            # THE LAST SEAT: room and approval as one step (`seat_locked/2`).
            let_in_result =
              if let_in do
                Autogenesis.Rsvps.seat_locked(build.id, fn ->
                  if Autogenesis.Rsvps.full?(build, Autogenesis.Rsvps.counts(build.id), 1 + (before.plus_ones || 0), 0),
                    do: {:error, :full},
                    else: Autogenesis.Rsvps.set_approval(build.id, key, "approved")
                end)
              end

            full? = let_in_result == {:error, :full}

            with {:ok, _} <- let_in_result do
              AutogenesisWeb.BuildChannel.Components.notify_rail(build, key)
              AutogenesisWeb.BuildChannel.Components.mirror_headcount(socket, build)
              AutogenesisWeb.BuildChannel.Components.notify_guest_approved(build, key)
            end

            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:rsvp_changed, build.id})

            Autogenesis.Funnel.track("rsvp_paid_set", %{
              user_id: user_id,
              build_id: build.id,
              props: %{"paid" => paid, "let_in" => let_in and not full?, "chip_in" => Autogenesis.Payment.chip_in?(build)}
            })

            payload = %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, AutogenesisWeb.BuildChannel.Components.socket_identity(socket))}

            # The tick stands either way; a full room is said, not swallowed –
            # the host tapped to let somebody in and nobody was.
            if full? do
              {:reply, {:error, %{code: "full", message: "Marked as paid – but there's no room left. Raise the spots to let them in."}}, socket}
            else
              {:reply, {:ok, payload}, socket}
            end

          _ ->
            {:reply, {:error, %{code: "not_found", message: "They haven't answered yet."}}, socket}
        end
    end
  end

  # ANSWER THE EVENT'S QUESTIONS, without re-answering the RSVP itself
  # (ASKS-PLAN §1). The Going step collects them the first time, but a host
  # can add a question after people have already said yes, and a guest can
  # skip one and come back — both need a write that touches ONLY `answers`.
  # Re-using rsvp_set for that would re-run the approval gate, the waitlist
  # and the capacity check on somebody who has changed nothing about whether
  # they are coming.
  #
  # Deliberately narrow: the caller's OWN row, an existing one (you answer
  # questions about an event you are coming to), the event row and never a
  # session's. Nothing here can change status, plus-ones or a seat.
  def handle_in("rsvp_answer", %{"answers" => %{} = answers}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :dispatch)

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Join the event to answer."}}, socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        key = to_string(member_id)
        ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
        questions = Autogenesis.Asks.questions(ast)

        case Autogenesis.Rsvps.get(build.id, key) do
          nil ->
            {:reply, {:error, %{code: "no_rsvp", message: "Say whether you're coming first."}}, socket}

          %{answers: existing} = _row when questions != [] ->
            # A guest answers only what is put to them: a host-set answer (a
            # race number) is neither theirs to write nor to clear.
            merged =
              (existing || %{})
              |> Map.merge(Autogenesis.Asks.guest_write(existing, answers, questions))
              |> Autogenesis.Asks.normalize_answers(questions)

            case Autogenesis.Rsvps.set(build.id, key, %{"answers" => merged}, key) do
              {:ok, _row} ->
                AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
                {:reply, {:ok, %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, member_id)}}, socket}

              {:error, _} ->
                {:reply, {:error, %{message: "That answer didn't save."}}, socket}
            end

          _ ->
            {:reply, {:error, %{code: "not_asked", message: "This event isn't asking anything."}}, socket}
        end
    end
  end

  def handle_in("rsvp_answer", _params, socket) do
    {:reply, {:error, %{message: "answers required"}}, socket}
  end

  # A HOST ANSWERS FOR A GUEST. The sibling of rsvp_answer, and it exists for
  # the same reason rsvp_answer exists rather than reusing rsvp_set: this
  # changes nothing about whether that person is coming, so it must not touch
  # status, plus-ones, approval, the waitlist or a seat — and `rsvp_set_for`
  # goes through write_rsvp, which reads params["status"] and would clear the
  # answer it was asked to keep.
  #
  # IT CLOSES A CONTRADICTION THE DOCTRINE CARRIED. "A fact about ONE GUEST the
  # organizer needs before the day IS an ask, never hand-rolled" and "a `paid`
  # flag is the OWNER's to flip" both describe "has this guest paid" and named
  # opposite owners — because an ask could only ever be answered by the guest.
  # Now it can be answered by either, so both rules can be true at once.
  #
  # Narrow on purpose, the same four ways: a host only, someone on the roster,
  # an EXISTING row (you answer questions about an event someone is coming to),
  # and the event's own row — never a session's.
  def handle_in("rsvp_answer_for", %{"member_key" => key, "answers" => %{} = answers}, socket)
      when is_binary(key) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can answer for someone else."}},
         socket}

      not AutogenesisWeb.BuildChannel.Components.roster_member?(build, key) ->
        {:reply, {:error, %{code: "not_found", message: "That person isn't on the guest list."}},
         socket}

      true ->
        ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
        questions = Autogenesis.Asks.questions(ast)

        case Autogenesis.Rsvps.get(build.id, key) do
          nil ->
            {:reply,
             {:error, %{code: "no_rsvp", message: "They haven't said whether they're coming yet."}},
             socket}

          %{answers: existing} = _row when questions != [] ->
            merged =
              (existing || %{})
              |> Map.merge(Autogenesis.Asks.normalize_answers(answers, questions))
              |> Autogenesis.Asks.normalize_answers(questions)

            # set_by is the HOST, not the guest — the row records who wrote it.
            case Autogenesis.Rsvps.set(build.id, key, %{"answers" => merged}, to_string(user_id)) do
              {:ok, _row} ->
                AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
                # What they now see ("Race number · 142") – they are told.
                AutogenesisWeb.BuildChannel.Components.notify_host_set(build, key, existing || %{}, merged, questions)
                {:reply, {:ok, %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, user_id)}}, socket}

              {:error, _} ->
                {:reply, {:error, %{message: "That answer didn't save."}}, socket}
            end

          _ ->
            {:reply, {:error, %{code: "not_asked", message: "This event isn't asking anything."}},
             socket}
        end
    end
  end

  def handle_in("rsvp_answer_for", _params, socket) do
    {:reply, {:error, %{message: "member_key and answers required"}}, socket}
  end

  # NUMBER EVERYONE IN ORDER (owner, Sep 30 2026): a host-set NUMBER question
  # (race numbers, tables) gets the next free number for each person coming
  # who has none, in the order they answered – nobody's existing number moves.
  # Each person numbered is told, as when a host fills one in by hand.
  def handle_in("rsvp_number_in_order", %{"key" => qkey}, socket) when is_binary(qkey) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    questions = Autogenesis.Asks.questions(ast)
    q = Enum.find(Autogenesis.Asks.for_host(questions), &(&1["key"] == qkey and &1["kind"] == "number"))

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can number people."}}, socket}

      q == nil ->
        {:reply, {:error, %{code: "not_found", message: "That isn't a number you give out."}}, socket}

      true ->
        coming =
          build.id
          |> Autogenesis.Rsvps.list()
          |> Enum.filter(&(&1.status in ["going", "maybe"] and &1.item_key in [nil, ""] and Autogenesis.Rsvps.admitted?(&1)))

        numbered =
          for {key, n} <- Autogenesis.Asks.number_in_order(coming, q),
              row = Enum.find(coming, &(&1.member_key == key)),
              before = row.answers || %{},
              after_answers = Map.put(before, qkey, n),
              match?({:ok, _}, Autogenesis.Rsvps.set(build.id, key, %{"answers" => after_answers}, to_string(user_id))) do
            AutogenesisWeb.BuildChannel.Components.notify_host_set(build, key, before, after_answers, questions)
            key
          end

        if numbered != [], do: AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
        Autogenesis.Funnel.track("asks_numbered", %{build_id: build.id, user_id: user_id, props: %{"count" => length(numbered)}})

        {:reply,
         {:ok, %{"numbered" => length(numbered), "rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, user_id)}},
         socket}
    end
  end

  def handle_in("rsvp_number_in_order", _params, socket) do
    {:reply, {:error, %{message: "key required"}}, socket}
  end

  # THE SCHEDULE FOLLOWS THE EVENT. A host moved the date and the run of show
  # did not; this is them saying yes to the shift they were just shown.
  #
  # It is the ONE write the platform makes through the `agenda` pointer, and it
  # is a host act rather than a platform one — the same arrangement as
  # `poll_lock`, and the reason it is a tap and not a side effect of set_when.
  # The client names a number of DAYS and nothing else: which rows move, which
  # field holds their date and what the new value is are all re-derived here
  # from the page's own declaration.
  def handle_in("move_plan", %{"days" => days}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    n = AutogenesisWeb.BuildChannel.Components.plan_days(days)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can move the plan."}}, socket}

      n == 0 ->
        {:reply, {:error, %{message: "Nothing to move."}}, socket}

      true ->
        case Autogenesis.Agenda.shift(build, n) do
          {:ok, count} ->
            {:reply, {:ok, %{"moved" => count}}, socket}

          :noop ->
            {:reply, {:error, %{message: "There is no schedule on this event to move."}}, socket}
        end
    end
  end

  def handle_in("move_plan", _params, socket) do
    {:reply, {:error, %{message: "days required"}}, socket}
  end

  # WALK (Sep 23 2026): the event's own words after its date, time or place
  # moved (`Autogenesis.StaleWords`). "update_words" writes the rewrite the
  # host was shown – recomputed server-side, never text from the client – for
  # the lines they kept ("keys"; absent = all). "keep_words" is "leave them".
  # Both are the host's decision, so both end the offer.
  def handle_in("update_words", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    keys =
      case params do
        %{"keys" => ks} when is_list(ks) -> Enum.filter(ks, &is_binary/1)
        _ -> nil
      end

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      case Autogenesis.StaleWords.apply(build, keys) do
        {:ok, n} -> {:reply, {:ok, %{"updated" => n}}, socket}
        :noop -> {:reply, {:error, %{message: "Those words have already changed."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the event's words."}}, socket}
    end
  end

  def handle_in("keep_words", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      n = length(Autogenesis.StaleWords.offer(build) || [])
      Autogenesis.StaleWords.dismiss(build)
      Autogenesis.StaleWords.track(build, "stale_words_left", n)
      {:reply, {:ok, %{}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the event's words."}}, socket}
    end
  end

  # ONE-PANEL-PLAN §4: from the panel, opening or closing RSVPs waits for Save.
  def handle_in("rsvp_close", params, socket), do: AutogenesisWeb.BuildChannel.StagedSettings.rsvp_closed(socket, params, true)
  def handle_in("rsvp_open", params, socket), do: AutogenesisWeb.BuildChannel.StagedSettings.rsvp_closed(socket, params, false)

  # The host's decision on a pending answer (guest_privacy "approval").
  # Approving takes the seat the answer asked for, so the capacity check
  # runs HERE, not at request time.
  def handle_in("rsvp_approve", %{"member_key" => key, "decision" => decision} = params, socket)
      when is_binary(key) and decision in ["approve", "decline"] do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    row = Autogenesis.Rsvps.get(build.id, key)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can approve guests."}}, socket}

      is_nil(row) ->
        {:reply, {:error, %{code: "not_found", message: "That answer is gone."}}, socket}

      # UX-AUDIT-5 L4: somebody already let in asked to bring more. "approve"
      # gives them the extra seats (if they fit), "decline" is "just them" –
      # either way they stay let in.
      row.approval == "approved" and is_integer(row.plus_ones_asked) ->
        AutogenesisWeb.BuildChannel.Components.decide_more(socket, build, row, decision, user_id)

      decision == "approve" and row.status == "going" and
          Autogenesis.Rsvps.full?(build, Autogenesis.Rsvps.counts(build.id), 1 + (row.plus_ones || 0), 0) ->
        {:reply, {:error, %{code: "full", message: "No room left – raise the capacity first."}}, socket}

      true ->
        verdict = if decision == "approve", do: "approved", else: "declined"

        # THE LAST SEAT: letting a Going in is room and approval as one step
        # (`seat_locked/2`); the check above is the fast answer.
        saved =
          if verdict == "approved" and row.status == "going" do
            Autogenesis.Rsvps.seat_locked(build.id, fn ->
              if Autogenesis.Rsvps.full?(build, Autogenesis.Rsvps.counts(build.id), 1 + (row.plus_ones || 0), 0),
                do: {:error, :full},
                else: Autogenesis.Rsvps.set_approval(build.id, key, verdict)
            end)
          else
            Autogenesis.Rsvps.set_approval(build.id, key, verdict)
          end

        case saved do
          {:error, :full} ->
            {:reply, {:error, %{code: "full", message: "No room left – raise the capacity first."}}, socket}

          {:ok, _} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
            AutogenesisWeb.BuildChannel.Components.notify_rail(build, key)
            AutogenesisWeb.BuildChannel.Components.mirror_headcount(socket, build)
            if verdict == "approved", do: AutogenesisWeb.BuildChannel.Components.notify_guest_approved(build, key)

            # UX-AUDIT-5 M6: turning somebody down sends nothing unless the
            # host chose "Turn down and tell them" – then once, in the host's
            # words ("rsvp.turned_down").
            told? = verdict == "declined" and params["tell"] == true and row.approval != "declined"
            if told?, do: AutogenesisWeb.BuildChannel.Components.notify_turned_down(build, key)

            if verdict == "declined" do
              Autogenesis.Funnel.track("rsvp_turned_down", %{
                user_id: user_id,
                build_id: build.id,
                props: %{"told" => told?}
              })
            end

            {:reply, {:ok, %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, AutogenesisWeb.BuildChannel.Components.socket_identity(socket))}}, socket}

          _ ->
            {:reply, {:error, %{message: "Couldn't save that – try again."}}, socket}
        end
    end
  end

  # UX-AUDIT-6 M3 — "PAID BACK". Somebody who paid and is no longer coming
  # (or the event was called off) sits on the desk until a host ticks that
  # their money went back. Hosts only; the host's own record, like Paid.
  def handle_in("rsvp_paid_back", %{"member_key" => key} = params, socket) when is_binary(key) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      back? = params["back"] != false
      Autogenesis.PaidBack.mark(build.id, key, back?)
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:rsvp_changed, build.id})
      Autogenesis.Funnel.track("paid_back_set", %{user_id: user_id, build_id: build.id, props: %{"back" => back?}})
      {:reply, {:ok, %{"member_key" => key, "back" => back?}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can mark who was paid back."}}, socket}
    end
  end

  def handle_in("rsvp_approve", _params, socket) do
    {:reply, {:error, %{message: "member_key and decision required"}}, socket}
  end

  @doc """
  THE ONE RSVP WRITE. Public, and with a plain context map instead of a
  socket, because there are now TWO doors into it.

  SHELL-PLAN §3: every card on the home rail carries a Going | Maybe | Can't
  control, so changing your mind never costs a trip into the event. The rail
  runs on the USER channel, which has no build socket at all — and both ways
  of serving it from there were wrong. Re-implementing the write would put a
  second copy of the approval gate, the waitlist, the capacity check and the
  announce watermark in the product, and the day they drift is the day a
  guest walks past a full event's waitlist from the home screen. Joining a
  build channel per row would be nine sockets to draw one screen, and a build
  join carries the whole page down with it.

  So the second door calls the first. `ctx` is everything the write used the
  socket for, and nothing else:

      :identity  the caller's unified member id (account id | guest token)
      :user_id   the account behind it, or nil — the funnel's own field
      :surface   which state surface to mirror the headcount onto

  Returns `{:ok, %{status:, plus_ones:}}` or `{:error, %{code:, message:}}`.
  The REPLY is each channel's own business: the build channel owes the page a
  re-gated detail and a calendar link; the rail owes neither, because a row is
  not a page. Everything before the reply — every gate, every notification,
  every broadcast — happens here, once, for both.
  """
  def write_rsvp(ctx, build, member_key, params, set_by, by_host?) do
    status = params["status"]
    counts = Autogenesis.Rsvps.counts(build.id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    # "Full" before this write — so a freed seat can tell the hosts who's
    # waiting for it (see spot_opened/3).
    was_full? = Autogenesis.Rsvps.full?(build, counts, 1, 0)
    current = Autogenesis.Rsvps.get(build.id, member_key)
    current_seats = if current && current.status == "going", do: 1 + (current.plus_ones || 0), else: 0

    # DAYS-AND-SLOTS-PLAN §A2: a host letting in somebody who was waiting for
    # particular DAYS lets them in on those days, not on every day.
    params =
      with true <- by_host? and status == "going" and not is_list(params["days"]),
           true <- current == nil or current.status != "going",
           [_ | _] = days <- Autogenesis.DayCapacity.waited_days(Autogenesis.Rsvps.waiting_row(build.id, ast, member_key)) do
        Map.put(params, "days", days)
      else
        _ -> params
      end

    # UX-AUDIT-5 H2: no party size sent = the stored one stands. The home
    # screen's menu, a host's "Going for them" and an accepted invitation
    # send a status and nothing else, and each used to reset a +2 to +0 –
    # the headcount dropped by two and nobody was told. The capacity check
    # below then measures the party this answer actually holds.
    plus =
      case params["plus_ones"] do
        n when is_integer(n) and n >= 0 ->
          n

        s when is_binary(s) ->
          case Integer.parse(String.trim(s)) do
            {n, _} when n >= 0 -> n
            _ -> 0
          end

        _ ->
          (current && current.plus_ones) || 0
      end
    # The ceiling on this event's plus-ones: the host's own cap under the
    # platform's. Named once because the guest LIST is capped by the same
    # number and the two must not drift.
    # TEAMS: a team brings its teammates and nobody else – the team's size
    # less the member answering is the cap, whatever the event's own.
    team_size = Autogenesis.Guests.team_size(ast)

    plus_cap = Autogenesis.Rsvps.plus_cap(build, team_size)

    plus = min(plus, plus_cap)

    # GUESTS §1: the names of the people being brought, coerced against what
    # the page actually declares — names sent to an event that does not ask
    # for them are dropped here, not stored and puzzled over later (the same
    # rule asks follow). nil means "the writer sent none", which leaves what
    # is stored alone; a host answering for someone must not wipe them.
    guest_mode = Autogenesis.Guests.mode(ast)

    guests =
      case params["guests"] do
        l when is_list(l) ->
          if Autogenesis.Guests.asked?(guest_mode) do
            Autogenesis.Guests.normalize(l, if(guest_mode == "required", do: plus_cap, else: plus))
          else
            nil
          end

        _ ->
          nil
      end

    # In "required" the party size IS the number of names — Guests.seats/3 is
    # the one place that rule lives, so the write, the mirror and the desk
    # cannot disagree about how many seats this answer holds.
    plus = if is_list(guests), do: Autogenesis.Guests.seats(guest_mode, plus, guests), else: plus

    wanted_seats = if status == "going", do: 1 + plus, else: 0

    # UX-AUDIT-5 L4: somebody ALREADY LET IN who asks for more keeps the seats
    # they hold while the extra waits for a host (the split further down), so
    # the room is measured against what they already have. Without this a full
    # event refused the ask outright – "This event is full" – and the host
    # never heard it, which is the one thing L4 exists to prevent. Their own
    # "Let them in" checks the room at the moment they decide.
    growth_ask? =
      not by_host? and status == "going" and current != nil and
        current.approval == "approved" and plus > (current.plus_ones || 0)

    wanted_seats = if growth_ask?, do: 1 + (current.plus_ones || 0), else: wanted_seats

    # UX-AUDIT-6 M4 – AFTER RSVPs CLOSE, A GUEST CAN ALWAYS GO LOWER, AND
    # ANYTHING HIGHER IS A QUESTION FOR THE HOST. The deadline exists so the
    # host gets a firm number, and fewer people makes the number MORE right: a
    # +1 who dropped out comes off, Going can become Maybe or No. A late Going
    # (or Maybe from somebody who never answered) waits on the host like a
    # request to join, and a bigger party keeps the seats it had while the
    # extra waits – the approvals sheet's two existing shapes, so the host
    # answers them where they already answer requests. Only a deadline or the
    # host's own close; an event that is over or called off stays closed.
    close = if by_host?, do: nil, else: Autogenesis.Rsvps.close_reason(build, AutogenesisWeb.BuildChannel.Components.owner_today(build))
    # "Lower" is measured against an answer the host LET IN: a request still
    # waiting (or turned down) is not a seat, so re-sending it is not going
    # lower, and it cannot let itself in by being repeated.
    held = if current != nil and Autogenesis.Rsvps.admitted?(current), do: current
    late_ask? = close in ["deadline", "host"] and status != "clear" and not answer_lower?(status, held, plus)
    bigger_party? = late_ask? and status == "going" and held != nil and held.status == "going"

    # DAYS-AND-SLOTS-PLAN §A2: a day's own limit, for the days this going
    # answer ADDS – the pick it sent, else the one it already holds, else the
    # whole event. [] whenever no day limit is in force.
    day_limits? = status == "going" and not late_ask? and Autogenesis.DayCapacity.any?(build, ast)

    day_picked =
      if day_limits? do
        len = Autogenesis.RsvpDays.span_length(build)

        cond do
          is_list(params["days"]) and is_integer(len) -> Autogenesis.RsvpDays.normalize(params["days"], len)
          current != nil and current.status == "going" -> current.days || []
          true -> []
        end
      end

    day_full = if day_limits?, do: Autogenesis.DayCapacity.full_days(build, ast, member_key, day_picked, wanted_seats), else: []

    cond do
      status == "clear" ->
        # UX-AUDIT-6 M3: a Paid tick outlives the answer it was on.
        Autogenesis.PaidBack.keep(build, member_key, "cleared")
        # UX-AUDIT-6 M1: and the plus-ones who rode it go with it.
        Autogenesis.Companions.drop(build, member_key)
        Autogenesis.Rsvps.clear(build.id, member_key)
        AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
        AutogenesisWeb.BuildChannel.Components.notify_rail(build, member_key)
        AutogenesisWeb.BuildChannel.Components.mirror_headcount(ctx, build)
        AutogenesisWeb.BuildChannel.Components.spot_opened(build, ast, was_full?)
        {:ok, %{status: "clear", plus_ones: 0}}

      status not in Autogenesis.Sandbox.Rsvp.statuses() ->
        {:error, %{code: "invalid", message: "Answer going, maybe or no."}}

      # Hosts can still record answers after closing (the aunt who texted);
      # guests can't – EXCEPT to say they are not coming (UX-AUDIT-2 H5). A
      # deadline stops new yeses; it must not freeze every seat, or the
      # caterer's headcount is wrong and the waitlist never moves. A "no"
      # frees a seat and never takes one, so it is always accepted ("clear"
      # already returned above).
      # Only while the event is still ahead: after it has happened (or been
      # called off) there is no seat left to free.
      not by_host? and close not in [nil, "deadline", "host"] ->
        {:error, %{code: "closed", message: "RSVPs are closed for this event."}}

      # GUESTS §1: where the page requires every head to be named, a guest may
      # not bring somebody they have not named. A HOST recording an answer
      # they got by text still can — they may genuinely not know yet, and that
      # gap belongs on their own desk as a row to chase, not as a wall in
      # front of them while they are doing the platform a favour.
      # Names not sent = the names already stored (UX-AUDIT-5 H2: a kept +2
      # must not be refused for names the guest gave last time).
      not by_host? and guest_mode == "required" and status in ["going", "maybe"] and
          plus > 0 and length(guests || (current && current.guests) || []) < plus ->
        {:error, %{code: "names_required", message: "Add a name for everyone you're bringing."}}

      # A late ask holds no new seat until a host says so; the host's "Let
      # them in" checks the room then.
      status == "going" and not late_ask? and Autogenesis.Rsvps.full?(build, counts, wanted_seats, current_seats) ->
        {:error, %{code: "full", message: "This event is full – join the waitlist if there is one."}}

      day_full != [] ->
        Autogenesis.Funnel.track("rsvp_day_full", %{build_id: build.id, props: %{"days" => length(day_full), "by_host" => by_host?}})
        {:error, %{code: "day_full", message: Autogenesis.DayCapacity.full_message(build, day_full), days: day_full}}

      true ->
        # The note rides only when sent (UX-AUDIT-5 H2) – same rule as
        # everything below; "" still clears it.
        attrs = %{"status" => status, "plus_ones" => plus}
        attrs = if Map.has_key?(params, "note"), do: Map.put(attrs, "note", params["note"]), else: attrs

        # CARE-PLAN §1: needs ride the answer when the step sent them (a map,
        # possibly empty = "nothing to note"); absent = leave what's stored.
        attrs =
          case params["needs"] do
            %{} = n -> Map.put(attrs, "needs", Autogenesis.Needs.normalize(n))
            _ -> attrs
          end

        # PHASE-PLAN §2: transport rides the answer under the same rule as
        # needs — only when the Going step sent it, so a host answering for
        # someone never wipes how that guest said they were getting there.
        # Only the page's own Rsvp asks (`transport` is never on a session).
        attrs =
          case params["transport"] do
            m when is_binary(m) ->
              attrs
              |> Map.put("transport", m)
              |> Map.put("spare_seats", params["spare_seats"])

            _ ->
              attrs
          end

        # P2P-PLAN §2: the consent to be NAMED to the others sorting lifts.
        #
        # TWO GATES, and the second is the one that matters. The first is the
        # same rule the rest of this block follows: keyed on the client having
        # SENT the field, so an older client leaves the column alone rather
        # than silently revoking somebody.
        #
        # The second is `not by_host?`. This function is the ONE write path —
        # `rsvp_set_for` calls it too, with the host's own params — so without
        # this a host could post `share_transport: true` under a guest's
        # member_key and put that guest's name in front of strangers. Consent
        # that another person can grant is not consent, so the host's payload
        # cannot reach this field at all, in either direction.
        attrs =
          if not by_host? and Map.has_key?(params, "share_transport") do
            Map.put(attrs, "share_transport", params["share_transport"] == true)
          else
            attrs
          end

        # VIRTUAL-PLAN §M4: which way they are coming, under the same rule
        # again. GATED ON THE EVENT, not on the page: `Cohort.asked?/1` reads
        # the channel column, so a client that sends a mode to a non-hybrid
        # event is ignored rather than trusted — the four buttons only exist
        # because the platform said so, and the write path says so too.
        attrs =
          case params["mode"] do
            m when is_binary(m) ->
              if Autogenesis.Cohort.asked?(build),
                do: Map.put(attrs, "mode", m),
                else: attrs

            _ ->
              attrs
          end

        # ASKS-PLAN §1: the event's own questions, coerced against what the
        # page actually declares before anything is stored — an answer to a
        # question this event does not ask is dropped here, not persisted and
        # puzzled over later. Never on a session row.
        attrs =
          case params["answers"] do
            %{} = a ->
              questions = Autogenesis.Asks.questions(ast)
              existing = (current && current.answers) || %{}

              # The whole answer set is replaced here, so the host-set answers
              # on the row ride along: a guest going through the step again
              # must not wipe the race number a host gave them.
              answers =
                if by_host?,
                  do: Map.merge(Autogenesis.Asks.guest_write(existing, %{}, questions), Autogenesis.Asks.normalize_answers(a, questions)),
                  else: Autogenesis.Asks.guest_write(existing, a, questions)

              Map.put(attrs, "answers", answers)

            _ ->
              attrs
          end

        # The approval gate (guest_privacy "approval"): a guest's going/maybe
        # waits for a host; a host's own write, or a change by someone
        # already admitted, needs no second look. A "no" never does.
        #
        # SETTINGS-PLAN §5: THE CHIP-IN GATE holds a going answer the same way
        # until a host marks the chip-in arrived (`rsvp_paid`). Only a Going
        # holds a seat, so only a Going waits; somebody already coming when
        # the host turned the gate on keeps their place, and being invited by
        # name is no reason to skip paying.
        chip_in_hold? = Autogenesis.Payment.holds?(build, status)
        privacy_gate? = Autogenesis.GuestPrivacy.approval?(build)

        approval =
          cond do
            # UX-AUDIT-6 M4: a bigger party keeps what it had (below) – its
            # own approval included, never a fresh "approved"; anything else
            # higher than the answer they held waits for a host, except a
            # request the host already turned down, which stays turned down.
            bigger_party? -> held.approval
            late_ask? and current != nil and current.approval == "declined" -> "declined"
            late_ask? -> "pending"
            not privacy_gate? and not chip_in_hold? -> nil
            by_host? -> "approved"
            current && current.approval in ["approved", "declined"] -> current.approval
            status == "no" -> nil
            # Already coming before the chip-in gate existed – their place
            # stands (a nil approval on an admitted going answer).
            chip_in_hold? and not privacy_gate? and current != nil and current.status == "going" and
                is_nil(current.approval) ->
              nil

            chip_in_hold? and current != nil and not is_nil(current.paid_at) and
                (not privacy_gate? or Autogenesis.GuestPrivacy.invited_by_host?(build, member_key)) ->
              "approved"

            chip_in_hold? -> "pending"
            # D6 (owner, Sep 21 2026): somebody a host invited by name is
            # already chosen – they come straight in. A guest's invitation or
            # the link still waits.
            Autogenesis.GuestPrivacy.invited_by_host?(build, member_key) -> "approved"
            true -> "pending"
          end

        attrs = if is_list(guests), do: Map.put(attrs, "guests", guests), else: attrs

        # TEAMS: the team's name, from the Going step only and only where the
        # RSVP plays in teams – the rule guests and transport follow, so a
        # Maybe or a host answering for somebody never blanks it.
        attrs =
          if is_integer(team_size) and status == "going" and is_binary(params["team"]),
            do: Map.put(attrs, "team", params["team"]),
            else: attrs

        # MULTIDAY-PLAN §4: "Which days?" rides the answer under the same rule
        # as everything above – only when the step SENT a pick, so a host
        # answering for someone never wipes it – and only on a GOING answer of
        # an event that actually asks (the Rsvp's `days` on, several days).
        # A pick sent anywhere else is dropped here, the asks rule. Normalized
        # against the span: day numbers, all of them picked = [] (the whole
        # event).
        days_len =
          if is_list(params["days"]) and status == "going" and Autogenesis.RsvpDays.asked?(build, ast),
            do: Autogenesis.RsvpDays.span_length(build)

        days_pick = if is_integer(days_len), do: Autogenesis.RsvpDays.normalize(params["days"], days_len)
        attrs = if is_list(days_pick), do: Map.put(attrs, "days", days_pick), else: attrs

        # THEY CAME THROUGH THE GOING STEP (audit review, Sep 19 2026). The
        # step is the only door that sends these – the rail's one-tap Going and
        # an invitation's carry a status and nothing else – so their presence
        # IS the signal, and no client had to learn a new field. Stamped with
        # the questions it showed them, so a question the host adds later
        # re-opens the step while a SKIPPED optional one does not.
        step_sent? = not by_host? and Enum.any?(~w(answers needs transport guests days), &Map.has_key?(params, &1))

        attrs =
          if step_sent? and status in ["going", "maybe"] do
            attrs
            |> Map.put("step_done_at", DateTime.utc_now() |> DateTime.truncate(:second))
            |> Map.put("step_keys", Enum.map(Autogenesis.Asks.for_guest(Autogenesis.Asks.questions(ast)), & &1["key"]))
          else
            attrs
          end

        attrs = Map.put(attrs, "approval", approval)
        newly_pending? = approval == "pending" and not (current != nil and current.approval == "pending")

        # UX-AUDIT-5 L4: "let people in one by one" is the host deciding who
        # comes, and a party of one and a party of five are different
        # decisions. Somebody already let in who now wants MORE seats keeps
        # the ones the host let in, and the rest wait for a host ("Ana wants
        # to bring 4 more"). Fewer or the same clears any ask still waiting.
        let_in = if current, do: current.plus_ones || 0, else: 0

        {attrs, asks_more?} =
          cond do
            # UX-AUDIT-6 M4: after RSVPs close, the extra seats wait for a host
            # whether or not the event lets people in one by one.
            bigger_party? ->
              {attrs |> Map.put("plus_ones", let_in) |> Map.put("plus_ones_asked", plus),
               current.plus_ones_asked != plus}

            approval != "approved" or by_host? or is_nil(current) or current.approval != "approved" ->
              {attrs, false}

            status == "going" and plus > let_in ->
              {attrs |> Map.put("plus_ones", let_in) |> Map.put("plus_ones_asked", plus),
               current.plus_ones_asked != plus}

            # Fewer or the same SETTLES a waiting ask – but only from a writer
            # who actually sent a party size. `plus` falls back to what they
            # already hold, so without this a note edit, or a Maybe-then-Going
            # from the home rail, silently withdrew "Ana wants to bring 4
            # more": the desk row, the approvals count and the guest's own
            # "waiting for the host" line all vanished, and nobody was told.
            Map.has_key?(params, "plus_ones") ->
              {Map.put(attrs, "plus_ones_asked", nil), false}

            true ->
              {attrs, false}
          end

        # A host's own write settles any ask too – they just chose the number.
        attrs = if by_host?, do: Map.put(attrs, "plus_ones_asked", nil), else: attrs

        # A day this answer gives up frees a seat on it (§A2): the "spot
        # opened" nudge below reads whether any day was full before.
        was_day_full? = Autogenesis.DayCapacity.status(build, ast) |> Enum.any?(& &1["full"])

        save = fn -> Autogenesis.Rsvps.set(build.id, member_key, attrs, set_by) end

        # THE LAST SEAT: the room is asked again under the event's lock,
        # against the answers as they are NOW – the checks above ran before
        # another guest's answer for the same spot could land (`seat_locked/2`).
        saved_result =
          if status == "going" and not late_ask? do
            Autogenesis.Rsvps.seat_locked(build.id, fn ->
              now = Autogenesis.Rsvps.get(build.id, member_key)
              seats_now = if now && now.status == "going", do: 1 + (now.plus_ones || 0), else: 0
              days_now = if day_limits?, do: Autogenesis.DayCapacity.full_days(build, ast, member_key, day_picked, wanted_seats), else: []

              cond do
                Autogenesis.Rsvps.full?(build, Autogenesis.Rsvps.counts(build.id), wanted_seats, seats_now) ->
                  {:error, :full}

                # WALK-LOG Journey 32: a chip-in hold is asked for money, so it
                # counts the seats other holds are already waiting on – two
                # guests were both asked to pay for the one spot left, and the
                # second ended up paid with no seat.
                approval == "pending" and chip_in_hold? and not privacy_gate? and
                    Autogenesis.Rsvps.full?(
                      build,
                      Autogenesis.Rsvps.counts(build.id),
                      wanted_seats + Autogenesis.Rsvps.held_seats(build, member_key),
                      seats_now
                    ) ->
                  {:error, :held_full}

                days_now != [] ->
                  {:error, {:day_full, days_now}}

                # The waitlist goes first (`Rsvps.waiting_ahead/3`); a host
                # letting somebody in is the host's own call.
                not by_host? and
                    Autogenesis.Rsvps.full?(
                      build,
                      Autogenesis.Rsvps.counts(build.id),
                      wanted_seats + Autogenesis.Rsvps.waiting_ahead(build.id, ast, member_key),
                      seats_now
                    ) ->
                  {:error, :line}

                true ->
                  save.()
              end
            end)
          else
            save.()
          end

        case saved_result do
          {:error, :full} ->
            {:error, %{code: "full", message: "This event is full – join the waitlist if there is one."}}

          {:error, :held_full} ->
            Autogenesis.Funnel.track("chip_in_hold_refused_full", %{build_id: build.id, props: %{"held" => Autogenesis.Rsvps.held_seats(build, member_key)}})

            {:error,
             %{code: "full", message: "The last spot is waiting on someone's chip-in – join the waitlist and you're next if it opens."}}

          {:error, {:day_full, days}} ->
            {:error, %{code: "day_full", message: Autogenesis.DayCapacity.full_message(build, days), days: days}}

          {:error, :line} ->
            Autogenesis.Funnel.track("rsvp_held_for_line", %{build_id: build.id, props: %{}})
            {:error, %{code: "full", message: "Somebody's already waiting for that spot – join the waitlist and you're next after them."}}

          {:ok, saved} ->
            # UX-AUDIT-5 M1: a no frees what they were bringing, before the
            # broadcast below makes the host's desk read the list again.
            if status == "no", do: Autogenesis.ClaimRelease.free(build, member_key, "no")
            # WALKS-37-40-PLAN §2: a seat taken for the party grows and
            # shrinks with it.
            if status == "going" and current_seats != 1 + (saved.plus_ones || 0),
              do: Autogenesis.ClaimRelease.resize(build, member_key, 1 + (saved.plus_ones || 0))

            # An answer settles their place in line: "going" (they got in —
            # a host let them in, or a spot opened and they took it) and
            # "no" both leave the waitlist; a "maybe" keeps the spot.
            # DAYS-AND-SLOTS-PLAN §A2: somebody waiting for a DAY keeps
            # waiting for the days their answer still does not hold.
            was_waiting? =
              status in ["going", "no"] and
                Autogenesis.Rsvps.settle_waitlist(build.id, ast, member_key, status, saved.days, Autogenesis.RsvpDays.span_length(build))

            AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
            AutogenesisWeb.BuildChannel.Components.notify_rail(build, member_key)
            AutogenesisWeb.BuildChannel.Components.mirror_headcount(ctx, build)
            if newly_pending?,
              do:
                AutogenesisWeb.BuildChannel.Components.notify_hosts_of_request(build, member_key,
                  chip_in: chip_in_hold? and not privacy_gate? and not late_ask?
                )
            if asks_more?, do: AutogenesisWeb.BuildChannel.Components.notify_hosts_of_more(build, member_key, plus - let_in)
            if was_waiting? and by_host? and status == "going", do: AutogenesisWeb.BuildChannel.Components.notify_let_in(build, member_key)
            # "Remember for next time": the guest's own choice, never a host's.
            if not by_host? and params["remember"] == true and is_map(params["needs"]),
              do: Autogenesis.Needs.remember(build.id, member_key, params["needs"])
            if status != "going" or was_day_full?,
              do: AutogenesisWeb.BuildChannel.Components.spot_opened(build, ast, was_full? or was_day_full?)

            # UX-AUDIT M1: the guest's confirmation, worded by what actually
            # happened, now that it has. Only when the answer MOVED (a note
            # edit is not news) and only the guest's own act – a host
            # recording "the aunt who texted" is not the aunt asking for mail.
            # `GuestConfirm` emails account-less guests only.
            # UX-AUDIT-6 M4: a late ask is told it went to the host, in words
            # that say RSVPs have closed rather than "let in one by one".
            if not by_host? and (current == nil or current.status != status or current.approval != approval),
              do:
                Autogenesis.GuestConfirm.send(
                  build,
                  member_key,
                  cond do
                    late_ask? and approval == "pending" -> "late"
                    # SETTINGS-PLAN §5: what they are waiting on is their own
                    # chip-in, so that is what the email says.
                    chip_in_hold? and not privacy_gate? and approval == "pending" -> "chip_in"
                    true -> Autogenesis.GuestConfirm.kind_for(status, approval)
                  end
                )

            # UX-AUDIT-2 M5: "Anything else the host should know?" reaches the
            # host. A new or changed note is the guest's words to the hosts –
            # a push now, and their line in Messages → Guests – instead of one
            # truncated line on a list nobody was told to read.
            note = if is_binary(params["note"]), do: String.trim(params["note"]), else: ""

            if not by_host? and note != "" and (current == nil or String.trim(current.note || "") != note),
              do: Autogenesis.HostMessages.ask(build, member_key, nil, note, "rsvp_note")

            Autogenesis.Funnel.track("rsvp_set", %{
              user_id: Map.get(ctx, :user_id),
              build_id: build.id,
              props: %{"status" => status, "plus_ones" => plus, "by_host" => by_host?, "lifecycle" => build.lifecycle || ""}
            })

            # UX-AUDIT-5 M2: an answer from somebody whose yes came before the
            # day moved – the re-confirmation, by answer and by door.
            Autogenesis.DayMove.track_reconfirm(build, current, status, by_host?, Map.get(ctx, :door))

            # MULTIDAY-PLAN §8: how many of how many – whether "Which days?"
            # splits a trip or everyone simply takes the default.
            if is_list(days_pick) do
              Autogenesis.Funnel.track("rsvp_days_picked", %{
                user_id: Map.get(ctx, :user_id),
                build_id: build.id,
                props: %{
                  "picked" => if(days_pick == [], do: days_len, else: length(days_pick)),
                  "of" => days_len,
                  "all" => days_pick == [],
                  "by_host" => by_host?
                }
              })
            end

            if asks_more? do
              Autogenesis.Funnel.track("rsvp_party_growth_asked", %{
                user_id: Map.get(ctx, :user_id),
                build_id: build.id,
                props: %{"extra" => plus - let_in}
              })
            end

            # UX-AUDIT-6 M1: the plus-ones who left an email ride this answer
            # (sent only by the Going step; a no takes them off with it).
            # Only an answer the host has let in brings anybody: a request
            # still waiting, or one turned down, mails nobody.
            cond do
              is_list(params["companions"]) and approval in [nil, "approved"] ->
                Autogenesis.Companions.sync(build, member_key, params["companions"], status)

              is_list(params["companions"]) ->
                :ok

              status == "no" -> Autogenesis.Companions.drop(build, member_key)
              true -> :ok
            end

            if late_ask? do
              Autogenesis.Funnel.track("rsvp_late_asked", %{
                user_id: Map.get(ctx, :user_id),
                build_id: build.id,
                props: %{"status" => status, "kind" => if(bigger_party?, do: "more", else: "late"), "close" => close}
              })
            end

            {:ok, %{status: status, plus_ones: attrs["plus_ones"], approval: approval, late: late_ask?}}

          {:error, _} ->
            {:error, %{code: "save_failed", message: "Couldn't save your answer – try again."}}
        end
    end
  end

  # UX-AUDIT-6 M4: is this answer the same or LOWER than the one held – fewer
  # people, or down the ladder Going → Maybe → No? A "no" always is. The one
  # rule `write_rsvp/6` lets through after RSVPs close without asking a host.
  @doc false
  def answer_lower?("no", _current, _plus), do: true
  def answer_lower?("maybe", %{status: s}, _plus) when s in ["going", "maybe"], do: true
  def answer_lower?("going", %{status: "going"} = current, plus), do: plus <= (current.plus_ones || 0)
  def answer_lower?(_status, _current, _plus), do: false

  @doc """
  Everything `write_rsvp/6` used to take a socket for. The build channel's own
  handlers build one from their socket; the user channel builds one from an
  account, which is all a home-rail answer ever has.
  """
  def rsvp_ctx(%Phoenix.Socket{} = socket) do
    %{
      identity: AutogenesisWeb.BuildChannel.Components.socket_identity(socket),
      user_id: socket.assigns[:user_id],
      surface: AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)
    }
  end

  # ── THE CHOKE POINT (RUNNING-PLAN §2) ────────────────────────────────────
  #
  # Every write that changes something about an event already broadcast to
  # "build_<id>" — but each did it itself, at thirty-five call sites, so there
  # was nowhere to hang "and tell this event's own alerts". That missing choke
  # point is the whole reason the `event` topic was left on a fifteen-minute
  # poll: not that push was hard, but that there was no one place to push from.
  #
  # This is that place. Broadcast exactly as before, and when the message
  # carries a PLATFORM FACT, signal the alerts pipeline (debounced — see
  # `Autogenesis.Workers.EventRules`).
  #
  # The tag list is deliberately short. A draft edit, a desk note and a chat
  # message are not facts about the event, and waking every host alert on a
  # keystroke would be a worse bug than the latency this fixes.
  @fact_bearing ~w(rsvp_changed details_changed lifecycle_changed app_state_changed ast_swapped)a

  # Public so a test can hold this list against the messages the channel
  # actually sends. A tag added here that nothing broadcasts is a push path
  # that never runs; a fact-bearing message added WITHOUT its tag is an alert
  # that silently goes back to waiting for the poll — and both look identical
  # from the outside, which is a slow alert nobody can explain.
  @doc false
  def fact_bearing_tags, do: @fact_bearing

  # ====================================================================
  # RUN IT — the host desk (HOST-PLAN "Mimi the event manager"). OWNER ONLY.
  # ====================================================================
  # The desk is deterministic (Autogenesis.EventBrief.desk/2): a phase and
  # the rows that phase affords, each row an existing host-gated action.
  # No model writes anything on it (ASKING-PLAN retired the last draft,
  # the chase sheet's). Co-hosts keep the individual controls; the desk is
  # the owner's.

  def handle_in("host_desk", _params, socket) do
    # ONE SNAPSHOT for the whole desk. The brief, the watchers, Care, Manager
    # and Running each read what they need for themselves, which on this
    # handler was the build row four times and the roster, the settings keys
    # and the automation log three or four times each — ~60 queries per open
    # and per RSVP. The desk only reads (the manager's note is written from
    # its own Task, outside the scope), so a per-request snapshot is exact.
    Autogenesis.ReadScope.run(fn -> AutogenesisWeb.BuildChannel.Hosting.host_desk_reply(socket) end)
  end

  # UX-AUDIT-2 H3: the desk's "N haven't opened the invite · Resend". The same
  # invitation, in the host's words, to everyone who has not opened it –
  # `Unopened.resend/2` holds the pace and who may.
  def handle_in("resend_invites", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case Autogenesis.Unopened.resend(build, socket.assigns[:user_id]) do
      {:ok, n} -> {:reply, {:ok, %{"sent" => n}}, socket}
      {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
    end
  end

  # ASSISTANT-BLUEPRINT §3.1: move one of Mimi's jobs between Off, Ask me and
  # Handle it (or Off / On). `Autogenesis.Jobs.set/4` is the one writer and
  # holds the permission rules (handing over is the owner's, or a co-host's
  # while the owner allows it; the page is the owner's; taking back is any
  # host's). Replies with the fresh jobs list.
  def handle_in("mimi_job_set", %{"id" => id, "to" => to}, socket) when is_binary(id) and is_binary(to) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case Autogenesis.Jobs.set(build, id, to, user_id) do
        {:ok, _from} ->
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, build})
          fresh = Sandbox.get_build!(build.id)
          jobs = Autogenesis.Jobs.list(fresh, user_id)
          {:reply, {:ok, %{"jobs" => jobs, "handling" => Autogenesis.Plan.handling(jobs)}}, socket}

        {:error, msg} ->
          {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # COMING UP's controls: stop one send (this once), undo a stop, change its
  # words (this once, or "always say it this way"), send a queued act now.
  # The key is looked up in the server's own plan – see BuildChannel.Mimi.
  # "move" changes WHEN one goes (`at`, ISO UTC) and "delete" takes back a
  # host's own scheduled message (owner, Sep 25 2026).
  def handle_in("mimi_intent", %{"op" => op, "key" => key} = params, socket)
      when op in ["stop", "resume", "edit", "send_now", "move", "unmove", "delete"] and is_binary(key) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      facts = Autogenesis.EventBrief.build(build.id, today: AutogenesisWeb.BuildChannel.Components.owner_today(build))

      result =
        case op do
          # The door the stop came from: the desk's Coming up, or the
          # preview's detail card (WALK-LOG journey 7 – both read "desk").
          "stop" -> AutogenesisWeb.BuildChannel.Mimi.stop(build, facts, user_id, key, if(params["door"] == "preview", do: "preview", else: "desk"))
          "resume" -> AutogenesisWeb.BuildChannel.Mimi.resume(build, facts, user_id, key)
          "send_now" -> AutogenesisWeb.BuildChannel.Mimi.send_now(build, facts, user_id, key)
          "edit" -> AutogenesisWeb.BuildChannel.Mimi.edit(build, facts, user_id, key, to_string(params["words"] || ""), params["always"] == true)
          "move" -> AutogenesisWeb.BuildChannel.Mimi.move(build, facts, user_id, key, params["at"])
          # UX-AUDIT-12 M2: one of Mimi's messages back on her own time.
          "unmove" -> AutogenesisWeb.BuildChannel.Mimi.unmove(build, facts, user_id, key)
          "delete" -> AutogenesisWeb.BuildChannel.Mimi.delete(build, facts, user_id, key)
        end

      case result do
        :ok -> {:reply, {:ok, %{"ok" => true}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # DONE's Fix: correct the words of something Mimi already sent.
  def handle_in("mimi_fix", %{"id" => id, "words" => words}, socket) when is_binary(words) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case AutogenesisWeb.BuildChannel.Mimi.fix(build, user_id, id, words) do
        :ok -> {:reply, {:ok, %{"ok" => true}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # The popup a heads-up notification opens: one queued act, as Coming up
  # shows it, or "already dealt with".
  def handle_in("mimi_decision", %{"id" => id}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      facts = Autogenesis.EventBrief.build(build.id, today: AutogenesisWeb.BuildChannel.Components.owner_today(build))

      case AutogenesisWeb.BuildChannel.Mimi.decision(build, facts, user_id, id) do
        {:ok, line} -> {:reply, {:ok, %{"line" => line}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # PLAY-IT-THROUGH-PLAN — "How your event runs": every send and every phase
  # from the day the event was made to the day it lands in Memories, for the
  # replay. HOSTS ONLY, like the desk it is a view of (co-hosts included –
  # owner's ruling, Sep 21 2026). Reads only, apart from the host's own
  # "last looked" copy.
  def handle_in("play_run", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      # ONE-PANEL-PLAN §5: PREVIEW IS THE CURRENT EDITS. From the panel the
      # run is read off the event as the host's unsaved changes would leave
      # it – the page, the artwork, the day and every setting – so a day
      # moved in the editor moves every line of the run with it.
      build = AutogenesisWeb.BuildChannel.StagedSettings.as_edited(build, socket)

      # No ReadScope: this writes the host's seen-copy, and a snapshot cache
      # is for handlers that only read.
      facts =
        Autogenesis.EventBrief.build(build.id,
          today: AutogenesisWeb.BuildChannel.Components.owner_today(build),
          viewer: user_id,
          build: build
        )

      run = AutogenesisWeb.BuildChannel.Mimi.run(build, facts, user_id, params["door"])
      {:reply, {:ok, %{"run" => run}}, socket}
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # ASSISTANT-BLUEPRINT §3.7 — "USE ON NEW EVENTS" for Mimi: this event's job
  # positions, rewritten words and saved answers become the host's usual, and
  # every event they create starts from it. The host's own account setting,
  # so any host may set theirs (it touches no other host).
  def handle_in("mimi_defaults", %{"op" => op}, socket) when op in ["get", "save", "clear"] do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      result =
        case op do
          "save" -> Autogenesis.MimiDefaults.save_from(build, user_id)
          "clear" -> Autogenesis.MimiDefaults.clear(user_id)
          "get" -> {:ok, Autogenesis.MimiDefaults.summary(Autogenesis.MimiDefaults.get(user_id))}
        end

      case result do
        {:ok, summary} -> {:reply, {:ok, %{"usual" => summary}}, socket}
        _ -> {:reply, {:error, %{message: "Couldn't save that just now."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # ASSISTANT-BLUEPRINT §3.4 — THE ANSWER LIST. "answers" suggests what the
  # event can already answer (its details, its Q&A box) and returns the list;
  # the rest change it. Any host: saving an answer is saying words the host
  # would say, and nothing reaches a guest until a question matches one.
  def handle_in("answers", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      list =
        case params do
          %{"op" => "save", "answer" => %{} = a} ->
            case Autogenesis.Answers.save(build, a, to_string(params["source"] || "jobs")) do
              {:ok, _} -> {:ok, Autogenesis.Answers.list(build)}
              {:error, msg} -> {:error, msg}
            end

          %{"op" => "delete", "id" => id} when is_binary(id) ->
            {:ok, Autogenesis.Answers.delete(build, id)}

          %{"op" => "approve_all"} ->
            {:ok, Autogenesis.Answers.approve_all(build)}

          _ ->
            {:ok, Autogenesis.Answers.seed(build)}
        end

      case list do
        {:ok, items} -> {:reply, {:ok, %{"answers" => items}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # RUNNING-PLAN §1: pause or resume ONE row of "Runs by itself", whichever
  # subsystem owns it — a watcher family, the countdown, one of this host's own
  # alerts, or an automation the model built into the page. Host-gated like the
  # rest of the desk; `Running.set_enabled/4` refuses somebody else's alert on
  # its own, since a rule belongs to one person.
  def handle_in("running_set", %{"id" => id, "enabled" => enabled}, socket)
      when is_binary(id) and is_boolean(enabled) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case Autogenesis.Running.set_enabled(build, id, enabled, user_id) do
        {:ok, row} ->
          Autogenesis.Funnel.track("running_set", %{
            build_id: build.id,
            user_id: user_id,
            props: %{"row" => running_row_kind(id), "enabled" => enabled, "role" => host_role(build, user_id)}
          })

          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, build})
          {:reply, {:ok, Map.put(row, "running", Autogenesis.Running.list_json(build, user_id))}, socket}

        {:error, :not_pausable} ->
          {:reply,
           {:error,
            %{
              code: "not_pausable",
              message: "Mimi keeps this one on – it's how you find out when something's wrong."
            }}, socket}

        {:error, :forbidden} ->
          {:reply, {:error, %{code: "forbidden", message: "That alert belongs to someone else."}}, socket}

        _ ->
          {:reply, {:error, %{code: "failed", message: "Couldn't change that one."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  def handle_in("running_set", _params, socket) do
    {:reply, {:error, %{message: "id and enabled required"}}, socket}
  end

  # UX-AUDIT-10 H1: call off a row that cannot be paused – a reminder the page
  # queued for one moment that has not come yet. Its own event rather than
  # `running_set` with a false, because this one does not come back.
  def handle_in("running_cancel", %{"id" => id}, socket) when is_binary(id) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case Autogenesis.Running.cancel(build, id) do
        {:ok, row} ->
          Autogenesis.Funnel.track("running_cancelled", %{
            build_id: build.id,
            user_id: user_id,
            props: %{"row" => running_row_kind(id), "role" => host_role(build, user_id)}
          })

          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, build})
          {:reply, {:ok, Map.put(row, "running", Autogenesis.Running.list_json(build, user_id))}, socket}

        {:error, :gone} ->
          {:reply, {:error, %{code: "gone", message: "That one has already happened."}}, socket}

        _ ->
          {:reply, {:error, %{code: "failed", message: "Couldn't call that one off."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  def handle_in("running_cancel", _params, socket) do
    {:reply, {:error, %{message: "id required"}}, socket}
  end

  # WORDS-PLAN — what one row of "Runs by itself" says to guests, and the three
  # things a host can do with it: change it, put Mimi's words back, send
  # themselves a test. Host-gated like `running_set`; every write re-reads the
  # message and hands it back, so the sheet never shows words it guessed.
  def handle_in("words_for_row", %{"id" => row_id}, socket) when is_binary(row_id) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      messages = Autogenesis.Words.for_row(build, row_id)

      {:reply,
       {:ok,
        %{
          "row" => row_id,
          "messages" => messages,
          "slot_help" => Autogenesis.Words.slot_help(),
          # LLM-CALLS-PLAN D: still being written for this event – the sheet
          # waits over the whole list until `words_voiced`. Only a list the
          # pass is writing: the chat's lines are never voiced.
          "writing" =>
            Autogenesis.VoicePass.writing?(build.id) and
              Enum.any?(messages, &Autogenesis.Words.voiced?(to_string(&1["id"])))
        }},
       socket}
    end)
  end

  def handle_in("words_set", %{"id" => id, "text" => text}, socket) when is_binary(id) and is_binary(text) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      AutogenesisWeb.BuildChannel.Writes.words_reply(Autogenesis.Words.set(build, id, text), build, socket)
    end)
  end

  def handle_in("words_reset", %{"id" => id}, socket) when is_binary(id) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      AutogenesisWeb.BuildChannel.Writes.words_reply(Autogenesis.Words.reset(build, id), build, socket)
    end)
  end

  # One scheduled message on or off by itself – the countdown's and the
  # room's (Sep 17 2026). Any host, like the words themselves.
  def handle_in("words_set_on", %{"id" => id, "on" => on}, socket) when is_binary(id) and is_boolean(on) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      AutogenesisWeb.BuildChannel.Writes.words_reply(Autogenesis.Words.set_on(build, id, on), build, socket)
    end)
  end

  # UX-AUDIT-12 M2: when one of Mimi's messages goes, by its words id – Ask
  # Mimi's message card taps this (the desk's own controls move a Coming-up
  # line through `mimi_intent`'s "move"). `at` is the event's wall clock
  # ("YYYY-MM-DDTHH:MM"), `minute` a time of day only, `reset` Mimi's own.
  def handle_in("set_message_time", %{"line" => line} = params, socket) when is_binary(line) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      change =
        cond do
          params["reset"] == true ->
            :reset

          # DAYS-AND-SLOTS-PLAN §B9: how long before each person's own time.
          is_integer(params["lead"]) ->
            {:lead, params["lead"]}

          is_integer(params["minute"]) ->
            {:time, params["minute"]}

          is_binary(params["at"]) ->
            case NaiveDateTime.from_iso8601(String.slice(params["at"], 0, 16) <> ":00") do
              {:ok, n} -> {:at, NaiveDateTime.to_date(n), n.hour * 60 + n.minute}
              _ -> :bad
            end

          true ->
            :bad
        end

      case change != :bad and Autogenesis.MessageTimes.set_line(build, line, change) do
        {:ok, _} ->
          Autogenesis.Funnel.track(if(change == :reset, do: "message_time_reset", else: "message_time_moved"), %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{"job" => if(String.starts_with?(line, "ask"), do: "chase", else: "arc"), "moment" => line, "door" => to_string(params["door"] || "ask_mimi")}
          })

          {:reply, {:ok, %{"when" => Autogenesis.MessageTimes.when_label(build, line)}}, socket}

        {:error, msg} when is_binary(msg) ->
          {:reply, {:error, %{message: msg}}, socket}

        _ ->
          {:reply, {:error, %{message: "Pick a day and a time."}}, socket}
      end
    end)
  end

  def handle_in("words_test", %{"id" => id} = params, socket) when is_binary(id) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      draft = if is_binary(params["text"]), do: params["text"], else: nil

      case Autogenesis.Words.test(build, id, socket.assigns[:user_id], draft) do
        {:ok, line} -> {:reply, {:ok, %{"sent" => line}}, socket}
        {:error, msg} when is_binary(msg) -> {:reply, {:error, %{message: msg}}, socket}
        _ -> {:reply, {:error, %{message: "Couldn't send the test."}}, socket}
      end
    end)
  end

  def handle_in(event, _params, socket) when event in ["words_for_row", "words_set", "words_reset", "words_test"] do
    {:reply, {:error, %{message: "Those words didn't come through."}}, socket}
  end

  # ALERTS-PLAN §3.1 — the bolt's other half. NOT host-gated, and that is the
  # point: this is the one surface in the product that answers a guest's own
  # question about an event, which is "what is this going to send me, and can I
  # stop it". `Autogenesis.Coming` reads platform facts only — no roster, no
  # counts, nothing about anybody else on the page.
  # RUN-IT-PLAN part 2, §B: the host's one history of this event — the log
  # plus only the deliveries the log does not already say — and what is
  # coming, which is the top of that page. Host-gated: the log is the desk's.
  def handle_in("host_activity", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      {:reply,
       {:ok,
        %{
          "entries" => Autogenesis.Activity.for_host(build, user_id),
          "coming" => Autogenesis.Coming.for_viewer(build, AutogenesisWeb.BuildChannel.Hosting.viewer_member_key(socket))
        }}, socket}
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # EVENT-ALERTS-PLAN §3.4 — "Watch it", with a real preview. The desk row
  # shows how Mimi read the host's sentence BEFORE anything is saved; the
  # commit saves exactly that, with no second model call. Hosts only (owner or
  # co-host), like the facts the alert reads. See `Autogenesis.Watch`.
  def handle_in("preview_watch", %{"rule" => %{} = rule} = params, socket) do
    preview_watch(rule, params, socket)
  end

  def handle_in("preview_watch", %{"sentence" => sentence} = params, socket) when is_binary(sentence) do
    preview_watch(sentence, params, socket)
  end

  def handle_in("preview_watch", _params, socket),
    do: {:reply, {:error, %{"message" => "Choose a condition or describe what to watch."}}, socket}

  def handle_in("commit_watch", %{"token" => token} = params, socket) when is_binary(token) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      channels = if is_list(params["channels"]), do: params["channels"], else: nil
      tz = if is_integer(params["tz_offset"]), do: params["tz_offset"], else: 0

      case Autogenesis.Watch.commit(build, user_id, token, channels, tz_offset: tz) do
        {:ok, reply} ->
          {:reply, {:ok, reply}, socket}

        {:error, :expired} ->
          {:reply, {:error, %{"code" => "expired", "message" => "That preview expired."}}, socket}

        {:error, msg} when is_binary(msg) ->
          {:reply, {:error, %{"message" => msg}}, socket}

        _ ->
          {:reply, {:error, %{"message" => "Mimi couldn't save that."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  def handle_in("commit_watch", _params, socket),
    do: {:reply, {:error, %{"message" => "token required"}}, socket}

  def handle_in("whats_coming", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    {:reply, {:ok, Autogenesis.Coming.for_viewer(build, AutogenesisWeb.BuildChannel.Hosting.viewer_member_key(socket))}, socket}
  end

  # Turn this ONE event down, or back up. Keyed on the roster's unified member
  # id so a link guest has the same control an account holder does — the
  # majority of an event's audience has no account, and a mute they cannot
  # reach is not a mute.
  def handle_in("mute_event", %{"muted" => muted}, socket) when is_boolean(muted) do
    case AutogenesisWeb.BuildChannel.Hosting.viewer_member_key(socket) do
      nil ->
        {:reply, {:error, %{code: "forbidden", message: "Join this event first."}}, socket}

      key ->
        case Autogenesis.EventMutes.set(socket.assigns.build_id, key, muted) do
          {:ok, state} -> {:reply, {:ok, %{"muted" => state}}, socket}
          _ -> {:reply, {:error, %{message: "Couldn't change that."}}, socket}
        end
    end
  end

  def handle_in("mute_event", _params, socket) do
    {:reply, {:error, %{message: "muted required"}}, socket}
  end

  # UX-AUDIT M9: a guest's own email switches for this event, read and set
  # from the guest screen's bell – the mute (everything but a change of plan)
  # and this event's chat by email. The mute always worked for a link guest
  # on the server; nothing on their screen could reach it.
  def handle_in("mail_prefs", _params, socket) do
    case AutogenesisWeb.BuildChannel.Hosting.viewer_member_key(socket) do
      nil ->
        {:reply, {:error, %{code: "forbidden", message: "Join this event first."}}, socket}

      key ->
        build_id = socket.assigns.build_id

        {:reply,
         {:ok,
          %{
            "muted" => MapSet.member?(Autogenesis.EventMutes.keys(build_id), to_string(key)),
            "chat_mail" => not MapSet.member?(Autogenesis.ChatDelivery.chat_mail_off_keys(build_id), to_string(key))
          }}, socket}
    end
  end

  def handle_in("chat_mail", %{"on" => on}, socket) when is_boolean(on) do
    # THE SAME BAR AS `host_ask` (audit review, Sep 19 2026): a device token is
    # not somebody who joined. Without this, anybody holding the link could
    # append to the event's shared `chat_mail_off` row from a fresh browser,
    # unbounded and unrated – self-scoped, so nothing leaked, but it is a
    # write into shared event state by a stranger.
    build_id = socket.assigns.build_id
    key = AutogenesisWeb.BuildChannel.Hosting.viewer_member_key(socket)

    joined? =
      is_binary(key) and
        (is_integer(socket.assigns[:user_id]) or Autogenesis.Participants.get(build_id, key) != nil)

    if joined? do
      if on,
        do: Autogenesis.ChatDelivery.turn_chat_mail_on(build_id, to_string(key)),
        else: Autogenesis.ChatDelivery.turn_chat_mail_off(build_id, to_string(key))

      Autogenesis.Funnel.track("chat_mail_set", %{build_id: build_id, props: %{"on" => on, "door" => "event"}})
      {:reply, {:ok, %{"chat_mail" => on}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Join this event first."}}, socket}
    end
  end

  def handle_in("chat_mail", _params, socket) do
    {:reply, {:error, %{message: "on required"}}, socket}
  end

  # UX-AUDIT-5 L1: "Take me off this event", from the same sheet as the two
  # email switches above – a link guest's own Leave, on their own token only.
  # The host is not told. Body: `Members.leave_as_guest/1`.
  def handle_in("leave_as_guest", params, socket) do
    # UX-AUDIT-6 M3: "tell_paid": true – they paid, and chose to let the host
    # know so they can be paid back. Otherwise leaving stays private.
    AutogenesisWeb.BuildChannel.Members.leave_as_guest(socket, is_map(params) and params["tell_paid"] == true)
  end

  # UX-AUDIT M2: where guests' replies to this event's emails go. OWNER ONLY:
  # "to my email" puts the owner's own address on every guest email.
  def handle_in("set_reply_route", %{"to_host" => on}, socket) when is_boolean(on) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.owner?(socket.assigns[:user_id], build) do
      Autogenesis.EmailReplies.set_to_host(build.id, on)
      Autogenesis.Funnel.track("reply_route_set", %{user_id: socket.assigns[:user_id], build_id: build.id, props: %{"to_host" => on}})
      {:reply, {:ok, %{"replies_to_host" => on}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can change where replies go."}}, socket}
    end
  end

  def handle_in("set_reply_route", _params, socket) do
    {:reply, {:error, %{message: "to_host required"}}, socket}
  end

  # (`draft_nudge` – a model draft of one message in the host's voice – was
  # here. MESSAGES-PLAN took model drafts out of the composer, and ASKING-PLAN
  # took the last caller, the chase sheet's "Try another": the asks speak in
  # the event's own lines now, voiced once per event by `VoicePass`.)

  # What a co-host hears when the owner has not allowed co-hosts to hand jobs
  # to Mimi (Manager.may_hand_over?/2). Used by set_care and set_manager.
  @cohost_handover_refusal "The owner hasn't let co-hosts hand jobs to Mimi."

  # ASKING-PLAN §4 – WHEN MIMI ASKS, in the host's hand. Any host, like the
  # countdown's own switches: this moves or silences a message, it hands
  # nothing to Mimi. One of:
  #
  #   {"off": [moment]}                       which asks are switched off
  #   {"moment": m, "date": "YYYY-MM-DD"}     move one ask to that day
  #   {"moment": m, "reset": true}            back to the day that fits
  #
  # A moved day is stored relative to answer-by (after the start on an open
  # vote), so it follows the event if the event moves. Replies with the
  # desk's `asking` payload.
  def handle_in("set_asking", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    today = Autogenesis.Occurrence.event_today(build)

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      row = Autogenesis.AutoChase.get(build.id) || %{}
      shifts = Autogenesis.AskSchedule.shifts(row)

      change =
        case params do
          %{"off" => off} when is_list(off) ->
            {:ok, %{"off" => off}, "off"}

          %{"moment" => m, "reset" => true} when is_binary(m) ->
            # UX-AUDIT-12 M2: back to Mimi's day AND time.
            Autogenesis.MessageTimes.reset(build.id, "ask:" <> m)
            {:ok, %{"shift" => Map.delete(shifts, m)}, "reset"}

          %{"moment" => m, "date" => iso} when is_binary(m) and is_binary(iso) ->
            with true <- m in Autogenesis.AskSchedule.moments(),
                 {:ok, day} <- Date.from_iso8601(String.slice(iso, 0, 10)),
                 %{} = inputs <- Autogenesis.AskSchedule.inputs(build, today, row) do
              shift =
                case inputs[:answer_by] do
                  %Date{} = by -> %{"before" => max(Date.diff(by, day), 1)}
                  _ -> %{"after" => max(Date.diff(day, inputs.start), 1)}
                end

              # UX-AUDIT-12 M2: and, when the sheet sends one, its time of day.
              if is_integer(params["minute"]), do: Autogenesis.MessageTimes.move_ask(build.id, m, params["minute"])

              {:ok, %{"shift" => Map.put(shifts, m, shift)}, "moved"}
            else
              _ -> {:error, "That day doesn't work for this ask."}
            end

          _ ->
            {:error, "That didn't come through."}
        end

      case change do
        {:ok, update, kind} ->
          {:ok, _} = Autogenesis.AutoChase.set(build, update)

          Autogenesis.Funnel.track("asking_set", %{
            user_id: user_id,
            build_id: build.id,
            props: %{"change" => kind, "moment" => to_string(params["moment"] || ""), "off" => length(update["off"] || [])}
          })

          {:reply, {:ok, %{"asking" => Autogenesis.EventBrief.asking(Sandbox.get_build!(build.id), today)}}, socket}

        {:error, msg} ->
          {:reply, {:error, %{code: "invalid", message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # ====================================================================
  # CO-HOSTS + EVENT DETAILS (HOST-PLAN §2) — owner/host tooling.
  # ====================================================================

  # Owner-only: elevate/demote a member (account holders only) to co-host.
  def handle_in("set_cohost", %{"user_id" => uid} = params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    on? = params["on"] != false

    # An Ask Mimi co-host card taps this same handler with "door" => "ask_mimi".
    reply =
    cond do
      not AutogenesisWeb.BuildChannel.Writes.owner?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner can name co-hosts."}}, socket}

      true ->
        case Integer.parse(to_string(uid)) do
          {account_id, ""} when account_id != build.owner_id ->
            case Sandbox.set_cohost(build.id, account_id, on?) do
              {:ok, _} ->
                AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, build})
                # Tell them (in-app + push, tap-through to the event). Their
                # host controls light up on the next open — the socket's
                # capability context is fixed per connection.
                if on?, do: AutogenesisWeb.BuildChannel.Hosting.notify_cohost(build, account_id, socket.assigns[:user_id])
                {:reply, {:ok, %{"user_id" => to_string(account_id), "cohost" => on?}}, socket}

              {:error, :not_a_member} ->
                {:reply, {:error, %{code: "not_found", message: "Invite them first – co-hosts are members."}}, socket}

              {:error, _} ->
                {:reply, {:error, %{message: "Couldn't update co-hosts."}}, socket}
            end

          _ ->
            {:reply,
             {:error, %{code: "invalid", message: "Co-hosts need a Mimi account – invite them by email as a co-host."}},
             socket}
        end
    end

    Autogenesis.HostCard.track_reply(reply, build, socket.assigns[:user_id], "cohost", [if(on?, do: "on", else: "off")], params)
  end

  # UX-AUDIT-5 M5 — HAND THIS EVENT ON (Autogenesis.HostOffers). Four events:
  # the Settings read, the owner's offer (also the Ask Mimi card's tap, door
  # "ask_mimi"), the owner's withdraw, and the co-host's answer.
  def handle_in("host_offer", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build),
      do: {:reply, {:ok, Autogenesis.HostOffers.sheet(build, user_id)}, socket},
      else: {:reply, {:error, %{code: "forbidden"}}, socket}
  end

  def handle_in("offer_host", %{"user_id" => uid} = params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    door = if params["door"] == "ask_mimi", do: "ask_mimi", else: "settings"

    reply =
      case Autogenesis.HostOffers.offer(build, user_id, uid, params["then"], door) do
        {:ok, view} -> {:reply, {:ok, %{"host_offer" => view}}, socket}
        {:error, code, message} -> {:reply, {:error, %{code: code, message: message}}, socket}
      end

    Autogenesis.HostCard.track_reply(reply, build, user_id, "hand_over", ["hand_over"], params)
  end

  def handle_in("withdraw_host_offer", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case Autogenesis.HostOffers.withdraw(build, socket.assigns[:user_id]) do
      :ok -> {:reply, {:ok, %{"host_offer" => nil}}, socket}
      {:error, code, message} -> {:reply, {:error, %{code: code, message: message}}, socket}
    end
  end

  # The co-host's yes or no. A yes replies before the `host_changed` push
  # reaches this socket, and the app reopens the event on that push.
  def handle_in("answer_host_offer", %{"accept" => accept?}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    result =
      if accept? == true,
        do: Autogenesis.HostOffers.accept(build, user_id),
        else: Autogenesis.HostOffers.decline(build, user_id)

    case result do
      {:ok, _} -> {:reply, {:ok, %{"accepted" => true}}, socket}
      :ok -> {:reply, {:ok, %{"accepted" => false}}, socket}
      {:error, code, message} -> {:reply, {:error, %{code: code, message: message}}, socket}
    end
  end

  # CARE-PLAN §3d: "Let Mimi handle it" – ANY HOST (owner ruling, Sep 16
  # 2026). It authorizes sends in the event's name, and a co-host is one of the
  # people the event speaks for: guests still only get words a host approved.
  # %{"weather" => bool, "coverage" => bool, "coverage_template" => str}; reply
  # is the desk's care block.
  def handle_in("set_care", params, socket) when is_map(params) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can hand things to Mimi."}}, socket}

      # Handing a job over needs the owner's say-so for co-hosts; taking one
      # back never does (Manager.may_hand_over?/2).
      Autogenesis.Manager.hands_over?(params) and not Autogenesis.Manager.may_hand_over?(build, user_id) ->
        {:reply, {:error, %{code: "cohost_not_allowed", message: @cohost_handover_refusal}}, socket}

      true ->
        {:ok, care} = Autogenesis.Care.set(build, params)
        AutogenesisWeb.BuildChannel.Hosting.track_handover(build, user_id, "care", params)
        {:reply, {:ok, %{"care" => care}}, socket}
    end
  end

  # MANAGER-PLAN §1: the two switches — OWNER only (they authorize acting
  # in the event's name). Reply is the desk's manager block.
  # SKELETON §7: "run it again" — a NEW event with the same page and none of
  # the history. Owner-only: it creates a build under their account, and a
  # co-host forking someone else's event into their own is not a thing
  # anyone asked for.
  # ── VISUAL-PLAN: the event's artwork ──────────────────────────────────────
  #
  # Three doors, deliberately cheapest-first, because only one of them costs a
  # model call:
  #
  #   pick_motif        free — swap to one of the two alternates the original
  #                     generation already returned
  #   set_motif_palette free — recolor the artwork the host already has
  #   regenerate_motif  one call — new artwork, optionally in their own words
  #
  # OWNER-gated, matching the theme sheet these live in: how the event looks is
  # edit-mode tooling, which the doctrine keeps owner-only.

  # The held alternates, composed for preview ON DEMAND rather than riding on
  # every page load. They are owner-only information and useless to anyone who
  # cannot pick one, so building them costs nothing until a host opens the
  # sheet that offers them.
  def handle_in("list_motif_options", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      # The event as the host is looking at it: in edit mode the drawing
      # waiting in the draft is "On now", and it is not offered again.
      seen =
        if AutogenesisWeb.BuildChannel.Hosting.in_session?(socket),
          do: AutogenesisWeb.BuildChannel.Hosting.with_staged_look(build),
          else: build

      {:reply,
       {:ok,
        %{
          "options" => motif_choices(seen, 12, AutogenesisWeb.BuildChannel.Hosting.current_motif_id(build)),
          # THE HOST'S FIVE (owner, Sep 25 2026): how many drawings are saved,
          # counting one waiting in the draft, and the most there can be.
          "drawn" => Autogenesis.Motif.drawn_count(AutogenesisWeb.BuildChannel.Hosting.with_staged_look(build)),
          "drawn_max" => Autogenesis.Motif.max_drawn()
        }}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the artwork."}},
       socket}
    end
  end

  # Addressed by ID, which every current sheet sends. The index clause below
  # is for installed apps from Sep 4–12 2026 only (the index sender was
  # replaced Sep 12); delete it once a version floor is set past them –
  # CLEANUP-PLAN §9 row 23. Both land on one write path.
  def handle_in("pick_motif", %{"id" => id}, socket) when is_binary(id) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build -> set_motif_choice(build, id, socket) end)
  end

  def handle_in("pick_motif", %{"index" => index}, socket) when is_integer(index) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      case Autogenesis.Motif.swap(build, index) do
        # A page change like any other: it waits for Save (UX-AUDIT-11 H2).
        {:ok, chosen, options} ->
          AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif: chosen, motif_options: options}, socket)

        :error ->
          {:error, "That look is no longer available."}
      end
    end)
  end

  def handle_in("set_motif_palette", %{"palette" => colors}, socket) when is_map(colors) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      # The artwork being recoloured is the one the draft holds when it holds
      # one – a second colour edit must build on the first, and a drawing
      # picked but not yet saved is the one on the host's screen.
      with %{} = raw <- Autogenesis.Builds.Draft.look(Autogenesis.Builds.Draft.get(build.id))["motif"] || build.motif,
           {:ok, spec} <- Autogenesis.Motif.parse(raw),
           {:ok, recolored} <- Autogenesis.Motif.with_palette(spec, colors) do
        # A page change: it waits for Save (UX-AUDIT-11 H1).
        AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif: recolored}, socket)
      else
        # `with_palette/2` refuses an edit that would orphan a color the
        # artwork paints with — the slot name would survive substitution and
        # render black. Nothing is written.
        _ -> {:error, "Could not apply those colors."}
      end
    end)
  end

  # EVENT-IMAGE-PLAN §3 — how loud this event is. Free: the artwork does not
  # change, only which of it is drawn and how large. `none` puts it away
  # without discarding anything, so the switch back is the same tap.
  def handle_in("set_motif_variant", %{"variant" => variant} = params, socket) when is_binary(variant) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      if variant in Autogenesis.Motif.variants() do
        # A page change: it waits for Save (UX-AUDIT-11 H1).
        AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif_variant: variant}, socket)
      else
        {:error, "That is not one of the looks."}
      end
    end)
    # An Ask Mimi artwork card (look=) taps this same door.
    |> Autogenesis.HostCard.track_reply(%{id: socket.assigns.build_id}, socket.assigns[:user_id], "artwork", ["look"], params)
  end

  # COVER HEIGHT (owner, Sep 22 2026) — how tall the host's own photo is drawn
  # at the top of the event: short | medium | tall. A write, never a
  # regeneration, and the photo only (see `Motif.cover_heights/0` for why the
  # generated artwork keeps the heights it is composed at).
  def handle_in("set_cover_height", %{"height" => height} = params, socket) when is_binary(height) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      # "auto" (owner, Sep 28 2026) hands the shape back to the photo's own.
      if height in Autogenesis.Motif.cover_heights() or height == "auto" do
        # A page change: it waits for Save (UX-AUDIT-11 H1).
        stored = if height == "auto", do: nil, else: height
        result = AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{cover_height: stored}, socket)

        with {:ok, _} <- result do
          Autogenesis.Funnel.track("cover_height_set", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{
              "height" => height,
              "door" => if(params["door"] in ~w(artwork ask_mimi), do: params["door"], else: "artwork")
            }
          })
        end

        result
      else
        {:error, "That is not one of the heights."}
      end
    end)
    # An Ask Mimi artwork card (height=) taps this same door.
    |> Autogenesis.HostCard.track_reply(%{id: socket.assigns.build_id}, socket.assigns[:user_id], "artwork", ["height"], params)
  end

  # THE PHOTO'S POINT (owner, Sep 27 2026): where every crop of the host's
  # photo is aligned – {"x", "y"} 0–1 from the Look sheet's drag, or
  # {"auto": true} to hand it back to the automatic look. A page change like
  # the height: it waits for Save.
  def handle_in("set_cover_focus", params, socket) when is_map(params) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      # COVER-PLAN §5: and how far the host zoomed in about it ("zoom", 1–3).
      point =
        case params do
          %{"auto" => true} -> :auto
          %{"x" => x, "y" => y} when is_number(x) and is_number(y) -> {x, y, params["zoom"]}
          _ -> nil
        end

      with {:ok, attrs} <- Autogenesis.CoverFocus.host_attrs(build, point),
           {:ok, _} = result <- AutogenesisWeb.BuildChannel.Hosting.write_look(build, attrs, socket) do
        Autogenesis.Funnel.track("cover_focus_set", %{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          props: %{
            "by" => if(point == :auto, do: "auto_asked", else: "host"),
            "door" => if(params["door"] == "ask_mimi", do: "ask_mimi", else: "artwork")
          }
        })

        with {_, _, z} when is_number(z) <- point do
          Autogenesis.Funnel.track("cover_zoom_set", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{"zoom" => z, "door" => if(params["door"] == "ask_mimi", do: "ask_mimi", else: "host")}
          })
        end

        result
      end
    end)
    # An Ask Mimi artwork card (frame= / zoom=) taps this same door.
    |> Autogenesis.HostCard.track_reply(%{id: socket.assigns.build_id}, socket.assigns[:user_id], "artwork", ["focus"], params)
  end

  # LIGHT OR DARK, BY THE PICTURE (COVER-PLAN §3): a host's app has the cover
  # and read how light it is. A fact about the picture, not a page change –
  # stored at once, only for the live cover or the one waiting in this host's
  # draft, and only from somebody who can edit the event.
  def handle_in("report_cover_tone", %{"url" => url, "tone" => tone}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      staged = AutogenesisWeb.BuildChannel.Hosting.with_staged_look(build)
      covers = [Autogenesis.Motif.cover_for(build), Autogenesis.Motif.cover_for(staged)]

      case Autogenesis.CoverTone.record(build.id, url, tone, covers) do
        :ok ->
          Autogenesis.Funnel.track("cover_tone_read", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{"tone" => tone}
          })

          {:reply, :ok, socket}

        {:error, code} ->
          {:reply, {:error, %{code: code}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  def handle_in("report_cover_tone", _params, socket),
    do: {:reply, {:error, %{code: "bad_request"}}, socket}

  # EVENT-IMAGE-PLAN §1 — the host's own word over their own artwork. A WRITE,
  # never a regeneration: the fragment holds no text, so the platform draws
  # this string over the drawing and changing it is one field, which is the
  # entire reason it is declared rather than baked in.
  def handle_in("set_motif_display", %{"style" => style} = params, socket) when is_map(style) and not is_map_key(params, "text") do
    # THE WORDS' SIZE, PLACE AND TILT (Journey 19) – a page change like the
    # words themselves, so it waits for Save. Merged over what is set, so one
    # control never resets another; an empty value clears that one part.
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      current = Autogenesis.Motif.Display.sanitize_style(Map.get(AutogenesisWeb.BuildChannel.Hosting.with_staged_look(build), :motif_display_style))
      cleared = for {k, v} <- style, v in [nil, ""], do: k
      next = current |> Map.drop(cleared) |> Map.merge(Autogenesis.Motif.Display.sanitize_style(style))

      Autogenesis.Funnel.track("artwork_words_styled", %{
        user_id: socket.assigns[:user_id],
        build_id: build.id,
        props: Map.take(style, ~w(size place tilt))
      })

      AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif_display_style: if(next == %{}, do: nil, else: next)}, socket)
    end)
  end

  def handle_in("set_motif_display", params, socket) when is_map(params) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      case Autogenesis.Motif.Display.sanitize(params["text"]) do
        # A page change: it waits for Save (UX-AUDIT-11 H1).
        {:ok, text} ->
          AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif_display: text}, socket)

        # An emptied field must SILENCE a display the artwork declared, not
        # fall back to it — so "cleared" is stored as "" and read differently
        # from never having typed anything.
        :clear ->
          AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif_display: ""}, socket)

        :error ->
          {:error, "That cannot be drawn on the artwork."}
      end
    end)
  end

  # EVENT-IMAGE-PLAN §4 — the event's own picture, through either door.
  #
  #   {"url": "..."}                 a file the host just uploaded
  #   {"query": "...", "kind": "..."} a thing they NAMED, resolved server-side
  #
  # The url door only accepts one of OUR OWN uploads. The card renderer fetches
  # whatever is stored and embeds it, so an arbitrary host-supplied address
  # would be the server fetching a URL a user chose — the resolver door exists
  # precisely so naming a thing does not require that.
  #
  # {"url": ""} takes the picture off. The variant is left alone: `photo` with
  # no picture falls back to the artwork on its own, so putting one back
  # restores the choice instead of asking for it again.
  def handle_in("set_cover_image", params, socket) when is_map(params) do
    # THE ONE ARTWORK CHANGE THAT IS LIVE AT ONCE (owner, Sep 24 2026): the
    # host pins a picture and backs out to see it on their home.
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      with {:ok, attrs} <- Autogenesis.Cover.attrs(build, params),
           do: AutogenesisWeb.BuildChannel.Hosting.write_look(build, attrs, socket)
    end)
  end

  # CREATE-PLAN §16 — THE PICTURE PICKER. One page of results for a tab and a
  # query (`PicturePicker.search/3`), and the mood chips for this event. Owner
  # only, the same gate as the artwork it feeds; a tapped result comes back
  # through `set_cover_image` as `{"pick": id}`, never as a URL.
  def handle_in("search_pictures", params, socket) when is_map(params) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      case Autogenesis.PicturePicker.search(build, user_id, params) do
        {:ok, page} ->
          {:reply, {:ok, page}, socket}

        {:error, message} ->
          {:reply, {:error, %{code: "search_failed", message: message}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the artwork."}}, socket}
    end
  end

  # MEDIA-AUDIT U2 – the page's Background photo through the same picker as the
  # cover. A tapped result comes back as its signed id and is turned into an
  # address here (a stock photo kept as our own copy, like the cover's); the
  # app then stages it as the theme's `background_image`, the way an upload
  # already was, so it waits for Save with the rest of the look.
  def handle_in("resolve_picture_pick", %{"pick" => token}, socket) when is_binary(token) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      case Autogenesis.Cover.resolve_pick(token, build) do
        {:ok, url, _credit} ->
          {:reply, {:ok, %{"url" => url}}, socket}

        {:ok, url} ->
          {:reply, {:ok, %{"url" => url}}, socket}

        {:error, message} ->
          {:reply, {:error, %{code: "invalid", message: message}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the look."}}, socket}
    end
  end

  # THE STICKERS THIS EVENT IS OFFERED (Journey 21): by its occasion, its
  # month, then the everyday set – served, so a new set needs no app release.
  def handle_in("sticker_set", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"groups" => Autogenesis.Stickers.groups(build)}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can decorate the event."}}, socket}
    end
  end

  def handle_in("picture_moods", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"moods" => Autogenesis.PicturePicker.moods(build), "tabs" => Autogenesis.PicturePicker.tabs()}},
       socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the artwork."}}, socket}
    end
  end

  # Queued, not awaited: generation is a model call and the sheet must not sit
  # on it. The client shows the artwork it has until the new one lands.
  def handle_in("regenerate_motif", params, socket) when is_map(params) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    # An Ask Mimi artwork card (new=) taps this same door, quota and all.
    reply =
    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      # The five, the quota and the queue are one door (`Hosting.request_motif/3`)
      # – Make it yours' Ask box asks for artwork through it too.
      case AutogenesisWeb.BuildChannel.Hosting.request_motif(build, socket.assigns[:user_id], params["prompt"]) do
        :ok -> {:reply, {:ok, %{"queued" => true}}, socket}
        {:error, code, message} -> {:reply, {:error, %{code: code, message: message}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the artwork."}},
       socket}
    end

    Autogenesis.HostCard.track_reply(reply, build, socket.assigns[:user_id], "artwork", ["new"], params)
  end

  # THE HOST'S FIVE (owner, Sep 25 2026): a saved drawing out of the strip, to
  # make room. Written at once – the strip is the host's tooling, not page
  # content. The drawing on the event, live or waiting in the draft, stays.
  def handle_in("dismiss_motif", %{"id" => id}, socket) when is_binary(id) do
    AutogenesisWeb.BuildChannel.Hosting.with_motif_owner(socket, fn build ->
      staged = AutogenesisWeb.BuildChannel.Hosting.with_staged_look(build)

      worn = [
        AutogenesisWeb.BuildChannel.Hosting.current_motif_id(build),
        AutogenesisWeb.BuildChannel.Hosting.current_motif_id(staged)
      ]

      held = Map.get(build, :motif_options) || []

      cond do
        id in worn ->
          {:error, "That one is on the event – choose another first."}

        not Enum.any?(held, &(is_map(&1) and &1["id"] == id)) ->
          {:error, "That drawing is already gone."}

        true ->
          kept = Enum.reject(held, &(is_map(&1) and &1["id"] == id))

          with {:ok, updated} <-
                 build |> Sandbox.Build.motif_changeset(%{motif_options: kept}) |> Autogenesis.Repo.update() do
            Autogenesis.Funnel.track("artwork_drawing_dismissed", %{
              user_id: socket.assigns[:user_id],
              build_id: build.id,
              props: %{"drawn" => Autogenesis.Motif.drawn_count(AutogenesisWeb.BuildChannel.Hosting.with_staged_look(updated))}
            })

            {:ok,
             if(AutogenesisWeb.BuildChannel.Hosting.in_session?(socket),
               do: AutogenesisWeb.BuildChannel.Hosting.with_staged_look(updated),
               else: updated)}
          end
      end
    end)
  end



  # ONE IMPLEMENTATION, TWO DOORS — the same shape `write_rsvp/6` took for
  # SHELL-PLAN §3. The artwork sheet asks over the BUILD channel; the wait
  # screen's picker asks over the USER channel, because it is showing an event
  # that is still being made and joining a build channel to draw a strip is a
  # socket for a picture.
  #
  # Public so `UserChannel` can call it. Owner-gating stays at each door, since
  # each one knows its own socket.
  @doc """
  Every look this event could wear, best first, EXCLUDING the one it wears now.

  Two sources and the order matters: what the event is HOLDING comes first (a
  generated look the host has already seen, which the bank cannot give back),
  then the bank's own shortlist for this event.

  Composed on demand rather than carried on the row. A preview is unpainted like
  every other motif surface — the client resolves role names against its own
  tokens, so a tile looks like what the event would actually become.
  """
  def motif_choices(build, limit \\ 12, live_id \\ nil) do
    held =
      (Map.get(build, :motif_options) || [])
      |> Enum.with_index()
      |> Enum.flat_map(fn {raw, index} ->
        case Autogenesis.Motif.parse(raw) do
          {:ok, spec} -> [{spec, index}]
          {:error, _} -> []
        end
      end)

    seen = MapSet.new(held, fn {spec, _} -> spec["id"] end)
    current_id = AutogenesisWeb.BuildChannel.Hosting.current_motif_id(build)

    from_bank =
      build
      |> AutogenesisWeb.BuildChannel.Hosting.bank_brief()
      |> Autogenesis.Motif.Bank.shortlist(limit)
      |> Enum.reject(&(&1["id"] in seen or &1["id"] == current_id))
      |> Enum.map(&{&1, nil})

    (held ++ from_bank)
    |> Enum.reject(fn {spec, _} -> spec["id"] == current_id end)
    |> Enum.take(limit)
    |> Enum.map(fn {spec, index} ->
      %{
        "id" => spec["id"],
        "source" => spec["source"],
        # The old index-addressed door still works, so a client that has not
        # moved to ids keeps swapping held looks. nil for a bank candidate,
        # which has no index because it is not on the row.
        "index" => index,
        # One of the host's saved drawings: it can be removed to make room.
        "drawn" => index != nil and Autogenesis.Motif.drawn?(spec),
        # The one guests see now, while the host looks at a draft that wears
        # another: it cannot be removed.
        "live" => live_id != nil and spec["id"] == live_id,
        "preview" => Autogenesis.Motif.svg_for(spec, :card, 600, 315),
        "palette" => spec["palette"] || %{},
        "palette_dark" => spec["palette_dark"] || %{}
      }
    end)
  end

  @doc """
  Put one look on the event, addressed by its stable id.

  Public for the same reason as `motif_choices/2`. `socket` is the build
  channel's (the pick waits for Save) or `:live` from the wait screen. Returns
  the write's result, or `{:error, reason}` when the id names nothing this
  event can wear.
  """
  def set_motif_choice(build, id, socket) when is_binary(id) do
    # What goes back into the strip is what the host is looking at: the
    # drawing waiting in their draft when there is one, not the saved row's.
    base = if socket == :live, do: build, else: AutogenesisWeb.BuildChannel.Hosting.with_staged_look(build)

    held =
      (Map.get(base, :motif_options) || [])
      |> Enum.flat_map(fn raw ->
        case Autogenesis.Motif.parse(raw) do
          {:ok, spec} -> [spec]
          {:error, _} -> []
        end
      end)

    # HELD FIRST: if the host is holding a look with this id it is the one they
    # have seen, and a bank entry that happened to share the id must not shadow
    # it.
    case Enum.find(held, &(&1["id"] == id)) || Autogenesis.Motif.Bank.get(id) do
      nil ->
        {:error, "That look is no longer available."}

      chosen ->
        {:ok, chosen, options} = Autogenesis.Motif.choose(base, chosen)

        # An earlier saved drawing going back on: whether people return to
        # them is what the five are for.
        if Autogenesis.Motif.drawn?(chosen) and Enum.any?(held, &(&1["id"] == id)) do
          Autogenesis.Funnel.track("artwork_drawing_repicked", %{user_id: build.owner_id, build_id: build.id})
        end

        case socket do
          # The wait screen, while the event is still being made (UserChannel):
          # nobody has it and there is no draft to hold it in.
          :live ->
            build
            |> Sandbox.Build.motif_changeset(%{motif: chosen, motif_options: options})
            |> Autogenesis.Repo.update()

          # A page change: it waits for Save (UX-AUDIT-11 H2) – picking a
          # drawing went live at once while its colours waited, and a Save
          # after a recolour then put the old drawing back.
          socket ->
            AutogenesisWeb.BuildChannel.Hosting.write_look(build, %{motif: chosen, motif_options: options}, socket)
        end
    end
  end

  def set_motif_choice(_, _, _), do: {:error, "That look is no longer available."}

  # RUN-IT-AGAIN: who could come along to the copy, counted per answer, with
  # the rule each count follows — so the choice shows "4 came" and says what
  # "came" means here. Owner-only, like the act it prepares; counts only,
  # never names, so nothing here needs a guest-privacy read.
  def handle_in("fork_people", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.owner?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"options" => Autogenesis.Reuse.people_options(build)}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can run it again."}}, socket}
    end
  end

  # Params (all optional, `Reuse.fork_options/0`): "people" ("came" | "yes" | "ordered" | "none", default none),
  # "waitlist" (true also invites the people still waiting), "stock" ("left"), "lots" ("none"),
  # "lifecycle" + "lifecycle_param" for a copy with a different time shape.
  # The reply carries "invited" so the host is told how many invitations went.
  def handle_in("fork_event", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    params =
      if is_map(params) do
        params
        |> Map.take(Autogenesis.Reuse.fork_options())
        # Telemetry only: which door started the copy (the desk passes "desk").
        |> Map.put("door", AutogenesisWeb.BuildChannel.Hosting.fact_door(params) |> then(&if(&1 == "unknown", do: "settings", else: &1)))
      else
        %{}
      end

    # An Ask Mimi "run it again" card lands here through the same flow Settings
    # runs (door ask_mimi, which fork_with already records).
    reply =
    if AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build) do
      case Autogenesis.Reuse.fork_with(build, user_id, params) do
        {:ok, new_build, people} ->
          # `ChannelSerializer` (singular) IS NOT A MODULE. There is no such
          # alias in this file and no such module in the app — it resolved to
          # a bare `Elixir.ChannelSerializer`, which Elixir warns about and
          # compiles anyway. So "Run it again" forked the event and then
          # raised on the way out: the copy was made, the reply crashed the
          # channel, and the host saw it fail. The arity was wrong too —
          # there is no `build_summary/1` on the real module either.
          {:reply,
           {:ok,
            %{
              "build" => S.build_summary(new_build, "owner"),
              "invited" => people.invited,
              "skipped" => people.skipped,
              # Held until the copy has a day (`Reuse.release_invites/1`).
              "waiting" => Map.get(people, :waiting, 0)
            }}, socket}

        {:error, reason} when is_binary(reason) ->
          {:reply, {:error, %{code: "fork_failed", message: reason}}, socket}

        _ ->
          {:reply, {:error, %{code: "fork_failed", message: "Could not copy the event."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can run it again."}}, socket}
    end

    Autogenesis.HostCard.track_reply(reply, build, user_id, "again", ["again"], params)
  end

  # SKELETON §7: "start it over" — the SAME event, its rows cleared and its
  # guest list emptied, for a page whose link is already out. Destructive and
  # unrecoverable, so owner-only and confirmed on the client.
  def handle_in("reset_event", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build) do
      case Autogenesis.Reuse.reset(build, user_id) do
        {:ok, cleared} ->
          broadcast!(socket, "state_reset", %{})
          # Same undefined module as `fork_event` above: "Start it over"
          # cleared the event and then raised on the reply.
          {:reply, {:ok, %{"build" => S.build_detail(cleared)}}, socket}

        # The event has happened and other people left things on it. Refusing
        # destroys nothing, and "Run it again" is what the host wants in every
        # case this catches — a fresh copy, with this one left as it was.
        {:error, {:has_history, counts}} ->
          {:reply,
           {:error,
            %{
              code: "has_history",
              message: AutogenesisWeb.BuildChannel.Hosting.reset_refusal(counts),
              photos: counts.photos,
              messages: counts.messages,
              guests: counts.guests
            }}, socket}

        _ ->
          {:reply, {:error, %{code: "failed", message: "Could not start it over."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can start it over."}}, socket}
    end
  end

  # Call it off. ANY HOST (owner ruling, Sep 16 2026: "there is a reason they
  # were invited to be cohosts"). It was owner-only beside fork and reset, but
  # it is the one of the three that destroys nothing and can be undone, and the
  # co-host is often the one who learns it cannot happen. The other hosts are
  # told who did it (`Hosting.tell_other_hosts/4`) – the owner must never hear
  # it from a guest.
  #
  # Nothing is destroyed — this is the whole difference between it and
  # `delete_build`, which leaves everyone who was coming holding a link to a
  # 404. The page, the answers, the chat and the guest list stay exactly where
  # they are, the guests are told in the same breath, and the .ics goes out
  # cancelled so the entry in their calendar strikes itself through.
  def handle_in("cancel_event", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    params = if is_map(params), do: params, else: %{}

    reason =
      case params["reason"] do
        r when is_binary(r) -> String.trim(r)
        _ -> nil
      end

    # An Ask Mimi call-off card taps this same handler ("door" => "ask_mimi"):
    # the same notice goes out, and the door rides on event_cancelled.
    reply =
    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can call it off."}}, socket}

      not is_nil(build.cancelled_at) ->
        {:reply, {:error, %{message: "It's already called off."}}, socket}

      true ->
        case Sandbox.set_cancelled(build.id, true, reason) do
          {:ok, off} ->
            # Telling them is not optional here, and it is not a proposal: a
            # cancellation with nobody told is not a cancellation, it is a
            # no-show. The one place the platform sends without a second tap
            # — because the tap that got here already said it. Sent off this
            # request (UX-AUDIT-11 L1): the host does not wait on every email;
            # the desk says "Telling everyone now" until it is done.
            Autogenesis.Announce.send_in_background(off, :cancel, fn -> Autogenesis.Announce.send_cancelled(off, reason) end)
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, off})

            AutogenesisWeb.BuildChannel.Hosting.tell_other_hosts(off, user_id, "called off #{off.title}.", "host_acted")

            Autogenesis.Funnel.track("event_cancelled", %{
              user_id: user_id,
              build_id: build.id,
              props: %{
                "lifecycle" => build.lifecycle || "",
                "reason" => if(reason in [nil, ""], do: "none", else: "given"),
                "by" => AutogenesisWeb.BuildChannel.Hosting.acted_by(build, user_id),
                "door" => if(params["door"] == "ask_mimi", do: "ask_mimi", else: "settings")
              }
            })

            {:reply, {:ok, %{"build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(Sandbox.get_build!(build.id), socket)}}, socket}

          _ ->
            {:reply, {:error, %{message: "Couldn't call it off – try again."}}, socket}
        end
    end

    Autogenesis.HostCard.track_reply(reply, build, user_id, "call_off", ["call_off"], params)
  end

  # ROUND-DAY-PLAN §1 — ONE ROUND OFF. Any host, like the whole call-off.
  # `"preview" => true` returns the words guests would get (Event details
  # shows them before the tap); otherwise it calls the round off through
  # `Autogenesis.RoundOff`, sending `text` when the host edited it. An Ask
  # Mimi card taps this same handler with "door" => "ask_mimi" and the words
  # the card showed.
  def handle_in("round_off", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    params = if is_map(params), do: params, else: %{}
    date = if is_binary(params["date"]) and params["date"] != "", do: params["date"]
    note = if is_binary(params["note"]), do: params["note"]

    reply =
      cond do
        not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
          {:reply, {:error, %{code: "forbidden", message: "Only a host can call one off."}}, socket}

        params["preview"] == true ->
          case Autogenesis.RoundOff.preview(build, date, note) do
            {:ok, preview} -> {:reply, {:ok, preview}, socket}
            {:error, words} -> {:reply, {:error, %{message: words}}, socket}
          end

        true ->
          door = if params["door"] == "ask_mimi", do: "ask_mimi", else: "details"

          case Autogenesis.RoundOff.call_off(build, date, note, user_id, door: door, text: params["text"]) do
            {:ok, info} ->
              updated = Sandbox.get_build!(build.id)

              AutogenesisWeb.BuildChannel.Hosting.tell_other_hosts(
                updated,
                user_id,
                "called off #{updated.title} on #{Autogenesis.Announce.long_date(info["day"])}.",
                "host_acted"
              )

              {:reply, {:ok, Map.put(info, "build", AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket))}, socket}

            {:error, words} when is_binary(words) ->
              {:reply, {:error, %{message: words}}, socket}

            _ ->
              {:reply, {:error, %{message: "Couldn't call it off – try again."}}, socket}
          end
      end

    if params["preview"] == true,
      do: reply,
      else: Autogenesis.HostCard.track_reply(reply, build, user_id, "round_off", ["round_off"], params)
  end

  # Back on. The mirror image, and the reason cancelling is reversible at all:
  # a host who taps the wrong thing at 11pm should not have to rebuild their
  # event, and the people who were told it was off have to be told it isn't.
  def handle_in("restore_event", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    params = if is_map(params), do: params, else: %{}

    reply =
    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can put it back on."}}, socket}

      is_nil(build.cancelled_at) ->
        {:reply, {:error, %{message: "It's already on."}}, socket}

      true ->
        case Sandbox.set_cancelled(build.id, false) do
          {:ok, on} ->
            # Off this request, like the call-off, and behind it (one lock).
            Autogenesis.Announce.send_in_background(on, :restore, fn -> Autogenesis.Announce.send_restored(on) end)
            AutogenesisWeb.BuildChannel.Hosting.tell_other_hosts(on, user_id, "put #{on.title} back on.", "host_acted")

            Autogenesis.Funnel.track("event_restored", %{
              user_id: user_id,
              build_id: build.id,
              props: %{
                "by" => AutogenesisWeb.BuildChannel.Hosting.acted_by(build, user_id),
                "door" => if(params["door"] == "ask_mimi", do: "ask_mimi", else: "settings")
              }
            })

            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, on})
            {:reply, {:ok, %{"build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(Sandbox.get_build!(build.id), socket)}}, socket}

          _ ->
            {:reply, {:error, %{message: "Couldn't put it back on – try again."}}, socket}
        end
    end

    Autogenesis.HostCard.track_reply(reply, build, user_id, "back_on", ["back_on"], params)
  end

  # ANNOUNCE-PLAN §4: put a concern down. Any host — the desk is theirs — and
  # at the severity it currently has, so a dismissal cannot hide the same
  # concern getting worse.
  def handle_in("dismiss_concern", %{"id" => id} = params, socket) when is_binary(id) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    severity =
      case params["severity"] do
        s when s in ["info", "attention", "urgent"] -> String.to_existing_atom(s)
        _ -> :attention
      end

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      case Autogenesis.Care.dismiss(build.id, id, severity) do
        {:ok, _} -> {:reply, {:ok, %{"dismissed" => id}}, socket}
        _ -> {:reply, {:error, %{message: "Couldn't put that down – try again."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}
    end
  end

  # HOST AS SENSOR (Autogenesis.HostCheck): the host answers a question only
  # they can answer. Host-gated like every other desk act, and the answer is
  # validated against the closed vocabulary in HostCheck rather than here —
  # this row decides whether a message goes to somebody, so a value nobody
  # taught must not be able to reach it.
  def handle_in("host_check", %{"check" => check, "answer" => answer}, socket)
      when is_binary(check) and is_binary(answer) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      case Autogenesis.HostCheck.record(build.id, check, answer) do
        {:ok, a} ->
          Autogenesis.Funnel.track("host_check_answered", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{"check" => check, "answer" => a}
          })

          {:reply, {:ok, %{"check" => check, "answer" => a}}, socket}

        _ -> {:reply, {:error, %{message: "Couldn't save that – try again."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}
    end
  end

  # The Undo on the snackbar.
  def handle_in("undismiss_concern", %{"id" => id}, socket) when is_binary(id) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      Autogenesis.Care.undismiss(build.id, id)
      {:reply, {:ok, %{"restored" => id}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}
    end
  end

  # The two switches. "Let Mimi act" is ANY HOST's (owner ruling, Sep 16
  # 2026); "let Mimi shape the page" stays the OWNER's, because a page change is
  # edit-mode work and edit mode is theirs. A co-host's write that touches
  # `shape` is refused whole rather than half-applied, so the desk never shows
  # a switch that moved when it did not.
  def handle_in("set_manager", params, socket) when is_map(params) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can hand things to Mimi."}}, socket}

      Map.has_key?(params, "shape") and not AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner can let Mimi change the page."}}, socket}

      Map.has_key?(params, "cohosts") and not AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner decides what co-hosts can hand to Mimi."}}, socket}

      Autogenesis.Manager.hands_over?(Map.take(params, ["act"])) and
          not Autogenesis.Manager.may_hand_over?(build, user_id) ->
        {:reply, {:error, %{code: "cohost_not_allowed", message: @cohost_handover_refusal}}, socket}

      true ->
        {:ok, settings} = Autogenesis.Manager.set(build, params)
        AutogenesisWeb.BuildChannel.Hosting.track_handover(build, user_id, "manager", params)
        {:reply, {:ok, %{"manager" => settings}}, socket}
    end
  end

  # "LET MIMI HANDLE IT ALL" (owner, Sep 17 2026) — a shortcut that turns every
  # automatic job on (`Manager.handle_all/2`). Same gates as `set_manager`:
  # any host who may hand jobs over; the page part only for the owner.
  def handle_in("mimi_handle_all", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can hand things to Mimi."}}, socket}

      not Autogenesis.Manager.may_hand_over?(build, user_id) ->
        {:reply, {:error, %{code: "cohost_not_allowed", message: @cohost_handover_refusal}}, socket}

      true ->
        owner? = AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build)
        {:ok, settings} = Autogenesis.Manager.handle_all(build, owner?: owner?)

        Autogenesis.Funnel.track("mimi_handle_all", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"door" => to_string(params["door"] || "desk"), "by" => if(owner?, do: "owner", else: "cohost")}
        })

        {:reply, {:ok, %{"manager" => settings}}, socket}
    end
  end

  # What guests may get from Mimi once it is all hers – the preview the
  # shortcut shows first. Host-only; it is the host's words.
  def handle_in("mimi_handle_all_preview", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"messages" => Autogenesis.Manager.handle_all_preview(build)}}, socket}
    else
      {:reply, {:ok, %{"messages" => []}}, socket}
    end
  end

  # MANAGER-PLAN §2: a suggestion's "Do it" — any host, the platform's own
  # verb, run as the owner would have tapped it. The verb table is closed
  # (Autogenesis.Manager.verbs/0); args ride from the desk row.
  def handle_in("manager_act", %{"verb" => verb} = params, socket) when is_binary(verb) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    args = if is_map(params["args"]), do: params["args"], else: %{}

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}

      verb not in Autogenesis.Manager.verbs() ->
        {:reply, {:error, %{code: "invalid", message: "Mimi doesn't know how to do that."}}, socket}

      # A few verbs stay the OWNER's alone even on a co-host's desk. Without
      # this, "Do it again" on the closing row is a way around `fork_event`'s
      # owner check: this handler gates on host?/2, that one on owner?/2, and
      # both reach the same Reuse.fork/3.
      Autogenesis.Manager.owner_only?(verb) and not AutogenesisWeb.BuildChannel.Writes.owner?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner can run it again."}}, socket}

      true ->
        # A host's desk send is the host sending: it gets an id and a Sent row
        # like the composer's, so it can be corrected later (SentMessages).
        # Care's own sends (jobs handed over) do not pass through here.
        args =
          if verb == "send_blast",
            do: Map.put(args, "broadcast_id", Autogenesis.SentMessages.new_id()),
            else: args

        # WHICH HOST IS DOING THIS. A private answer is signed by its author,
        # and a co-host's word used to reach the guest under the owner's name
        # because `do_run` had only `build.owner_id` to hand (audit review,
        # Sep 19 2026). Every other verb ignores it.
        args = Map.put(args, "acting_host_id", socket.assigns[:user_id])

        case Autogenesis.Manager.run(build, verb, args, concern: params["concern"], auto: false) do
          {:ok, summary} ->
            if verb == "send_blast" do
              audience =
                case Autogenesis.Rsvps.blast_audience(args["audience"]) do
                  {:ok, a} -> a
                  _ -> "everyone"
                end

              AutogenesisWeb.BuildChannel.Access.log_broadcast(
                build.id,
                socket.assigns[:user_id],
                to_string(args["text"] || ""),
                audience,
                nil,
                nil,
                broadcast_id: args["broadcast_id"],
                written_by: args["written_by"]
              )
            end

            # ASSISTANT-BLUEPRINT §3: the host did this one themselves, so it
            # is spent – Mimi's lane must not queue the same act a minute later
            # on a job that is Handle it. Recorded as sent under the act's key.
            if is_binary(params["concern"]) and params["concern"] != "" do
              Autogenesis.Intents.record_sent(build, Autogenesis.Care.intent_key(params["concern"]), %{
                job: params["family"] || "desk",
                title: summary,
                words: args["text"],
                result: "You sent it",
                # A message it sent is the host's own row on Done
                # (`Plan.done/4`), so this one steps aside for it.
                broadcast_id: args["broadcast_id"]
              })

              Autogenesis.Funnel.track("concern_acted", %{
                user_id: socket.assigns[:user_id],
                build_id: build.id,
                props: %{"family" => params["family"] || "", "door" => params["door"] || "desk", "edited" => params["edited"] == true}
              })
            end

            # §3.4 "Save as an answer": the host just answered a question in
            # their own words – the next person who asks it gets them from Mimi.
            with %{"q" => q, "a" => a} when is_binary(q) and is_binary(a) <- params["save_answer"] do
              Autogenesis.Answers.save(build, %{"q" => q, "a" => a}, "desk")
            end

            # DESK-PLAN §5: what naturally follows, offered with the result.
            # The build is RE-READ because that is the point — the follow-on
            # for a date move is the change notice, and the notice only exists
            # once the date has actually moved.
            next = Autogenesis.Manager.follow_on(Sandbox.get_build!(build.id), verb)
            {:reply, {:ok, %{"summary" => summary, "next" => next}}, socket}

          {:error, :no_one_waiting} ->
            {:reply, {:error, %{message: "Nobody is waiting any more."}}, socket}

          {:error, :full} ->
            {:reply, {:error, %{message: "No room left – raise the capacity first."}}, socket}

          # A verb that already speaks the host's language (reply_private).
          {:error, msg} when is_binary(msg) ->
            {:reply, {:error, %{message: msg}}, socket}

          {:error, _} ->
            {:reply, {:error, %{message: "That didn't go through – try again."}}, socket}
        end
    end
  end

  # ── UX-AUDIT-2 M5: A GUEST'S PRIVATE LINE TO THE HOST ─────────────────────
  #
  # One thread per guest per event (`Autogenesis.HostMessages`). A guest reads
  # and writes their OWN; a host reads anybody's and answers one a guest
  # started – only a guest starts one (MESSAGES-PLAN, Sep 25 2026). Nothing
  # here is visible to any other guest.

  def handle_in("host_thread", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    me = AutogenesisWeb.BuildChannel.Components.socket_identity(socket)
    host? = AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build)

    key =
      case params["member_key"] do
        k when is_binary(k) and k != "" and host? -> k
        _ -> me && to_string(me)
      end

    if is_binary(key) do
      {:reply, {:ok, %{"messages" => Autogenesis.HostMessages.thread(build.id, key), "member_key" => key}}, socket}
    else
      {:reply, {:ok, %{"messages" => []}}, socket}
    end
  end

  # Messages → Guests (MESSAGES-PLAN): every guest who has written to the
  # hosts, newest first. HOSTS ONLY – a guest has their own one thread.
  def handle_in("host_threads", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"threads" => Autogenesis.HostMessages.threads(build.id)}}, socket}
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # `about` (optional): the broadcast id of the one-way message a guest is
  # answering from Alerts – the thread opens with that message in it
  # (`HostMessages.ask_about/4`, which reads it off the guest's own copy).
  def handle_in("host_ask", %{"text" => text} = params, socket) when is_binary(text) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    me = AutogenesisWeb.BuildChannel.Components.socket_identity(socket)

    cond do
      # The error says "add your name first", and now it is true: a device
      # token alone is not somebody the host can answer. An account holder is
      # named by their account; a guest must have named themselves (the same
      # bar the chat's first post sets), or this door is a way for anyone
      # holding a link to write into the hosts' bell from a fresh browser.
      is_nil(me) ->
        {:reply, {:error, %{code: "name_required", message: "Add your name first, so the host knows who's asking."}}, socket}

      # The code is what the app acts on – it asks the name, then sends again
      # (WALK-LOG journey 3).
      is_nil(socket.assigns[:user_id]) and is_nil(Autogenesis.Participants.get(build.id, to_string(me))) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "private_question", "name", "Add your name first, so the host knows who's asking.")

      # …AND AN EMAIL (owner, Sep 25 2026): the host's answer has to reach
      # them, not wait for them to reopen the event on this device.
      AutogenesisWeb.BuildChannel.Access.link_guest?(socket) and
          not AutogenesisWeb.BuildChannel.Access.reachable_guest?(socket, build.id) ->
        AutogenesisWeb.BuildChannel.Access.gate_refused(socket, "private_question", "email", "Leave an email so the host's answer can reach you.")

      AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{message: "You're hosting this one."}}, socket}

      true ->
        result =
          case params["about"] do
            bid when is_binary(bid) and bid != "" -> Autogenesis.HostMessages.ask_about(build, to_string(me), text, bid)
            _ -> Autogenesis.HostMessages.ask(build, to_string(me), nil, text, "ask")
          end

        case result do
          {:ok, _} -> {:reply, {:ok, %{"messages" => Autogenesis.HostMessages.thread(build.id, to_string(me))}}, socket}
          {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
        end
    end
  end

  # `entry` (optional): the door the host came by – "messages" (the Guests
  # tab), "push" – for telemetry. An answer only: a thread the guest started.
  def handle_in("host_reply", %{"member_key" => key, "text" => text} = params, socket)
      when is_binary(key) and is_binary(text) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case Autogenesis.HostMessages.reply(build, user_id, key, text, params["entry"]) do
        {:ok, _} -> {:reply, {:ok, %{"messages" => Autogenesis.HostMessages.thread(build.id, key)}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      Autogenesis.Funnel.track("host_thread_refused", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"reason" => "not_host", "entry" => to_string(params["entry"] || "thread")}
      })

      {:reply, {:error, %{code: "forbidden", message: "Only a host can answer a guest privately."}}, socket}
    end
  end

  # MANAGER-PLAN §3: a tidy (or its undo) — OWNER only (it publishes a page
  # change). Deterministic: the same node op a host's edit-mode tap runs.
  def handle_in("manager_shape", %{"nid" => nid, "prop" => prop} = params, socket) when is_binary(nid) and is_binary(prop) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      undo? = params["undo"] == true
      tidy = %{"nid" => nid, "prop" => prop, "value" => params["value"], "was" => params["was"]}

      # THE SAVE RULE (owner, Sep 24 2026): a host's tap on a page fix WAITS
      # FOR SAVE, from the desk, a decision card or Make it yours – nothing on
      # the page is live until saved, whichever door. Publishing it here also
      # overwrote an open draft with the live page plus the fix, so a look the
      # host was trying in Make it yours was lost. The one live path left is
      # the Done list's Undo of a fix Mimi made herself (`undo` without
      # `stage`): it takes back something already live.
      stage? = params["stage"] == true or not undo?

      case Autogenesis.Shape.apply_tidy(build, tidy, undo: undo?, auto: false, stage: stage?) do
        {:ok, summary, was} ->
          door = if params["door"] in ~w(make_it_yours desk decision), do: params["door"], else: "desk"

          Autogenesis.Funnel.track("page_fix_staged", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{"prop" => prop, "door" => door, "undo" => undo?}
          })

          # The socket's session is left as it was: Make it yours is already
          # an edit session and shows the change; a desk tap outside edit mode
          # keeps the host on the live event, and the desk's "not live yet"
          # row names what is waiting.
          {:reply, {:ok, %{"summary" => summary, "staged" => true, "was" => was}}, socket}

        {:ok, summary} -> {:reply, {:ok, %{"summary" => summary}}, socket}
        {:error, :not_found} -> {:reply, {:error, %{message: "That part isn't on the event any more."}}, socket}
        {:error, _} -> {:reply, {:error, %{message: "Couldn't change the event – try again."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the event."}}, socket}
    end
  end

  # Host-gated: the event-details card in the hub. Only the whitelisted
  # columns, only through details_changeset. A cleared field is "".
  #
  # TWO DOORS: an Ask Mimi settings card applies through THIS handler (the push
  # carries "door" => "ask_mimi"), so its validation and its side effects –
  # approving whoever waited, the photo batch, the broadcasts – are the
  # Settings page's own. The door only changes what telemetry records.
  #
  # SETTINGS-PLAN §2 (owner, Sep 27 2026): SAVE IS FOR WHAT GUESTS SEE ON THE
  # EVENT. A setting that does not change the event page – who can find it,
  # who may invite, the memory afterwards, the chat, what Mimi watches for –
  # is written now even while the panel is open, and only the rest waits for
  # Save. One call can carry both halves; the reply says which keys are live.
  def handle_in("set_event_details", %{"details" => details} = params, socket) when is_map(details) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    staged = AutogenesisWeb.BuildChannel.StagedSettings

    {live, held} = staged.split(details)

    reply =
      if live != %{} and AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) and
           staged.staging?(socket, build, params) do
        now_socket = Phoenix.Socket.assign(socket, :draft_session, false)
        now_params = params |> Map.drop(["stage"]) |> Map.put("details", live)

        case write_event_details(build, now_params, now_socket) do
          {:reply, {:ok, body}, _} when held == %{} ->
            staged.track_live(socket, build, live)
            {:reply, {:ok, Map.put(body, "live", Map.keys(live))}, socket}

          {:reply, {:ok, _body}, _} ->
            staged.track_live(socket, build, live)

            case write_event_details(Sandbox.get_build!(build.id), Map.put(params, "details", held), socket) do
              {:reply, {:ok, body}, s} -> {:reply, {:ok, Map.put(body, "live", Map.keys(live))}, s}
              other -> other
            end

          other ->
            other
        end
      else
        write_event_details(build, params, socket)
      end

    Autogenesis.HostCard.track_reply(reply, build, socket.assigns[:user_id], "details", Map.keys(details), params)
  end

  def handle_in("set_event_details", _params, socket) do
    {:reply, {:error, %{message: "details required"}}, socket}
  end

  # ONE-PANEL-PLAN §4: Make it yours' chips and the desk's details row, held
  # for Save on the event's own channel (the account channel's
  # `set_build_facts`, checked now and written at Save).
  def handle_in("stage_build_facts", params, socket) when is_map(params),
    do: AutogenesisWeb.BuildChannel.StagedSettings.stage_build_facts(socket, params)

  # ====================================================================
  # CALLS-PLAN §3 — THE EVENT'S ZOOM MEETING (any host)
  # ====================================================================

  # What Event details and the desk offer about the call, for THIS host:
  # "connect" (no Zoom on their account), "create", "created" (Mimi's meeting
  # is the event's link) or nil (not online, or a link of their own), plus
  # the recordings switch and whether Zoom last refused a change.
  def handle_in("call_status", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    uid = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(uid, build) do
      row = Autogenesis.Calls.get(build.id) || %{}

      {:reply,
       {:ok,
        %{
          "offer" => Autogenesis.Calls.offer(build, uid),
          "provider" => row["provider"],
          "zoom_account" => Autogenesis.Integrations.Zoom.status(uid)["account"],
          "recordings" => Autogenesis.CallRecordings.status(build),
          "sync_failed" => is_binary(row["sync_failed_at"])
        }}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can see this."}}, socket}
    end
  end

  # "Create the Zoom meeting" – Event details, the desk's row, Ask Mimi's card.
  # Answers like set_event_details does (the build, and what the audience is
  # now owed), because it IS a details write: the link lands on the event.
  def handle_in("call_create", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    uid = socket.assigns[:user_id]
    door = if params["door"] in ~w(settings desk ask_mimi), do: params["door"], else: "settings"

    if AutogenesisWeb.BuildChannel.Writes.host?(uid, build) do
      case Autogenesis.Calls.create(build, uid, door) do
        {:ok, updated} ->
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, updated})

          {:reply,
           {:ok,
            Map.merge(
              %{"build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket)},
              AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, updated)
            )}, socket}

        {:error, words} ->
          {:reply, {:error, %{code: "call_failed", message: words}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can create the event's call."}}, socket}
    end
  end

  # CALLS-PLAN §4: "Add Zoom recordings to Memories", the host's switch.
  def handle_in("call_recordings_set", %{"on" => on}, socket) when is_boolean(on) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      case Autogenesis.CallRecordings.set(build, on) do
        {:error, _} -> {:reply, {:error, %{message: "This event has no Zoom meeting from Mimi."}}, socket}
        _ -> {:reply, {:ok, Autogenesis.CallRecordings.status(build)}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change this."}}, socket}
    end
  end

  # ====================================================================
  # PHOTO APPROVAL — the host's gate on what the album shows other people
  # ====================================================================
  # Host-gated like every other act on somebody else's picture. Approving is
  # NOT deleting: withdrawing an approval puts the photograph back to being
  # visible only to whoever added it, while removing one is
  # `owner_collection_op` and is a different act with a different consequence.
  #
  # Each of these refreshes THIS socket's cached scope config and broadcasts so
  # every other socket rebuilds its own. That cache is what makes
  # project_for_socket a DB-free transform, and it is exactly where the
  # approved set lives — without the refresh a guest would keep seeing the old
  # wall until they reconnected, which is the one moment the host is watching.
  #
  # APPROVING NUDGES THE ARCHIVE SWEEP (Sep 16 2026). The morning a host lets
  # last night's photographs through is the moment `ArchiveActivity` exists
  # for, and until now nothing signalled it — the pictures were announced only
  # when somebody next added a row. `touched/1` is the same debounced signal a
  # collection insert sends, so approving twenty in a row is one push, and the
  # sweep announces a photograph at most once however often it is hidden and
  # shown again.
  def handle_in("approve_memory", %{"media_ref" => ref}, socket) when is_binary(ref) do
    AutogenesisWeb.BuildChannel.Writes.with_media_gate(socket, fn build ->
      from = AutogenesisWeb.BuildChannel.Writes.photo_state(build, ref)
      result = Autogenesis.MemoryApprovals.approve(build.id, ref, socket.assigns[:user_id])

      if result == :ok do
        Autogenesis.ArchiveActivity.touched(build.id)
        AutogenesisWeb.BuildChannel.Writes.track_photo("photo_shown", build, socket, from)
      end

      result
    end)
  end

  def handle_in("approve_memory", _params, socket),
    do: {:reply, {:error, %{message: "media_ref required"}}, socket}

  # KEEP IT HIDDEN, or TAKE AN APPROVAL BACK — one act, because both leave the
  # photograph where they must: visible to whoever added it and to the hosts,
  # to nobody else, and no longer waiting on the desk. Never a delete; "Take
  # this photo down" is `memory_remove` / `owner_collection_op`.
  #
  # Same gate and same refresh as approving (`with_media_gate`), which is what
  # takes it off every guest's page gallery, drop, memory view, album and tile
  # at once. Refused while the gate is off: with everybody seeing everything
  # there is nothing to hide FROM, and a row written then would be flipped
  # back by the switch-on batch anyway.
  def handle_in("hide_memory", %{"media_ref" => ref}, socket) when is_binary(ref) do
    AutogenesisWeb.BuildChannel.Writes.with_media_gate(socket, fn build ->
      if Autogenesis.MemoryApprovals.gated?(build) do
        from = AutogenesisWeb.BuildChannel.Writes.photo_state(build, ref)
        result = Autogenesis.MemoryApprovals.hide(build.id, ref, socket.assigns[:user_id])

        if result == :ok do
          AutogenesisWeb.BuildChannel.Writes.track_photo("photo_hidden", build, socket, from)
          # A hidden photo reaches not even its adder now (Sep 18 2026), so
          # they are told it wasn't shared – once, in the host's words.
          if from != "hidden", do: Autogenesis.Screening.tell_photo_author(build, ref)
        end

        result
      else
        :error
      end
    end)
  end

  def handle_in("hide_memory", _params, socket),
    do: {:reply, {:error, %{message: "media_ref required"}}, socket}

  # What is waiting, for the desk row and the album's own markers. ONE read
  # (Memories.partitioned) behind both, so the count and the wall cannot
  # disagree about which pictures are pending.
  # CROSS-EVENT AVAILABILITY — what this viewer already has on, so the grid and
  # the poll on THIS event can say so.
  #
  # PER SOCKET, NEVER SHARED STATE. It is assembled from the caller's own
  # answers and their own events and it goes to them alone: telling somebody
  # that Thursday is busy is helpful, telling the room that THEY are busy on
  # Thursday hands over a diary nobody asked for. `except` is this build —
  # you are not busy with the very event you are looking at.
  def handle_in("list_commitments", _params, socket) do
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id]

    rows =
      Autogenesis.Availability.commitments(identity, except: socket.assigns[:build_id])

    {:reply, {:ok, %{"commitments" => rows}}, socket}
  end

  # UX-AUDIT-4 M6: what each shown picture on this event shows, for a screen
  # reader – `%{needle => sentence}` (`Screening.alts/1`). Only pictures
  # anybody may see are in it, so every viewer gets the one map; changes
  # arrive as the "media_alts" push.
  def handle_in("media_alts", _params, socket) do
    {:reply, {:ok, %{"alts" => Autogenesis.Screening.alts(socket.assigns[:build_id])}}, socket}
  end

  def handle_in("list_pending_memories", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      {:reply, {:ok, AutogenesisWeb.BuildChannel.Writes.pending_payload(build)}, socket}
    else
      {:reply, {:error, %{message: "Only a host can see what is waiting"}}, socket}
    end
  end

  # ====================================================================
  # WAITLIST — the platform half of the one-node Waitlist component.
  # ====================================================================
  # Joining stamps identity AND customer_token (= the caller's member id)
  # server-side, and inserts with unique_by customer_token — one spot per
  # person, enforced inside the single-writer closure, so a double-tap or a
  # hostile client can never hold two spots or forge someone else's. The
  # note is trimmed and capped. A join notifies the owner (someone is
  # waiting); leaving is the member's own row only (own_only), the owner
  # works the list through the gated owner collection path instead.
  @waitlist_note_max_chars 200

  def handle_in("waitlist_join", %{"collection" => collection} = params, socket)
      when is_binary(collection) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    note = String.trim(to_string(params["note"] || ""))
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    guard = AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :waitlist)

    participant =
      if is_binary(member_id), do: Autogenesis.Participants.get(build_id, member_id), else: nil

    # DAYS-AND-SLOTS-PLAN §A2: waiting for particular DAYS – only days that
    # have their own limit in force; [] is the whole event, as before.
    days =
      case params["days"] do
        l when is_list(l) ->
          limits = Autogenesis.DayCapacity.limits(build, ast)
          l
          |> Enum.map(fn
            s when is_binary(s) -> (match?({_, ""}, Integer.parse(s)) && elem(Integer.parse(s), 0)) || nil
            n -> n
          end)
          |> Enum.filter(&Map.has_key?(limits, &1))
          |> Enum.uniq()
          |> Enum.sort()

        _ ->
          []
      end

    waiting = if days != [] and member_id != nil, do: Autogenesis.Rsvps.waiting_row(build_id, ast, to_string(member_id))

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Sign in to join the waitlist."}},
         socket}

      # The host chose no waiting list for a full event (Rsvp "when_full":
      # "closed" – the host's option, Oct 10 2026).
      match?(%{"when_full" => "closed"}, Autogenesis.Rsvps.event_rsvp_node(ast)) ->
        {:reply, {:error, %{code: "closed", message: "It's full, and the host isn't keeping a waiting list."}}, socket}

      # Already in line and now waiting for more days: the same place in
      # line, for every day they want.
      is_map(waiting) ->
        Autogenesis.Rsvps.wait_for_days(build_id, ast, to_string(member_id), Autogenesis.DayCapacity.waited_days(waiting) ++ days)
        Autogenesis.Funnel.track("waitlist_day_joined", %{build_id: build_id, props: %{"days" => length(days), "again" => true}})
        AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build_id)
        {:reply, {:ok, %{"days" => days}}, socket}

      # A place in line is a seat-to-be: the same name + reachability the
      # RSVP asks for, so the platform can tell them when a spot opens.
      is_binary(member_id) and is_nil(participant) ->
        {:reply,
         {:error, %{code: "name_required", message: "Add your name so the host knows who's waiting."}},
         socket}

      is_binary(member_id) and not AutogenesisWeb.BuildChannel.Components.participant_reachable?(participant) ->
        {:reply,
         {:error, %{code: "email_required", message: "Leave an email so you hear when a spot opens up."}},
         socket}

      String.trim(collection) not in AutogenesisWeb.BuildChannel.Writes.waitlist_collections(ast) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event has no waitlist with that name."}},
         socket}

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        caller_name = socket.assigns[:caller_name] || "Guest"

        action = %{
          "type" => "sequence",
          "steps" => [
            %{
              "type" => "collection_insert",
              "collection" => String.trim(collection),
              # One spot per person: rejected inserts halt the sequence, so
              # the owner is never notified about a duplicate that didn't land.
              "unique_by" => "customer_token",
              "value_source" =>
                %{
                  "name" => caller_name,
                  "note" => String.slice(note, 0, @waitlist_note_max_chars),
                  "customer_token" => to_string(member_id)
                }
                |> then(&if(days != [], do: Map.put(&1, "days", days), else: &1))
                # F95 (Journey 70): the party waits whole – a pair refused the
                # last places is seated as a pair when a place opens.
                |> then(&case Autogenesis.DayCapacity.waiting_party(params["party"], ast) do
                  nil -> &1
                  party -> Map.put(&1, "party", party)
                end)
            },
            %{
              "type" => "notify",
              "to" => "$owner",
              "message" =>
                if(days == [],
                  do: "#{caller_name} joined the waitlist",
                  else: "#{caller_name} is waiting for #{Enum.map_join(days, ", ", &Autogenesis.PerDay.label(build, &1))}"
                )
            }
          ]
        }

        if days != [], do: Autogenesis.Funnel.track("waitlist_day_joined", %{build_id: build_id, props: %{"days" => length(days)}})

        # A place in line that LANDED is taking part (never before the checks).
        reply =
          socket
          |> AutogenesisWeb.BuildChannel.Writes.run_component_write(build, ast, action)
          |> AutogenesisWeb.BuildChannel.Writes.record_if_ok(socket, build)

        # The Rsvp block reads the waitlist off the rsvp payload — repaint.
        AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build_id)

        # UX-AUDIT M1: the place in line, confirmed – only once it landed.
        if match?({:reply, {:ok, _}, _}, reply) and is_binary(member_id),
          do: Autogenesis.GuestConfirm.send(build, member_id, "waitlist")

        reply
    end
  end

  def handle_in("waitlist_join", _params, socket) do
    {:reply, {:error, %{message: "collection required"}}, socket}
  end

  # Leave the waitlist — the member's OWN row only. own_only on the delete is
  # what enforces it server-side (created_by == caller, unforgeable); the
  # owner removes anyone through the gated owner collection path instead, so
  # this open path never needs owner powers. No undo stash: rejoining IS the
  # undo, and the freed spot should be immediately claimable.
  def handle_in("waitlist_leave", %{"collection" => collection, "id" => id}, socket)
      when is_binary(collection) and is_binary(id) do
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]
    build = Sandbox.get_build!(socket.assigns.build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    cond do
      member_id == nil ->
        {:reply, {:error, %{code: "forbidden", message: "Sign in to manage your spot."}},
         socket}

      String.trim(collection) not in AutogenesisWeb.BuildChannel.Writes.waitlist_collections(ast) ->
        {:reply,
         {:error, %{code: "invalid", message: "This event has no waitlist with that name."}},
         socket}

      true ->
        action = %{
          "type" => "collection_delete",
          "collection" => String.trim(collection),
          "match_key" => "id",
          "match_value" => id,
          # A host works the list (remove anyone); everyone else, own row only.
          "own_only" => not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build)
        }

        reply = AutogenesisWeb.BuildChannel.Writes.run_component_write(socket, build, ast, action)
        AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
        reply
    end
  end

  def handle_in("waitlist_leave", _params, socket) do
    {:reply, {:error, %{message: "collection and id required"}}, socket}
  end

  # CURRENTLY (profile "current obsessions" wall): the owner adds a
  # {kind, title} entry and the PLATFORM resolves the cover art server-side
  # (real book/movie/tv/music art via the images provider) before appending
  # {id, kind, title, image} to the bound $state array. Owner-gated;
  # draft-aware like update_owner_field. Deletes need no server help — the
  # client writes the filtered array through __owner_field_update__.
  @currently_kinds ~w(book movie tv music game other)

  def handle_in("currently_add", %{"key" => key, "kind" => kind, "title" => title}, socket)
      when is_binary(key) and is_binary(kind) and is_binary(title) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    key = AutogenesisWeb.BuildChannel.Writes.normalize_owner_state_key(key)
    title = title |> String.trim() |> String.slice(0, 120)
    kind = if kind in @currently_kinds, do: kind, else: "other"

    cond do
      # Any host, the same line as update_owner_field (Sep 16 2026).
      not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can add here."}}, socket}

      title == "" ->
        {:reply, {:error, %{message: "Give it a title first."}}, socket}

      true ->
        row = %{
          "id" => Ecto.UUID.generate(),
          "kind" => kind,
          "title" => title,
          "image" => AutogenesisWeb.BuildChannel.Writes.resolve_currently_art(kind, title)
        }

        # Only the OWNER's add is staged into their draft, as update_owner_field
        # does; a co-host is not inside the owner's edit session.
        if AutogenesisWeb.BuildChannel.Writes.owner_session?(socket, build) do
          # Stage like any other inline owner edit — viewers see it at publish.
          base =
            case AutogenesisWeb.BuildChannel.Writes.read_app_state(build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)) do
              stored when is_map(stored) and map_size(stored) > 0 -> AutogenesisWeb.BuildChannel.Support.stringify_keys(stored)
              _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))
            end

          base =
            AutogenesisWeb.BuildChannel.Support.draft_view_state(
              base,
              Autogenesis.Builds.Draft.get(build.id)
            )

          list = List.wrap(Map.get(base, key)) ++ [row]
          Autogenesis.Builds.Draft.put_override(build.id, key, list)

          {:reply, {:ok, %{state: Map.put(base, key, list), draft: %{"has_changes" => true}}},
           socket}
        else
          result =
            Autogenesis.Builds.StateServer.update_on(build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
              base =
                if map_size(stored) > 0,
                  do: stored,
                  else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))

              ns = Map.put(base, key, List.wrap(Map.get(base, key)) ++ [row])
              {ns, ns}
            end)

          case result do
            {:ok, new_state} ->
              AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

              {:reply, {:ok, %{state: new_state}}, socket}

            {:error, _} ->
              {:reply, {:error, %{message: "Could not save"}}, socket}
          end
        end
    end
  end

  def handle_in("currently_add", _params, socket) do
    {:reply, {:error, %{message: "key, kind, and title required"}}, socket}
  end

  # ====================================================================
  # MEDIA LINK — the owner pastes a Spotify / Apple Music / YouTube /
  # SoundCloud / Vimeo link (or a song title) and the PLATFORM resolves it
  # into one canonical media ref before it touches shared state.
  #
  # Why this is a reserved intent and not an action: resolving a link means
  # naming providers, calling vendor oEmbed endpoints, and deciding what can
  # actually play. None of that belongs in generated AST logic, and the value
  # written here is served to every visitor — so it has to be the server that
  # decides, and the server that refuses. This is also the path that finally
  # gives UrlGuard a caller: before it, a pasted `file://` or `127.0.0.1` link
  # went into shared state with nothing but a client-side `isNotEmpty` check.
  #
  # Owner-gated and draft-aware, exactly like currently_add. Writes a MAP, not
  # a string — MediaCard reads the whole ref.
  # ====================================================================
  @media_hints ~w(music video)

  def handle_in("media_link_resolve", %{"key" => key, "input" => input} = params, socket)
      when is_binary(key) and is_binary(input) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    key = AutogenesisWeb.BuildChannel.Writes.normalize_owner_state_key(key)
    hint = if params["hint"] in @media_hints, do: params["hint"], else: "music"

    # The HOSTING TEAM sets the event's song or playlist (CRUD-PLAN §4B).
    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      case Autogenesis.Providers.MediaLink.resolve(String.slice(input, 0, 2048), hint) do
        {:ok, ref} ->
          AutogenesisWeb.BuildChannel.Writes.write_owner_value(build, socket, key, ref, %{ref: ref})

        {:error, :unsafe} ->
          {:reply, {:error, %{code: "unsafe_url", message: "That link can't be used here."}},
           socket}

        {:error, _} ->
          {:reply,
           {:error,
            %{
              code: "unrecognized",
              message: "Couldn't find that one. Try a Spotify, Apple Music or YouTube link."
            }}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change this."}}, socket}
    end
  end

  def handle_in("media_link_resolve", _params, socket) do
    {:reply, {:error, %{message: "key and input required"}}, socket}
  end
  # FACTS-HANDOFF §3: the allowlist this handler gates on and the list the
  # MANAGER reads are one function. Two walks would be two answers to "which
  # collections are Q&A boxes", and both failure directions are silent — a
  # question the host can never be told about, or a read of rows no box owns.
  defp write_event_details(build, %{"details" => details} = params, socket) do
    details_door = if params["door"] == "ask_mimi", do: "ask_mimi", else: "settings_form"

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      attrs =
        details
        |> Map.take(Enum.map(Autogenesis.Sandbox.Build.details_fields(), &Atom.to_string/1))
        # rsvp_closed has its own switch (rsvp_close / rsvp_open).
        |> Map.delete("rsvp_closed")

      # The currency belongs to the EVENT, so only the owner's own device tag
      # can decide it — a co-host in Paris editing a New York event's cost must
      # not re-denominate it. Nothing is stamped when a currency already exists.
      opts =
        if build.owner_id == socket.assigns[:user_id] do
          [owner_locale: (socket.assigns[:caller_locale_ctx] || %{})["caller_locale"]]
        else
          []
        end

      # ONE-PANEL-PLAN §4: while the panel is open (or a desk card asks) the
      # save is checked against the event as it would stand and waits for
      # Save, which runs this very handler with it.
      staging? = AutogenesisWeb.BuildChannel.StagedSettings.staging?(socket, build, params)

      shown =
        if staging?,
          do: AutogenesisWeb.BuildChannel.StagedSettings.preview(build, Autogenesis.Builds.Draft.get(build.id))

      case if(staging?,
             do: {:staged, Sandbox.Build.details_changeset(shown, attrs)},
             else: Sandbox.set_event_details(build.id, attrs, opts)
           ) do
        {:staged, %Ecto.Changeset{valid?: true}} ->
          AutogenesisWeb.BuildChannel.StagedSettings.stage(socket, build, "set_event_details", %{
            "attrs" => attrs,
            "door" => params["door"]
          })

        {:staged, %Ecto.Changeset{} = cs} ->
          field = cs.errors |> Enum.map(fn {k, _} -> to_string(k) end) |> Enum.join(", ")
          {:reply, {:error, %{code: "invalid", message: "Check #{field}."}}, socket}

        {:ok, updated} ->
          # The gates that change what people already have (whoever was
          # waiting is let in; photos already on the wall keep their place)
          # live in EventDetails.settle/3, shared with Mimi's details verb so
          # neither door can write the switch without its consequence.
          batch = Autogenesis.EventDetails.settle(build, updated, socket.assigns[:user_id])

          if build.guest_privacy == "approval" and updated.guest_privacy != "approval",
            do: AutogenesisWeb.BuildChannel.Components.mirror_headcount(socket, updated)

          # THE ONE PART OF THIS THAT CANNOT BE LEFT HALF-DONE. Visibility IS
          # an approval row, so a switch that turned on without its batch has
          # hidden every picture already on the wall — the exact retroactive
          # hiding the design forbids, arriving silently. The column goes back
          # to false and the host is told nothing changed, because a gate that
          # is off is the state they were already in.
          if batch == :error do
            {:reply,
             {:error,
              %{message: "Couldn't turn photo approval on just now – nothing changed. Try again in a moment."}},
             socket}
          else
            if build.photo_approval != updated.photo_approval do
              AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:media_gate_changed, updated})
            end

            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, updated})
            AutogenesisWeb.BuildChannel.Hosting.track_details_save(build, updated, socket.assigns[:user_id], details_door)

            if {build.payment, build.payment_required} != {updated.payment, updated.payment_required} do
              Autogenesis.Funnel.track("chip_in_set", %{
                user_id: socket.assigns[:user_id],
                build_id: build.id,
                props: %{
                  "on" => Autogenesis.Payment.chip_in?(updated),
                  "required" => Autogenesis.Payment.required?(updated),
                  "amount" => Autogenesis.Rsvps.priced?(%{updated | payment: nil}),
                  "door" => details_door
                }
              })
            end

            # GROUP-PICKS: typing the place settles "the group picks the place".
            # Never takes away a vote people have answered from this door — the
            # confirm lives on the wait screen; here the block simply stays.
            if Map.has_key?(attrs, "location"),
              do: Autogenesis.GroupPicks.sync(build.id, socket.assigns[:user_id])

            {:reply,
             {:ok,
              Map.merge(
                %{"build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket)},
                AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, updated)
              )}, socket}
          end

        {:error, %Ecto.Changeset{} = cs} ->
          field = cs.errors |> Enum.map(fn {k, _} -> to_string(k) end) |> Enum.join(", ")
          {:reply, {:error, %{code: "invalid", message: "Check #{field}."}}, socket}

        _ ->
          {:reply, {:error, %{message: "Couldn't save the details."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can edit event details."}}, socket}
    end
  end

  defp qa_collections(ast), do: Autogenesis.Questions.collections(ast)

  # Flatten an action into the individual steps that write to a state key or
  # collection — descending EVERY branch construct the executor runs:
  # sequence steps, conditional on_true/on_false, and dispatch cases/default.
  # Each of those may hold an inline action map, a LIST of steps, or a bare
  # STRING naming another action in the AST's actions map (the executor
  # resolves all three — see run_dispatch_branch / resolve_step). Before this
  # walk matched the executor, a mutation tucked into a dispatch case (or a
  # string step) escaped key- and row-scope checks entirely: the branch ran,
  # the check never saw it. `visited` guards named-action cycles.
  @doc false
  def mutations(action, actions_map), do: AutogenesisWeb.BuildChannel.Writes.mutations(action, actions_map, MapSet.new())


  def handle_in("update_input", %{"bind" => bind, "value" => value}, socket) do
    build_id = socket.assigns.build_id
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    # This write path is intentionally OPEN (collaborative inputs) — which is
    # exactly why it needs the public-build spam guard AND the declared-binds
    # gate below: open means "any member may write the keys the app's inputs
    # bind", never "any member may write any key".
    cond do
      # EXTERNAL-TIER input gate: external viewers (link visitors) don't get
      # the open collaborative path – visitor-facing forms draft into $local
      # and submit through a dispatch opened to everyone instead. Read LIVE
      # (Writes.acting_tier/2): a signed-in guest who has taken part since
      # joining is on the list now.
      AutogenesisWeb.BuildChannel.Writes.acting_tier(socket, build) == "external" ->
        {:reply,
         {:error,
          %{code: "forbidden", message: "Shared inputs aren't available to visitors."}}, socket}

      not AutogenesisWeb.BuildChannel.Inputs.declared_input_bind?(build, ast, bind) ->
        {:reply, {:error, %{code: "forbidden", message: "That field isn't editable."}}, socket}

      true ->
        case AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :input) do
          {:error, msg} ->
            {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

          :ok ->
            AutogenesisWeb.BuildChannel.Inputs.update_input_write(build_id, ast, bind, value, socket)
        end
    end
  end

  # ====================================================================
  # GAME MOVES — server-authoritative turn-based boards (events pivot, P3).
  # ====================================================================
  # The renderer's shared TicTacToe/ConnectFour boards used to push whole
  # client-computed board maps through update_input: rules were advisory (any
  # member could write any board), and external-tier guests couldn't play at
  # all. A move is now its own event: the bind must belong to a game
  # component IN THE TREE (same derive-from-the-AST posture as the
  # declared-binds gate), the move runs through GameEngine (seats, turns,
  # legality, wins — server-decided), and EVERY admitted viewer may play —
  # guests included; the engine's seat rules are the security, which is the
  # point of a shared board at a party. The :input spam limits apply.
  def handle_in("game_move", %{"bind" => bind, "game" => game, "move" => move}, socket)
      when is_binary(bind) and is_binary(game) and is_map(move) do
    build_id = socket.assigns.build_id
    build = Sandbox.get_build!(build_id)
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    caller = socket.assigns[:user_id] || socket.assigns[:guest_id]

    cond do
      AutogenesisWeb.BuildChannel.Writes.game_bind_for(build, ast, bind) != game ->
        {:reply, {:error, %{code: "forbidden", message: "That board isn't playable."}}, socket}

      true ->
        case AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :input) do
          {:error, msg} ->
            {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

          :ok ->
            AutogenesisWeb.BuildChannel.Writes.game_move_write(build_id, ast, bind, game, move, caller, socket)
        end
    end
  end

  def handle_in("game_move", _params, socket) do
    {:reply, {:error, %{message: "Missing bind, game, or move"}}, socket}
  end
  @doc false
  def collect_input_binds(ast) do
    AutogenesisWeb.BuildChannel.Inputs.collect_input_binds(ast, MapSet.new(["$local.active_tab"]), 0)
  end

  # OWNER-ONLY durable write, for owner-fillable content like a VideoEmbed's video
  # URL. The generic update_input above is intentionally open (collaborative
  # inputs everyone edits), so owner-only content must go through THIS gated path
  # — otherwise any viewer of a shared/public build could overwrite it over the
  # wire. Also reclaims a replaced Stream video so it stops billing.
  def handle_in("update_owner_field", %{"key" => key, "value" => value}, socket)
      when is_binary(key) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case if(String.starts_with?(key, "_c"), do: AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "update_owner_field")) do
      nil ->
    build = Sandbox.get_build!(socket.assigns.build_id)
    key = AutogenesisWeb.BuildChannel.Writes.normalize_owner_state_key(key)

    # The HOSTING TEAM fills host content (a payment link, the photos, a
    # video) on the normal page — CRUD-PLAN §4B. A draft is the owner's edit
    # session, so only the owner's write is staged into it.
    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      if AutogenesisWeb.BuildChannel.Writes.owner_session?(socket, build) do
        # DRAFT SESSION: stage the write instead of mutating shared state — no
        # broadcast, viewers keep the published value. NOTE: no video reclaim
        # here; a replaced video must survive a discard, so the old asset is
        # only reclaimable once the draft publishes (leak-tolerant by design).
        draft = Autogenesis.Builds.Draft.put_override(build.id, key, value)

        base =
          case AutogenesisWeb.BuildChannel.Writes.read_app_state(build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)) do
            stored when is_map(stored) and map_size(stored) > 0 -> AutogenesisWeb.BuildChannel.Support.stringify_keys(stored)
            _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))
          end

        new_state = AutogenesisWeb.BuildChannel.Support.draft_view_state(base, draft)
        {:reply, {:ok, %{state: new_state, draft: %{"has_changes" => true}}}, socket}
      else
        result =
          Autogenesis.Builds.StateServer.update_on(build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn stored ->
            base =
              if map_size(stored) > 0,
                do: stored,
                else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))

            AutogenesisWeb.BuildChannel.Inputs.reclaim_replaced_video(Map.get(base, key), value)
            ns = Map.put(base, key, value)
            {ns, ns}
          end)

        case result do
          {:ok, new_state} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

            {:reply, {:ok, %{state: new_state}}, socket}

          {:error, _} ->
            {:reply, {:error, %{message: "Could not save"}}, socket}
        end
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change this."}}, socket}
    end

      locked ->
        locked
    end
  end

  def handle_in("update_owner_field", _params, socket) do
    {:reply, {:error, %{message: "Missing key or value"}}, socket}
  end

  def handle_in("update_input", _params, socket) do
    {:reply, {:error, %{message: "Missing bind or value"}}, socket}
  end

   # ---- POST a message ----
  # Write side of the same boundary as list_messages. send_message fans out to
  # every joined socket, so an ungated guest post reaches the whole audience.
  #
  # Only an ACCOUNT posts (owner, Sep 25 2026): a link guest reads the chat
  # but is refused with `sign_in_required`, named or not – see the cond
  # below. BuildMessages still takes a participant sender, so messages link
  # guests posted before the ruling keep their names.
  def handle_in("send_message", %{"body" => body}, socket) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    guest_id = socket.assigns[:guest_id]
    build = Sandbox.get_build!(build_id)

    cond do
      # A page opened through the link on an event that has since gone
      # invite-only. The `{:visibility_changed, _}` handler closes those, and
      # this is the race: nothing is posted from a door that is shut.
      not AutogenesisWeb.BuildChannel.Access.still_admitted?(build, socket) ->
        AutogenesisWeb.BuildChannel.Members.refuse_closed(socket)

      is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.app_member?(build_id, user_id) ->
        AutogenesisWeb.BuildChannel.Inputs.send_message_guarded(build_id, user_id, body, socket)

      # An account that came in by the link posts like a named guest does —
      # and a post that went out is taking part (Sandbox.record_participation/2,
      # after the guarded send, never before it). The line above is what keeps
      # a shut door shut.
      # Not allowed back (Autogenesis.EventBans): a page still open after a ban.
      is_integer(user_id) and Autogenesis.EventBans.banned?(build_id, user_id) ->
        AutogenesisWeb.BuildChannel.Members.refuse(socket)

      is_integer(user_id) ->
        build_id
        |> AutogenesisWeb.BuildChannel.Inputs.send_message_guarded(user_id, body, socket)
        |> AutogenesisWeb.BuildChannel.Writes.record_if_ok(socket, build)

      # WRITING IN THE CHAT TAKES AN ACCOUNT (owner, Sep 25 2026): a name or an
      # email is not enough of a gate against somebody who found the link.
      # Reading is unchanged – `list_messages` still answers anyone the event
      # admits, with other guests' names gated as before.
      is_binary(guest_id) ->
        Autogenesis.Funnel.track("chat_post_refused", %{build_id: build_id, props: %{"reason" => "signed_out"}})

        {:reply,
         {:error, %{code: "sign_in_required", message: "Sign in to write in the chat."}},
         socket}

      true ->
        {:reply, {:error, %{code: "forbidden", message: "Join this event to post in the chat."}},
         socket}
    end
  end
 
  def handle_in("send_message", _params, socket) do
    {:reply, {:error, %{message: "Missing message body"}}, socket}
  end

  # ---- in-app audio upload (VoiceRecorder): BUILD-scoped presign. No per-app
  # quota — voice clips are size-capped (2MB ≈ 60s) by the SIGNED size in the
  # presign, and blocking a user's 201st clip is a worse experience than the
  # storage it saves. The per-event `upload` guard still bounds the rate (it
  # had none, so a script could mint links as fast as it could ask). The
  # audio_count column is still bumped for observability.
  def handle_in("request_audio_upload_url", %{"filename" => filename, "content_type" => ct} = params, socket)
      when is_binary(filename) and is_binary(ct) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns[:user_id]
    build = Sandbox.get_build!(build_id)

    case AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :upload) do
      {:error, msg} ->
        Autogenesis.Uploads.track_refusal("rate_limited", "audio", user_id, door: "audio", build_id: build_id)
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      :ok ->
        case Autogenesis.Uploads.presign(user_id, filename, ct, "audio", size: params["size"], door: "audio", build_id: build_id) do
          {:ok, urls} ->
            AutogenesisWeb.BuildChannel.Inputs.bump_audio_count(build_id)
            {:reply, {:ok, urls}, socket}

          {:error, msg} ->
            {:reply, {:error, %{message: msg}}, socket}
        end
    end
  end

  def handle_in("request_audio_upload_url", _params, socket) do
    {:reply, {:error, %{message: "invalid audio upload request"}}, socket}
  end

  # ---- report user-generated content (e.g. an audio clip) for review ----
  def handle_in("report_content", %{"kind" => kind, "url" => url}, socket)
      when is_binary(kind) and is_binary(url) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :report) do
      {:error, msg} ->
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      :ok ->
        Autogenesis.Moderation.report(socket.assigns.build_id, socket.assigns.user_id, kind, url)
        {:reply, {:ok, %{}}, socket}
    end
  end

  def handle_in("report_content", _params, socket) do
    {:reply, {:error, %{message: "invalid report"}}, socket}
  end

  # UX-AUDIT-6 M2 — "ASK TO TAKE THIS DOWN": a photo, a guestbook entry or a
  # review, for any reason, by anybody on the event (Autogenesis.ItemReports).
  # The hosts decide on the review screen; a photo is gone for the asker at
  # once. `collection` names an entry's list (the component knows it).
  def handle_in("report_item", %{"kind" => kind, "id" => ref} = params, socket)
      when kind in ["photo", "guestbook", "review"] and is_binary(ref) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    reporter =
      case {socket.assigns[:user_id], socket.assigns[:guest_id]} do
        {uid, _} when is_integer(uid) -> {:account, uid}
        {_, token} when is_binary(token) and token != "" -> {:participant, token}
        _ -> nil
      end

    cond do
      is_nil(reporter) ->
        {:reply, {:error, %{code: "sign_in", message: "Open the event from your invitation to report something."}}, socket}

      match?({:error, _}, AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :report)) ->
        {:reply, {:error, %{code: "rate_limited", message: "That's a lot of reports – try again in a bit."}}, socket}

      # An entry must come from a list the page's own Guestbook / Reviews
      # declares – the same closed allowlist their write paths use – so a
      # "report" can never point Mimi's take-down at arbitrary event data.
      kind != "photo" and
          not AutogenesisWeb.BuildChannel.Writes.report_collection_allowed?(build, kind, params["collection"]) ->
        {:reply, {:error, %{code: "not_found", message: "That isn't here any more."}}, socket}

      true ->
        opts = [
          reason: params["reason"],
          collection: if(is_binary(params["collection"]), do: params["collection"]),
          surface: AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)
        ]

        case Autogenesis.ItemReports.report(build, kind, ref, reporter, opts) do
          {:ok, _} ->
            if kind == "photo" and Map.get(socket, :joined, false),
              do: push(socket, "memories_changed", %{"memories" => AutogenesisWeb.BuildChannel.Access.memories_payload(build, socket)})

            {:reply, {:ok, %{"reported" => true}}, socket}

          {:error, :own} ->
            {:reply, {:error, %{code: "own", message: "It's yours – you can take it down yourself."}}, socket}

          {:error, :not_found} ->
            {:reply, {:error, %{code: "not_found", message: "That isn't here any more."}}, socket}

          _ ->
            {:reply, {:error, %{code: "failed", message: "Couldn't send that – try again."}}, socket}
        end
    end
  end

  def handle_in("report_item", _params, socket) do
    {:reply, {:error, %{code: "bad_request", message: "kind and id required"}}, socket}
  end

  # UX-AUDIT-6 M5 — "AS A GUEST": a pass for one preview join, and why a
  # guest's copy differs from the host's (no reasons, no switch). Hosts only.
  def handle_in("guest_preview", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    mode = if params["as"] in AutogenesisWeb.BuildChannel.Preview.modes(), do: params["as"], else: "new"

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      # ONE-PANEL-PLAN §5: GUEST VIEW IS THE CURRENT EDITS. From the panel the
      # pass says so, and the stand-in's join draws the event as the host's
      # unsaved changes would leave it – the page, the look and every setting,
      # gated as a guest is gated.
      edited? = socket.assigns[:draft_session] == true and Autogenesis.Builds.Draft.active?(build.id)
      shown = if edited?, do: AutogenesisWeb.BuildChannel.StagedSettings.as_edited(build), else: build
      unsaved? = edited? and Autogenesis.Builds.Draft.has_changes?(Autogenesis.Builds.Draft.get(build.id))

      Autogenesis.Funnel.track("guest_preview_opened", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"as" => mode, "unsaved" => unsaved?}
      })

      {:reply,
       {:ok,
        %{
          "token" => AutogenesisWeb.BuildChannel.Preview.grant(build.id, mode, edited?),
          "share_token" => build.share_token,
          "differences" => AutogenesisWeb.BuildChannel.Preview.differences(shown),
          # The banner says the view includes changes nobody else has yet.
          "unsaved" => unsaved?
        }}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can preview the event."}}, socket}
    end
  end

  # UX-AUDIT-6 M2 — THE REVIEW SCREEN, for hosts: every reported or flagged
  # thing as a row with its answers (EventBrief.review_rows/1).
  def handle_in("review_queue", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      rows = Autogenesis.ReviewQueue.rows(build)
      {:reply, {:ok, %{"rows" => rows, "count" => length(rows)}}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can see this."}}, socket}
    end
  end

  # A host's answer to a reported photo, entry or review: "remove" | "keep".
  def handle_in("resolve_item_report", %{"target" => target, "decision" => decision}, socket)
      when is_binary(target) and decision in ["remove", "keep"] do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      case Autogenesis.ItemReports.decide(build, target, decision, user_id) do
        {:ok, outcome} -> {:reply, {:ok, %{"target" => target, "outcome" => outcome}}, socket}
        _ -> {:reply, {:error, %{message: "Couldn't do that – try again."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can decide that."}}, socket}
    end
  end

  # ---- DELETE a chat message: the sender's own, or any as a host ----
  # Soft and silent (BuildChannel.ChatModeration): every open chat loses the
  # line through `{:message_deleted, id}`, with no placeholder left behind.
  def handle_in("delete_message", %{"id" => id}, socket) do
    AutogenesisWeb.BuildChannel.ChatModeration.delete_message(socket, id)
  end

  def handle_in("delete_message", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}
  end

  # ---- EDIT your own chat message ----
  # The sender only (BuildMessages.edit/4). Every open chat gets the new words
  # and an "edited" note through `{:message_edited, payload}`; nothing is sent
  # again.
  def handle_in("edit_message", %{"id" => id, "body" => body}, socket) when is_binary(body) do
    AutogenesisWeb.BuildChannel.ChatModeration.edit_message(socket, id, body)
  end

  def handle_in("edit_message", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id or words"}}, socket}
  end

  # ---- REPORT somebody else's chat message ----
  # Hides it for the reporter at once; the platform queue always, the hosts'
  # desk unless the message was a host's or Mimi's own. Rate-limited as :report.
  def handle_in("report_message", %{"id" => id} = params, socket) do
    AutogenesisWeb.BuildChannel.ChatModeration.report_message(socket, id, params["reason"])
  end

  def handle_in("report_message", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}
  end

  # ---- the desk's reported-message row: "Remove message" / "Keep it" ----
  def handle_in("resolve_report", %{"id" => id, "decision" => decision}, socket) do
    AutogenesisWeb.BuildChannel.ChatModeration.resolve_report(socket, id, decision)
  end

  def handle_in("resolve_report", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id or decision"}}, socket}
  end

  # ---- SCREENING: the host's call on something Mimi checked ----
  # The desk row's answer (Show everyone / Keep hidden, Remove / Keep it) and
  # the Undo on something she did by herself. Host-gated.
  def handle_in("screen_decide", %{"id" => id, "decision" => decision}, socket) do
    AutogenesisWeb.BuildChannel.ChatModeration.screen_decide(socket, id, decision)
  end

  def handle_in("screen_decide", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing id or decision"}}, socket}
  end

  # ---- ASKING TO JOIN: the desk row's Let them in / Not this time ----
  # The same answer as the home Alert's (`respond_join_request` on the user
  # channel): any host, a request still waiting on THIS event re-read here –
  # the client names a person and a verdict, nothing else – and every copy
  # of the request settled, so the other hosts' Alerts stop asking.
  def handle_in("join_request_answer", %{"requester_id" => rid, "approve" => approve}, socket) when is_boolean(approve) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    requester = AutogenesisWeb.UserChannel.Helpers.normalize_build_id(rid)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can answer that."}}, socket}

      not is_integer(requester) or
          not Enum.any?(Autogenesis.Notifications.pending_join_requests(build.id), &(&1.requester_id == requester)) ->
        {:reply, {:error, %{code: "settled", message: "That one's already been answered."}}, socket}

      true ->
        resolution = if approve, do: "approved", else: "declined"
        if approve, do: AutogenesisWeb.UserChannel.Helpers.approve_join_request(build, requester)
        Autogenesis.Notifications.settle_join_requests(build.id, requester, resolution)

        Autogenesis.Funnel.track("join_request_answered", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"resolution" => resolution, "by" => AutogenesisWeb.BuildChannel.Hosting.acted_by(build, user_id), "door" => "desk"}
        })

        {:reply, {:ok, %{"handled" => resolution}}, socket}
    end
  end

  def handle_in("join_request_answer", _params, socket) do
    {:reply, {:error, %{code: "invalid", message: "Missing who or the answer"}}, socket}
  end

  # ---- MODERATION: the host's own rules for this event ----
  # "What isn't okay here", in their words ("no brands on clothing"). Any
  # host; "" clears them. Mimi reads them on every check from then on.
  def handle_in("set_screen_rules", %{"text" => text}, socket) when is_binary(text) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      case Autogenesis.Screening.set_rules(build, text, socket.assigns[:user_id]) do
        {:ok, saved} -> {:reply, {:ok, %{"rules" => saved}}, socket}
        _ -> {:reply, {:error, %{"message" => "Couldn't save your rules – try again."}}, socket}
      end
    end)
  end

  def handle_in("set_screen_rules", _params, socket) do
    {:reply, {:error, %{"message" => "Missing text"}}, socket}
  end

  # BLUR (Sep 27 2026): may Mimi blur the part of a picture that breaks a rule
  # instead of keeping it out? Any host, like the rules.
  def handle_in("set_screen_blur", %{"on" => on}, socket) when is_boolean(on) do
    AutogenesisWeb.BuildChannel.Writes.with_host_build(socket, fn build ->
      case Autogenesis.Screening.set_blur(build, on, socket.assigns[:user_id]) do
        {:ok, saved} -> {:reply, {:ok, %{"on" => saved}}, socket}
        _ -> {:reply, {:error, %{"message" => "Couldn't save that – try again."}}, socket}
      end
    end)
  end
 
  # ---- LOAD message history (paginated, newest-first) ----
  # Build chat is MEMBER space, not audience space. A public build is joinable
  # by anyone, so without this an anonymous link visitor could page the entire
  # history with an arbitrary limit — the same leak list_invites below was
  # hardened for. app_member?/2 is the right predicate: a claimed, named
  # participant counts even without an account; a bare public-link token does
  # not.
  #
  # EVENTS PIVOT (guests have a voice): READING the chat needs only what
  # reading the page needs — the join boundary (fetch_authorized) already
  # decided this socket may see the event, and a guest watching the
  # conversation before giving a name is the Partiful feed, not a leak.
  # Posting stays identity-bearing (send_message).
  def handle_in("list_messages", params, socket) do
    build_id = socket.assigns.build_id
    member_id = socket.assigns[:user_id] || socket.assigns[:guest_id]

    if not is_nil(member_id) do
      AutogenesisWeb.BuildChannel.Inputs.list_messages_reply(build_id, params, socket)
    else
      {:reply, {:error, %{code: "forbidden", message: "Join this event to see the chat."}}, socket}
    end
  end

  # ---- THE CO-HOSTS CHAT (owner, Sep 25 2026) ----
  # The hosting team's own room beside the group chat (`Autogenesis.HostChat`),
  # once the team is two or more. Every handler reads the team LIVE, so a
  # co-host who was just demoted is refused on their very next tap; nothing
  # here ever answers a guest with more than "not for you".
  def handle_in("host_chat_list", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if Autogenesis.HostChat.member?(build, user_id) do
      Autogenesis.Funnel.track("host_chat_opened", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"team" => length(Autogenesis.HostChat.team_ids(build))}
      })

      {:reply,
       {:ok,
        %{
          "messages" => Autogenesis.HostChat.list(build, user_id),
          "summary" => Autogenesis.HostChat.summary(build, user_id)
        }}, socket}
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "This chat is for the event's hosts."}}, socket}
    end
  end

  def handle_in("host_chat_send", %{"body" => body}, socket) when is_binary(body) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    with :ok <- AutogenesisWeb.BuildChannel.Access.spam_guard(socket, build, :message),
         {:ok, payload, team} <- Autogenesis.HostChat.post(build, user_id, body) do
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:host_chat, "host_chat_message", payload, team})
      Task.start(fn -> Autogenesis.HostChat.deliver(build, payload, team, user_id) end)

      Autogenesis.Funnel.track("host_chat_sent", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"team" => length(team)}
      })

      {:reply, {:ok, %{"message" => payload}}, socket}
    else
      {:error, msg} when is_binary(msg) -> {:reply, {:error, %{"code" => "rate_limited", "message" => msg}}, socket}
      {:error, reason} -> {:reply, {:error, AutogenesisWeb.BuildChannel.Inputs.host_chat_refusal(reason)}, socket}
    end
  end

  def handle_in("host_chat_send", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message body"}}, socket}
  end

  def handle_in("host_chat_edit", %{"id" => id, "body" => body}, socket) when is_binary(body) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case Autogenesis.HostChat.edit(build, socket.assigns[:user_id], id, body) do
      {:ok, payload, team} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:host_chat, "host_chat_edited", payload, team})
        {:reply, {:ok, %{"message" => payload}}, socket}

      {:error, reason} ->
        {:reply, {:error, AutogenesisWeb.BuildChannel.Inputs.host_chat_refusal(reason)}, socket}
    end
  end

  def handle_in("host_chat_edit", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id or words"}}, socket}
  end

  def handle_in("host_chat_delete", %{"id" => id}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case Autogenesis.HostChat.delete(build, socket.assigns[:user_id], id) do
      {:ok, id, team} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:host_chat, "host_chat_deleted", %{"id" => id}, team})
        {:reply, {:ok, %{"id" => id}}, socket}

      {:error, reason} ->
        {:reply, {:error, AutogenesisWeb.BuildChannel.Inputs.host_chat_refusal(reason)}, socket}
    end
  end

  def handle_in("host_chat_delete", _params, socket) do
    {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}
  end

  # Seeing the room is reading it, on every device this host has.
  def handle_in("host_chat_read", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    Autogenesis.HostChat.mark_read(build, socket.assigns[:user_id])
    {:reply, {:ok, %{"summary" => Autogenesis.HostChat.summary(build, socket.assigns[:user_id])}}, socket}
  end

  def handle_in("list_invites", _params, socket) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)
    invites = Autogenesis.Invites.list_for_build(build_id)

    # Account-less email invitees (pre-provisioned participants nobody has
    # claimed yet) live in the participants table, not the invites table —
    # merge them in as pending pseudo-invites so the invite surfaces show
    # EVERYONE who's been asked, not just account holders.
    participant_invites =
      Autogenesis.Participants.list_pending_invited(build_id)
      |> Enum.filter(&(is_binary(&1.email) and &1.email != ""))
      |> Enum.map(fn p ->
        %{
          id: nil,
          status: "pending",
          build_id: build_id,
          build_title: nil,
          build_icon: nil,
          sender_email: nil,
          receiver_email: p.email,
          participant: true,
          # UX-AUDIT-3 M3: asked to co-host, and not signed in yet.
          cohost_pending: Autogenesis.Participants.cohost_intent?(build_id, p.email),
          # UX-AUDIT-4 M2: it never arrived – the Invite panel says so rather
          # than "Invited", and the id is what the fix names. HOSTS ONLY: the
          # "names" rung below drops both.
          bounced: Autogenesis.Sandbox.Participant.bounced?(p),
          participant_id: p.id
        }
      end)

    # WHO WAS ASKED IS THE HOST'S LIST (Sep 17 2026), in three rungs:
    #
    #   * HOSTS (owner + co-hosts) — everything, addresses included. The gate
    #     used to be "owner or any collaborator", and one RSVP made a
    #     collaborator, so a stranger with the link could read every address
    #     the host had typed in. It also claimed to mirror the invite gate, and
    #     did not on a "hosts" event.
    #   * MEMBERS the guest list admits — who was asked and how they answered,
    #     never an address.
    #   * EVERYONE ELSE (somebody who came by the link, a guest, a member the
    #     guest-list setting holds back) — the SHAPE only: one row per invite
    #     with its status and no identity, so "N invited" badges keep working
    #     and no UI learns a new failure mode, plus `counts`.
    viewer = AutogenesisWeb.BuildChannel.Components.socket_identity(socket)
    all = invites ++ participant_invites

    level =
      cond do
        Sandbox.host?(build, user_id) -> "hosts"
        Sandbox.full_member?(build, user_id) and Autogenesis.GuestPrivacy.list_allowed?(build, viewer) -> "names"
        true -> "counts"
      end

    payload =
      case level do
        "hosts" -> all
        "names" -> Enum.map(all, &(&1 |> AutogenesisWeb.BuildChannel.Inputs.redact_invite_emails() |> Map.drop([:bounced, :participant_id])))
        "counts" -> Enum.map(all, &Map.take(&1, [:status, :build_id, :participant, "status", "build_id", "participant"]))
      end

    if level != "hosts" and all != [] do
      Autogenesis.Funnel.track("invite_list_redacted", %{
        user_id: user_id,
        build_id: build_id,
        props: %{
          "level" => level,
          "viewer" =>
            cond do
              not is_integer(user_id) -> "guest"
              Sandbox.full_member?(build, user_id) -> "member"
              Sandbox.member_source(build_id, user_id) == "link" -> "link"
              true -> "visitor"
            end,
          "invites" => length(all)
        }
      })
    end

    counts = Enum.frequencies_by(all, &to_string(Map.get(&1, :status) || Map.get(&1, "status") || "pending"))

    {:reply, {:ok, %{invites: payload, counts: counts, level: level}}, socket}
  end

  def handle_in("evolve", %{"prompt" => prompt} = params, socket) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)

    # AI-DOOR audit (owner, Sep 29 2026): co-hosts ask too ("owners invite
    # for a reason"), and every ask is an LLM call someone pays for, so every
    # asker is held to the daily quota – not only the owner.
    editor? = AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build)

    quota =
      if editor? and not typed_undo?(prompt),
        do: Autogenesis.SpamGuard.check_generation_quota(:evolves, user_id),
        else: :ok

    cond do
      editor? and typed_undo?(prompt) ->
        typed_undo(socket)

      quota != :ok ->
        # Daily generation quota (cost gate): every evolve is an LLM call.
        {:error, msg} = quota
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        AutogenesisWeb.BuildChannel.Inputs.do_evolve(build, prompt, params, user_id, build_id, socket)
    end
  end

  def handle_in("evolve", _params, socket) do
    {:reply, {:error, %{message: "Missing prompt"}}, socket}
  end

  # "UNDO THAT", TYPED (stress pass, Sep 30 2026). Typed into the Ask box it
  # went to the model, which routed it to the look lane – and a lane cannot
  # know what the page looked like before. It is the history's Undo: the
  # draft's latest step taken back, with no model call and no quota, and the
  # answer in the box's one reply (no Undo of the undo – Redo is in the
  # history menu). Only a bare undo; anything more is an ordinary ask.
  @typed_undo ~r/^\s*(please\s+)?(undo|revert|go back|put it back|take it back|change it back)(\s+(that|it|this|the last (change|one|thing)))?(\s+(please|pls))?\s*[.!]*\s*$/iu

  @doc false
  def typed_undo?(prompt) when is_binary(prompt), do: Regex.match?(@typed_undo, prompt)
  def typed_undo?(_), do: false

  defp typed_undo(socket) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)

    {status, line} =
      case AutogenesisWeb.BuildChannel.Editing.draft_time_travel(:undo, socket) do
        {:reply, {:ok, _}, _} -> {"done", "Undid the last change."}
        {:reply, {:error, %{code: "page_locked"}}, _} -> {"unchanged", "Mimi is redoing the event – undo once she's done."}
        {:reply, {:error, _}, _} -> {"unchanged", "There's nothing to undo yet."}
      end

    Autogenesis.Funnel.track("ask_undo_typed", %{user_id: socket.assigns[:user_id], build_id: socket.assigns.build_id, props: %{"ok" => status == "done"}})

    AutogenesisWeb.BuildChannel.Components.broadcast_build(
      socket.assigns.build_id,
      {:ask_reply, socket.assigns[:user_id], %{"ask" => token, "status" => status, "lines" => [line]}}
    )

    {:reply, {:ok, %{status: "evolving", ask: token}}, socket}
  end

  def handle_in("get_state", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    tier = socket.assigns[:viewer_tier] || "internal"
    {:reply, {:ok, AutogenesisWeb.BuildChannel.Inputs.surface_state_payload(socket, build, tier, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket))}, socket}
  end

  # PER-SURFACE STATE (Phase 2) — the client reports which surface is active;
  # the server records the namespace AND returns that surface's state, so a tab
  # switch swaps its state in with one round trip. The client sends the TAB name
  # ("internal" | "external"); the server resolves it through the
  # linked-fallback chain (a linked tab shares "internal" state).
  def handle_in("set_active_surface", %{"surface" => tab}, socket)
      when tab in ["internal", "external"] do
    build = Sandbox.get_build!(socket.assigns.build_id)
    tier = socket.assigns[:viewer_tier] || "internal"
    # Gated: the namespace a VIEWER is allowed to park on, not merely the one
    # that exists on the document. See permitted_namespace/4.
    ns = AutogenesisWeb.BuildChannel.Writes.permitted_namespace(AutogenesisWeb.BuildChannel.Support.decode_ast(build), tab, build, socket)
    socket = socket |> assign(:state_surface, ns) |> assign(:scope_config, AutogenesisWeb.BuildChannel.Writes.scopes_for(build, ns))
    {:reply, {:ok, AutogenesisWeb.BuildChannel.Inputs.surface_state_payload(socket, build, tier, ns)}, socket}
  end

  def handle_in("set_active_surface", _params, socket) do
    {:reply, {:error, %{message: "Unknown surface"}}, socket}
  end

  # ====================================================================
  # DRAFT SESSION (Edit Mode publish gate)
  #
  # While the owner edits, changes accumulate in Builds.Draft instead of
  # landing live: draft evolves stage their AST, inline owner writes stage
  # state overrides. Viewers keep seeing the published app. Exiting edit
  # mode publishes (through the normal evolve pipeline) or discards.
  # ====================================================================

  # EPOCH ROLLOVER (events pivot, recurring pages): the owner's "start next
  # round". Archives the AST-declared per-occurrence state/collections into a
  # snapshot and resets them to seeds — see Autogenesis.Epochs for the whole
  # contract. Owner-only PLATFORM chrome, deliberately not a generated
  # action: the epochs block is a declaration the platform acts on, so the
  # reset authority stays with the platform exactly like the lifecycle field.
  # Runs on the socket's active surface (a linked fork shares internal's
  # state row, matching how its runtime state is shared).
  def handle_in("epoch_rollover", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      surface = socket.assigns[:state_surface] || "internal"

      # UX-AUDIT-3 H2: any recurring event has rounds, declared or not – the
      # platform's half resets and the page's own state is left alone.
      opts = if Autogenesis.Epochs.has_rounds?(build), do: [undeclared: :platform], else: []

      case Autogenesis.Epochs.rollover(build.id, surface, opts) do
        {:ok, summary} ->
          # GAP-PLAN B2: a rollover suggests the "next round" blast the same
          # way the sweeper's milestones do — as a prefill the client offers,
          # never an automatic send.
          next_label =
            case build.lifecycle_param do
              p when is_binary(p) -> Autogenesis.ShareCopy.next_phrase(p)
              _ -> nil
            end

          prefill =
            "New round of #{build.title || "the event"} is open" <>
              if(next_label, do: " – see you #{next_label}! ", else: "! ")

          summary = Map.put(summary, "suggested_blast", prefill)
          {:reply, {:ok, summary}, socket}

        {:error, :no_epochs} ->
          {:reply,
           {:error,
            %{code: "no_epochs", message: "This event has no per-round state to reset."}},
           socket}

        # Once per meeting (`Epochs.rollover/3`): a second press for the same
        # meeting is not something to try again.
        {:error, :already_rolled} ->
          word = build |> Autogenesis.Occurrence.round_label() |> String.downcase()

          {:reply,
           {:error, %{code: "already_rolled", message: "This #{word} is already closed – the next one starts fresh on its day."}},
           socket}

        {:error, _} ->
          {:reply, {:error, %{message: "Couldn't start the next round – try again."}}, socket}
      end
    else
      {:reply,
       {:error, %{code: "forbidden", message: "Only a host can start the next round."}},
       socket}
    end
  end

  # ROUNDS-PLAN: the archived rounds ("Past rounds" behind the NextUp round
  # line). Hosts and admitted members get who came and the round's state;
  # a viewer the guest-privacy gate does not admit gets dates and counts.
  def handle_in("epoch_history", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id]
    full? = AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) or Autogenesis.GuestPrivacy.list_allowed?(build, identity)

    names =
      build
      |> AutogenesisWeb.BuildChannel.Access.roster_members()
      |> Map.new(fn m -> {to_string(m["user_id"]), m["signature_name"] || "Guest"} end)

    surface = socket.assigns[:state_surface] || "internal"

    # Rounds are no longer pruned at 24, so the sheet pages instead. The reply
    # carries the TOTAL because a list that silently stops is indistinguishable
    # from an event that only ran that many times.
    opts = [
      limit: AutogenesisWeb.BuildChannel.Editing.clamp_int(params["limit"], 1, 100, 24),
      offset: AutogenesisWeb.BuildChannel.Editing.clamp_int(params["offset"], 0, 100_000, 0)
    ]

    rounds = Autogenesis.Epochs.history(build.id, names, full?, surface, opts)

    # F60 (Journey 59): an ended series opens its history from the after
    # screen – the first page only, so paging does not count twice.
    if opts[:offset] == 0 do
      Autogenesis.Funnel.track("past_rounds_opened", %{
        user_id: socket.assigns[:user_id],
        build_id: build.id,
        props: %{"after" => Autogenesis.PagePhase.past?(build), "host" => AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build), "rounds" => length(rounds)}
      })
    end

    {:reply,
     {:ok,
      %{
        "rounds" => rounds,
        "total" => Autogenesis.Epochs.total(build.id, surface),
        # UX-AUDIT-7 H3: the read ACROSS the rounds the sheet is already
        # showing – one line per regular, came/carried/missed. Pure over
        # `rounds`, so it costs one Store read however many rounds are up.
        # HOST-ONLY: who is drifting away is not a list to put in front of the
        # people on it, and `full?` is the same gate the names ride.
        "regulars" =>
          if(AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build),
            do: Autogenesis.Epochs.regulars_across(build.id, rounds, names),
            else: []
          )
      }}, socket}
  end

  # COMPONENT-CONTRACT-PLAN §4 – ONE PAST ROUND'S MEMORIES PAGE, opened from
  # the series tile in the memories gallery. The round's own records, behind
  # the same gate as "Past rounds" (`epoch_history` above).
  def handle_in("round_view", %{"date" => date}, socket) when is_binary(date) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id]
    full? = AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) or Autogenesis.GuestPrivacy.list_allowed?(build, identity)
    surface = socket.assigns[:state_surface] || "internal"

    case Autogenesis.Epochs.round_view(build.id, date, full?, surface) do
      %{} = view -> {:reply, {:ok, view}, socket}
      nil -> {:reply, {:error, %{code: "not_found", message: "That round isn't here any more."}}, socket}
    end
  end

  def handle_in("draft_start", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      draft = Autogenesis.Builds.Draft.start(build.id)
      socket = assign(socket, :draft_session, true)

      # UX-AUDIT-11 H1: the owner's screen shows the live event until here, so
      # a draft that is already waiting (an idea Mimi added, a card tapped on
      # the desk) arrives with the reply – the page, its state and the staged
      # artwork – and edit mode opens on it.
      view =
        if Autogenesis.Builds.Draft.has_changes?(draft) do
          base =
            case AutogenesisWeb.BuildChannel.Writes.read_app_state(build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)) do
              m when is_map(m) and map_size(m) > 0 -> AutogenesisWeb.BuildChannel.Support.stringify_keys(m)
              _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(AutogenesisWeb.BuildChannel.Support.decode_ast(build), "state", %{}))
            end

          %{state: base, ast: AutogenesisWeb.BuildChannel.Support.decode_ast(build)}
          |> AutogenesisWeb.BuildChannel.Support.apply_draft_view(build, true, true)
          |> Map.take([:ast, :state, :draft])
          |> Map.put(:build, AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket))
        else
          %{}
        end

      {:reply,
       {:ok,
        Map.merge(view, %{
          has_changes: Autogenesis.Builds.Draft.has_changes?(draft),
          can_undo: Autogenesis.Builds.Draft.can_undo?(draft),
          can_redo: Autogenesis.Builds.Draft.can_redo?(draft)
        })}, socket}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can edit this event."}},
       socket}
    end
  end

  def handle_in("publish_draft", params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    # PUBLISH-AND-KEEP-EDITING (the edit bar's Publish button): the session
    # continues, so a fresh empty draft is started right after the publish —
    # otherwise the next edit would bypass the gate and land live.
    resume = is_map(params) and params["resume"] == true

    if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      draft = Autogenesis.Builds.Draft.get(build.id)
      socket = assign(socket, :draft_session, resume)

      # TIME-SHAPE-PLAN §1: facts the edit box staged ("move it to the 12th")
      # are written FIRST, as the owner, through FactChange — then the page
      # ships by whichever path below. A fact that cannot be written does not
      # cost the owner their page publish: it is held and put back in the
      # draft, and the reply says why. `confirm_retract` is the owner's yes to
      # dropping answered votes, sent on a second publish after being asked.
      facts =
        AutogenesisWeb.BuildChannel.Hosting.publish_staged_facts(build, draft, user_id,
          confirm_retract: is_map(params) and params["confirm_retract"] == true,
          owner_locale: (socket.assigns[:caller_locale_ctx] || %{})["caller_locale"]
        )

      # WALK-LOG journey 7: the artwork staged in the Look sheet (the picture,
      # its height, the variant) is written here too, before the page ships.
      facts = AutogenesisWeb.BuildChannel.Hosting.publish_staged_look(build, draft, socket, facts)

      # ONE-PANEL-PLAN §4: the settings the panel held – run in order through
      # their own handlers, after the facts and before the page. A call Save
      # cannot write now stays waiting, with what came after it, and the reply
      # says why.
      settings =
        AutogenesisWeb.BuildChannel.StagedSettings.publish(
          if(facts.reply == %{}, do: build, else: Sandbox.get_build!(build.id)),
          draft,
          socket
        )

      facts = %{facts | reply: Map.merge(facts.reply, settings.reply)}

      # The rows changed with Edit list, replayed one by one onto the rows
      # as they are now – before the page, so a block added in this session
      # finds its rows when it lands (`Draft.list_ops/1`).
      rows_written = AutogenesisWeb.BuildChannel.Hosting.publish_staged_rows(build, draft, user_id)

      # The page's part of the draft: the paths below decide on this alone.
      # And the row as the facts left it, so nothing below writes a stale one.
      draft = if draft, do: Map.drop(draft, ["facts", "facts_page_rebuilt", "look", "settings", "list_ops"])
      build = if facts.reply == %{}, do: build, else: Sandbox.get_build!(build.id)

      reply =
      cond do
        not Autogenesis.Builds.Draft.has_changes?(draft) ->
          # Nothing staged — just end (or freshly restart) the session. Rows
          # alone are a Save all the same.
          Autogenesis.Builds.Draft.clear(build.id)
          if resume, do: Autogenesis.Builds.Draft.start(build.id)
          {:reply, {:ok, %{published: rows_written > 0}}, socket}

        is_binary(Autogenesis.Builds.Draft.ast_json(draft)) ->
          if Autogenesis.Builds.Draft.evolve_staged?(draft) do
            # A session that staged an AI evolve ships through the evolve
            # pipeline (version row + smoke check can call the LLM) — async
            # on the :builds queue, same backpressure/retry story as an
            # evolve. The client shows the standard "updating…" treatment
            # until :build_evolved lands.
            %{
              "kind" => "publish_draft",
              "build_id" => build.id,
              "user_id" => user_id,
              "resume" => resume,
              # TIME-SHAPE-PLAN §1: the job clears the draft after shipping,
              # so held facts and a still-owed shape rebuild ride along and
              # are handled after the page lands.
              "held_facts" => with({f, _} <- facts.held, do: f),
              "held_rebuilt" => with({_, r} <- facts.held, do: r),
              # ONE-PANEL-PLAN §4: settings Save could not write, likewise.
              "held_settings" => settings.held,
              "then_rebuild" => facts.rebuild
            }
            |> Autogenesis.Workers.BuildRunner.new()
            |> Oban.insert()

            Autogenesis.EditEvent.record(%{
              user_id: user_id,
              build_id: build.id,
              kind: "draft_publish",
              meta: %{
                "has_ast" => true,
                "overrides" => map_size(Map.get(draft, "state_overrides") || %{})
              }
            })

            {:reply, {:ok, %{published: true, status: "publishing"}}, socket}
          else
            # QUICK PUBLISH: only mechanical node ops / version picks staged
            # — synchronous, no "updating…" timer, no LLM smoke loop.
            # Publishing a pasted card should feel like saving, not building.
            case Builds.publish_draft_quick(build, user_id, resume) do
              :ok ->
                Autogenesis.EditEvent.record(%{
                  user_id: user_id,
                  build_id: build.id,
                  kind: "draft_publish",
                  meta: %{
                    "has_ast" => true,
                    "quick" => true,
                    "overrides" => map_size(Map.get(draft, "state_overrides") || %{})
                  }
                })

                {:reply, {:ok, %{published: true, status: "published"}}, socket}

              _ ->
                {:reply, {:error, %{message: "Could not save – try again."}}, socket}
            end
          end

        true ->
          # Inline edits only — fold into shared state synchronously (cheap)
          # and broadcast so every viewer updates now.
          overrides = Map.get(draft, "state_overrides") || %{}

          case Builds.fold_draft_overrides(build.id, overrides, false) do
            new_state when is_map(new_state) ->
              Autogenesis.Builds.Draft.clear(build.id)
              if resume, do: Autogenesis.Builds.Draft.start(build.id)

              AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), new_state})

              Autogenesis.EditEvent.record(%{
                user_id: user_id,
                build_id: build.id,
                kind: "draft_publish",
                meta: %{"has_ast" => false, "overrides" => map_size(overrides)}
              })

              {:reply, {:ok, %{published: true, state: new_state}}, socket}

            _ ->
              {:reply, {:error, %{message: "Could not save – try again."}}, socket}
          end
      end

      # The synchronous paths are done: put held facts back into the draft
      # they just cleared, and rebuild a written shape's page live. (The async
      # path carries both in its job.)
      case reply do
        {:reply, {:ok, %{status: "publishing"}}, _} ->
          :ok

        {:reply, {:ok, _}, _} ->
          with {f, r} <- facts.held, do: Autogenesis.Builds.Draft.restage_facts(build.id, f, r)
          with [_ | _] = held <- settings.held, do: Autogenesis.Builds.Draft.restage_settings(build.id, held)
          AutogenesisWeb.BuildChannel.Hosting.rebuild_after_publish(build.id, facts.rebuild)

        _ ->
          with {f, r} <- facts.held, do: Autogenesis.Builds.Draft.restage_facts(build.id, f, r)
          with [_ | _] = held <- settings.held, do: Autogenesis.Builds.Draft.restage_settings(build.id, held)
      end

      AutogenesisWeb.BuildChannel.Hosting.with_published_facts(reply, facts)
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can save."}}, socket}
    end
  end

  def handle_in("discard_draft", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      draft = Autogenesis.Builds.Draft.get(build.id)
      had_ast = is_binary(Autogenesis.Builds.Draft.ast_json(draft))
      Autogenesis.Builds.Draft.clear(build.id)

      # Acceptance telemetry: a discarded draft evolve is a reverted evolve.
      if had_ast, do: Builds.mark_latest_evolve_reverted(build.id)

      # A silent exit (no changes) isn't a discard DECISION — only log real ones.
      if Autogenesis.Builds.Draft.has_changes?(draft) do
        Autogenesis.EditEvent.record(%{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          kind: "draft_discard",
          meta: %{
            "had_ast" => had_ast,
            "overrides" => map_size(Map.get(draft || %{}, "state_overrides") || %{})
          }
        })
      end

      # The client follows up with get_state to repaint the published view.
      # The saved event rides along so staged artwork leaves the owner's
      # screen with the draft (WALK-LOG journey 7).
      {:reply,
       {:ok,
        %{
          discarded: Autogenesis.Builds.Draft.has_changes?(draft),
          build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket)
        }}, assign(socket, :draft_session, false)}
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can discard."}}, socket}
    end
  end

  def handle_in(event, %{} = params, socket)
      when event in ["save_section", "list_saved_sections", "install_saved_section"] do
    AutogenesisWeb.BuildChannel.SavedSections.handle(event, params, socket)
  end

  # QUICK NODE OPS (Edit Mode): delete a block, or move it among its siblings.
  # Strictly path-addressed against the DRAFT AST (see Draft.apply_node_op for
  # the grammar + type-fingerprint guard). The mutation stages into the draft
  # like any other edit — owner-only view, publish/discard decides its fate.
  def handle_in("draft_node_op", %{"op" => op, "path" => path, "type" => type} = params, socket)
      when is_binary(op) and is_list(path) and is_binary(type) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "draft_node_op") do
      nil ->
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      # Idempotent: quick ops imply an edit session even if draft_start raced.
      Autogenesis.Builds.Draft.start(build.id)

      base_json =
        Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build.id)) ||
          build.raw_code

      with ast when ast != %{} <- AutogenesisWeb.BuildChannel.Support.decode_raw_ast(base_json),
           {:ok, new_ast} <-
             Autogenesis.Builds.Draft.apply_node_op(ast, op, path, type, params["props"],
               # Read from the ROW, never from the client: the event's language
               # is a platform fact, and an insert that could name its own
               # language would be a client choosing which words the platform
               # speaks.
               language: build.language,
               # TO_PAGE: a copy takes the words the block shows now, unsaved
               # inline edits included.
               overrides: Map.get(Autogenesis.Builds.Draft.get(build.id) || %{}, "state_overrides") || %{}
             ),
           :ok <- AutogenesisWeb.BuildChannel.Editing.node_op_semantics_ok(op, ast, new_ast),
           :ok <- AutogenesisWeb.BuildChannel.Editing.rsvp_removal_ok(build, ast, new_ast),
           {:ok, encoded} <- Jason.encode(new_ast) do
        Autogenesis.Builds.Draft.put_ast(build.id, encoded, "node_op")

        # Sync every owner DEVICE live (the acting socket also applies from the
        # reply; the extra push is an idempotent re-swap). A fresh mutation
        # always means undo-yes / redo-no.
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:draft_changed, %{build: build, ast: new_ast, can_undo: true, can_redo: false}})

        Autogenesis.EditEvent.record(%{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          kind: "node_#{op}",
          node_type: type,
          meta: %{"path_depth" => length(path)}
        })

        # READY DESIGNS (COMPONENT-CONTRACT-PLAN §6): what a host adds from the
        # palette, and in which look. For an insert `type` IS the template id,
        # so "design" is the look they picked ("hero.photo") and "part" the
        # block it is a look of ("hero"); a part with one look has both equal.
        if op == "insert" do
          Autogenesis.Funnel.track("block_added", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{
              "part" => Autogenesis.InsertTemplates.part_of(type),
              "design" => type,
              # COMPONENT-CONTRACT-PLAN §9: which page it went on.
              "page" => Autogenesis.EventPages.page_of_path(new_ast, path)
            }
          })

          # §3b: a vote added by hand – the second on one event shows as votes >= 2.
          Autogenesis.Poll.track_added(build.id, socket.assigns[:user_id], ast, new_ast, "host")

          # DAYS-AND-SLOTS-PLAN §B7: a list added beside the page's others.
          lists = length(Autogenesis.Claims.declared_specs(new_ast))

          if lists > length(Autogenesis.Claims.declared_specs(ast)) and lists > 1,
            do: Autogenesis.Funnel.track("claims_list_added", %{user_id: socket.assigns[:user_id], build_id: build.id, props: %{"lists" => lists}})
        end

        # WHO SEES WHO DID IT: the host changing a block's `identity` from its
        # sheet (staged; publish applies) – a Q&A box, a sticker wall, or a
        # block showing a people list. From and to are the levels in force,
        # so clearing back to the default reads as the default it lands on.
        if op == "set_style" and is_map(params["props"]) and Map.has_key?(params["props"], "identity") do
          Autogenesis.Funnel.track("guest_names_set", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: Autogenesis.GuestNames.identity_change(ast, new_ast, path)
          })
        end

        # UX-AUDIT-4 M6: the host described a picture for a screen reader
        # ("Describe this picture"), or cleared it to make it decoration.
        if op == "set_style" and is_map(params["props"]) and Map.has_key?(params["props"], "alt") do
          Autogenesis.Funnel.track("picture_described", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{
              "component" => type,
              "cleared" => String.trim(to_string(params["props"]["alt"] || "")) == ""
            }
          })
        end

        # DECORATE-PLAN: the host's own decorations, counted from the tree.
        if op == "move_decor" or (op == "set_style" and is_map(params["props"]) and Map.has_key?(params["props"], "decor")) do
          Autogenesis.Decor.track_changes(build.id, socket.assigns[:user_id], ast, new_ast, "host")
        end

        # A block sent to the other page, moved or copied (Sep 30 2026).
        if op == "to_page" and is_map(params["props"]) do
          Autogenesis.Funnel.track("block_page_sent", %{
            user_id: socket.assigns[:user_id],
            build_id: build.id,
            props: %{"block" => type, "page" => params["props"]["page"], "copy" => params["props"]["copy"] == true, "door" => "host"}
          })
        end

        # COMPONENT-CONTRACT-PLAN §8: a platform part's look and slots, and a
        # block's pages – from the host's door.
        AutogenesisWeb.BuildChannel.Editing.track_parts_and_pages(socket, build, op, path, type, params["props"])

        {:reply, {:ok, %{ast: new_ast}}, assign(socket, :draft_session, true)}
      else
        {:error, :unsafe_move} ->
          {:reply,
           {:error, %{code: "unsafe_move", message: "That block can't live there – it reads data that only exists where it was."}},
           assign(socket, :draft_session, true)}

        {:error, :plans_only} ->
          {:reply,
           {:error,
            %{
              code: "plans_only",
              message: "The RSVP, votes and the countdown only work before the event, so they stay on Plans."
            }}, assign(socket, :draft_session, true)}

        {:error, :rsvp_needed} ->
          {:reply,
           {:error,
            %{
              code: "rsvp_needed",
              message:
                "Guests need this RSVP to see the address or the guest list. Set Address and guest list to \"Anyone who opens it\" first, or add another RSVP."
            }}, assign(socket, :draft_session, true)}

        _ ->
          {:reply,
           {:error, %{message: "That section moved or changed – try again."}},
           assign(socket, :draft_session, true)}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can edit this event."}},
       socket}
    end

      locked ->
        locked
    end
  end

  def handle_in("draft_node_op", _params, socket) do
    {:reply, {:error, %{message: "Missing op, path, or type"}}, socket}
  end

  # Hosts get the same ready recipes as agents, with optional Mimi prompts.
  def handle_in("list_insert_templates", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{templates: Autogenesis.InsertTemplates.palette_for(build)}}, socket}
    else
      {:reply, {:error, %{message: "Only hosts can edit this event."}}, socket}
    end
  end

  # ====================================================================
  # ONE-PASS — ACCEPTED ADDITIONS (the suggestions the host said yes to)
  # ====================================================================
  # The palette above is the INSTANT half: a tap materializes the block here
  # and now. This is the other half — a block that has to be planned before it
  # can exist. The reply is immediate and carries the pending record, so the
  # host sees the block as coming the moment they tap; the work happens on the
  # :additions queue and splices in when it is done
  # (Autogenesis.Workers.AdditionRunner).
  #
  # The LABEL is host-facing and is stored verbatim: it is the words that were
  # on the chip they tapped, so the pending row cannot describe itself
  # differently from the thing they agreed to. The PROMPT is the capability
  # card's own working request, never the label — and never anything a client
  # composed, which is why only `card` is accepted here and the prompt is
  # looked up server-side.
  def handle_in("accept_addition", %{"card" => card_id} = params, socket) when is_binary(card_id) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) ->
        {:reply, {:error, %{message: "Only the owner can add to this event."}}, socket}

      is_nil(Autogenesis.Shape.card(card_id)) ->
        {:reply, {:error, %{message: "Unknown suggestion."}}, socket}

      # AT MOST A FEW BUILDING AT ONCE (PRODUCT-FLOW "Paid model calls with no
      # ceiling"). Every accept is a planning call, usually a wording call, and
      # sometimes the full builder; and the registry's cap used to drop the
      # oldest record while its job ran on and billed.
      Autogenesis.PendingAdds.in_flight(build.id) >= Autogenesis.PendingAdds.max_in_flight() ->
        {:reply, {:error, %{code: "busy", message: "Mimi is still adding the last few – try this one when one lands."}}, socket}

      # An accepted suggestion IS an AI edit, and counts as one – including
      # when it turns out to need the full builder.
      match?({:error, _}, quota = Autogenesis.SpamGuard.check_generation_quota(:evolves, user_id)) ->
        {:error, msg} = quota
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        # ONE WAY IN, shared with Mimi's own adds (AdditionRunner.start/4).
        case Autogenesis.Workers.AdditionRunner.start(build, card_id, user_id) do
          {:ok, record} ->
            # Which door: an Idea on the desk, a gap row's "Add it" (the same
            # card the desk said was missing), or the "Make it yours" panel on a
            # new event (CREATE-PLAN §16). Anything else is an older client.
            Autogenesis.Funnel.track("idea_accepted", %{
              user_id: user_id,
              build_id: build.id,
              # AI-DOOR-PLAN: which phase group it was taken from.
              props: %{
                "card" => card_id,
                "door" => accept_door(params["door"]),
                "phase" => Autogenesis.CapabilityCards.phase(card_id) || "any"
              }
            })

            {:reply, {:ok, %{pending: record}}, socket}

          _ ->
            {:reply, {:error, %{message: "Couldn't start that just now."}}, socket}
        end
    end
  end

  def handle_in("accept_addition", _params, socket) do
    {:reply, {:error, %{message: "Missing card"}}, socket}
  end

  # The host cleared a failed addition (or is retrying, which dismisses the old
  # record and accepts again). Dismissing one still PLANNING does not cancel
  # the job — it cannot, the call is already out — but the job checks the record
  # before it does anything and drops out when it is gone.
  def handle_in("dismiss_addition", %{"id" => id}, socket) when is_binary(id) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      Autogenesis.PendingAdds.dismiss(build.id, id)
      Autogenesis.Workers.AdditionRunner.broadcast_pending(build.id)
      {:reply, {:ok, %{pending: Autogenesis.PendingAdds.list(build.id)}}, socket}
    else
      {:reply, {:error, %{message: "Only the owner can edit this event."}}, socket}
    end
  end

  def handle_in("dismiss_addition", _params, socket) do
    {:reply, {:error, %{message: "Missing id"}}, socket}
  end


  # AI-DOOR-PLAN — LEAVING EDIT MODE WITH ADDS STILL BUILDING. The host was
  # asked: Wait (they stay, nothing is sent), "Save now – add the rest when
  # ready" (`save_now`: the draft is published by the app's own Save, and the
  # adds still building land LIVE when they finish, on that say-so), or
  # Discard (`discard`: the draft goes by the app's own Discard, and the adds
  # still building are dropped – a job checks its record before it writes, so
  # one already planning stops there). Owner-only, like every add.
  def handle_in("exit_with_adds", %{"choice" => choice, "ids" => ids}, socket)
      when choice in ["save_now", "discard"] and is_list(ids) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    ids = ids |> Enum.filter(&is_binary/1) |> Enum.take(20)

    if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      case choice do
        "save_now" -> Autogenesis.PendingAdds.allow_live(build.id, ids)
        "discard" -> Enum.each(ids, &Autogenesis.PendingAdds.dismiss(build.id, &1))
      end

      Autogenesis.Workers.AdditionRunner.broadcast_pending(build.id)

      Autogenesis.Funnel.track("edit_exit_with_adds", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"choice" => choice, "count" => length(ids)}
      })

      {:reply, {:ok, %{pending: Autogenesis.PendingAdds.list(build.id)}}, socket}
    else
      {:reply, {:error, %{message: "Only the owner can edit this event."}}, socket}
    end
  end

  def handle_in("exit_with_adds", _params, socket) do
    {:reply, {:error, %{message: "Missing choice"}}, socket}
  end

  # THE DESK'S IDEAS — things this event could have (owner, Sep 17 2026: the
  # chip rail left the top of the event for the desk).
  #
  # WANTS ONLY. Every gap is already a desk row, with its evidence sentence and
  # its own "Add it"; listing it here too was the same proposal twice. What is
  # PENDING and what the host TURNED DOWN are subtracted inside the cap
  # (`:skip`), so a "no thanks" brings the next idea up instead of shrinking
  # the list. Shape stays pure — both are read here.
  #
  # Owner-only. A guest deciding what the page should contain is not a thing
  # this platform does.
  def handle_in("list_additions", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      pending =
        build.id
        |> Autogenesis.PendingAdds.list()
        |> Enum.map(& &1["card"])
        |> Enum.reject(&is_nil/1)

      # WHAT THE HOST IS SHAPING, not what guests see (WALK-LOG journey 3).
      # Once guests have the event, an accepted idea lands in the draft and
      # stops being pending – and judged against the live page, which does
      # not have it yet, the same idea was offered again with its "Add".
      judged =
        case Autogenesis.Builds.Draft.get(build.id) do
          %{"ast" => ast} when is_binary(ast) -> %{build | raw_code: ast}
          _ -> build
        end

      additions =
        Autogenesis.Shape.additions_for(judged,
          wants_only: true,
          skip: pending ++ Autogenesis.PendingAdds.declined(build.id)
        )

      {:reply, {:ok, %{additions: additions}}, socket}
    else
      {:reply, {:ok, %{additions: []}}, socket}
    end
  end

  # "Not for this event" on one of the desk's Ideas: it is not offered again
  # here. Replies with the refreshed list so the next idea takes its place.
  def handle_in("decline_idea", %{"card" => card}, socket) when is_binary(card) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      Autogenesis.PendingAdds.decline(build.id, card)
      Autogenesis.Funnel.track("idea_declined", %{user_id: user_id, build_id: build.id, props: %{"card" => card}})
      handle_in("list_additions", %{}, socket)
    else
      {:reply, {:error, %{message: "Only a host can change the event."}}, socket}
    end
  end

  def handle_in("decline_idea", _params, socket) do
    {:reply, {:error, %{message: "Missing card"}}, socket}
  end

  # UNDO on the "Added …" notice: take that one addition back out. Owner-only
  # (it publishes a page change), and only for a short while after it landed.
  def handle_in("undo_addition", %{"id" => id}, socket) when is_binary(id) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      case Autogenesis.Workers.AdditionRunner.undo(build.id, id, user_id) do
        {:ok, summary} ->
          {:reply, {:ok, %{"summary" => summary}}, socket}

        {:error, :gone} ->
          {:reply, {:error, %{code: "gone", message: "That can't be undone any more – remove it in Make it yours."}}, socket}

        {:error, _} ->
          {:reply, {:error, %{code: "changed", message: "The event has changed since – remove it in Make it yours."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the event."}}, socket}
    end
  end

  def handle_in("undo_addition", _params, socket) do
    {:reply, {:error, %{message: "Missing id"}}, socket}
  end

  # What is still coming. Owner-only: a guest has no business seeing a block
  # the host has not landed yet, and a pending badge on a guest's page would be
  # a promise nobody made them.
  def handle_in("list_pending_adds", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{pending: Autogenesis.PendingAdds.list(build.id)}}, socket}
    else
      {:reply, {:ok, %{pending: []}}, socket}
    end
  end

  # ====================================================================
  # AUDIENCE SURFACES (Phase 2) — unlink (fork) / re-link, staged through
  # the draft gate like every other edit: viewers keep the published app
  # until the owner publishes. fork = deep-copy internal into the surface
  # (no-op when already forked, so a raced double-tap can't clobber a
  # customized fork); relink = discard the fork (the confirm dialog is
  # client-side). Owner-only.
  #
  # ====================================================================

  # THE VIBE MENU — the platform's aesthetic presets, served from the single
  # source of truth (Autogenesis.Vibes) so the Edit Mode picker can never
  # drift from the generator's menu. Read-only; any member may fetch it.
  def handle_in("list_vibes", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    for_event = Autogenesis.Vibes.for_event(build)

    # THE LOOKS FOR EVENTS LEAD (Journeys 17 and 21): the platform order puts
    # the occasion looks before the older ones, and each carries the name a
    # host reads. Nothing is dropped – every look is still here.
    event_ids = Autogenesis.Vibes.event_ids()
    ids = event_ids ++ (Autogenesis.Vibes.ids() -- event_ids)

    vibes =
      Enum.map(ids, fn id ->
        %{
          "id" => id,
          "name" => Autogenesis.Vibes.name(id),
          "for_event" => id in for_event,
          "theme" => Autogenesis.Vibes.expand(id)
        }
      end)

    # The "Looks" strip: which presets to try for THIS event – the look it
    # wears, then the ones made for its occasion and month, then the best
    # matches on its words.
    current = AutogenesisWeb.BuildChannel.Support.decode_ast(build) |> Map.get("theme") |> Autogenesis.Vibes.nearest_theme()

    suggested =
      (List.wrap(current) ++ for_event ++ Autogenesis.Vibes.suggest(current, "#{build.title} #{build.prompt}"))
      |> Enum.uniq()
      |> Enum.take(8)

    {:reply, {:ok, %{vibes: vibes, suggested: suggested, current: current}}, socket}
  end

  # DRAFT THEME (Edit Mode restyle): stage a full or partial app theme into
  # the draft — a preset pick sends the preset's 8 tokens, a single-control
  # tweak sends just that key merged over the current theme client-side.
  # Sanitized server-side (closed token sets, hex-checked accents), staged
  # via the same put_ast path as node ops: previewable, undoable, published
  # or discarded with everything else.
  def handle_in("draft_theme", %{"theme" => theme}, socket) when is_map(theme) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "draft_theme") do
      nil ->
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      # The staging itself is shared with `apply_look` (a saved look while an
      # edit session is open): `Editing.stage_theme/4`.
      case AutogenesisWeb.BuildChannel.Editing.stage_theme(build, theme, socket.assigns[:user_id]) do
        {:ok, new_ast} ->
          # THE PAGE BACKGROUND AS THE DRAFT HAS IT (COVER-PLAN §2): the
          # background's source and its two sliders live in the theme, and the
          # ground is worked out on the server – without this the host moved a
          # slider and saw nothing until Save.
          ground = AutogenesisWeb.BuildChannel.Editing.draft_ground(build, new_ast)
          {:reply, {:ok, %{ast: new_ast, ground: ground}}, assign(socket, :draft_session, true)}

        _ ->
          {:reply, {:error, %{message: "Could not apply that style – try again."}},
           assign(socket, :draft_session, true)}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can edit this event."}},
       socket}
    end

      locked ->
        locked
    end
  end

  def handle_in("draft_theme", _params, socket) do
    {:reply, {:error, %{message: "Missing theme"}}, socket}
  end

  # SAVED LOOKS (Sep 17 2026, owner) — one of the host's own saved looks on
  # this event. The OWNER's (a co-host runs the event, not its look), and only
  # a look that is the caller's own. Three doors send it: Make it yours, edit
  # mode, and an Ask Mimi look card.
  #
  # It is STAGED, through the same write as `draft_theme`, whichever door
  # (UX-AUDIT-11). Only a page still being made – no tree to stage into – gets
  # it live, through `DeclaredTheme.declare/2` (declared beats generated, so
  # it lands wearing it), and every open page repaints. A saved look is complete
  # (`SavedLooks.complete/1`), so this replaces the look rather than mixing.
  def handle_in("apply_look", %{"look_id" => look_id} = params, socket) when is_integer(look_id) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "apply_look") do
      nil ->
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    door = if params["door"] in ~w(make_it_yours edit_mode ask_mimi), do: params["door"], else: "unknown"

    track = fn staged ->
      Autogenesis.Funnel.track("look_applied", %{user_id: user_id, build_id: build.id, props: %{"door" => door, "staged" => staged}})
    end

    look = if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build), do: Autogenesis.SavedLooks.get_owned(user_id, look_id)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can change how the event looks."}}, socket}

      is_nil(look) ->
        {:reply, {:error, %{code: "not_found", message: "That look isn't saved any more."}}, socket}

      # UX-AUDIT-11 (owner, Sep 24 2026): NOTHING ON THE PAGE IS LIVE UNTIL
      # SAVED, so a look always waits in the draft – one is opened for it.
      # Edit mode and the Make it yours dock are edit sessions and show it at
      # once; a card tapped on the desk leaves the host on the live event, and
      # the desk's waiting row names it.
      AutogenesisWeb.BuildChannel.Support.decode_ast(build) != %{} ->
        case AutogenesisWeb.BuildChannel.Editing.stage_theme(build, look.theme, user_id, %{"look_id" => look.id}) do
          {:ok, new_ast} ->
            track.(true)

            if door in ~w(make_it_yours edit_mode) or AutogenesisWeb.BuildChannel.Hosting.in_session?(socket) do
              {:reply,
               {:ok,
                %{
                  "theme" => new_ast["theme"],
                  "staged" => true,
                  # The page background as the look leaves it (COVER-PLAN §2).
                  "ground" => AutogenesisWeb.BuildChannel.Editing.draft_ground(build, new_ast)
                }}, assign(socket, :draft_session, true)}
            else
              Autogenesis.Builds.Draft.note_waiting(build.id, "A saved look")
              {:reply, {:ok, %{"staged" => true, "waiting" => true}}, socket}
            end

          _ ->
            {:reply, {:error, %{code: "failed", message: "Could not use that look – try again."}}, socket}
        end

      true ->
        {:ok, effective} = Autogenesis.DeclaredTheme.declare(build.id, look.theme)
        AutogenesisWeb.BuildChannel.Editing.broadcast_live_theme(build.id)
        track.(false)
        {:reply, {:ok, %{"theme" => effective, "staged" => false}}, socket}
    end
    # An Ask Mimi look card taps this same door.
    |> Autogenesis.HostCard.track_reply(build, user_id, "look", ["look"], params)

      locked ->
        locked
    end
  end

  def handle_in("apply_look", _params, socket) do
    {:reply, {:error, %{code: "invalid", message: "Which look?"}}, socket}
  end

  # RESET CUSTOM COMPONENT COLORS — strip every owner per-node accent/accent2
  # so the app falls back to its theme. Staged like everything else:
  # previewable, undoable, published or discarded with the session.
  def handle_in("draft_clear_styles", _params, socket) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "draft_clear_styles") do
      nil ->
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      Autogenesis.Builds.Draft.start(build.id)

      base_json =
        Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build.id)) ||
          build.raw_code

      with ast when ast != %{} <- AutogenesisWeb.BuildChannel.Support.decode_raw_ast(base_json),
           cleared <- Autogenesis.Builds.Draft.clear_node_styles(ast),
           {:ok, encoded} <- Jason.encode(cleared) do
        Autogenesis.Builds.Draft.put_ast(build.id, encoded, "clear_styles")

        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:draft_changed, %{build: build, ast: cleared, can_undo: true, can_redo: false}})

        Autogenesis.EditEvent.record(%{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          kind: "draft_clear_styles",
          meta: %{}
        })

        {:reply, {:ok, %{ast: cleared}}, assign(socket, :draft_session, true)}
      else
        _ ->
          {:reply, {:error, %{message: "Could not reset styles – try again."}},
           assign(socket, :draft_session, true)}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only the owner can edit this event."}},
       socket}
    end

      locked ->
        locked
    end
  end

  # SESSION UNDO / REDO — step the draft back/forward one mutation (evolve,
  # node op, inline edit, history pick). This is the fast recovery path that
  # makes confirmation-free delete honest. Version-based time travel lives in
  # the history sheet; these only ever touch the staged session.
  def handle_in("draft_undo", _params, socket), do: AutogenesisWeb.BuildChannel.Editing.draft_time_travel(:undo, socket)
  def handle_in("draft_redo", _params, socket), do: AutogenesisWeb.BuildChannel.Editing.draft_time_travel(:redo, socket)

  # AI-DOOR audit (Sep 30 2026): the × on an ask still waiting its turn. Only
  # the host's own, only before it starts; the ask is refunded to the quota.
  def handle_in("ask_cancel", %{"ask" => ask}, socket) when is_binary(ask) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    withdrawn =
      AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) and
        Autogenesis.Workers.BuildRunner.withdraw_ask(build.id, ask)

    if withdrawn, do: Autogenesis.SpamGuard.refund_generation_quota(:evolves, user_id)
    Autogenesis.Funnel.track("ask_withdrawn", %{user_id: user_id, build_id: build.id, props: %{"ok" => withdrawn}})
    {:reply, {:ok, %{"withdrawn" => withdrawn}}, socket}
  end

  # A NEW EVENT'S NOTE put away (owner, Sep 30 2026): the × on the reply that
  # carried it. The owner's alone – it was only ever handed to them.
  def handle_in("build_note_seen", _params, socket) do
    build_id = socket.assigns.build_id

    if Sandbox.get_build!(build_id).owner_id == socket.assigns[:user_id] do
      Autogenesis.Builds.clear_build_note(build_id)
      Autogenesis.Funnel.track("build_note_seen", %{user_id: socket.assigns[:user_id], build_id: build_id})
    end

    {:reply, :ok, socket}
  end

  # AI-DOOR audit (Sep 29 2026): the Undo on an ask's reply under Make it
  # yours' Ask box. It undoes that ask's landing and nothing else – only while
  # it is still the draft's latest step, so an Undo tapped after the host
  # moved on can never take their own edit away.
  def handle_in("ask_undo", %{"ask" => ask}, socket) when is_binary(ask) do
    ok = Autogenesis.Builds.Draft.ask_on_top?(socket.assigns.build_id, ask)
    Autogenesis.Funnel.track("ask_undo_tapped", %{user_id: socket.assigns[:user_id], build_id: socket.assigns.build_id, props: %{"ok" => ok}})

    if ok,
      do: AutogenesisWeb.BuildChannel.Editing.draft_time_travel(:undo, socket),
      else: {:reply, {:error, %{code: "moved", message: "The event has changed since – use Undo in the history menu."}}, socket}
  end

  def handle_in("select_version", %{"index" => index}, socket) when is_integer(index) do
    # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026).
    case AutogenesisWeb.BuildChannel.Hosting.page_locked(socket, "select_version") do
      nil ->
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)
    versions = Sandbox.list_app_versions_for_build(build.id)

    cond do
      # Rolling the app to another version rewrites the AST for EVERYONE viewing
      # it (multiplayer undo/redo) — same "editing the app" class as evolve, so
      # it's owner-only. A non-owner can fork to make their own changes.
      build.owner_id != user_id ->
        {:reply,
         {:error,
          %{
            code: "forbidden",
            message: "Only the owner can change the event version. You can fork it to make changes."
          }}, socket}

      # DRAFT SESSION: undo/redo/history jumps stage into the draft instead of
      # rewriting the live app for everyone — the pick publishes (or vanishes)
      # with the rest of the session. Owner sockets only see the swap.
      index >= 0 and index < length(versions) and
          AutogenesisWeb.BuildChannel.Writes.owner_session?(socket, build) ->
        version = Enum.at(versions, index)

        # FACTS WIN (Sep 16 2026): a version protects the page, not the event's
        # facts, so the platform's votes are brought in line with what the
        # event owes NOW before the pick is staged.
        restored = Autogenesis.GroupPicks.reconcile_json(build.id, version.raw_code)
        Autogenesis.Builds.Draft.put_ast(build.id, restored, "version_pick")
        AutogenesisWeb.BuildChannel.Components.track_restore(build, user_id, "draft_version", version.raw_code, restored)

        # Owner devices sync live via {:draft_changed}; this socket included.
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:draft_changed,
           %{
             build: build,
             ast: AutogenesisWeb.BuildChannel.Support.decode_raw_ast(restored),
             can_undo: true,
             can_redo: false
           }})

        # This socket's undo/redo arrows track the picked index; the pointer is
        # per-draft-session, so push (not broadcast).
        push(socket, "version_added", %{
          versions:
            Enum.map(versions, fn v ->
              %{id: v.id, version_number: v.version_number, prompt: v.prompt, inserted_at: v.inserted_at, changes: Map.get(v, :changes)}
            end),
          latest_index: index
        })

        {:reply, {:ok, %{index: index, draft: true}}, socket}

      index >= 0 and index < length(versions) ->
        # 1. Use your exact existing context helper
        # FACTS WIN, as in the draft branch above. The reconciled tree is
        # written in place of the version's code with NO new version row, so
        # "restore version N" still lands on N in the history sheet; restoring
        # N again reconciles again, to the same page.
        restored = Autogenesis.GroupPicks.reconcile_json(build.id, Enum.at(versions, index).raw_code)
        result = Builds.apply_version(build, List.update_at(versions, index, &Map.put(&1, :raw_code, restored)), index)
        AutogenesisWeb.BuildChannel.Components.track_restore(build, user_id, "live_version", Enum.at(versions, index).raw_code, restored)

        #  Broadcast the UI change to EVERYONE viewing the app (Multiplayer
        #  Undo!) — via PubSub so each socket applies AUDIENCE egress (a
        #  restored version may carry forks that must not reach non-owners).
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:ast_swapped,
           %{
             build: build,
             ast: result.ast,
             versions:
               Enum.map(versions, fn v ->
                 %{
                   id: v.id,
                   version_number: v.version_number,
                   prompt: v.prompt,
                   inserted_at: v.inserted_at,
                   changes: Map.get(v, :changes)
                 }
               end),
             latest_index: result.index
           }})

        # Reply exactly as you did before
        {:reply, {:ok, %{ast: result.ast, index: result.index}}, socket}

      true ->
        {:reply, {:error, %{message: "Version index out of range"}}, socket}
    end

      locked ->
        locked
    end
  end

  def handle_in("select_version", _params, socket) do
    {:reply, {:error, %{message: "Missing or invalid index"}}, socket}
  end

  def handle_in("invite", %{"email" => email} = params, socket) do
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    build = Sandbox.get_build!(build_id)
  
    # Ladder semantics: members can exist on ANY rung (inviting is an action,
    # not a mode — no more visibility flip on invite). OCCASION-PLAN §3: the
    # rule that used to be written out here (owner or any collaborator) is
    # now `invite_policy` on the build, answered in one place so the host can
    # tighten it and all three invite doors agree.
    can_invite = Autogenesis.Invites.may_invite?(build, user_id)

    # HOST-PLAN §2: only the OWNER hands out the co-host elevation.
    as_cohost = params["cohost"] == true and AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build)

    # INVITE-IMPORT §3: this door had no cap and no rate limit of any kind.
    # Deliberately NOT `spam_guard/3`, which exempts the owner — the owner is
    # precisely who can send a thousand of these, and every one is an email
    # from us with their event's name on it.
    within_rate = Autogenesis.SpamGuard.allow?({:invite, build_id, user_id}, [{20, 60}, {100, 3600}])

    cond do
      can_invite and not within_rate ->
        {:reply,
         {:error,
          %{
            code: "rate_limited",
            message: "That is a lot of invitations at once – give it a minute."
          }}, socket}

      true ->
        AutogenesisWeb.BuildChannel.Editing.do_invite(socket, build, user_id, email, as_cohost, can_invite)
    end
  end

  def handle_in("invite", _params, socket) do
    {:reply, {:error, %{message: "Missing email"}}, socket}
  end
  

  # ---- invite_friend ----
  # Payload: {"friend_user_id": 17}
  
  def handle_in("invite_friend", %{"friend_user_id" => friend_user_id}, socket) do
    Logger.info("[invite_friend] ENTERED. raw friend_user_id: #{inspect(friend_user_id)}")
    build_id = socket.assigns.build_id
    user_id = socket.assigns.user_id
    
    # Coerce to integer in case the client sent a string
    friend_user_id =
      case friend_user_id do
        n when is_integer(n) -> n
        s when is_binary(s) -> 
          case Integer.parse(s) do
            {n, ""} -> n
            _ -> nil
          end
        _ -> nil
      end

    if is_nil(friend_user_id) do
      {:reply,
      {:error, %{"code" => "bad_request", "message" => "friend_user_id must be an integer"}},
      socket}
    else


    build = Sandbox.get_build!(build_id)
  
    # OCCASION-PLAN §3: one gate, shared with the email door above.
    can_invite = Autogenesis.Invites.may_invite?(build, user_id)

    cond do
      not can_invite ->
        {:reply,
        {:error,
          %{
            "code" => "forbidden",
            "message" => "Only the owner or members can invite"
          }}, socket}

      true ->
        # Verify friendship to block enumeration attacks.
        case Social.relationship_status(user_id, friend_user_id) do
          {:accepted, _} ->
            friend = Accounts.get_user!(friend_user_id)

            case Autogenesis.Invites.send(build.id, user_id, friend.email) do
              {:ok, _invite} ->
                {:reply, {:ok, %{}}, socket}

              {:error, msg} ->
                {:reply, {:error, %{"code" => "error", "message" => msg}}, socket}
            end
  
          _ ->
            {:reply,
            {:error, %{"code" => "not_friends", "message" => "Friend not found"}},
            socket}
        end
    end
    end
  end
  
  def handle_in("invite_friend", _params, socket) do
    {:reply,
    {:error, %{"code" => "bad_request", "message" => "friend_user_id required"}},
    socket}
  end

  # ---- list_friends (OCCASION-PLAN §3) ----
  # The pick list behind "open to specific people" and the invite quick-add.
  # Served from THIS channel rather than the user channel purely so the event
  # details sheet can ask with the service it already holds — the alternative
  # was threading a second service through every caller of that sheet.
  #
  # HOST-GATED: this is the host's own social graph, and the sheet it feeds
  # is owner-only tooling. Names only, never emails.
  # ---- person_card ----
  #
  # WHO IS THIS? Tapping a name on an event page did nothing, anywhere: the
  # RSVP list's row is a bare Text, and the only person-actions in the product
  # sit behind an overflow menu in the roster and need an ACCOUNT plus an
  # accepted friendship before they offer anything. Meanwhile the four social handles a person chose to publish are
  # stored, policy-readable (`:members` scope, and in `readable_facets/0`) and
  # reach zero pixels, because the directory shipped to the client is capped at
  # name/avatar/pronouns/timezone/locale.
  #
  # This is a SHEET: who they are, the links they chose to
  # show, and their public upcoming events. Deliberately a channel read rather
  # than a widening of `@member_display_facets` — that list is what `$members`
  # publishes to the AST, and handing every generated page everyone's Instagram
  # is a capability nobody asked for. The platform draws this one.
  #
  # TWO GATES, neither of them new. You must be admitted to the guest list
  # (if you cannot see who is coming, there is nobody to tap), and the subject
  # must be on THIS event's roster, so the handler cannot be used to probe
  # arbitrary accounts. Everything past that is `MemberProfile`'s call — it is
  # the single authorization path for another person's facets, and a second
  # opinion here is how the two come to disagree.
  #
  # A TOKEN GUEST resolves to a name and nothing else, by construction:
  # `facet_value({:guest, _}, _)` answers "" for every facet but the name, and
  # there is no path from a token to an account. That is the sign-in incentive,
  # not a hole to paper over.
  def handle_in("person_card", %{"member_key" => key}, socket) when is_binary(key) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    viewer = AutogenesisWeb.BuildChannel.Components.socket_identity(socket)

    cond do
      # A card is for a person you tapped, not a roster to page through
      # (Sep 17 2026) – the same budget as the off-event door.
      not Autogenesis.PersonCard.within_rate?(viewer) ->
        Autogenesis.Funnel.track("privileged_refused", %{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          props: %{"call" => "person_card", "reason" => "rate_limited", "door" => "event"}
        })

        {:reply, {:error, %{"code" => "rate_limited", "message" => "You're doing that a bit too fast – give it a moment."}}, socket}

      not Autogenesis.GuestPrivacy.list_allowed?(build, viewer) ->
        {:reply, {:error, %{"code" => "forbidden", "message" => "Who's coming isn't shown on this event."}}, socket}

      not on_roster?(build, key) ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Not on this event."}}, socket}

      # THE THIRD GATE (Sep 17 2026): the roster includes everybody who only
      # took part through the link, and sharing a roster is not knowing
      # somebody. Hosts see everyone on their own event; anyone else needs
      # both of them to be members the list lets them see, or to know each
      # other anyway — the off-event door's rule (PersonCard.event_verdict/4).
      reason = card_refusal(build, viewer, key, socket) ->
        Autogenesis.Funnel.track("privileged_refused", %{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          props: %{"call" => "person_card", "reason" => reason, "door" => "event"}
        })

        {:reply, {:error, %{"code" => "forbidden", "message" => "Profiles open between people the host has let in."}}, socket}

      true ->
        # A MAP, NOT A BARE ID, and this line is the whole bug that kept this
        # sheet blank: `:members` (and now the members half of `:circle`)
        # resolves against the build a reference lives in, so a viewer with no
        # build on it failed every check and `MemberProfile` correctly handed
        # back "" for the name, the avatar, the pronouns and all four handles.
        # The card drew its own empty state and nothing anywhere was wrong.
        # It is also what makes a token guest resolve to their name, since
        # `load_subject/2` looks a participant up BY BUILD.
        card = AutogenesisWeb.BuildChannel.Editing.person_card(%{caller_id: viewer, build_id: build.id}, key)
        # No "Message privately" on the card any more (MESSAGES-PLAN): only a
        # guest starts a private line. `can_message` (the community DM rule)
        # is the card's one way to write to a person.
        {:reply, {:ok, Autogenesis.PersonCard.track_opened(card, "event", socket.assigns[:user_id], build.id)}, socket}
    end
  end

  def handle_in("list_friends", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      friends =
        user_id
        |> Social.list_friends()
        |> Enum.map(fn %{user: u} ->
          %{
            "user_id" => u.id,
            "name" => u.username || String.split(to_string(u.email), "@") |> hd()
          }
        end)

      {:reply, {:ok, %{"friends" => friends}}, socket}
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "Hosts only"}}, socket}
    end
  end

  # ---- invite_friends (OCCASION-PLAN §3) ----
  # The quick-add, not a new capability: every one of them goes through the
  # same Invites.send/4 as a single invite and is refused there for the same
  # reasons. Gated by the same may_invite?/2 as the other two doors.
  def handle_in("invite_friends", _params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case Autogenesis.Invites.invite_friends(build, socket.assigns[:user_id]) do
      {:ok, result} -> {:reply, {:ok, result}, socket}
      {:error, msg} -> {:reply, {:error, %{"code" => "forbidden", "message" => msg}}, socket}
    end
  end

  def handle_in("diagnose_capture", %{"image_url" => image_url} = params, socket)
      when is_binary(image_url) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    cond do
      not AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{message: "Only a host can diagnose this event."}}, socket}

      AutogenesisWeb.BuildChannel.Editing.diagnose_throttled?(socket) ->
        {:reply, {:error, %{message: "One moment – still reading the last capture."}},
         socket}

      true ->
        nids =
          params["nids"]
          |> List.wrap()
          |> Enum.filter(&is_binary/1)
          |> Enum.take(6)

        note =
          case params["note"] do
            n when is_binary(n) -> String.slice(n, 0, 500)
            _ -> nil
          end

        ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
        subtrees = AutogenesisWeb.BuildChannel.Editing.collect_nid_subtrees(ast, nids)
        theme = (is_map(ast) && Map.get(ast, "theme")) || %{}

        # Async so the channel stays responsive while the model looks
        # (same socket_ref pattern as ask_assistant below).
        ref = socket_ref(socket)

        Task.start(fn ->
          reply =
            case Autogenesis.AI.diagnose_capture(image_url, note, subtrees, theme) do
              {:ok, result} -> result
              {:error, msg} -> %{"error" => msg}
            end

          Phoenix.Channel.reply(ref, {:ok, reply})
        end)

        {:noreply, assign(socket, :last_diagnose_at, System.monotonic_time(:millisecond))}
    end
  end

  def handle_in("diagnose_capture", _params, socket) do
    {:reply, {:error, %{message: "Missing capture image."}}, socket}
  end

  def handle_in("ask_assistant", %{"question" => question} = params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    # CHECKBACK-PLAN §3: HOSTS ONLY, and this gate narrows nothing — every
    # client door into the panel is already host-gated (miniapp_screen.dart's
    # desk "ask" row, the day-before brief, and the first-build hint sheet the
    # creator sees; the app-bar "Assistant" button opens the DESK). Until now
    # the rule that a guest never gets an interlocutor was enforced by the UI
    # and not by the server, which is exactly the kind of gate that survives
    # right up until something pushes the event directly.
    if not AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      {:reply, {:ok, %{"error" => "The assistant is the host's."}}, socket}
    else
      # Each question is an LLM call someone pays for — rate-limit strangers on
      # public builds BEFORE any work happens. The denial rides the normal
      # "error" key, so the chat panel renders it as an ordinary bubble.
      AutogenesisWeb.BuildChannel.Editing.ask_assistant_guarded(question, params, build, socket)
    end
  end

  def handle_in("ask_assistant", _params, socket) do
    {:reply, {:ok, %{"error" => "Please type a question."}}, socket}
  end

  # The user's saved assistant conversation for THIS build (per-user, server-side
  # so it follows them across devices). Returns most-recent-last.
  def handle_in("load_assistant_history", _params, socket) do
    msgs = AutogenesisWeb.BuildChannel.Editing.assistant_history(socket.assigns.build_id, socket.assigns.user_id)
    {:reply, {:ok, %{"messages" => msgs}}, socket}
  end

  def handle_in("clear_assistant_history", _params, socket) do
    Sandbox.Store.put(
      socket.assigns.build_id,
      AutogenesisWeb.BuildChannel.Editing.assistant_history_key(socket.assigns.user_id),
      %{"messages" => []}
    )

    {:reply, {:ok, %{}}, socket}
  end

# NOTE: socket_ref/1 is provided by Phoenix.Channel and lets a spawned Task
# reply to the original push after we've returned {:noreply, ...}. This is the
# same mechanism the docs recommend for long-running handlers. The 15s timeout
# inside RuntimeLLM bounds the Task.

  def handle_in(_unhandled_event, _params, socket), do: {:noreply, socket}

  # ---- person_card helpers ----
  # Below the last handle_in clause on purpose: a defp between two of them
  # splits the clause group.
  defp on_roster?(build, key) do
    build
    |> AutogenesisWeb.BuildChannel.Access.roster_members()
    |> Enum.any?(fn m -> to_string(m["user_id"]) == to_string(key) end)
  end

  # The refusal's reason, or nil when the card may open (a truthy cond test).
  defp card_refusal(build, viewer, key, socket) do
    host? = AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build)

    case Autogenesis.PersonCard.event_verdict(build, viewer, key, host?) do
      :ok -> nil
      {:refused, reason} -> reason
    end
  end

  # ONE CONTACT, AS `Invites.send_many/3` wants it: atom keys, an address it
  # will re-check for itself, and a name only when there is one. A row without
  # a usable address is dropped HERE rather than sent on as nil, so the tally
  # `send_many` returns still counts it as invalid — the host is told about
  # every row they chose, and never told a number that quietly excludes some.
  defp contact_row(%{"email" => email} = row) when is_binary(email) do
    case String.trim(email) do
      "" -> []
      addr -> [%{email: addr, name: AutogenesisWeb.BuildChannel.Editing.contact_name(row["name"])}]
    end
  end

  defp contact_row(_), do: []

  # The door an accepted idea came through, from a closed set: the desk's Ideas,
  # a gap row, or the "Make it yours" panel on a new event (CREATE-PLAN §16).
  defp accept_door(door) when door in ["gap", "dock"], do: door
  defp accept_door(_), do: "idea"


  

  # =====================================================================
  # SERVER PUBSUB → CLIENT PUSHES
  # =====================================================================

  @impl true
  def handle_info({:after_join_effects, effects}, socket) do
    socket = AutogenesisWeb.BuildChannel.Support.dispatch_effects(socket, effects)
    {:noreply, socket}
  end

  def handle_info({:new_message, payload}, socket) do
    # A block hides the sender from this viewer, both directions
    # (Social.blocked_between?/2). list_messages filters the same way.
    # UX-AUDIT-2 M3: and the sender's name only where the list gate allows.
    if AutogenesisWeb.BuildChannel.Members.show_message?(socket, payload) do
      {msg, socket} = AutogenesisWeb.BuildChannel.Members.gate_live_message(socket, payload)
      push(socket, "new_message", msg)
      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  # A chat message was corrected by its sender. The same filter as a new
  # message (a blocked sender's words never reach this viewer).
  def handle_info({:message_edited, payload}, socket) do
    if AutogenesisWeb.BuildChannel.Members.show_message?(socket, payload) do
      {msg, socket} = AutogenesisWeb.BuildChannel.Members.gate_live_message(socket, payload)
      push(socket, "message_edited", msg)
      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  # UX-AUDIT-2 M5: a guest's thread with the hosts moved. Only the guest
  # whose thread it is and the hosts hear it; the payload names whose.
  def handle_info({:host_thread_changed, key}, socket) do
    me = AutogenesisWeb.BuildChannel.Components.socket_identity(socket)

    # A thread moving is rare (a person typed), so the host check reads the
    # row rather than keeping a copy on every socket.
    host? = fn ->
      is_integer(socket.assigns[:user_id]) and
        AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], Sandbox.get_build!(socket.assigns.build_id))
    end

    if to_string(me || "") == key or host?.() do
      push(socket, "host_thread_changed", %{"member_key" => key})
    end

    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  # THE CO-HOSTS CHAT (owner, Sep 25 2026): a message, an edit or a take-back
  # in the hosts' room reaches ONLY the sockets of the team named in it – the
  # team read when it was written, so nobody demoted a moment earlier hears
  # it. A guest's socket drops it here and never knows it passed.
  def handle_info({:host_chat, event, payload, team}, socket) do
    if is_integer(socket.assigns[:user_id]) and socket.assigns[:user_id] in team do
      push(socket, event, payload)
    end

    {:noreply, socket}
  end

  # The hosting team changed (a co-host added or taken off): each socket asks
  # what the room now is FOR ITS OWN viewer – the tab appears, disappears or
  # keeps its count. nil tells a client there is no room for them.
  def handle_info(:host_chat_team, socket) do
    if is_integer(socket.assigns[:user_id]) do
      build = Sandbox.get_build!(socket.assigns.build_id)
      push(socket, "host_chat_state", %{"summary" => Autogenesis.HostChat.summary(build, socket.assigns[:user_id])})
    end

    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  # A chat message was deleted (its sender, or a host). Every socket drops it;
  # the payload is the id alone, so nothing about who removed it travels.
  def handle_info({:message_deleted, id}, socket) do
    push(socket, "message_deleted", %{"id" => id})
    {:noreply, socket}
  end

  # A report hides the message for its REPORTER at once, on every device they
  # have open. Only the sockets whose identity is `key` hear it — the same
  # "message_deleted" push, because for them it is gone.
  def handle_info({:message_hidden, id, key}, socket) do
    if AutogenesisWeb.BuildChannel.ChatModeration.hidden_for?(socket, key) do
      push(socket, "message_deleted", %{"id" => id})
    end

    {:noreply, socket}
  end

  # MODERATION: the set of page uploads Mimi is holding changed (one arrived,
  # a verdict landed, a host showed or hid one). The cut is cached on the
  # socket so every push stays DB-free; this refreshes it and re-sends the
  # state through it, so a held picture leaves a guest's page — or comes back
  # — while they look.
  def handle_info({:screen_held_changed, needles}, socket) do
    socket = assign(socket, :screen_held, needles)
    surface = AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)
    build = Sandbox.get_build!(socket.assigns.build_id)

    push(socket, "state_updated", %{
      surface: surface,
      state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(AutogenesisWeb.BuildChannel.Writes.current_app_state(build, surface), socket)
    })

    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  # UX-AUDIT-4 M6: a picture was described (or its description taken back
  # when a host hid it). The whole map, so the app never has to merge.
  def handle_info({:media_alts_changed, alts}, socket) when is_map(alts) do
    push(socket, "media_alts", %{"alts" => alts})
    {:noreply, socket}
  end

  # Background LLM task result lands here. The write itself is
  # Autogenesis.LlmResult.write/5 – the one write-back the schedule runner uses
  # too, so a scheduled AI step lands exactly like a tapped one.
  def handle_info({:apply_llm_result, target, result, append}, socket) do
    Autogenesis.LlmResult.write(
      socket.assigns.build_id,
      AutogenesisWeb.BuildChannel.Writes.socket_surface(socket),
      target,
      result,
      append
    )

    {:noreply, socket}
  end

  # State updated by ANY server-side source — dispatch_action from another
  # client, the sweeper firing a notification rule, an LLM background task,
  # etc. All routes converge here.
  @impl true
  def handle_info({:state_updated, new_state}, socket) do
    # LEGACY 2-tuple broadcasts (workers, sweepers, topic updates) touch the
    # BASE/internal state. Only a socket currently viewing the internal surface
    # cares; one parked on a forked surface ignores it (its surface is a
    # separate row).
    if AutogenesisWeb.BuildChannel.Writes.socket_surface(socket) == "internal" do
      push(socket, "state_updated", %{
        surface: "internal",
        state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket)
      })
    end

    {:noreply, socket}
  end

  # PER-SURFACE broadcast (Phase 2): a state change on a specific surface. Only
  # push to a socket currently viewing THAT surface — an internal viewer never
  # receives an external viewer's write, and vice versa. The `surface` tag lets
  # the client apply it to the right surface.
  def handle_info({:app_state_changed, surface, new_state}, socket) do
    if AutogenesisWeb.BuildChannel.Writes.socket_surface(socket) == surface do
      push(socket, "state_updated", %{
        surface: surface,
        state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(new_state, socket)
      })
    end

    # Rows added/removed change which topics the collection-fetch bridge
    # must watch — recompute the subscription set from the fresh state (the
    # materialized collection rides in it, so this is map work, not a DB
    # read). No-op for builds without collection_fetch actions.
    socket =
      if surface == "internal" and (socket.assigns[:live_specs] || []) != [] do
        AutogenesisWeb.BuildChannel.Support.subscribe_resolved_topics(socket, new_state)
      else
        socket
      end

    socket =
      if surface == "internal" and (socket.assigns[:cf_specs] || []) != [] do
        AutogenesisWeb.BuildChannel.Support.subscribe_cf_topics(socket, socket.assigns.cf_specs, new_state)
      else
        socket
      end

    {:noreply, socket}
  end

  # A staged quick op / history pick / undo step landed — sync every owner
  # device's draft view live. No toast: these are rapid-fire interactions,
  # unlike evolves. Optional keys (state after an undo restored overrides,
  # undo/redo availability) ride along when the origin computed them.
  #
  # Edit-session screens only (UX-AUDIT-11 H1): the owner's other screens show
  # the live event, and a draft swapped into them is exactly the confusion
  # that fixed – the host seeing a change their guests do not.
  def handle_info({:draft_changed, %{build: build, ast: ast} = msg}, socket) do
    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) and
         AutogenesisWeb.BuildChannel.Hosting.in_session?(socket) do
      payload =
        %{ast: ast}
        |> AutogenesisWeb.BuildChannel.Support.maybe_take(msg, :state)
        |> AutogenesisWeb.BuildChannel.Support.maybe_take(msg, :has_changes)
        |> AutogenesisWeb.BuildChannel.Support.maybe_take(msg, :can_undo)
        |> AutogenesisWeb.BuildChannel.Support.maybe_take(msg, :can_redo)
        |> AutogenesisWeb.BuildChannel.Support.maybe_take(msg, :fact_lines)

      push(socket, "draft_updated", payload)
    end

    {:noreply, socket}
  end

  # THE PHOTO'S POINT was found (`CoverFocus`, Sep 27 2026): every open page
  # redraws its crops around it.
  def handle_info({:cover_focus_changed, _build_id}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    push(socket, "build_updated", %{build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket), ast: nil})
    {:noreply, socket}
  end

  # New artwork the host asked for landed in their draft (`MotifRunner`,
  # UX-AUDIT-11): an edit-session screen shows it at once; everyone else keeps
  # the live event.
  def handle_info({:draft_look_changed, _build_id}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    owner? = AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build)

    if owner? and AutogenesisWeb.BuildChannel.Hosting.in_session?(socket) do
      push(socket, "build_updated", %{build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket), ast: nil})
      push(socket, "draft_updated", %{has_changes: true, can_undo: true, can_redo: false})
    end

    # The drawing is in the strip either way (owner, Sep 25 2026): an open
    # artwork sheet shows it, and "On its way" ends.
    if owner?, do: push(socket, "motif_strip", %{status: "saved"})

    {:noreply, socket}
  end

  # New artwork the host asked for did not come (`MotifRunner`): their open
  # event says so, so "On its way" does not wait for ever.
  def handle_info({:motif_failed, _build_id}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      push(socket, "motif_strip", %{status: "failed", message: "Couldn't make new artwork – try again."})
    end

    {:noreply, socket}
  end

  # A DRAFT evolve landed: the staged AST reaches ONLY the owner's sockets —
  # viewers keep the published app until an explicit publish.
  # Outside the edit session the owner keeps the live event (UX-AUDIT-11 H1):
  # an AI change that landed in the draft is said, not shown – the desk's row
  # names it and Look opens edit mode on it.
  def handle_info({:draft_evolved, result}, socket) do
    owner? = AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], result.build)

    if owner? and not AutogenesisWeb.BuildChannel.Hosting.in_session?(socket) and Map.get(result, :quiet) != true do
      push(socket, "toast", %{message: "Ready in your edits – guests see it once you save.", variant: "success"})
    end

    if owner? and AutogenesisWeb.BuildChannel.Hosting.in_session?(socket) do
      # The evolve renumbered the page's words (`Draft.overlay_state/2`), so
      # the state rides along – the app's copy is the live event's, and its
      # `_c26` is somebody else's heading now.
      payload = %{
        ast: result.ast,
        # An AI add's reply is WHERE IT WENT (WALK-LOG journey 7), not the
        # model's own sentence about it.
        changes: placed_changes(result, "save when you're done."),
        # A staged evolve is a fresh mutation: undo-yes / redo-no.
        can_undo: true,
        can_redo: false,
        # AI-DOOR-PLAN: which phase an AI add landed in ({phase, count} or
        # nil), so the app can say so and show that tab.
        placed: Map.get(result, :placed)
      }

      payload =
        case AutogenesisWeb.BuildChannel.Writes.read_app_state(result.build.id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)) do
          m when is_map(m) and map_size(m) > 0 ->
            base = AutogenesisWeb.BuildChannel.Support.stringify_keys(m)
            Map.put(payload, :state, AutogenesisWeb.BuildChannel.Support.draft_view_state(base, Autogenesis.Builds.Draft.get(result.build.id)))

          _ ->
            payload
        end

      push(socket, "draft_updated", payload)

      # `quiet`: an idea that landed in the draft is already said by the desk's
      # row ("… is waiting in your edits · Look") – its own pop-up went too
      # (WALK-LOG journey 7), and a line here would say it again. A placed add
      # says it in the what-changed bubble above, so no second line either.
      unless Map.get(result, :quiet) == true or is_binary(placed_words(Map.get(result, :placed), "")) do
        push(socket, "toast", %{message: "Draft updated – save when you're done.", variant: "success"})
      end
    end

    {:noreply, socket}
  end

  # TIME-SHAPE-PLAN §1: a fact change the owner typed into the edit box —
  # staged in their draft (`kind: "staged"`, with the Publish lines), or, with
  # no draft open, the confirm card to tap (`"proposal"`), or the reason it
  # can't be (`"clone"` / `"refused"` / `"same"`). Owner sockets only, like
  # every draft push: it is the owner's session. See Autogenesis.EditFacts.
  # AI-DOOR audit (Sep 29 2026): one ask's reply, to the host who asked –
  # each of their open apps (another host's box asked nothing).
  def handle_info({:ask_reply, actor_id, payload}, socket) do
    if actor_id != nil and socket.assigns[:user_id] == actor_id, do: push(socket, "ask_reply", payload)
    {:noreply, socket}
  end

  # A whole-page rewrite started or ended (owner, Sep 29 2026): every host's
  # app greys, then un-greys, its hand edits to the page.
  def handle_info({:draft_rewriting, _build_id, on}, socket) do
    if socket.assigns[:user_id] &&
         AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], Sandbox.get_build!(socket.assigns.build_id)),
       do: push(socket, "draft_rewriting", %{"on" => on == true})

    {:noreply, socket}
  end

  def handle_info({:edit_facts, build, payload}, socket) do
    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      push(socket, "edit_facts", payload)
    end

    {:noreply, socket}
  end

  # ONE-PASS: the pending set changed (claimed, landed or failed). Owner-only
  # for the same reason `list_pending_adds` is — the whole message is dropped
  # for anyone else rather than pushed empty, so a guest's client never has to
  # know this surface exists.
  def handle_info({:pending_adds, _build_id, records}, socket) do
    if socket.assigns[:user_id] &&
         AutogenesisWeb.BuildChannel.Writes.editor?(
           socket.assigns[:user_id],
           Sandbox.get_build!(socket.assigns.build_id)
         ) do
      push(socket, "pending_adds", %{"pending" => records})
    end

    {:noreply, socket}
  end

  # An accepted addition is on the page: the owner's screen shows "Added … ·
  # Undo" and marks the block. Owner-only, like the pending list it follows.
  def handle_info({:addition_landed, _build_id, landing}, socket) do
    if socket.assigns[:user_id] &&
         AutogenesisWeb.BuildChannel.Writes.editor?(
           socket.assigns[:user_id],
           Sandbox.get_build!(socket.assigns.build_id)
         ) do
      push(socket, "addition_landed", landing)
    end

    {:noreply, socket}
  end

  def handle_info({:build_evolved, result}, socket) do
    # Per-socket audience egress: the owner gets the full evolved document,
    # everyone else their resolved surface (and a scrubbed raw_code).
    owner? = AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], result.build)
    tier = socket.assigns[:viewer_tier] || "internal"

    ast =
      if owner?,
        do: result.ast,
        else: AutogenesisWeb.BuildChannel.Writes.viewer_doc(result.ast, result.build, tier, socket)

    # A published evolve may have reshaped the external surface — recompute
    # this external socket's read-narrowing set so new bindings flow.
    socket =
      if tier == "external",
        do: assign(socket, :external_read_keys, Autogenesis.Audiences.referenced_state_keys(ast)),
        else: socket

    # A newly-added StickerWall or QABox (any surface), or a changed identity
    # on one, must reach the egress cut too.
    socket = assign(socket, :sticker_keys, AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(result.ast))
    socket = assign(socket, :qa_keys, qa_collections(result.ast))
    socket = assign(socket, :guest_names, Autogenesis.GuestNames.egress(result.ast))

    # An evolve may have added or changed read scopes — including seals and
    # their derived-key cascade. Refresh the cached config so a newly-declared
    # scope bites on the very next push, not at reconnect (access control
    # follows the export-grant rule: immediate, never staged).
    socket = assign(socket, :scope_config, AutogenesisWeb.BuildChannel.Writes.scopes_for(result.build, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)))

    # STATE RIDES THE SWAP (Phase 6r3): the ship pipeline already mounted the
    # evolved surface (smoke_refine → load_state ran its on_mount, fetches and
    # all) — result.state IS that surface's fresh state. Ship it with the AST
    # to every socket currently ON that surface, through the same egress chain
    # as any state push, so the client swaps tree+state atomically instead of
    # rendering the new tree against stale keys ("No positions yet") until a
    # backstop re-pull. Sockets parked on other surfaces get the AST only —
    # their rows didn't change.
    evolved_surface = Map.get(result, :surface) || "internal"

    base_payload = %{
      build: AutogenesisWeb.BuildChannel.Writes.detail_for_socket(result.build, socket),
      ast: ast,
      # Plain-language what-changed for the client's change bubbles (may be nil).
      # The owner's AI add says where it went instead (WALK-LOG journey 7).
      changes: if(owner?, do: placed_changes(result, "it's live."), else: Map.get(result, :changes))
    }

    payload =
      if AutogenesisWeb.BuildChannel.Writes.socket_surface(socket) == evolved_surface and is_map(Map.get(result, :state)) do
        base_payload
        |> Map.put(:surface, evolved_surface)
        |> Map.put(:state, AutogenesisWeb.BuildChannel.Writes.project_for_socket(result.state, socket))
        |> Map.put(:initial_local, Map.get(result, :initial_local) || %{})
      else
        base_payload
      end

    push(socket, "build_updated", payload)

    push(socket, "version_added", %{
      versions:
        Enum.map(result.versions, fn v ->
          %{id: v.id, version_number: v.version_number, prompt: v.prompt, inserted_at: v.inserted_at, changes: Map.get(v, :changes)}
        end),
      latest_index: result.latest_index
    })

    # AI-DOOR-PLAN: the owner is told where an AI add landed; everyone else
    # keeps the generic line. WALK-LOG journey 7: a Save that went through
    # the background publish (any draft with an AI edit in it) ended on "App
    # evolved successfully!" – the wrong word, and no Play it through, which
    # the quick Save offers. The owner's Save now reads the same either way.
    toast =
      cond do
        owner? and Map.get(result, :saved) == true ->
          %{message: "Saved – your changes are live.", variant: "success", open: "play_run", open_label: "Preview"}

        # Said in the what-changed bubble ("Added at the end of Afterwards –
        # it's live."); a toast would be the same line twice.
        owner? and is_binary(placed_words(Map.get(result, :placed), "it's live.")) ->
          nil

        true ->
          %{message: "The event was updated.", variant: "success"}
      end

    if toast, do: push(socket, "toast", toast)

    # The RSVP's own read (its questions and their tallies) is built from the
    # page, so a saved page re-reads it: a removed question stayed in "What
    # you asked" until a reload (WALK-LOG Journey 38, Part 1 #6).
    send(self(), {:rsvp_changed, result.build.id})

    {:noreply, socket}
  end

  def handle_info({:title_changed, build}, socket) do
    push(socket, "title_changed", %{build: AutogenesisWeb.BuildChannel.Writes.detail_for_socket(build, socket)})
    {:noreply, socket}
  end

  # A version restore (history pick) swapped the live AST — per-socket egress,
  # same audience rules as :build_evolved, without the evolve toast.
  def handle_info({:ast_swapped, %{build: build, ast: full_ast} = msg}, socket) do
    owner? = AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build)
    tier = socket.assigns[:viewer_tier] || "internal"

    # Keep the attributed collections current when the live AST is swapped
    # (a publish, a version restore).
    socket = assign(socket, :sticker_keys, AutogenesisWeb.BuildChannel.Writes.stickerwall_collections(full_ast))
    socket = assign(socket, :qa_keys, qa_collections(full_ast))
    socket = assign(socket, :guest_names, Autogenesis.GuestNames.egress(full_ast))

    push(socket, "build_updated", %{
      build: AutogenesisWeb.BuildChannel.Writes.detail_for_socket(build, socket),
      ast: if(owner?, do: full_ast, else: AutogenesisWeb.BuildChannel.Writes.viewer_doc(full_ast, build, tier, socket))
    })

    push(socket, "version_added", %{
      versions: Map.get(msg, :versions, []),
      latest_index: Map.get(msg, :latest_index, 0)
    })

    {:noreply, socket}
  end

  # A TopicServer this channel subscribed to (see subscribe_live_topics/1)
  # broadcast fresh data. Write it into the build's app_state under every
  # target key that fetches this {topic, params}, recompute derived keys,
  # and fan out the new state to all clients on this build.
  #
  # The equality check makes concurrent channels idempotent: with N viewers,
  # the first to process the update persists + broadcasts; the rest see the
  # value already applied and do nothing.
  def handle_info({:topic_update, topic, params, value, _prev_value}, socket) do
    targets = Map.get(socket.assigns[:live_topic_targets] || %{}, {topic, params}, [])

    # LIVE-DATA-PLAN §2: resolved reads are re-run through the resolver rather
    # than written raw — the server is warm, so it is instant, and it is what
    # gives an event-anchored weather read its day's projection. A value the
    # executor would refuse to write (loading, failed, locked) is refused here.
    resolved_writes =
      for {target, fetch_params} <-
            Map.get(socket.assigns[:live_resolved] || %{}, {topic, params}, []),
          {:ok, v} <- [AutogenesisWeb.BuildChannel.Support.safe_resolve(topic, fetch_params)],
          not ActionExecutor.degraded_fetch?(v),
          do: {target, v}

    if targets != [] or resolved_writes != [] do
      build_id = socket.assigns.build_id
      build = Sandbox.get_build!(build_id)
      # SERVER AUTOMATION runs from the BASE (internal) tree only — a topic
      # refresh recomputes the shared derived keys the internal surface
      # declares, never a fork's (forks share the single runtime app_state).
      ast = Autogenesis.Audiences.base(AutogenesisWeb.BuildChannel.Support.decode_ast(build))

      result =
        Autogenesis.Builds.StateServer.update_on(build_id, "internal", fn stored ->
          base =
            if map_size(stored) > 0,
              do: stored,
              else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

          {new_state, changed?} =
            Enum.reduce(targets, {base, false}, fn target, {st, ch} ->
              if Map.get(st, target) == value do
                {st, ch}
              else
                {Map.put(st, target, value), true}
              end
            end)

          {new_state, changed?} =
            Enum.reduce(resolved_writes, {new_state, changed?}, fn {target, v}, {st, ch} ->
              current = Map.get(st, target)

              if current == v or AutogenesisWeb.BuildChannel.Support.unit_clash?(current, v) do
                {st, ch}
              else
                {Map.put(st, target, v), true}
              end
            end)

          if changed? do
            # CALLER-LOCAL DATES: recompute_derived reads the tz offset from a
            # transient $context so date-window/streak derivations anchor on
            # THIS writer's day (matches the dispatch path); stripped before
            # the state is stored or broadcast.
            ns =
              new_state
              |> Map.put("$context", %{
                "caller_tz_offset" =>
                  AutogenesisWeb.BuildChannel.Access.tz_offset_from_context(socket.assigns[:user_context] || %{})
              })
              |> ActionExecutor.recompute_derived(ast)
              |> Map.delete("$context")

            {ns, {ns, true}}
          else
            {base, {base, false}}
          end
        end)

      case result do
        {:ok, {new_state, true}} ->
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, "internal", new_state})

        _ ->
          :noop
      end
    end

    # COLLECTION-FETCH half of the bridge: this topic key belongs to one or
    # more rows of a collection_fetch action. Re-run the action — the topic
    # is warm now, so the fetch is instant — and the result writes onto the
    # row(s). Idempotent across N viewer channels: the executor returns the
    # state unchanged when every row already carries these values, and an
    # unchanged run broadcasts nothing.
    cf_actions = Map.get(socket.assigns[:cf_topic_actions] || %{}, {topic, params}, [])

    if cf_actions != [] do
      AutogenesisWeb.BuildChannel.Support.rerun_collection_fetch(socket, cf_actions)
    end

    {:noreply, socket}
  end

  @doc false
  def __resolved_live_specs__(ast), do: AutogenesisWeb.BuildChannel.Support.resolved_live_specs(ast)
  @doc false
  def __unit_clash__(a, b), do: AutogenesisWeb.BuildChannel.Support.unit_clash?(a, b)

  # ---- (4) New handle_info for visibility changes ----
  #
  # GOING INVITE-ONLY SHUTS THE DOOR ON OPEN PAGES TOO (Sep 17 2026). The tier
  # is fixed per socket, so a page opened through the link kept posting,
  # voting and reading the list on an event that no longer admitted it. Each
  # socket re-asks the join's question (Access.still_admitted?/2) and one the
  # event no longer admits is told the invite-only line and closed; opening
  # it again meets the join itself — ask to join, for an account. People who
  # came by the link are closed too until the host keeps them, which is the
  # sheet the switch opens. (`set_slug` rides this message without changing
  # the rung; the check is then a no-op.)
  def handle_info({:visibility_changed, build}, socket) do
    if AutogenesisWeb.BuildChannel.Access.still_admitted?(build, socket) do
      push(socket, "build_updated", %{
        build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket),
        ast: nil
      })

      {:noreply, socket}
    else
      Autogenesis.Funnel.track("access_closed", %{
        user_id: socket.assigns[:user_id],
        build_id: build.id,
        props: %{
          "subject" => if(is_integer(socket.assigns[:user_id]), do: "account", else: "guest"),
          "tier" => to_string(socket.assigns[:viewer_tier]),
          "via_link" => Sandbox.member_source(build.id, socket.assigns[:user_id]) == "link"
        }
      })

      AutogenesisWeb.BuildChannel.Members.close(socket)
    end
  end

  # Lifecycle changed while sockets are live (a DatePoll lock-in, or an owner
  # lifecycle edit): push the fresh platform shape so countdowns/rail state
  # repaint without a rejoin. Same payload contract as visibility_changed.
  def handle_info({:lifecycle_changed, build}, socket) do
    push(socket, "build_updated", %{
      build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket),
      ast: nil
    })

    {:noreply, socket}
  end

  # HOST-PLAN §1b: every RSVP write repaints every open client. The payload
  # is per-viewer (`mine`), so each socket projects its own.
  def handle_info({:rsvp_changed, build_id}, socket) do
    build = Sandbox.get_build!(build_id)
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id]
    # The detail rides too: an answer (or an approval) may have just opened
    # the guest-privacy gate for THIS viewer — the address lives on it.
    push(socket, "rsvp_changed", %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, identity), "build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket)})
    # …and the guest-list gate: date-poll voter names ride it, cut from the
    # cached viewer, so an answer that admits them re-pushes state with names.
    socket = AutogenesisWeb.BuildChannel.Writes.refresh_list_gate(socket, build)
    {:noreply, socket}
  end

  # CHECK-IN: somebody arrived (or was taken back). Only two kinds of socket
  # care, and neither needs a payload built for everybody: the guest themself
  # (their code becomes "You're checked in") and the hosts, whose door screens
  # re-read the list. Everyone else hears nothing.
  def handle_info({:check_in_changed, build_id, member_key}, socket) do
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id]
    user_id = socket.assigns[:user_id]

    build = Sandbox.get_build!(build_id)
    host? = is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)
    rsvp = fn -> push(socket, "rsvp_changed", %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, identity), "build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket)}) end

    cond do
      # Hosts: the door re-reads, and their RSVP list's marks move.
      host? ->
        push(socket, "check_in_changed", %{})
        rsvp.()

      # The guest themself, and – when the host shows who is here – everyone.
      Map.get(build, :check_in_public) == true or
          (is_binary(member_key) and identity != nil and to_string(identity) == member_key) ->
        rsvp.()

      true ->
        :ok
    end

    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  # HOST-PLAN §2: event details edited (or a co-host set) — the hub card, the
  # Rsvp component's cap/deadline and the calendar link all re-read the
  # build; the RSVP payload re-projects (capacity/closed live on it too).
  # PHOTO APPROVAL — the gate moved, or one picture was let through. Rebuild
  # this socket's cached scope config BEFORE re-projecting, because that cache
  # holds the approved set; then push state so the wall changes under a guest
  # without them reconnecting.
  # FACTS-HANDOFF §1: a photograph landed in (or left) the platform's own home.
  # The rows are deliberately NOT page state, so there is nothing in the state
  # push that would carry them — this hands each socket its own gated list
  # instead, which is also what keeps a pending photo visible to the person who
  # added it and to nobody else.
  def handle_info({:memories_changed, build_id}, socket) do
    build = Sandbox.get_build!(build_id)
    push(socket, "memories_changed", %{"memories" => AutogenesisWeb.BuildChannel.Access.memories_payload(build, socket)})
    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  def handle_info({:media_gate_changed, build}, socket) do
    socket = assign(socket, :scope_config, AutogenesisWeb.BuildChannel.Writes.scopes_for(build, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)))
    surface = AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)

    push(socket, "state_updated", %{
      surface: surface,
      state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(AutogenesisWeb.BuildChannel.Writes.current_app_state(build, surface), socket)
    })

    {:noreply, socket}
  end

  # UX-AUDIT M7: a queued guest list, going out – to hosts only (the counts
  # are about who the host is inviting, which is nobody else's business).
  def handle_info({:invite_import_progress, progress}, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build),
      do: push(socket, "invite_import", progress)

    {:noreply, socket}
  end

  def handle_info({:details_changed, build}, socket) do
    identity = socket.assigns[:user_id] || socket.assigns[:guest_id]

    push(socket, "build_updated", %{
      build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket),
      ast: nil
    })

    push(socket, "rsvp_changed", %{"rsvp" => AutogenesisWeb.BuildChannel.Components.rsvp_payload(build, identity)})
    # FACTS-HANDOFF §1: "Let people add photos" is a detail, so the drop appears
    # and disappears on this message. Without it the switch would read as doing
    # nothing until the next join.
    push(socket, "memories_changed", %{"memories" => AutogenesisWeb.BuildChannel.Access.memories_payload(build, socket)})
    # The guest-list gate is a detail too: a host closing it takes date-poll
    # voter names off every guest's device here, and opening it gives them back.
    socket = AutogenesisWeb.BuildChannel.Writes.refresh_list_gate(socket, build)
    {:noreply, socket}
  end


  # A collaborator row was inserted (the Sandbox join path): the owner and
  # existing collaborators see the count update without a refresh.
  
  def handle_info({:collaborator_added, _user_id}, socket) do
    # We don't have the build in this message — re-fetch and push.
    build = Sandbox.get_build!(socket.assigns.build_id)
  
    push(socket, "build_updated", %{
      build: AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket),
      ast: nil
    })
  
    {:noreply, socket}
  end

  # Somebody was taken off this event (remove_member, with or without a ban).
  # Every socket on the build hears it; the one that IS that person is told
  # the calm line and closed, so a page left open is not a way back in.
  def handle_info({:access_ended, key}, socket) do
    if AutogenesisWeb.BuildChannel.Members.ended_for?(socket, key) do
      push(socket, "removed", AutogenesisWeb.BuildChannel.Members.removed_payload())
      {:stop, :normal, socket}
    else
      {:noreply, socket}
    end
  end

  # UX-AUDIT-5 M5: an offer to hand the event on was made, withdrawn, answered
  # or lapsed. Only the two people it is about are shown it (the owner and the
  # co-host it went to); every other socket hears nothing.
  def handle_info({:host_offer_changed, build_id}, socket) do
    user_id = socket.assigns[:user_id]

    if is_integer(user_id) do
      build = Sandbox.get_build!(build_id)

      if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build),
        do: push(socket, "host_offer_changed", %{"host_offer" => Autogenesis.HostOffers.for_viewer(build, user_id)})
    end

    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  # The event changed hands. The socket's role, tier and owner context were
  # fixed at join, so the two people whose role changed are told to reopen
  # (the app rejoins on "host_changed"); an old owner who chose to leave gets
  # the "removed" line and the page closes. Everyone else repaints on the
  # `details_changed` that rides with this.
  def handle_info({:host_changed, old_id, new_id, then}, socket) do
    user_id = socket.assigns[:user_id]

    cond do
      is_integer(user_id) and user_id == new_id ->
        push(socket, "host_changed", %{"role" => "owner"})
        {:noreply, socket}

      is_integer(user_id) and user_id == old_id and then == "leave" ->
        push(socket, "removed", %{"message" => "You handed this event on and left it."})
        {:stop, :normal, socket}

      is_integer(user_id) and user_id == old_id ->
        push(socket, "host_changed", %{"role" => "cohost"})
        {:noreply, socket}

      true ->
        {:noreply, socket}
    end
  end

  # UX-AUDIT-6 M2: something was reported, or a host or Mimi decided – hosts'
  # desks re-read how much is waiting (the review button and the row).
  def handle_info({:review_queue_changed, build_id}, socket) do
    build = Sandbox.get_build!(build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build),
      do: push(socket, "review_changed", %{"count" => Autogenesis.ReviewQueue.count(build_id)})

    {:noreply, socket}
  rescue
    _ -> {:noreply, socket}
  end

  def handle_info(_unhandled, socket), do: {:noreply, socket}

  # "Added to Memories – save when you're done." Which page an AI add went
  # to (COMPONENT-CONTRACT-PLAN §2): each page is its own screen, so the line
  # names the page the new blocks are on, in the tab's own word.
  defp placed_words(%{"phase" => phase, "count" => n}, tail) when is_integer(n) and n > 0 do
    case Autogenesis.EventPages.label(phase) do
      nil -> nil
      label -> "Added to #{label} – #{tail}"
    end
  end

  defp placed_words(_, _), do: nil

  # The what-changed bubble for an evolve: the placement line when an AI add
  # landed in a tab (WALK-LOG journey 7 – the bubble showed the model's own
  # sentence and the placement toast was never seen), the model's changes
  # otherwise.
  defp placed_changes(result, tail) do
    case placed_words(Map.get(result, :placed), tail) do
      line when is_binary(line) -> %{"added" => [line], "changed" => [], "removed" => []}
      nil -> Map.get(result, :changes)
    end
  end

  # UX-AUDIT-12 M4: which kind of Running row a pause or a call-off touched.
  defp running_row_kind("arc"), do: "countdown"
  defp running_row_kind("alert:" <> _), do: "alert"
  defp running_row_kind("send:" <> _), do: "message"
  defp running_row_kind("auto:" <> _), do: "automation"
  defp running_row_kind("watch:" <> _), do: "job"
  defp running_row_kind(_), do: "other"

  defp host_role(build, user_id), do: if(build.owner_id == user_id, do: "owner", else: "cohost")
  defp preview_watch(input, params, socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      opts = if is_integer(params["rule_id"]), do: [rule_id: params["rule_id"]], else: []
      # The host's own words beside Mimi's reading of them (WALK-LOG journey 4).
      opts = if is_binary(params["said"]), do: Keyword.put(opts, :said, params["said"]), else: opts
      # AUTOMATIONS: "Change it" on one of the host's page automations – the
      # new reading replaces it once saved (`auto:<kind>:<id>`).
      opts = if is_binary(params["replaces"]), do: Keyword.put(opts, :replaces, params["replaces"]), else: opts

      case Autogenesis.Watch.preview(build, user_id, input, opts) do
        {:ok, reply} -> {:reply, {:ok, reply}, socket}
        {:error, msg} when is_binary(msg) -> {:reply, {:error, %{"message" => msg}}, socket}
        _ -> {:reply, {:error, %{"message" => "Mimi couldn't read that just now."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

end
