defmodule AutogenesisWeb.BuildChannel.Access do
  @moduledoc """
  Who may join and what a socket carries: the join tier table, context assembly and the spam guard.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  require Logger
  alias Autogenesis.Sandbox
  alias Autogenesis.Accounts

  # The member display facets shipped in the $members directory (never a
  # mediated facet — payments/contact are unreachable as values by construction).
  @member_display_facets ~w(name avatar pronouns timezone locale)

  # ====================================================================
  # SPAM GUARD — rate limits for user-generated writes on PUBLIC builds.
  # ====================================================================
  # Policy: every member who is not a HOST is limited — link/public (strangers)
  # and private (a compromised participant shouldn't hammer writes; M3).
  # The owner and co-hosts are exempt (co-hosts since Sep 16 2026). Limits are per user (or guest token) per build,
  # deliberately generous — they exist to stop scripts and grief, not to
  # interrupt real people, so a trusted circle never notices. Each surface
  # carries a burst cap and, where content accumulates, a daily cap.
  @spam_limits %{
    # Any dispatched action (inserts, votes, reactions). Generous — games
    # and reaction bars tap fast.
    dispatch: [{60, 60}, {2_000, 86_400}],
    # Open collaborative input writes (update_input).
    input: [{60, 60}],
    # Place autocomplete lookups (PlaceInput). Read-only and debounced client
    # side, so the ceiling is generous — it exists to stop a scripted crawl of
    # the geocoder on our key, not to pace a person typing a cafe name.
    place_search: [{40, 60}, {600, 86_400}],
    # Guestbook signs — content on someone's public face.
    guestbook: [{3, 60}, {20, 86_400}],
    # Review submits (Reviews component) — public content, tighter than a
    # guestbook: nobody writes ten sincere reviews of one business in a day.
    review: [{2, 60}, {10, 86_400}],
    # Waitlist joins (Waitlist component) — unique_by already blocks true
    # duplicates; this stops join/leave churn scripts.
    waitlist: [{3, 60}, {10, 86_400}],
    # Q&A questions (QABox component) — public-page submissions, pending
    # until the owner answers; guestbook-tier limits.
    qa: [{3, 60}, {15, 86_400}],
    # Community chat messages.
    message: [{10, 60}, {300, 86_400}],
    # Corrections to one's own chat messages (EDIT, Sep 2026).
    message_edit: [{20, 60}, {300, 86_400}],
    # Moderation reports (report spam is also spam).
    report: [{10, 3_600}],
    # Assistant questions — each one is an LLM call someone pays for.
    assistant: [{10, 60}, {100, 86_400}],
    # Presigned upload URLs. Each one is a write credential against a shared
    # bucket, so the ceiling is the point: request_upload_url had no gate and
    # no limit, which made any joined socket (a guest on a public build
    # included) an unbounded credential mint. Comfortably above a real photo
    # picker's burst — you cannot pick 20 files a minute by hand.
    upload: [{20, 60}, {200, 86_400}],
    # A HOST'S upload ceiling (the owner's and each co-host's). Every other kind
    # exempts the hosts, and
    # uploads did too — which left the one account that can mint links on
    # every event it creates with no per-event bound at all. Higher, never
    # none: a host loading an album after the night is the heaviest real use.
    upload_host: [{60, 60}, {1_000, 86_400}],
    # Photos into the platform's own leave-behind home. DELIBERATELY THE MOST
    # GENEROUS CEILING HERE, because the behaviour it has to allow is somebody
    # emptying a camera roll from last night — the one moment this feature
    # exists for. The bytes are capped one layer down — the presign signs the
    # declared size into the link (`Uploads.presign/5`) and rate-limits it
    # (`upload`, plus a per-account daily byte quota) — so this guards the row
    # count, not the storage.
    memory: [{60, 60}, {400, 86_400}]
  }

  # The kinds that are a model call. A co-host is exempt from every other limit.
  @paid_kinds [:assistant]

  # FACTS-HANDOFF §1. The one refusal in the drop that is a PRODUCT decision
  # rather than a failure, so it reads as an invitation: the photograph is
  # worth an account because the account is what makes it findable again.
  @memory_sign_in "Sign in to add photos – they stay yours, and they follow you into your own memories."

  # ====================================================================
  # JOIN AUTHORIZATION — the tier table (events pivot, PIVOT-PLAN Phase 1)
  #
  #   | visibility | owner    | member   | authed     | guest      |
  #   |------------|----------|----------|------------|------------|
  #   | private    | internal | internal | denied     | denied     |
  #   | link       | internal | internal | external¹  | external¹  |
  #   | public     | internal | internal | external   | external   |
  #
  #   ¹ only when the caller PRESENTS the share token ("guest-by-possession"):
  #     the unguessable /e/<token> URL IS the invite. Constant-time compare
  #     against build.share_token (Visibility.token_matches?). No token →
  #     denied, same as private — a denied authed caller still gets the
  #     ask-to-join CTA (denial_payload → request_join).
  #
  # "private" (LOCKED) stays allowlist-only: owner, collaborators, claimed
  # participants, invite codes. Owners who want to know exactly who's in use
  # that rung; owners dropping a link in the group chat use "link".
  #
  # Returns {:ok, build, relationship} — :owner | :member | :authed | :guest.
  # ====================================================================

  # NOT ALLOWED BACK (Autogenesis.EventBans) is checked BEFORE the table, on
  # every rung and for every door that ends here — the link, the public page,
  # the slug and an invite code all arrive as this join. `{:error, :removed}`
  # is answered with the calm line, never the ask-to-join CTA. The owner is
  # never banned (Members refuses), so the owner row is not re-checked.
  def authorize_join(build_id, user_id, _guest_id, invite_code, share_token)
       when is_integer(user_id) do
    with :ok <- allowed_account(build_id, user_id) do
      case AutogenesisWeb.BuildChannel.Support.fetch_authorized(build_id, user_id, share_token) do
        # SIGNED IN WITH AN INVITATION (PRODUCT-FLOW "Invite links that don't
        # quite work"). The join redeems the code right after this and makes
        # them a member – but only once they are in, and a private event
        # refused them before it could. The code opens any rung for a guest
        # (the clause below), so it does for an account too; a code whose
        # invitation names a banned address still opens nothing.
        {:error, :denied} = denied ->
          with build when not is_nil(build) <- Sandbox.get_build(build_id),
               false <- invite_banned?(build_id, invite_code),
               true <- valid_invite?(build, invite_code) do
            {:ok, build, :authed}
          else
            true ->
              track_ban_refused(build_id, user_id, "account")
              {:error, :removed}

            _ ->
              denied
          end

        other ->
          other
      end
    end
  end

  def authorize_join(build_id, nil, guest_id, invite_code, share_token)
       when is_binary(guest_id) do
    build = Sandbox.get_build!(build_id)

    cond do
      # WALKS-37-40-PLAN §5: a device that named itself with the address the
      # event is a surprise for.
      Autogenesis.Surprise.kept_off?(build_id, guest_id) ->
        track_surprise_refused(build_id, "join")
        {:error, :surprise}

      # This device, or the address on the invitation its code belongs to.
      Autogenesis.EventBans.banned?(build_id, guest_id) or invite_banned?(build_id, invite_code) ->
        track_ban_refused(build_id, nil, "guest")
        {:error, :removed}

      # ANYONE WITH THE LINK: on a "link" build an account-less guest
      # presenting the share token – which every address hands over – enters
      # at the external tier, no account, nothing installed. This is the
      # ten-second guest join: tap the group-chat link, see the page, RSVP.
      #
      # PUBLIC-MEMORIES-PLAN: once the event has happened, only a guest who
      # took part (a participant row for this device) is still let onto the
      # page by the link; anyone else gets the memory door.
      Autogenesis.Visibility.token_admits?(build.visibility) and
          Autogenesis.Visibility.token_matches?(build, share_token) ->
        if Autogenesis.PublicMemories.door_closed?(build) and
             not Autogenesis.Participants.exists?(build.id, guest_id),
           do: Autogenesis.PublicMemories.closed_door(build, nil),
           else: {:ok, build, :guest}

      # TEAMS-PLAN §1 – ANYONE AT LINCOLN.EDU: a guest this device already
      # proved an address at the domain for comes back in by the event's
      # address like a link guest, while the door still admits that address.
      build.visibility == "domain" and
        Autogenesis.Visibility.token_matches?(build, share_token) and
          Autogenesis.Participants.door_admits?(build, guest_id) ->
        {:ok, build, :guest}

      # A MEMBER COMES BACK IN (MANUAL-LIFECYCLE-AUDIT F96, Journey 71). The
      # host made the event invite-only and chose Keep all: the link guests
      # became approved members (`Sandbox.keep_link_participants/2`) – and on
      # the same device, opening the same address, were refused, because
      # this branch only asked about the link, a domain and a code. A guest
      # this device already is, on the list as a member (invited or kept –
      # `Participants.full?/2`), gets in on any rung. Bans and the surprise
      # are asked first, above.
      Autogenesis.Participants.full?(build.id, guest_id) ->
        {:ok, build, :guest}

      # An INVITATION's code opens any rung; the join claims it (→ member)
      # right after this. The rejoin code a link guest was mailed opens only
      # while the link does (Participants.code_admits?/2) – and the one the
      # domain door handed over, while that door admits its address.
      valid_invite?(build, invite_code) ->
        {:ok, build, :guest}

      true ->
        {:error, :denied}
    end
  rescue
    _ -> {:error, :not_found}
  end

  def authorize_join(_build_id, _user_id, _guest_id, _invite, _token),
    do: {:error, :denied}

  @doc "Recheck a launcher candidate without opening the event or loading its page."
  def listed_relationship(build, user_id) do
    with :ok <- allowed_account(build.id, user_id),
         rel when rel in [:owner, :member] <- AutogenesisWeb.BuildChannel.Support.listed_relationship(build, user_id),
         tier when is_binary(tier) <- Autogenesis.Visibility.viewer_tier(build.visibility, rel) do
      {:ok, rel}
    else
      _ -> :denied
    end
  end

  defp allowed_account(build_id, user_id) do
    cond do
      # WALKS-37-40-PLAN §5: the person it is a surprise for meets a closed
      # door – never the event, and never the ask-to-join one.
      Autogenesis.Surprise.kept_off?(build_id, user_id) ->
        track_surprise_refused(build_id, "join")
        {:error, :surprise}

      Autogenesis.EventBans.banned?(build_id, user_id) ->
        track_ban_refused(build_id, user_id, "account")
        {:error, :removed}

      true -> :ok
    end
  end

  # External-tier viewers hold the built-in "visitor" pseudo-role, everyone
  # else their one built-in role – what the renderer's visible_roles gate and
  # scope read_roles see. (Opening an ACTION to visitors is "open_to":
  # "everyone", read by Writes.authorize_tier.)
  def tier_roles("external", _identity, _build), do: ["visitor"]
  def tier_roles(_tier, identity, build), do: AutogenesisWeb.BuildChannel.Writes.role_ids(identity, build)

  def tier_role_name("external", _identity, _build), do: "visitor"
  def tier_role_name(_tier, identity, build), do: AutogenesisWeb.BuildChannel.Writes.role_name(identity, build)

  defp valid_invite?(build, code) when is_binary(code) and code != "" do
    case Autogenesis.Participants.get_by_claim_code(build.id, code |> String.trim() |> String.upcase()) do
      nil -> false
      p -> Autogenesis.Participants.code_admits?(build, p)
    end
  end

  defp valid_invite?(_build, _code), do: false

  @doc """
  WOULD THIS OPEN SOCKET STILL GET IN, on the build as it stands now? Asked by
  the `{:visibility_changed, build}` handler after the host goes invite-only:
  the tier is fixed per socket, so without this a page opened through the link
  kept working on an event that no longer admits it — posting, voting and
  reading the list. Hosts and members stay; a link participant stays only once
  the host keeps them; a guest stays only with an invitation of their own.
  """
  def still_admitted?(build, socket) do
    user_id = socket.assigns[:user_id]
    guest_id = socket.assigns[:guest_id]

    cond do
      Autogenesis.Visibility.token_admits?(build.visibility) -> true
      # TEAMS-PLAN §1: on the domain rung an account at the domain is in
      # whether or not it is on the list yet.
      is_integer(user_id) ->
        build.owner_id == user_id or Sandbox.admitted_member?(build, user_id) or
          Autogenesis.Visibility.door_admits_account?(build, user_id)

      is_binary(guest_id) ->
        Autogenesis.Participants.full?(build.id, guest_id) or Autogenesis.Participants.door_admits?(build, guest_id)

      true ->
        false
    end
  rescue
    _ -> true
  end

  @doc """
  TEAMS-PLAN §1: what a refused join adds so the app can draw the door –
  `%{door: %{"kind" => "domain", "domain" => "lincoln.edu"}}` when the event
  is open to a domain and the caller holds its address; nothing otherwise, so
  an id walked to says nothing about any event.
  """
  def door_of(build_id, share_token) do
    with {id, ""} <- Integer.parse(to_string(build_id)),
         %{visibility: "domain"} = build <- Sandbox.get_build(id),
         true <- Autogenesis.Visibility.token_matches?(build, share_token),
         domain when is_binary(domain) <- Autogenesis.DomainDoor.of(build) do
      %{door: %{"kind" => "domain", "domain" => domain}}
    else
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # An invite code whose invitation names a banned address (or a banned
  # device token) opens nothing.
  defp invite_banned?(build_id, code) when is_binary(code) and code != "" do
    case Autogenesis.Participants.get_by_claim_code(build_id, code |> String.trim() |> String.upcase()) do
      %{token: token, email: email} -> Autogenesis.EventBans.banned?(build_id, {:guest, token, email})
      _ -> false
    end
  end

  defp invite_banned?(_build_id, _code), do: false

  @doc false
  # WALKS-37-40-PLAN §5 telemetry: the surprise kept its person out – at the
  # join, naming themselves, or an invitation. Never who.
  def track_surprise_refused(build_id, door) do
    Autogenesis.Funnel.track("surprise_refused", %{build_id: build_id, props: %{"door" => door}})
  rescue
    _ -> :ok
  end

  # MODERATION-PLAN telemetry: a ban that actually kept somebody out at the
  # door. Never the guest's token.
  defp track_ban_refused(build_id, user_id, subject) do
    Autogenesis.Funnel.track("ban_refused", %{
      user_id: user_id,
      build_id: build_id,
      props: %{"door" => "join", "subject" => subject}
    })
  end

  # Attach a pending invite participant to this device's token (claim), migrating
  # any role assignment. Best-effort — a failure just leaves them a plain guest.
  #
  # A LINK IS A KEY TO AN UNOPENED INVITATION, NOT PROOF OF WHO YOU ARE (UX-AUDIT-3
  # H1, Sep 19 2026). The button in every guest email carries the code, and
  # forwarding an email – or pasting the link in a group chat – is the most
  # ordinary thing a guest does. So the link binds only an invitation nobody has
  # opened yet (`pending:`), and says so ("You're invited as Ana · Not Ana?").
  # Once a device holds the identity, the link opens the event as whoever is
  # holding it and returns `{:held, p}`: the app asks "I'm Ana / I'm someone
  # else", and "I'm Ana" mails a FRESH code to Ana's address – the one proof a
  # forwarded link cannot carry (`request_rejoin_code`). That fresh code's own
  # link is the one exception, and binds once (`Participants.reclaim_ready?/2`).
  #
  # Returns `{:bound, p}` | `{:held, p}` | `:ok` (nothing to say).
  def maybe_claim_invite(build_id, guest_id, code) do
    # Throttle claim attempts PER BUILD (not per guest token — an attacker rotates
    # fresh tokens per socket, so a per-guest key is evadable). Real usage is a
    # handful of invitees; this only bites an enumeration loop. Defense-in-depth
    # behind the widened 80-bit code — either alone makes guessing infeasible.
    if claim_attempt_allowed?(build_id) do
      normalized = code |> String.trim() |> String.upcase()

      case Autogenesis.Participants.get_by_claim_code(build_id, normalized) do
        # Their own invitation, on the device that holds it: nothing to ask –
        # unless the host has since asked them to CO-HOST, and then this
        # open is the one place they hear it (walk, Journey 34: a guest
        # already on the trip opened the co-host email and was told nothing).
        %{token: ^guest_id} = p ->
          if Autogenesis.Participants.cohost_intent?(build_id, p.email), do: {:bound, p}, else: :ok

        # Folded into an account already: it is that account's, and a link
        # can neither take it nor ask about it.
        %{absorbed_at: %DateTime{}} ->
          :ok

        %{token: "pending:" <> _} = p ->
          bind_invite(build_id, normalized, guest_id, p)

        # UX-AUDIT-4 M4: somebody the host put on the list by name and has
        # since sent their invitation. No device has ever held a `named:`
        # token, so this is their first arrival – exactly a pending row's
        # case, and the host's answer for them moves with the claim.
        %{token: "named:" <> _} = p ->
          bind_invite(build_id, normalized, guest_id, p)

        %{token: "guest:" <> _} = p ->
          if Autogenesis.Participants.reclaim_ready?(build_id, normalized) do
            bind_invite(build_id, normalized, guest_id, p)
          else
            Autogenesis.Funnel.track("invite_held", %{build_id: build_id})
            {:held, p}
          end

        _ ->
          :ok
      end
    else
      :ok
    end
  rescue
    _ -> :ok
  end

  defp bind_invite(build_id, code, guest_id, %{token: old_token} = p) do
    case Autogenesis.Participants.claim(build_id, code, guest_id) do
      {:ok, _} ->
        # The funnel's missing invite tail: a claim IS acceptance.
        # (Best-effort; Funnel swallows failures.)
        Autogenesis.Funnel.track("invite_accepted", %{build_id: build_id})
        reclaim_guest(build_id, old_token, guest_id)
        Autogenesis.Participants.clear_reclaim(build_id, code)
        {:bound, p}

      _ ->
        :ok
    end
  end

  @doc """
  What the app is told about the invitation this link carried, for the join
  reply: `%{"state" => "bound" | "held", "name" => …, "email_hint" => …}`, or
  nil when there is nothing to ask. The address is masked (`a•••@gmail.com`):
  whoever holds a forwarded link must not learn the invitee's address from it.
  """
  def invite_reply({state, %{} = p}) when state in [:bound, :held] do
    %{
      "state" => Atom.to_string(state),
      # An invitee the host named nothing is "Guest" on the list, which is no
      # name to ask about – the app falls back to the masked address.
      "name" => if(p.name == Autogenesis.Participants.invitee_fallback_name(), do: nil, else: p.name),
      "email_hint" => mask_email(p.email),
      # UX-AUDIT-3 M3: the owner asked them to co-host – the app offers the
      # sign-in that makes the host tools theirs.
      "cohost" => Autogenesis.Participants.cohost_intent?(p.build_id, p.email)
    }
  end

  def invite_reply(_), do: nil

  @doc false
  def mask_email(email) when is_binary(email) do
    case String.split(email, "@", parts: 2) do
      [local, domain] when local != "" -> String.first(local) <> "•••@" <> domain
      _ -> nil
    end
  end

  def mask_email(_), do: nil

  @doc """
  EVERYTHING THAT FOLLOWS A GUEST TO A NEW DEVICE, in one place. A claim
  repoints the participant's token; this carries what was keyed on the old one
  – their RSVP, and their orders and records on the page – and tells the hosts when it is a first
  arrival rather than a device move.

  Both guest doors call it: the emailed link (`maybe_claim_invite/3`) and the
  typed code (`claim_participant`). The link used to move the page role and
  not the RSVP, so a guest who tapped "rejoin" on a new device showed as unanswered and
  their answer sat on a token nobody holds (PRODUCT-FLOW "Invite links that
  don't quite work").
  """
  def reclaim_guest(build_id, old_token, guest_id) do
    Autogenesis.Rsvps.migrate_key(build_id, old_token, guest_id)
    # Walk Oct 10 2026, F18: and what they did on the page – the order the
    # receipt was about, a review, a claim – keyed on the old device's token.
    case Autogenesis.Identity.carry_device(build_id, old_token, guest_id) do
      moved when moved > 0 -> Autogenesis.Funnel.track("device_carried", %{build_id: build_id, props: %{"moved" => moved}})
      _ -> :ok
    end

    # A claim is also how a returning guest moves to a new device, so only a
    # still-PENDING invitation arriving for the first time is somebody joining.
    if String.starts_with?(old_token, "pending:"),
      do: Autogenesis.HostNews.joined(build_id, guest_id)

    :ok
  end

  # The authed twin of maybe_claim_invite/3. Same throttle, same best-effort
  # contract: a failure leaves them exactly as they arrived. The identity
  # check lives in `Participants.claim_for_user/3` (the invitation's address
  # must already be one of this account's), so the typed code obeys it too.
  def maybe_claim_invite_as_user(build_id, user_id, code) do
    if claim_attempt_allowed?(build_id) do
      normalized = code |> String.trim() |> String.upcase()

      case Autogenesis.Participants.claim_for_user(build_id, normalized, user_id) do
        {:ok, result} ->
          Autogenesis.Funnel.track("invite_accepted", %{build_id: build_id})
          AutogenesisWeb.BuildChannel.Writes.maybe_tell_joined(build_id, user_id, result)
          :ok

        # Sent to an address this account does not hold: they are here as
        # THEMSELVES, and the invitation stays with the person it was sent to.
        {:error, :not_yours} ->
          admit_as_self(build_id, user_id)

        _ ->
          :ok
      end
    else
      :ok
    end
  rescue
    _ -> :ok
  end

  @doc """
  UX-AUDIT-3 H1: a signed-in person opened a live invitation that was sent to
  an address they do not hold – most often their own other address, sometimes
  a friend's forwarded email. A valid code for THIS event still lets them in,
  as themselves (a member, so an invite-only event opens), while the
  invitation itself stays pending for the person it was sent to. Nothing about
  the invitee moves to them.
  """
  def admit_as_self(build_id, user_id) do
    case Sandbox.get_build(build_id) do
      %{} = build ->
        unless Sandbox.collaborator?(build_id, user_id) or build.owner_id == user_id,
          do: Sandbox.add_member(build, user_id, "claim")

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def claim_attempt_allowed?(build_id) do
    Autogenesis.SpamGuard.allow?({:claim, build_id}, [{10, 60}, {60, 3600}])
  rescue
    _ -> true
  end

  # Display identity for the caller — real name/avatar for accounts, a neutral
  # "Guest" for public-link visitors.
  def caller_display(user_id, _guest_id) when is_integer(user_id) do
    caller = Autogenesis.Accounts.get_user!(user_id)
    {Autogenesis.Accounts.User.signature_name(caller), caller.signature_font}
  end

  def caller_display(_user_id, _guest_id), do: {"Guest", nil}

  @doc """
  The name a write is stamped with. Read again for an account the socket
  joined holding the fallback (WALK 2026-10-09 F04): a guest who made an
  account to sign the guestbook joined the event before the device's merge
  gave the account their name, and signed as "Mimi user".
  """
  def current_caller_name(socket) do
    name = socket.assigns[:caller_name]
    uid = socket.assigns[:user_id]

    if is_integer(uid) and name in [nil, "", Autogenesis.Accounts.User.fallback_name()] do
      case Autogenesis.Accounts.get_user(uid) do
        %{} = u -> Autogenesis.Accounts.User.signature_name(u)
        _ -> name || "Guest"
      end
    else
      name || "Guest"
    end
  end

  # ── GUEST GATES (owner, Sep 25 2026) ─────────────────────────────────────
  #
  # What a link guest (no account) must give at each door:
  #
  #   guestbook entry, review         an account – after-event words that stay
  #                                   on the Memories page, like photos
  #   the question box                a name (not on an ANONYMOUS box, which
  #                                   exists so people can ask unknown)
  #   a private question to the host  a name and an email – the answer has to
  #                                   reach them
  #   the date vote                   a name and an email – a voter hears the
  #                                   day that is picked
  #
  # One refusal shape for all of them: the code the app acts on (the sign-in
  # screen, the name prompt, the email prompt), counted so we can see which
  # gate stops people.

  @gate_codes %{"account" => "sign_in_required", "name" => "name_required", "email" => "email_required"}

  @doc "Refuse at a guest gate. `need` is \"account\", \"name\" or \"email\"."
  def gate_refused(socket, action, need, message) when is_map_key(@gate_codes, need) do
    Autogenesis.Funnel.track("guest_gate_refused", %{
      build_id: socket.assigns.build_id,
      props: %{"action" => action, "need" => need}
    })

    {:reply, {:error, %{code: Map.fetch!(@gate_codes, need), message: message}}, socket}
  end

  @doc """
  A SECRET DRAW TAKES AN ACCOUNT (owner, Sep 30 2026). `secret_assign` sends
  each match to an account and skips any row without one, so a link guest
  who joined the draw was silently left out of it. Joining – any insert or
  upsert into a collection a `secret_assign` draws from – now asks them to
  sign in first, the guestbook's gate. `:ok`, or the refusal reply.
  """
  def draw_gate(socket, ast, action) do
    draws = draw_collections(ast)

    if is_integer(socket.assigns[:user_id]) or draws == [] or not joins_draw?(action, draws),
      do: :ok,
      else: gate_refused(socket, "secret_draw", "account", "Sign in to join the draw, so your match can reach you.")
  end

  defp draw_collections(ast) when is_map(ast) do
    (ast["actions"] || %{})
    |> Map.values()
    |> Enum.flat_map(&action_maps/1)
    |> Enum.filter(&(&1["type"] == "secret_assign" and is_binary(&1["collection"])))
    |> Enum.map(& &1["collection"])
  end

  defp draw_collections(_), do: []

  defp joins_draw?(action, draws) do
    action
    |> action_maps()
    |> Enum.any?(&(&1["type"] in ~w(collection_insert collection_upsert) and &1["collection"] in draws))
  end

  # Every action map in an action, its sequence steps and branches included.
  defp action_maps(%{} = m), do: [m | Enum.flat_map(Map.values(m), &action_maps/1)]
  defp action_maps(l) when is_list(l), do: Enum.flat_map(l, &action_maps/1)
  defp action_maps(_), do: []

  @doc "A guest who came by the link, with no account."
  def link_guest?(socket),
    do: not is_integer(socket.assigns[:user_id]) and is_binary(socket.assigns[:guest_id])

  @doc "A link guest the platform can reach: named, with a working email."
  def reachable_guest?(socket, build_id) do
    socket.assigns[:guest_id]
    |> then(&Autogenesis.Participants.get(build_id, &1))
    |> AutogenesisWeb.BuildChannel.Components.participant_reachable?()
  end

  # A link guest who has not given a name yet. Words other people read – a
  # guestbook entry, a review – carry a name, the same lazy-identity rule as
  # the chat and the RSVP (owner ruling, Sep 16 2026): the reply is
  # `name_required`, the app opens the name prompt and retries. An account
  # always has a name.
  def unnamed_guest?(socket, build_id) do
    guest_id = socket.assigns[:guest_id]

    not is_integer(socket.assigns[:user_id]) and is_binary(guest_id) and
      case Autogenesis.Participants.get(build_id, guest_id) do
        %{name: name} when is_binary(name) -> String.trim(name) == ""
        _ -> true
      end
  end

  # PROFILE PRIMITIVES (Phase 3): the caller's socials. Reuses the loaded
  # owner struct when the caller IS the owner (no extra query); guests have
  # no account, so theirs is empty (→ "" caller-stamps).
  def caller_socials(user_id, %Autogenesis.Accounts.User{id: user_id} = owner)
       when is_integer(user_id),
       do: Autogenesis.Accounts.User.socials(owner)

  def caller_socials(user_id, _owner) when is_integer(user_id) do
    Autogenesis.Accounts.User.socials(Autogenesis.Accounts.get_user!(user_id))
  rescue
    _ -> %{}
  end

  def caller_socials(_user_id, _owner), do: %{}

  # The dispatch-context slice for the primitives: owner_socials (the
  # executor's $profile.owner.* source) + one caller_<field> stamp per
  # registry field ("" when unset — spec: absent resolves to empty string).
  def social_context(socket) do
    caller = socket.assigns[:caller_socials] || %{}

    Enum.reduce(
      Autogenesis.Accounts.User.social_fields(),
      %{
        "owner_socials" => socket.assigns[:owner_socials] || %{},
        # Viewer's platform language for $context.caller_language at dispatch
        # time (owner-side is inside owner_socials as "language").
        "caller_language" => socket.assigns[:caller_language] || "en"
      },
      fn f, acc -> Map.put(acc, "caller_#{f}", Map.get(caller, f) || "") end
    )
    # CAPABILITY LAYER (Phase 2): caller locale/timezone + derived facets at
    # dispatch — same $context contract as the join reply.
    |> Map.merge(socket.assigns[:caller_locale_ctx] || %{})
    # CAPABILITY LAYER (Phase 3): caller pronouns at dispatch.
    |> Map.put("caller_pronouns", socket.assigns[:caller_pronouns] || "")
  end

  # CAPABILITY LAYER (Phase 3): the caller's pronouns, "" for guests/unset.
  def caller_pronouns(user_id) when is_integer(user_id) do
    case Autogenesis.Accounts.get_user(user_id) do
      %Autogenesis.Accounts.User{} = user -> Autogenesis.Accounts.User.pronouns(user)
      _ -> ""
    end
  end

  def caller_pronouns(_), do: ""


  # CAPABILITY LAYER (Phase 4): the projected member directory for this viewer,
  # keyed by member_id (stringified for JSON). Members = owner + collaborators
  # (account ids) + joined participants (tokens). project_many authorizes per
  # facet, so a non-member viewer resolves an all-empty directory.
  def build_members_directory(caller_id, build_id) do
    member_ids =
      Sandbox.audience_user_ids(build_id) ++
        Enum.map(Autogenesis.Participants.list_joined(build_id), & &1.token)

    # The guest-list gate, read once for the whole directory: a name on the
    # event follows it (`CapabilityPolicy`'s on-the-list rule), and asking it
    # per person would be a query for every guest.
    list_allowed =
      case Sandbox.get_build(build_id) do
        %{} = build -> Autogenesis.GuestPrivacy.list_allowed?(build, caller_id)
        _ -> false
      end

    viewer = %{"caller_id" => caller_id, "build_id" => build_id, "list_allowed" => list_allowed}

    viewer
    |> then(&Accounts.MemberProfile.project_many(&1, member_ids, @member_display_facets))
    |> Map.new(fn {id, facets} -> {to_string(id), facets} end)
  rescue
    _ -> %{}
  end

  # CAPABILITY LAYER (Phase 5): turn each mediated capability effect into a
  # resolved, authorized client target ({:capability, map}). `viewer` is the
  # dispatch context (caller_id + build_id). Non-capability effects pass through.
  def resolve_capability_effects(effects, viewer) do
    Enum.map(effects, fn
      {:pay_member, mid, amount, memo} ->
        {:capability, pay_capability(viewer, mid, amount, memo, "pay")}

      {:request_from_member, mid, amount, memo} ->
        {:capability, pay_capability(viewer, mid, amount, memo, "request")}

      {:show_payment_methods, mid} ->
        {:capability, pay_capability(viewer, mid, nil, nil, "methods")}

      {:contact_member, mid, hint} ->
        {:capability, contact_capability(viewer, mid, hint)}

      {:book_member, mid} ->
        {:capability, contact_capability(viewer, mid, "book")}

      {:share_to_member, mid, payload} ->
        {:capability, share_capability(viewer, mid, payload)}

      other ->
        other
    end)
  end

  # A PERSON'S HANDLES ARE NOT A LIST TO PAGE THROUGH (Sep 17 2026). Pay and
  # contact had no limit of any kind, so even a legitimate caller could walk
  # every id on an event. Generous for a person settling up; a scripted sweep
  # stops at the first minute. Every refusal is counted by its reason.
  @reach_limits [{12, 60}, {60, 86_400}]

  # `resolve` is MemberProfile.resolve_payment/2 or resolve_contact/2: the
  # verdict and the value in one read. Returns the value, `%{}` on a refusal.
  defp reach(viewer, mid, call, resolve) do
    caller = viewer["caller_id"] || viewer[:caller_id]
    build_id = viewer["build_id"] || viewer[:build_id]

    result =
      if Autogenesis.SpamGuard.allow?({:member_reach, build_id, caller}, @reach_limits),
        do: resolve.(viewer, mid),
        else: {:refused, "rate_limited"}

    case result do
      {:ok, value} ->
        value

      {:refused, reason} ->
        Autogenesis.Funnel.track("privileged_refused", %{
          user_id: if(is_integer(caller), do: caller),
          build_id: build_id,
          props: %{"call" => call, "reason" => reason}
        })

        %{}
    end
  rescue
    _ -> %{}
  end

  def pay_capability(viewer, mid, amount, memo, mode) do
    handles = reach(viewer, mid, "pay", &Accounts.MemberProfile.resolve_payment/2)

    %{
      "type" => "pay_member",
      "mode" => mode,
      "member_id" => to_string(mid),
      "member_name" => Accounts.MemberProfile.display_name(viewer, mid),
      "amount" => amount,
      "memo" => memo,
      # %{"venmo" => "raf-m", …} — empty when unauthorized or unset. The client
      # builds the branded deep link / copy-handle / QR fallback from this.
      "handles" => handles,
      "available" => map_size(handles) > 0
    }
  end

  defp contact_capability(viewer, mid, hint) do
    channels = reach(viewer, mid, "contact", &Accounts.MemberProfile.resolve_contact/2)

    %{
      "type" => "contact_member",
      "member_id" => to_string(mid),
      "member_name" => Accounts.MemberProfile.display_name(viewer, mid),
      "hint" => hint,
      # %{"email" => …, "phone" => …} — empty when unauthorized or unset.
      "channels" => channels,
      "available" => map_size(channels) > 0
    }
  end

  defp share_capability(viewer, mid, payload) do
    %{
      "type" => "share_to_member",
      "member_id" => to_string(mid),
      "member_name" => Accounts.MemberProfile.display_name(viewer, mid),
      "payload" => payload,
      "available" => Accounts.MemberProfile.can_reach?(viewer, mid)
    }
  end

  # CAPABILITY LAYER (Phase 2): the caller's locale/timezone + derived display
  # facets as a "caller_*" map. `user_context` carries the live device locale/tz.
  # Guests (no account) get device/default; a real account layers its stored
  # preference (locale) over the device, while timezone stays live-device-first.
  def caller_locale_ctx(user_id, user_context) do
    user =
      case user_id do
        id when is_integer(id) -> Autogenesis.Accounts.get_user(id)
        _ -> nil
      end

    Autogenesis.Locale.display_facets(
      stored_locale: user && Autogenesis.Accounts.User.locale(user),
      stored_timezone: user && Autogenesis.Accounts.User.timezone(user),
      device_locale: user_context["locale"],
      device_timezone: user_context["timezone"]
    )
    |> Autogenesis.Locale.prefix_keys("caller_")
    # CALLER-LOCAL DATES: client-reported UTC offset (minutes) → $context.
    # caller_tz_offset on every dispatch, so ActionExecutor date windows,
    # streaks and "$today" anchor on the DISPATCHING viewer's wall clock.
    |> Map.put("caller_tz_offset", tz_offset_from_context(user_context))
  end

  # Clamped to real-world zones (UTC-14..UTC+14); unreported/garbage → 0 (UTC),
  # the pre-existing behavior.
  def tz_offset_from_context(%{"tz_offset" => n})
       when is_integer(n) and n >= -840 and n <= 840,
       do: n

  def tz_offset_from_context(_), do: 0

  # The primitives snapshot for the build OWNER: their socials registry PLUS
  # their platform content language under "language", so $profile.owner.language
  # resolves through the same owner_socials path as $profile.owner.venmo etc.
  def owner_primitives(%Autogenesis.Accounts.User{} = owner) do
    owner
    |> Autogenesis.Accounts.User.socials()
    |> Map.put("language", owner.content_language || "en")
    # CAPABILITY LAYER (Phase 3): $profile.owner.pronouns (owner-fill), "" unset.
    |> Map.put("pronouns", Autogenesis.Accounts.User.pronouns(owner))
    # BRAND (owner, Sep 22 2026): $profile.owner.logo / .logo_dark, "" unset.
    # Public like the owner's name – a logo exists to be shown on their events.
    |> Map.merge(Autogenesis.Brand.owner_facets(owner))
    # CAPABILITY LAYER (Phase 5): the owner's OUTBOUND tip handles ($profile.owner.
    # venmo/cashapp/paypal) — the one documented exception where a payment handle
    # is public-fill (a member's is never readable). Merges over legacy socials.
    |> Map.merge(Autogenesis.Accounts.User.payments(owner))
    # CAPABILITY LAYER (Phase 2): owner locale/timezone + derived display facets
    # so $profile.owner.timezone / .currency / .locale / … resolve through the
    # same owner-fill path. Owner is not the viewer → stored values only (no
    # device), timezone seeded from the stored locale's country when unset.
    |> Map.merge(
      Autogenesis.Locale.display_facets(
        stored_locale: Autogenesis.Accounts.User.locale(owner),
        stored_timezone: Autogenesis.Accounts.User.timezone(owner)
      )
    )
  end

  def owner_primitives(_), do: %{"language" => "en"}

  # The viewing user's platform content language (ISO 639-1), "en" for guests.
  def caller_content_language(user_id) when is_integer(user_id) do
    case Autogenesis.Accounts.get_user(user_id) do
      %{content_language: l} when is_binary(l) and l != "" -> l
      _ -> "en"
    end
  end

  def caller_content_language(_), do: "en"

  # The owner's display signature (name + font) — shown in the share UI so a
  # collaborator can see who shared the app with them.
  # Load the build's owner account once (nil on missing/failed), so the three
  # owner_* projections below share a single query instead of one each.
  def load_owner(%{owner_id: oid}) when is_integer(oid) do
    Autogenesis.Accounts.get_user!(oid)
  rescue
    _ -> nil
  end

  def load_owner(_), do: nil

  @doc """
  TEAMS-PLAN §2: the account guests see as the host – the team, on a team
  event, else the owner already loaded.
  """
  def load_host(%{team_id: t}, owner) when is_integer(t) do
    case Autogenesis.Accounts.get_user(t) do
      %Autogenesis.Accounts.User{} = team -> team
      _ -> owner
    end
  rescue
    _ -> owner
  end

  def load_host(_build, owner), do: owner

  @doc """
  The owner-fill map with the TEAM's face over it on a team event: its logo
  ($profile.owner.logo / .logo_dark) and its name ($profile.owner.name).
  Everything else – payments, language, zone – stays the owner's.
  """
  def host_facets(primitives, %Autogenesis.Accounts.User{kind: "team"} = team, _owner) do
    primitives
    |> Map.merge(Autogenesis.Brand.owner_facets(team))
    |> Map.put("name", Autogenesis.Accounts.User.signature_name(team))
  end

  def host_facets(primitives, _host, _owner), do: primitives

  @doc "The team hosting a build, for its payload: %{id, name, handle} or nil."
  def team_card(%{team_id: t}, %Autogenesis.Accounts.User{kind: "team", id: t} = team) when is_integer(t) do
    %{"id" => t, "name" => Autogenesis.Accounts.User.signature_name(team), "handle" => team.username}
  end

  def team_card(_, _), do: nil

  def owner_display(%Autogenesis.Accounts.User{} = owner),
    do: {Autogenesis.Accounts.User.signature_name(owner), owner.signature_font}

  def owner_display(_), do: {nil, nil}

  # SUGGESTION REFRESH — the "suggestions" chips stored on a build were
  # computed at its last generation, so they go stale: an event keeps
  # suggesting nothing new even though it still lacks a day-of schedule or a
  # reminder. For the OWNER, recompute
  # the deterministic candidates at join time against CURRENT reality and
  # lead with them; the model-emitted ones fill the remainder. The gap rules
  # self-retire (an added export button removes its own candidate), so chips
  # never suggest what the app already does. Best-effort: any failure leaves
  # the stored chips untouched.
  def merge_fresh_suggestions(reply, build, user_id) do
    if AutogenesisWeb.BuildChannel.Writes.editor?(user_id, build) do
      # The event's time shape and audience: every candidate rule keys on
      # them, and this refresh passed neither, so on join it could only ever
      # offer the audience-free data gaps (AI-DOOR-PLAN found it).
      opts = [
        existing_ast: AutogenesisWeb.BuildChannel.Support.decode_ast(build),
        lifecycle: lifecycle_of(build),
        subject_model: Map.get(build, :subject_model)
      ]

      fresh = Autogenesis.SuggestionCandidates.for_generation(opts)
      by_phase = Autogenesis.SuggestionCandidates.by_phase(opts)

      # WALK-LOG journey 7: no hint for what the event already has – the
      # model's stored chips included ("Add a photo gallery" on a page that
      # takes photos).
      covered = fn list ->
        Autogenesis.SuggestionCandidates.drop_covered(list, opts[:existing_ast], photo_drop: Map.get(build, :photo_drop))
      end

      reply =
        Map.update(reply, :build, %{}, fn detail ->
          stored = detail |> Map.get("suggestions") |> List.wrap()
          Map.put(detail, "suggestions", (fresh ++ stored) |> Enum.uniq() |> then(covered) |> Enum.take(6))
        end)

      # AI-DOOR-PLAN: the edit box's hints for each phase tab.
      Map.update(reply, :build, %{}, &Map.put(&1, "suggestions_by_phase", Map.new(by_phase, fn {p, l} -> {p, covered.(l)} end)))
    else
      reply
    end
  rescue
    e ->
      Logger.warning("suggestion refresh failed: #{inspect(e)}")
      reply
  end

  defp lifecycle_of(%{lifecycle: l} = build) when is_binary(l) and l != "", do: {l, Map.get(build, :lifecycle_param)}
  defp lifecycle_of(_), do: nil

  # Does the PLATFORM hold this event's media (rather than a gallery the page
  # built for itself)? Both halves matter: `Memories.spec_for/2` answers with
  # the page's declaration whenever there is one, so this is false for
  # photo-wall and the three other declaring exemplars, and their own gallery
  # keeps the writes it always had.
  def platform_memories?(ast, build) do
    case Autogenesis.Memories.spec_for(ast, build) do
      %{source: source} -> source == Autogenesis.Memories.platform_source()
      _ -> false
    end
  end

  @doc """
  `"can_message"` on every roster row: may THIS viewer send that person a
  direct message? The rule is `Messaging.send_message/3`'s – people in each
  other's community – read once for the whole list (`Social.friend_ids/1`),
  so the guest list offers Message only where it will go through. It used to
  offer it on every account and refuse after the message was typed
  (PRODUCT-FLOW "Doors the app never opens").
  """
  def with_can_message(rows, viewer_id) when is_list(rows) and is_integer(viewer_id) do
    friends = viewer_id |> Autogenesis.Social.friend_ids() |> Enum.map(&to_string/1) |> MapSet.new()

    Enum.map(rows, fn
      %{} = row -> Map.put(row, "can_message", MapSet.member?(friends, to_string(row["user_id"] || "")))
      other -> other
    end)
  rescue
    _ -> rows
  end

  def with_can_message(rows, _viewer_id) when is_list(rows),
    do: Enum.map(rows, fn %{} = row -> Map.put(row, "can_message", false); other -> other end)

  def with_can_message(rows, _), do: rows

  # May the platform's drop take ANOTHER picture? The host's switch: showing
  # what is already there is `platform_memories?/2`, adding more is this.
  def platform_drop_open_for_adds?(ast, build),
    do: is_nil(Autogenesis.Memories.spec(ast)) and Autogenesis.Memories.platform_home?(build)

  # Is `ref` a row of the platform's own drop that this viewer can see? The
  # door for a like and a pin taken on the drop: never a page's own gallery,
  # and never a photograph the approval gate keeps from this viewer.
  def drop_ref?(build, ref, viewer_key) when is_binary(ref) do
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    platform_memories?(ast, build) and
      build
      |> Autogenesis.Memories.items_for(viewer_key)
      |> Enum.any?(&(to_string(&1["id"]) == ref))
  rescue
    _ -> false
  end

  def drop_ref?(_build, _ref, _viewer_key), do: false

  # WHAT THIS VIEWER SEES IN THE DROP, composed per socket exactly as the RSVP
  # payload is — because the approval gate is a per-viewer question and a
  # payload built once for everybody is how a pending photograph reaches the
  # wrong person.
  #
  # `mine` RATHER THAN `by`: the block needs to know which rows this person may
  # take down, and nothing more. Handing out `created_by` would put an identity
  # on the wire that no surface draws, which is the rule the memory view
  # already follows.
  @doc """
  May this socket – a guest with no account – add photos to the drop? Only
  when the host switched it on (`builds.guest_photos`) and the guest has
  given a name, so the host knows whose picture it is.
  """
  def guest_adds?(build, socket) do
    guest = socket.assigns[:guest_id]

    Map.get(build, :guest_photos) == true and is_nil(socket.assigns[:user_id]) and is_binary(guest) and guest != "" and
      match?(%{name: n} when is_binary(n) and n != "", Autogenesis.Participants.get(build.id, guest))
  rescue
    _ -> false
  end

  def memories_payload(build, socket) do
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    user_id = socket.assigns[:user_id]
    viewer_key = to_string(user_id || socket.assigns[:guest_id] || "")

    # WOULD the platform offer this occasion a drop — archetype only, with the
    # host's switch and the calendar left out. The Event details switch is drawn
    # on this rather than on `on`, or it would vanish the moment a host used it
    # and there would be no way back.
    offered? = is_nil(Autogenesis.Memories.spec(ast)) and Autogenesis.Memories.offers_home?(build)

    if platform_memories?(ast, build) and drop_open?(build) do
      gated? = Autogenesis.MemoryApprovals.gated?(build)

      # `hidden` rides beside `pending` (Sep 16 2026: a host can keep a photo
      # hidden, or take an approval back). Since Sep 18 2026 only a HOST ever
      # receives a hidden row — not even whoever added it, who is told it
      # wasn't shared (`Screening.tell_author/1`) — so the flag is the host's
      # marker alone. (The drop's "Only you" for a hidden row is now reached
      # only by a waiting one.)
      {approved, hidden} =
        if gated?, do: Autogenesis.MemoryApprovals.decisions(build), else: {MapSet.new(), MapSet.new()}

      # THE SAME HEART AS THE MEMORY AND THE ALBUM (owner, Sep 16 2026): one
      # like per person per picture, counted in one read for the whole drop.
      # Likes are per ACCOUNT here, like every other surface that draws them.
      {like_counts, mine_likes} =
        Autogenesis.MemoryLikes.read(build.id, if(is_integer(user_id), do: to_string(user_id)))

      visible = Autogenesis.Memories.items_for(build, viewer_key)

      # WHO ADDED IT (owner, Sep 19 2026: a little avatar that taps into their
      # profile) – `Autogenesis.MediaPeople`, the one rule the memory and the
      # album read too. A viewer the host keeps from the guest list gets
      # `mine` alone, as before.
      people = Autogenesis.MediaPeople.people(build, visible, viewer_key)

      items =
        visible
        |> Enum.map(fn item ->
          ref = to_string(Map.get(item, "id") || "")

          item
          |> Map.delete("by")
          |> Autogenesis.MediaPeople.put_by(item, people)
          |> Map.put("mine", viewer_key != "" and to_string(Map.get(item, "by") || "") == viewer_key)
          |> Map.put("pending", gated? and not MapSet.member?(approved, ref))
          |> Map.put("hidden", gated? and MapSet.member?(hidden, ref))
          |> Map.put("likes", Map.get(like_counts, ref, 0))
          |> Map.put("liked", MapSet.member?(mine_likes, ref))
        end)

      can_moderate? = is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)
      adds? = platform_drop_open_for_adds?(ast, build)

      %{
        "on" => true,
        "offered" => offered?,
        # With adding switched off the drop still shows what came in; it just
        # offers no Add, and its empty line says why rather than "sign in".
        # A guest with no account adds too, named, when the host switched
        # it on (`guest_adds?/2`).
        "can_add" => adds? and (is_integer(user_id) or guest_adds?(build, socket)),
        "can_like" => is_integer(user_id),
        # The cover the memories wall wears. Hosts choose it wherever the
        # pictures are, so the drop carries it as the memory view does.
        "pin" => Map.get(build, :memory_pin),
        "can_pin" => can_moderate?,
        "can_moderate" => can_moderate?,
        "gated" => gated?,
        # AFTER-PLAN §4: does this drop ALSO take documents? The client uses it
        # to name the drop ("Photos and files"), open a picker that offers a
        # PDF, and upload one as a file. The server asks the same question
        # again at both doors, so this is a courtesy, never the gate.
        "files" => Autogenesis.Memories.takes_files?(build),
        "sign_in" =>
          cond do
            not adds? -> "Adding photos is turned off for this event."
            Map.get(build, :guest_photos) == true and is_nil(user_id) -> "Answer with your name and you can add photos."
            true -> @memory_sign_in
          end,
        "items" => items
      }
    else
      %{"on" => false, "offered" => offered?, "can_add" => false, "items" => []}
    end
  rescue
    _ -> %{"on" => false, "offered" => false, "can_add" => false, "items" => []}
  end

  # FROM THE DAY OF THE EVENT ONWARD, which is her call: no empty photo box on
  # an invite to something three weeks away.
  #
  # `PagePhase.for_build/2` IS the reading, rather than a date comparison of
  # this surface's own — a second predicate for "has it begun" is how the RSVP
  # once came to close on day one of a three-day trip. It is coarser than the
  # words in one place and deliberately left there: an undated or tbd occasion
  # reads "during" (the platform's word for something simply running), so its
  # drop appears before a date exists. That page is live and being organised,
  # which is not the case the rule was protecting anyone from.
  #
  # The WRITE path is not gated on this. A block nobody can see is already all
  # the gate it needs, and a second copy of the rule on the write is a second
  # thing to get wrong.
  defp drop_open?(build), do: Autogenesis.PagePhase.for_build(build) != "before"

  def maybe_put_caption(row, ""), do: row
  def maybe_put_caption(row, caption), do: Map.put(row, "caption", String.slice(caption, 0, 140))

  # :ok, or {:error, friendly_message}. Counts the hit as a side effect.
  def spam_guard(socket, build, kind) do
    user_id = socket.assigns[:user_id]
    member = user_id || socket.assigns[:guest_id]

    # ANY HOST, not only the owner (Sep 16 2026): a co-host running the event
    # was held to a guest's limits – a burst of approvals or check-ins read as
    # spam. Only an account can be a host, so a guest pays no lookup.
    host? = is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)

    cond do
      # Uploads are the one kind a host is limited on – higher, not exempt
      # (see `upload_host` in @spam_limits).
      host? and kind == :upload ->
        if Autogenesis.SpamGuard.allow?({:upload_host, build.id, user_id}, Map.fetch!(@spam_limits, :upload_host)),
          do: :ok,
          else: {:error, "You're doing that a bit too fast – give it a moment and try again."}

      # A MODEL CALL keeps its per-person ceiling for a co-host: the exemption
      # is for running the event, and each of these is paid work. The owner
      # stays exempt, as it always was.
      host? and not (kind in @paid_kinds and not AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build)) ->
        :ok

      Autogenesis.SpamGuard.allow?(
        {kind, build.id, member || spam_fallback_key(socket)},
        Map.fetch!(@spam_limits, kind)
      ) ->
        :ok

      true ->
        {:error, "You're doing that a bit too fast – give it a moment and try again."}
    end
  end

  # An UNIDENTIFIED socket (no user_id, no guest_id — any future
  # admission path that skips guest-token minting) used to skip the guard
  # entirely: `member == nil -> :ok` meant no identity = UNLIMITED, the inverse
  # of intent. There is no durable identity to key on, so key on the transport
  # pid — per-connection, which still turns "unlimited" into "one connection's
  # budget" and makes a hammering script pay a reconnect per window. (IP would
  # be stronger but isn't captured in connect_info today.)
  defp spam_fallback_key(socket) do
    {:anon, socket.transport_pid}
  end

  # The owner's platform avatar url / emoji, for ProfileHeader identity.
  # TEAMS-PLAN §2: a team's face is its logo.
  def owner_avatar(%Autogenesis.Accounts.User{kind: "team"} = team) do
    b = Autogenesis.Brand.get(team)
    [team.profile_icon_url, b["logo"], b["logo_dark"]] |> Enum.find(&(is_binary(&1) and &1 != ""))
  end

  def owner_avatar(%Autogenesis.Accounts.User{} = owner), do: owner.profile_icon_url
  def owner_avatar(_), do: nil

  def caller_avatar(user_id, %Autogenesis.Accounts.User{id: user_id} = user),
    do: user.profile_icon_emoji || user.profile_icon_url

  def caller_avatar(user_id, _owner) when is_integer(user_id) do
    user = Autogenesis.Accounts.get_user!(user_id)
    user.profile_icon_emoji || user.profile_icon_url
  rescue
    _ -> nil
  end

  def caller_avatar(_user_id, _owner), do: nil

  # THE VIEWER'S OWN EMAIL, and only ever their own. ContactCapture has taught
  # `"from":"caller_email"` since it shipped, five templates use it on checkout
  # forms, and the key existed nowhere — so the pre-seed silently no-opped and
  # every signed-in buyer retyped an address the platform already held. Found by
  # two route-test agents independently. Same shape as caller_avatar/2: free when
  # the caller is the owner we already loaded, one row otherwise, "" for a guest.
  def caller_email(user_id, %Autogenesis.Accounts.User{id: user_id} = user), do: user.email || ""

  def caller_email(user_id, _owner) when is_integer(user_id) do
    Autogenesis.Accounts.get_user!(user_id).email || ""
  rescue
    _ -> ""
  end

  def caller_email(_user_id, _owner), do: ""

  def owner_icon(%Autogenesis.Accounts.User{} = owner), do: owner.profile_icon_emoji
  def owner_icon(_), do: nil

  # The event's address — its custom address, else mimi.example/<handle>/<event>.
  # Backs $context.public_url and the join payload. One definition, in
  # Autogenesis.Addresses; this name stays because every reader calls it.
  def public_url_for(build), do: Autogenesis.Addresses.url_for(build)

  # https://<slug>.mimi.example, built off the configured web base's host.
  def slug_url(slug), do: Autogenesis.Addresses.custom_url(slug)

  def show_my_activity?(_build_id, user_id) when not is_integer(user_id), do: true
  def show_my_activity?(build_id, user_id), do: Sandbox.show_activity?(build_id, user_id)

  def to_limit(n) when is_integer(n), do: n |> max(1) |> min(50)
  def to_limit(_), do: 20

  # One row per SEND, not per recipient — see AutomationLog.list_broadcasts.
  # Fire-and-forget: a failed log must never fail the send that was already
  # dispatched.
  # `broadcast_id` ties this row to the send's in-app copies and `written_by`
  # says whose words they were – both read by an edit (SentMessages).
  def log_broadcast(build_id, user_id, message, scope, recipients, channels, opts \\ []) do
    Autogenesis.AutomationLog.record("broadcast", %{
      build_id: build_id,
      user_id: user_id,
      detail:
        %{
          "message" => String.slice(message, 0, 500),
          "scope" => scope,
          "recipients" => recipients,
          "channels" => normalize_broadcast_channels(channels)
        }
        |> maybe_put("broadcast_id", opts[:broadcast_id])
        |> maybe_put("written_by", opts[:written_by])
    })
  end

  defp maybe_put(map, _k, v) when v in [nil, ""], do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)

  def normalize_broadcast_channels(list) when is_list(list) do
    Enum.uniq(["in_app" | Enum.filter(Enum.map(list, &to_string/1), &(&1 in ["email", "push"]))])
  end

  def normalize_broadcast_channels(_), do: ["in_app"]

  # PEOPLE groups the roster by answer. The status rides only the rows the
  # privacy gate above already admitted, so this widens nothing about who
  # sees whom; `Rsvps.statuses/2` decides what a pending answer looks like to
  # a host and to everyone else.
  def with_rsvp_status(members, build, host?) do
    statuses = Autogenesis.Rsvps.statuses(Autogenesis.Rsvps.list(build.id), host?)

    Enum.map(members, fn m ->
      case Map.get(statuses, to_string(m["user_id"])) do
        nil -> m
        status -> Map.merge(m, status)
      end
    end)
  end

  # WALKS-37-40-PLAN §3 – HELPING. Somebody holding something on one of the
  # event's lists who never answered the RSVP is not "No answer": People
  # shows them as Helping (a host already sees what they took on – `took`,
  # `People.with_reach/3`). Only rows with no answer get the mark; everybody
  # else is grouped by their answer.
  def with_helping(members, build) do
    case Autogenesis.Helping.unanswered(build) do
      none when map_size(none) == 0 ->
        members

      helping ->
        Enum.map(members, fn m ->
          if Map.has_key?(helping, to_string(m["user_id"])) and not is_binary(m["rsvp"]),
            do: Map.put(m, "helping", true),
            else: m
        end)
    end
  rescue
    _ -> members
  end

  # MANUAL-LIFECYCLE-AUDIT, sixteenth walk (Journey 72): a pair refused the
  # last places and waiting in line sat under "No answer" with Nudge them,
  # though the desk and every count already read the line as an answer
  # (`Rsvps.responded_keys/1`). Somebody in line with no answer of their own
  # gets `waiting`, and People shows them as waiting for a spot.
  def with_waiting(members, build) do
    case MapSet.new(Autogenesis.Rsvps.waiting_keys(build)) do
      none when map_size(none) == 0 ->
        members

      waiting ->
        Enum.map(members, fn m ->
          if MapSet.member?(waiting, to_string(m["user_id"])) and not is_binary(m["rsvp"]),
            do: Map.put(m, "waiting", true),
            else: m
        end)
    end
  rescue
    _ -> members
  end

  def with_participant_contact(members, build, user_id) do
    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      contacts =
        build.id
        |> Autogenesis.Participants.list_joined()
        |> Map.new(fn p -> {p.token, {p.email, p.phone}} end)

      Enum.map(members, fn
        %{"kind" => "participant", "user_id" => token} = m ->
          {email, phone} = Map.get(contacts, token, {nil, nil})
          m |> Map.put("email", email) |> Map.put("phone", phone)

        m ->
          m
      end)
    else
      members
    end
  end

  # PEOPLE SAYS WHO CAME BY THE LINK (Sep 17 2026) — hosts only. A host could
  # not tell somebody they invited from somebody who tapped a forwarded link
  # and voted, which is the one thing they need to know to decide whether to
  # remove them or keep the door shut. `"via" => "link"` on those rows; no
  # field at all on everyone else's, and nothing for a non-host.
  def with_member_source(members, build, user_id) do
    if AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      link = MapSet.new(Sandbox.link_participants(build.id), & &1["key"])

      Enum.map(members, fn m ->
        if MapSet.member?(link, to_string(m["user_id"])), do: Map.put(m, "via", "link"), else: m
      end)
    else
      members
    end
  rescue
    _ -> members
  end

  # The roster as list_members ships it — shared with the RSVP payload
  # (names on the who's-going list) and the not-responded count.
  def roster_members(build) do
    build_id = build.id
    cohosts = MapSet.new(Sandbox.cohost_user_ids(build_id))

    # Account members (owner + collaborators).
    account_members =
      Autogenesis.Sandbox.audience_user_ids(build_id)
      |> Enum.map(fn uid ->
        {name, font, icon_emoji, icon_url} = AutogenesisWeb.BuildChannel.Writes.member_identity(uid)
        is_owner = uid == build.owner_id

        %{
          "user_id" => to_string(uid),
          "signature_name" => name,
          "signature_font" => font,
          "icon_emoji" => icon_emoji,
          "icon_url" => icon_url,
          "role" => if(is_owner, do: "owner", else: "participant"),
          "is_owner" => is_owner,
          # HOST-PLAN §2: the platform elevation, shown as a "Co-host" chip.
          "is_cohost" => MapSet.member?(cohosts, uid),
          "kind" => "account"
        }
      end)

    # Account-less PARTICIPANTS — first-class in the roster, keyed by their token.
    # JOINED only: invite_by_email pre-provisions "pending:" placeholder rows
    # for people who haven't opened the link — invitees, not members. They
    # surface via list_invites instead.
    participant_members =
      Autogenesis.Participants.list_joined(build_id)
      |> Enum.map(fn p ->
        %{
          "user_id" => p.token,
          "signature_name" => p.name,
          "signature_font" => nil,
          "icon_emoji" => nil,
          "icon_url" => nil,
          "role" => "participant",
          "is_owner" => false,
          "is_cohost" => false,
          "kind" => "participant"
        }
      end)

    account_members ++ participant_members
  end
end
