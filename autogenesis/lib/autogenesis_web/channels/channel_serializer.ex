defmodule AutogenesisWeb.ChannelSerializers do
  @moduledoc """
  Builds the JSON-safe payloads that flow through channels.
  Centralized so the shape stays consistent across channels and pushes.
  """

  @doc """
  Project a user for display to OTHER users. Respects the hide_email_from_others
  toggle and falls back to a friendly handle when fields are missing.
  
  Profile avatars are intentionally omitted from UI payloads; signatures are
  the user-facing identity.
  """
  def public_user(user) do
    # NO email. This is the COMMUNITY payload (the friends feed, owner cards)
    # shown to people who are not the owner. Email used to be included by
    # DEFAULT (opt-out via hide_email_from_others), which leaked every owner's
    # address to anyone browsing — harvestable PII. Contact info belongs only on
    # authorized surfaces (e.g. an explicit collaborator flow), never the public
    # card. Identity here is name/signature/handle.
    %{
      "id" => user.id,
      "username" => user.username,
      "signature_name" => Autogenesis.Accounts.User.signature_name(user),
      "signature_font" => user.signature_font,
      "display_handle" => Autogenesis.Accounts.User.display_handle(user),
      # Profile avatar (emoji or uploaded image) so People cards can
      # show the person's face, not a build icon. Both nil until the owner sets
      # one; the client falls back to a monogram. NOT PII — it's the same
      # avatar shown on their public page.
      "profile_icon_emoji" => user.profile_icon_emoji,
      "profile_icon_url" => user.profile_icon_url
    }
  end

  @doc """
  Serialize a LIST of builds with a SINGLE collaborator-count query (one grouped
  query for all builds) instead of one per build. This is what kills the count
  flood: every list/refresh used to fire N `collaborator_count` queries.
  `role_fun` maps a build to its viewer role (e.g. &role_for(&1, user_id)).
  """
  # opts: viewer: the caller's unified member id (account id | participant
  # token) — when given, each summary carries the viewer's OWN RSVP
  # ("my_rsvp") so the home rail can say "You're going" / "Not going".
  def build_summaries(builds, role_fun, opts \\ []) when is_list(builds) do
    ids = Enum.map(builds, & &1.id)
    mine =
      case Keyword.get(opts, :viewer) do
        nil -> %{}
        key -> Autogenesis.Rsvps.mine_for_builds(ids, key)
      end
    counts = Autogenesis.Sandbox.collaborator_counts(ids)
    # Pulse cache rows (events pivot: the rail's headline stat) — one grouped
    # query for the whole list, same reasoning as the count batch above.
    pulses = Autogenesis.Sandbox.Store.get_raw_many(ids, "pulse")
    # HOST-PLAN §1d: the RSVP counts — one grouped query for the list.
    rsvps = Autogenesis.Rsvps.counts_for_builds(ids)
    # SHELL-PLAN §2: the card's WHO line says how many are outstanding, which
    # is the roster minus the answers — two more grouped queries for the whole
    # list. EVERY fact on this payload is batched or projected; a per-row read
    # here is the count flood coming back wearing a new noun.
    rosters = Autogenesis.Rsvps.roster_sizes(builds)
    # …and the host is not someone "to answer" on their own card
    # (`rail_rosters/2`); the scheduling line keeps the full roster.
    to_answer = Autogenesis.Rsvps.rail_rosters(builds, rosters)
    # WALKS-37-40-PLAN §3: and not the people helping without answering –
    # the marshal who isn't running is not "to answer" (`Helping`). Costs
    # nothing for the events with no list.
    to_answer = Autogenesis.Helping.unanswered_counts(builds) |> Enum.reduce(to_answer, fn {id, n}, acc -> if is_integer(acc[id]), do: Map.put(acc, id, max(acc[id] - n, 0)), else: acc end)
    # SHELL-PLAN §4: when each event's album last changed, so the memories
    # door can badge without decoding an AST per past event on every open –
    # and (owner, Sep 29 2026) how many photos and files it holds, the
    # memory tile's count, from the same read.
    albums = Autogenesis.ArchiveActivity.album_stamps(ids)
    # SHELL-PLAN §5: how far along a `tbd` event's own scheduling decision is,
    # so the NO DATE YET rows can say "3 of 6 answered" and "Ready to pick"
    # instead of only naming the state they are in.
    #
    # Obeys the batching rule above and is bounded twice over: it walks only
    # the builds that are `tbd` (an event leaves that set the moment it has a
    # date), and spends at most two grouped reads for the whole list however
    # long it is. The instrument itself is found in `raw_code`, which this
    # list already has in memory — no query at all.
    scheduling = Autogenesis.Scheduling.progress_for_builds(builds)
    # MEMORIES-PLAN §5 (owner, Sep 16 2026): a running series is in memories
    # from its first closed round. One grouped read of `epochs_index`, for the
    # recurring builds only.
    rounds = Autogenesis.Epochs.closed_rounds_for(builds)

    # UX-AUDIT-2 H4: a "no" is not a night you had. `Attendance.declined_many`
    # is the one reader (a check-in at the door beats the answer), asked only
    # of the events this viewer answered "no" to – usually none, so usually
    # no query at all.
    declined =
      case Keyword.get(opts, :viewer) do
        nil ->
          MapSet.new()

        key ->
          no_ids = for {id, %{status: "no"}} <- mine, do: id

          no_ids
          |> Autogenesis.Attendance.declined_many()
          |> Enum.filter(fn {_id, set} -> MapSet.member?(set, to_string(key)) end)
          |> MapSet.new(&elem(&1, 0))
      end

    # HIDE FROM MY MEMORIES (owner, Sep 25 2026): the events this viewer took
    # out of their own gallery. One query for the whole list.
    # REMOVE FOR GOOD (Sep 27 2026) is a hidden one that never comes back:
    # the Hidden memories page leaves it out.
    {hidden, removed} =
      case Keyword.get(opts, :viewer) do
        id when is_integer(id) -> {Autogenesis.PublicMemories.hidden_ids(id), Autogenesis.PublicMemories.removed_ids(id)}
        _ -> {MapSet.new(), MapSet.new()}
      end

    with_roles = Enum.map(builds, fn build -> {build, role_fun.(build)} end)
    owned_ids = for {build, "owner"} <- with_roles, do: build.id
    first_invites = Autogenesis.Invites.awaiting_first_invite(owned_ids)

    Enum.map(with_roles, fn {b, role} ->
      build_summary(
        b,
        role,
        Map.get(counts, b.id, 0),
        Map.get(pulses, b.id),
        Map.get(rsvps, b.id, Autogenesis.Rsvps.counts([])),
        %{
          offer_first_invite: MapSet.member?(first_invites, b.id),
          roster_size: Map.get(rosters, b.id, 0),
          to_answer: Map.get(to_answer, b.id),
          memories_at: albums |> Map.get(b.id, %{}) |> Map.get(:at),
          memories_count: albums |> Map.get(b.id, %{}) |> Map.get(:count, 0),
          scheduling: Map.get(scheduling, b.id),
          rounds: Map.get(rounds, b.id)
        }
      )
      |> Map.put("my_rsvp", my_rsvp_map(Map.get(mine, b.id)))
      |> Map.put("declined", MapSet.member?(declined, b.id))
      |> Map.put("memory_hidden", MapSet.member?(hidden, b.id))
      |> Map.put("memory_removed", MapSet.member?(removed, b.id))
    end)
  end

  # The scheduling progress as the rail reads it; nil when this event is not
  # deciding a date, and nil for a SINGLE-BUILD caller, which supplies no
  # `scheduling` for the same reason it supplies no roster — see the note on
  # `extra` below. The card falls back to its shape line, which is what every
  # tbd row said before this existed.
  def scheduling_map(%{instrument: instrument, answered: answered}, roster)
      when is_integer(answered) do
    %{
      "instrument" => instrument && to_string(instrument),
      "answered" => answered,
      # 0 rather than nil when the roster was not measured: the card only
      # spends it on a comparison, and "answered >= 0" is false-ish in the
      # direction that shows the count rather than claiming "Ready to pick".
      "roster" => if(is_integer(roster), do: roster, else: 0)
    }
  end

  def scheduling_map(_, _), do: nil

  # The viewer's own answer as the rail reads it; nil when unanswered.
  def my_rsvp_map(%{status: status, plus_ones: plus, approval: approval} = r) when is_binary(status) do
    # UX-AUDIT-6 M3: their own Paid tick, so leaving from the rail can remind
    # them they paid (and offer to tell the host).
    %{"status" => status, "plus_ones" => plus || 0, "approval" => approval, "paid" => not is_nil(Map.get(r, :paid_at))}
  end

  def my_rsvp_map(_), do: nil

  @doc """
  WHEN THIS EVENT'S MEMORY LAST GREW, for the memories door's badge.

  An ordinary event: when its album last changed (`ArchiveActivity`'s stamp).

  A RUNNING series: when its latest round CLOSED, and nothing else. It is in
  memories from its first closed round (MEMORIES-PLAN §5), each close is one
  memory arriving, and it badges exactly once per round. The album stamp is
  ignored while it runs, because a photo added now belongs to the LIVE round
  (`Epochs.windows/2` slices on `created_at`), which is not in memories yet —
  counting it would light the door on every upload to a weekly.

  An ENDED series: the later of the two, so the final round's photos arrive
  once when it ends and the stamp never moves backwards.
  """
  def memories_stamp(build, album_at, rounds) do
    round_at =
      case rounds do
        %{"count" => n, "at" => at} when is_integer(n) and n > 0 -> at
        _ -> nil
      end

    cond do
      not is_binary(round_at) -> album_at
      not Autogenesis.Occurrence.ended?(build) -> round_at
      not is_binary(album_at) -> round_at
      later?(album_at, round_at) -> album_at
      true -> round_at
    end
  rescue
    _ -> album_at
  end

  defp later?(a, b) do
    with {:ok, x, _} <- DateTime.from_iso8601(a),
         {:ok, y, _} <- DateTime.from_iso8601(b) do
      DateTime.compare(x, y) == :gt
    else
      _ -> a > b
    end
  end

  # Whether the page asks its people anything – an answer, or a vote on the
  # day or the place. A substring read, not a decode: once per row of a list.
  defp asks_rsvp?(%{raw_code: raw}) when is_binary(raw), do: Regex.match?(~r/"type"\s*:\s*"(Rsvp|DatePoll|AvailabilityGrid|PlaceVote)"/, raw)
  defp asks_rsvp?(_), do: true

  # Single-build convenience: counts inline (1 query — fine for one build).
  def build_summary(build, role),
    do: build_summary(build, role, Autogenesis.Sandbox.collaborator_count(build.id))

  # `extra` carries the two facts only a LIST read can afford: the roster size
  # and the album stamp. Both are batched by `build_summaries/3` above and by
  # the friends-events list, which are the only two surfaces that draw cards.
  #
  # A SINGLE-BUILD CALLER SUPPLIES NEITHER, AND GETS `nil` FOR BOTH — not a
  # zero. There are two dozen of those call sites (a rename reply, a
  # visibility change, a join push) and none of them is drawing a who-line, so
  # fetching a roster for each would put back the N+1 the batches exist to
  # stop. `nil` means "not measured here" and the card leaves the line alone;
  # `0` would mean "nobody is outstanding", which is a claim, and on a row
  # refreshed by a rename it would be a false one.
  def build_summary(build, role, collaborator_count, pulse_row \\ :fetch, rsvp_counts \\ :fetch, extra \\ %{}) do
    rsvp_counts = if rsvp_counts == :fetch, do: Autogenesis.Rsvps.counts(build.id), else: rsvp_counts

    # An event with no RSVP asks nobody anything: a bake sale's buyers read
    # "2 to answer" on the host's home (WALK-LOG Journey 40, Found broken 6).
    outstanding =
      case Map.get(extra, :to_answer) || Map.get(extra, :roster_size) do
        n when is_integer(n) -> if asks_rsvp?(build), do: Autogenesis.Rsvps.outstanding(n, rsvp_counts), else: 0
        _ -> nil
      end

    # MEMORIES-PLAN §5 — THE CLOSED ROUNDS, which is what puts a RUNNING series
    # in memories. Unlike the roster this one IS read for a single-build
    # caller (`extra == %{}`, one Store read, recurring builds only): the
    # client replaces its row wholesale on an RSVP from the rail or a rename,
    # and a `nil` there would take a running series out of the grid until the
    # next list. A list caller that did not batch it (the friends' events —
    # never a memory) gets `nil`, meaning "not measured".
    rounds =
      case Map.fetch(extra, :rounds) do
        {:ok, r} ->
          r

        :error when map_size(extra) == 0 ->
          if Map.get(build, :lifecycle) == "recurring",
            do: Autogenesis.Epochs.closed_rounds_for([build]) |> Map.get(build.id)

        :error ->
          nil
      end

    %{
      "id" => build.id,
      "title" => build.title,
      "title_font" => build.title_font,
      "icon" => build.icon,
      "prompt" => build.prompt,
      "owner_id" => build.owner_id,
      "role" => role,
      "offer_first_invite" => role == "owner" && Map.get_lazy(extra, :offer_first_invite, fn ->
        MapSet.member?(Autogenesis.Invites.awaiting_first_invite([build.id]), build.id)
      end),
      "visibility" => build.visibility || "private",
      "door_domain" => Map.get(build, :door_domain),
      "team_id" => Map.get(build, :team_id),
      # Per-viewer pin (collaborator-row flag, populated by list_builds). Floats
      # the app to the top of the Public tab. False for owned/un-decorated builds.
      "pinned" => Map.get(build, :pinned) || false,
      # The viewer co-hosts it (list_builds/1): the rail offers them the host
      # tools their server gates allow.
      "is_cohost" => Map.get(build, :cohost) || false,
      # MEMORIES-PLAN §5 — this event reaches the viewer as a MEMORY ONLY: they
      # were at it and are no longer on it, so the tile and the memory view are
      # theirs and nothing else is. False for every build the launcher lists.
      "memory_only" => Map.get(build, :memory_only) || false,
      # RUN-IT-AGAIN — the event this one was run again from (nil for most).
      # No surface draws it yet; a later pass shows the lineage in Memories.
      "forked_from_id" => Map.get(build, :forked_from_id),
      # The custom address's slug. (The resolved address is NOT on summaries:
      # it reads the owner's handle, one query a row across a whole rail, and
      # no list surface shows it. build_detail and the join carry it.)
      "slug" => Map.get(build, :slug),
      "collaborator_count" => collaborator_count,
      # Declared multiplayer topology (nil until classified). Read-only for
      # clients — written server-side by the clarification/intake flows.
      # EVENTS PIVOT (time shapes): platform lifecycle
      # ("dated"|"recurring"|"tbd", nil = unclassified) +
      # its parameter (ISO date / cadence string).
      # Read-only for clients — written server-side (intake / owner lifecycle
      # edit / DatePoll lock-in, all via Sandbox.set_lifecycle).
      "lifecycle" => Map.get(build, :lifecycle),
      "lifecycle_param" => Map.get(build, :lifecycle_param),
      # The home rail's projection, computed HERE so every client paints the
      # same truth without reimplementing cadence math:
      #   lifecycle_next  ISO date the page is counting toward — the stored
      #                   date (dated / date-shaped goal), or the projected
      #                   next occurrence (recurring). nil when none: the
      #                   rail docks the row instead of placing it.
      #   lifecycle_label the human cadence line ("Weekly · Thu"); nil
      #                   except for recurring.
      "lifecycle_next" => lifecycle_next(build),
      "lifecycle_label" => lifecycle_label(build),
      # ROUND-DAY-PLAN: see round_day_fields/1.
      "day_by" => Autogenesis.Sandbox.Build.day_by(build),
      "day_tba" => Autogenesis.Occurrence.day_tba(build),
      "round_ends" => round_ends(build),
      # The open round's first day, where Set its day opens the calendar
      # (walk, Journey 33: "Set November's day" opened on October).
      "round_starts" => round_starts(build),
      # The open round's day by its own window ("November's day").
      "round_day" => Autogenesis.Occurrence.round_day(build),
      # SERIES-END §1: the declared last day of a repeat, and whether it has
      # run its course. BOTH are needed and neither replaces the other: the
      # date is what the page and the rail SAY ("until 19 Oct"), while `ended`
      # is the platform's own answer to "is it over", which is not the same as
      # today being past the end — a weekly ending on a Monday has no meeting
      # left from the Friday before. Projected rather than derived client-side
      # for the same reason lifecycle_next is: nobody else does cadence math.
      "lifecycle_end" => Map.get(build, :lifecycle_end),
      "ended" => Autogenesis.Occurrence.ended?(build),
      # MULTIDAY-PLAN §2: the span, projected like lifecycle_next so no client
      # compares dates. See span_fields/1.
      "last_day" => Autogenesis.Occurrence.last_day_iso(build),
      "span_day" => span_day(build),
      "range_label" => range_label(build),
      "over" => Autogenesis.PagePhase.past?(build),
      # The page's one declared headline stat, resolved server-side against
      # live state (see Autogenesis.Pulse). nil when the page declares none —
      # the rail then falls back to platform-known data only.
      "pulse" => pulse_text(build, pulse_row) || rsvp_headline(build, rsvp_counts),
      # HOST-PLAN §1d: the platform-owned RSVP counts (never generated
      # state). headcount = going + plus-ones.
      "rsvp_counts" => rsvp_counts_map(rsvp_counts),
      # UX-AUDIT-2 H5: the two columns that close answers, so the rail's
      # answer menu offers only what the server will take (after close:
      # "Can't" and clearing, never a new yes). The columns, not
      # `Rsvps.close_reason/2`: that reads the agenda and the owner's zone,
      # which is a query per row here. An event that has HAPPENED is not on
      # the rail at all, so the columns are the whole question for it.
      "rsvp_closed" => Map.get(build, :rsvp_closed) == true,
      "rsvp_deadline" => Map.get(build, :rsvp_deadline),
      # SHELL-PLAN §2 — THE CARD'S THIRD AND FOURTH FACTS.
      #
      # `place` is the venue NAME or "Online", never the street, never the
      # coordinates and never the join link: the rail has no viewer gate of
      # its own, so it may only carry what survives every gate. See
      # Autogenesis.Place, which owns that judgement for both engines.
      #
      # `outstanding` is the roster minus the answers — an aggregate over two
      # numbers a guest can already read off the page. Names are a different
      # question with a different gate and none of them reach this payload.
      "place" => Autogenesis.Place.line(build),
      "start_time" => Map.get(build, :start_time),
      "outstanding" => outstanding,
      # SHELL-PLAN §4: when this event's album last changed. The viewer's own
      # "last looked" rides the profile, and the client subtracts one from the
      # other — a badge is per-person and this fact is not.
      #
      # For a RUNNING series it is the moment its latest round CLOSED instead:
      # that close is the memory arriving, once per round, and a photo taken
      # during the live round is page activity rather than a new memory — see
      # `memories_stamp/3`.
      "memories_at" => memories_stamp(build, Map.get(extra, :memories_at), rounds),
      # THE MEMORY TILE'S COUNT (owner, Sep 29 2026): the photos and files in
      # the album everybody sees (`ArchiveActivity.album_stamps/1`). nil for a
      # single-build caller, which does not measure it.
      "memories_count" => Map.get(extra, :memories_count),
      # MEMORIES-PLAN §5 (owner, Sep 16 2026): how many rounds of this series
      # have CLOSED, and the day the latest one did. A series is in memories
      # from its first closed round while it still runs on the rail; the grid
      # dates its tile by `last_round_on`. nil on anything that is not
      # recurring, and nil when not measured (see `rounds` above).
      "rounds_closed" => rounds && rounds["count"],
      "last_round_on" => rounds && rounds["date"],
      # SHELL-PLAN §5: how far along a `tbd` event's scheduling decision is.
      # `%{"instrument" => "date_poll" | "slot_grid" | nil, "answered" => n,
      # "roster" => n}`, and nil on every event that is not deciding one.
      #
      # The ROSTER rides along rather than being left for the client to
      # subtract, because the client does not have it: `outstanding` above is
      # already the subtraction, and it is the RSVP's, not this one's. Two
      # different questions ("who is coming", "who has voted") whose numbers
      # would silently stand in for each other if the card had to guess.
      #
      # Same gate as `outstanding`: an aggregate, never a name.
      "scheduling" => scheduling_map(Map.get(extra, :scheduling), Map.get(extra, :roster_size)),
      # ANNOUNCE-PLAN §3: called off — the rail needs it to fold the row
      # rather than keep counting down to it.
      "cancelled" => not is_nil(Map.get(build, :cancelled_at)),
      "subject_model" => Map.get(build, :subject_model),
      # Paused-generation clarification (subject-model question); nil when
      # nothing is pending. Lets the launcher tile re-show the question after
      # a restart instead of sitting on "Building…" forever. The stored
      # "resume" args (user_context/attachments for the re-enqueue) are
      # server-only — stripped here so they never ride a channel payload.
      "pending_question" => public_pending_question(Map.get(build, :pending_question)),
      # explicit status field. Replaces the launcher's inference from
      # raw_code presence. Decoupling these means the launcher payload can
      # safely omit the AST without losing the "is this still generating?" signal.
      "status" => build_status(build),
      # UX-AUDIT-8 M2 – CAN THIS ONE BE TRIED AGAIN. The failure snackbar waits
      # for an open the host is actually present for, so it can be shown long
      # after the push that carried `retryable` has gone - it has to be able to
      # ask the row. A failure that was ours can be re-run; a decline cannot,
      # and offering Try again on one would be a button that cannot work.
      #
      # Spent only on the row that can use it, on the same terms as `card`
      # below: it is a Store read, and on nearly every rail the answer is zero
      # rows.
      "retryable" => build_status(build) == "failed" and Autogenesis.Builds.retryable?(build),
      # The event's share-card URL, but ONLY while it is still being made.
      # The wait screen watches that picture assemble, and a host who leaves it
      # and taps the row again has to be able to get back to it — the create
      # reply alone cannot serve that, since a reload has no reply to remember.
      # Signing is an HMAC, not a render, but it is still per row on a list
      # path, so it is spent only on the row that can use it (0 or 1, almost
      # always).
      "card" =>
        if(build_status(build) == "generating",
          do: Autogenesis.ShareCard.email_image_url(build)
        ),
      # CREATE-PLAN §3 — the setup facts, on the SAME terms as the card above
      # and for the same reason: a host who leaves the wait screen and taps the
      # in-flight row again has to get the confirm back, and a reload has no
      # push to remember. Spent only on the 0-or-1 rows that can use it, and
      # `SetupFacts.facts/1` is map reads over a row already in hand — no
      # query, so an ordinary home load pays nothing at all.
      "facts" =>
        if(build_status(build) == "generating", do: Autogenesis.SetupFacts.facts(build)),
      # WAIT-SCREEN FORM: the whole form, on the same 0-or-1-row terms.
      "form" =>
        if(build_status(build) == "generating",
          do: Autogenesis.SetupFacts.form(build, cohost_count(build.id))
        ),
      "inserted_at" => build.inserted_at,
      "updated_at" => build.updated_at
      # NOTE: raw_code is INTENTIONALLY omitted. The build channel's
      # build_detail/1 includes it for the miniapp screen. The launcher doesn't need it.
    }
  end

  @doc """
  CREATE-PLAN §3 — an event's SETUP FACTS, for the confirm on the wait screen.

  A separate payload from `build_summary/6` on purpose. The summary is drawn
  per row on every home load; this is drawn for exactly one build, the one
  being made, and only twice in its life (the naming beat and each correction).

  Both halves come from `Autogenesis.SetupFacts`, which is also what the desk's
  `details` row reads — so "what is still missing" cannot come to mean one
  thing on the wait screen and another on the desk an hour later.
  """
  def build_facts(build) do
    %{
      "build_id" => build.id,
      "facts" => Autogenesis.SetupFacts.facts(build),
      "form" => Autogenesis.SetupFacts.form(build, cohost_count(build.id)),
      "missing" => Autogenesis.SetupFacts.missing(build)
    }
  end

  # Co-hosts the host has named so far: those who have accepted, and those
  # still invited as co-hosts. The form shows a count, not the people — the
  # wait screen is for adding one, not managing the list.
  defp cohost_count(build_id) when is_integer(build_id) do
    import Ecto.Query

    accepted = length(Autogenesis.Sandbox.cohost_user_ids(build_id))

    pending =
      from(i in Autogenesis.Sandbox.Invite,
        where: i.build_id == ^build_id and i.as_cohost == true and i.status == "pending"
      )
      |> Autogenesis.Repo.aggregate(:count)

    accepted + pending
  rescue
    _ -> 0
  end

  defp cohost_count(_), do: 0

  defp surprise_detail(%{id: id}) when is_integer(id) do
    case Autogenesis.Surprise.get(id) do
      %{"name" => name} -> %{"name" => name}
      _ -> nil
    end
  end

  defp surprise_detail(_), do: nil

  def build_detail(build) do
    # PHASE-PLAN §1: the page's own phase and what each top-level section
    # weighs in it. Computed HERE, per request, exactly like lifecycle_next —
    # no AST rewrite, no draft, no version churn, and it turns over on its own
    # for pages that shipped months ago. `section_weights` is %{} whenever the
    # projection has nothing to say (host switched it off, no sections, or
    # nothing leads in this phase), which is the renderer's "change nothing".
    phase = Autogenesis.PagePhase.project(build)

    %{
      "id" => build.id,
      "title" => build.title,
      "title_font" => build.title_font,
      "icon" => build.icon,
      "prompt" => build.prompt,
      "owner_id" => build.owner_id,
      "raw_code" => build.raw_code,
      "visibility" => build.visibility || "private",
      # TEAMS-PLAN §1: the domain the "domain" rung opens to.
      "door_domain" => Map.get(build, :door_domain),
      # TEAMS-PLAN §2: the team hosting it (nil: its owner).
      "team_id" => Map.get(build, :team_id),
      # The claimed custom subdomain slug (nil until claimed), so the client can
      # show the current link and offer to edit it rather than re-claim.
      "slug" => Map.get(build, :slug),
      # The event's address as it is handed out, fresh on every build_updated
      # (a title rename moves it; a claimed custom address replaces it).
      "public_url" => Autogenesis.Addresses.url_for(build),
      # The join key — safe to serialize here: build_detail is only sent to
      # callers who already passed the tier table for this build.
      "share_token" => Map.get(build, :share_token),
      # Next-step suggestion chips (Edit Mode). [] when none.
      "suggestions" => Map.get(build, :suggestions) || [],
      # Declared multiplayer topology (nil until classified).
      # EVENTS PIVOT (time shapes): platform lifecycle
      # ("dated"|"recurring"|"tbd") + parameter; see
      # build_summary for the lifecycle_next/lifecycle_label contract.
      "lifecycle" => Map.get(build, :lifecycle),
      "lifecycle_param" => Map.get(build, :lifecycle_param),
      "lifecycle_next" => lifecycle_next(build),
      "lifecycle_label" => lifecycle_label(build),
      # GROUP-PICKS: the group is voting on the place (declared and not yet
      # settled). Event details draws its "the group picks" switch from this.
      "place_vote" => Autogenesis.GroupPicks.place_vote?(build),
      # ROUNDS-PLAN §1/§2: the host's moved next occurrence (nil = the
      # cadence's own day), whether the projected next is that override,
      # and the round the event is on (archived rounds + 1; 1 for a page
      # without epochs, whose "round" is simply its life).
      "next_date" => Map.get(build, :next_date),
      "next_is_override" => Autogenesis.Occurrence.overridden?(build),
      # ROUND-DAY-PLAN, as build_summary, plus the called-off rounds still to
      # come (Event details lists them, so a host can see what is off).
      "day_by" => Autogenesis.Sandbox.Build.day_by(build),
      "day_tba" => Autogenesis.Occurrence.day_tba(build),
      "round_ends" => round_ends(build),
      # The open round's first day, where Set its day opens the calendar
      # (walk, Journey 33: "Set November's day" opened on October).
      "round_starts" => round_starts(build),
      # The open round's day by its own window ("November's day").
      "round_day" => Autogenesis.Occurrence.round_day(build),
      "off_dates" => off_dates(build),
      # SERIES-END §1, same pair as build_summary.
      "lifecycle_end" => Map.get(build, :lifecycle_end),
      "ended" => Autogenesis.Occurrence.ended?(build),
      "last_occurrence" => Autogenesis.Occurrence.last_occurrence_iso(build),
      # MULTIDAY-PLAN §2, same four as build_summary.
      "last_day" => Autogenesis.Occurrence.last_day_iso(build),
      "span_day" => span_day(build),
      "range_label" => range_label(build),
      "over" => phase.phase == "after",
      # PAST-PLAN: added after it happened – a record, not a plan. Make it
      # yours and Settings keep to what a night that already happened has
      # (owner, Sep 27 2026).
      "retro" => Autogenesis.Attendance.retro?(build),
      "round" => round_number(build),
      # Whether "Past rounds" has anything in it – a called-off night counts
      # and takes no round number (`Epochs.past?/2`).
      "has_past_rounds" => Autogenesis.Epochs.past?(build.id),
      "round_label" => round_label(build),
      # The event's own moment (before | during | after) – for words, such as
      # a shell's "It's today". Which PAGE shows is "page" below.
      "page_phase" => phase.phase,
      # COMPONENT-CONTRACT-PLAN §1: the page a viewer sees, before | after.
      "page" => Map.get(phase, :page) || "before",
      # OCCASION-PLAN §1: what the platform reads each section as ABOUT —
      # `%{nid => role}`, absent for sections that resolve to nothing. Drives
      # the page's jump bar; a declared `role` wins over inference, and
      # inference only speaks when it is unambiguous.
      "section_roles" => Map.get(phase, :section_roles) || %{},
      # COMPONENT-CONTRACT-PLAN §1: the tabs the host is offered in edit
      # mode, one per page (Plans, Memories). Each tab draws its own screen.
      "host_tabs" => Map.get(phase, :host_tabs) || ["before", "after"],
      # UX-AUDIT-6 M5: why a guest's copy differs from the host's – the phase
      # tabs offer "As a guest" only when this is not empty.
      "guest_view" => AutogenesisWeb.BuildChannel.Preview.differences(build),
      "pulse" => pulse_text(build, :fetch) || rsvp_headline(build, Autogenesis.Rsvps.counts(build.id)),
      "rsvp_counts" => rsvp_counts_map(Autogenesis.Rsvps.counts(build.id)),
      # HOST-PLAN §2: the event details the platform acts on (hub card,
      # .ics, share card, the Rsvp primitive). Read-only for clients —
      # written through set_event_details / the create payload only.
      "details" => details_map(build),
      # GAP-PLAN A4: the first-person invite the host's share sheet sends
      # with the link. The owner's own words when they wrote some (the
      # "share_text" Store row), else the platform default for the page's
      # time shape (Autogenesis.ShareCopy) — computed HERE so the share
      # sheet, the OG description and the card all say the same thing.
      "share_text" => share_text(build),
      "share_text_custom" => custom_share_text(build.id) != nil,
      # GAP-PLAN E2: the add-to-calendar link; nil when the event has no
      # calendar shape (ongoing, tbd, goal without a deadline).
      "ics_url" => ics_url(build),
      # ANNOUNCE-PLAN §3: called off. Every surface that draws the event asks
      # this before anything else — the page's banner, the RSVP block, the
      # rail row. The reason is the host's own words and travels with it (nil
      # when they gave none; Mimi never invents one).
      "cancelled" => not is_nil(Map.get(build, :cancelled_at)),
      "cancelled_at" => Map.get(build, :cancelled_at),
      # The days a series called off, ISO – what a claim list's items on
      # those days read as off (F91; the server refuses their fills).
      "skipped_dates" => Map.get(build, :skipped_dates) || [],
      "cancelled_reason" => Map.get(build, :cancelled_reason),
      # WALKS-37-40-PLAN §5: who it is a surprise for – the NAME only, for
      # the quiet line above the page ("Don't share this link with Elena").
      # The address stays with the hosts (`get_surprise`). nil on every other
      # event.
      "surprise" => surprise_detail(build),
      # ANNOUNCE-PLAN §2: the calendar SEQUENCE, so a client can tell whether
      # the .ics someone is holding is still the current one.
      "revision" => Map.get(build, :revision) || 0,
      # VISUAL-PLAN: the event's generated artwork, composed per surface and
      # sent with its ROLE NAMES still in place. The client substitutes colors
      # from DesignTokens, which is authoritative for the page — that is what
      # makes a theme swap a repaint rather than a regenerate, and what makes
      # dark mode work without a second motif. nil for an event with no motif,
      # which is every event created before this shipped.
      "motif" => motif_map(build),
      # EVENT-IMAGE-PLAN §3/§4 — everything about the top of the event that is
      # NOT the artwork: which variant is in force, how tall the band is, and
      # the host's own picture when they chose one. Separate from "motif"
      # because an event can have a picture and no motif at all, and because
      # the variant is a fact about the EVENT — one place it comes from.
      "artwork" => Autogenesis.Motif.artwork(build),
      # MOTION-PLAN §11 — the PAGE GROUND: the light in the room the page is
      # standing in, as against the motif, which is its clothing. One of three
      # (an explicit backdrop image, the event's own cover blurred, or art
      # composed from the event's palette) and `Autogenesis.Ground` settles
      # WHICH so the two engines cannot disagree about it. nil means the host
      # asked for a flat page.
      "ground" => ground_map(build),
      # SHAREABLES: the three pictures of this event, as URLs the client can
      # show and save. All three are credential-free by construction and none
      # is an access key - the same class as "ics_url" above, which is why
      # they are not gated on the viewer either.
      #
      # NOTE the card here is the SIGNED image route, not /share/card/. That
      # one deliberately serves the generic brand card for anything off the
      # link/public rung, which is right for a crawler and wrong for a preview
      # shown to the host of a private event, who would see Mimi's own card
      # where their event should be.
      "shareables" => %{
        "poster" => Autogenesis.SharePoster.poster_url(build),
        "poster_filename" => Autogenesis.SharePoster.filename(build),
        # MEDIA-AUDIT U3 – the printable flyer, with a QR code, on two papers.
        "flyer_a4" => Autogenesis.SharePoster.flyer_url(build, :a4),
        "flyer_letter" => Autogenesis.SharePoster.flyer_url(build, :letter),
        "flyer_a4_filename" => Autogenesis.SharePoster.filename(build, :a4),
        "flyer_letter_filename" => Autogenesis.SharePoster.filename(build, :letter),
        "card" => Autogenesis.ShareCard.email_image_url(build),
        "link" => Autogenesis.Addresses.url_for(build)
      },
      # GAP-PLAN C2 (the floor metric): should the owner's client send a
      # first-paint capture of this build? Server-decided sampling (every
      # Nth build id) so the choice is cheap, deterministic and tunable.
      "floor_sample" => false,
      "subject_model" => Map.get(build, :subject_model),
      "collaborator_count" => Autogenesis.Sandbox.collaborator_count(build.id),
      "inserted_at" => build.inserted_at,
      "updated_at" => build.updated_at
    }
  end

  defp starts_at(build) do
    case Autogenesis.Occurrence.next(build) do
      %Date{} = d ->
        case Autogenesis.Zone.start_instant(build, d) do
          %DateTime{} = dt -> DateTime.to_iso8601(dt)
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @doc "The event-details columns as the client reads them (HOST-PLAN §2)."
  def details_map(build) do
    %{
      "start_time" => Map.get(build, :start_time),
      "end_time" => Map.get(build, :end_time),
      # UX-AUDIT H1: `$context.event.when`, composed once here (the floor's
      # precedent) so the client never does date, time or cadence arithmetic.
      "when_phrase" => Autogenesis.ShareCopy.when_phrase(build),
      "location" => Map.get(build, :location),
      "cost_per_person" => decimal_to_string(Map.get(build, :cost_per_person)),
      "cost_currency" => Map.get(build, :cost_currency),
      "capacity" => Map.get(build, :capacity),
      "plus_ones_max" => Map.get(build, :plus_ones_max),
      "rsvp_deadline" => Map.get(build, :rsvp_deadline),
      "rsvp_closed" => Map.get(build, :rsvp_closed) == true,
      # ALERTS-PLAN §2.6: whether the room takes replies. Sent to EVERYONE,
      # not just hosts — a guest whose composer is missing is owed the reason,
      # and a chat box that silently refuses reads as broken.
      "chat_closed" => Map.get(build, :chat_closed) == true,
      # UX-AUDIT M2: where guests' replies to event emails go – the owner's
      # own inbox when true, else back into Mimi.
      "replies_to_host" => Autogenesis.EmailReplies.to_host?(build.id),
      # Guest privacy + who the event is shown to (third pass) — the sheet
      # reads BOTH from here; they were saved fine and never read back, so
      # the picker always reopened on the defaults.
      "guest_privacy" => Map.get(build, :guest_privacy) || "open",
      # OCCASION-PLAN §2: the LIST gate, and the address's time term. Both
      # are sent RAW — `guest_list` nil means the host has not separated the
      # two, and the sheet must show "same as the address" rather than
      # silently pre-selecting the resolved value and writing it back on the
      # next save. `guest_list_effective` is what is actually in force.
      "guest_list" => Map.get(build, :guest_list),
      "guest_list_effective" => Autogenesis.GuestPrivacy.list_level(build),
      # THE THIRD GATE: whether a photograph waits for the host before other
      # guests see it. Sent to everyone rather than hosts only, because a guest
      # whose picture is not on the wall yet deserves to be told why — silence
      # there reads as a broken upload.
      "photo_approval" => Map.get(build, :photo_approval) == true,
      "photo_drop" => Map.get(build, :photo_drop) != false,
      "guest_photos" => Map.get(build, :guest_photos) == true,
      # CHECK-IN: to everyone, because a guest's own code is drawn off it.
      "check_in" => Map.get(build, :check_in) == true,
      "check_in_public" => Map.get(build, :check_in_public) == true,
      # DAYS-AND-SLOTS-PLAN §A: each day of a several-day event with what the
      # host chose for it (its own door, its own limit) – [] on one day. To
      # everyone: a day's limit is what the guest's "Which days?" chip reads.
      "per_day" => Autogenesis.PerDay.payload(build),
      "reveal_at" => Map.get(build, :reveal_at),
      # The guest list's own reveal (Sep 27 2026), beside the address's.
      "list_reveal_at" => Map.get(build, :list_reveal_at),
      # How to get in once you are there. Behind the ADDRESS gate, blanked by
      # GuestPrivacy.gate_detail/3 for a viewer it does not admit.
      "arrival_note" => Map.get(build, :arrival_note),
      "share_with" => Map.get(build, :share_with) || "none",
      # PUBLIC-MEMORIES-PLAN: the host's memory switch as it stands (the
      # default when they never set it), and whether they did set it. To
      # everyone, because a guest's own "on my profile" follows it.
      "memory_public" => Autogenesis.PublicMemories.public?(build),
      "memory_public_set" => is_boolean(Map.get(build, :memory_public)),
      # OCCASION-PLAN §3: who is shown it by NAME, and who may bring someone.
      "open_to_ids" => Map.get(build, :open_to_ids) || [],
      "invite_policy" => Map.get(build, :invite_policy) || "members",
      # VIRTUAL-PLAN §1: where the ATTENDEES are (in_person | virtual | hybrid),
      # nil for every event that has not said. `join_url` is sent RAW here and
      # narrowed by GuestPrivacy.gate_detail/3 for a viewer past the gate but
      # short of the floor — the same shape `arrival_note` follows, and
      # `join_locked` says which of "not yet" and "answer first" is holding it.
      "channel" => Map.get(build, :channel),
      "join_url" => Map.get(build, :join_url),
      # CALLS-PLAN §2.5: the service's name, ungated (the link itself is not).
      "join_service" => Autogenesis.JoinLinks.service_name(Map.get(build, :join_url)),
      # SETTINGS-PLAN §4: how the event takes money (nil | "chip_in") and
      # whether a guest's spot waits for it. To everyone: the RSVP a guest
      # answers draws its Chip in button off these.
      "payment" => Map.get(build, :payment),
      "payment_required" => Autogenesis.Payment.required?(build),
      # VIRTUAL-PLAN §M2: the event's own clock, or nil for floating. The
      # SHEET reads it; the per-viewer projection of every time into the
      # viewer's own zone is the expensive half of M2 and is deliberately not
      # built — a wrong calendar entry is the damaging failure, and that one
      # is fixed in the .ics.
      "time_zone" => Map.get(build, :time_zone),
      # UX-AUDIT-2 M2: THE START AS AN INSTANT, when the event has a clock and
      # a time – the next occurrence's start in UTC. The page's Join card read
      # the host's wall time as the VIEWER's local time, so a London guest of a
      # 7 PM Chicago book club saw "Happening now" at 7 PM London, six hours
      # early; and the page could not add "1 AM for you". Both now read this.
      # nil for a floating time, which is the in-person reading.
      "starts_at" => starts_at(build),
      # CARE-PLAN §2a: where it happens (outdoor | indoor | mixed | unknown).
      "setting" => Map.get(build, :setting) || "unknown",
      # ROUNDS-PLAN §2: when a round ends by itself ("next_day" | "manual").
      "round_reset" => Map.get(build, :round_reset) || "next_day",
      # SKELETON §2: the occasion's shape. Falls back to the shape the time
      # shape implies, so a pre-pivot page still reads as something rather
      # than leaving the host's chips blank.
      "archetype" => Autogenesis.Archetype.for_build(build),
      # SKELETON §6: what done looks like. `outcome_kind` is what the host
      # chose; `outcome_kind_effective` is what is actually in force once the
      # shape's default is applied, so the sheet can show the fallback
      # selected without writing it to the row.
      "outcome_kind" => Map.get(build, :outcome_kind),
      "outcome_kind_effective" => Autogenesis.Outcome.kind_for(build),
      "outcome_target" => Map.get(build, :outcome_target),
      # THE FLOOR, twice: the raw value for the host's own editor, and the
      # rendered phrase for `$context.event.floor`, which a page binds. The
      # phrase is composed HERE rather than on the client because the units
      # follow outcome_kind and that is a server fact.
      "outcome_floor" => Map.get(build, :outcome_floor),
      "outcome_floor_phrase" => Autogenesis.Outcome.floor_phrase(build) || "",
      # CARE-PLAN §2c: the cached world readers (weather/daylight/air/
      # collisions) — for the details card's forecast line. %{} outside the
      # 7-day window or before the sweeper's first pass.
      "conditions" => Autogenesis.Conditions.for_build(build)
    }
  end

  defp round_label(build) do
    page =
      case Jason.decode(Map.get(build, :raw_code) || "") do
        {:ok, %{} = ast} -> Autogenesis.Epochs.label(ast)
        _ -> nil
      end

    Autogenesis.Occurrence.round_label(build, page)
  rescue
    _ -> "Round"
  end

  defp round_number(build), do: Autogenesis.Epochs.round_number(build.id)

  defp decimal_to_string(%Decimal{} = d), do: Decimal.to_string(Decimal.normalize(d), :normal)
  defp decimal_to_string(nil), do: nil
  defp decimal_to_string(other), do: to_string(other)

  defp rsvp_counts_map(%{} = c) do
    %{
      "going" => c.going,
      "maybe" => c.maybe,
      "no" => c.no,
      "headcount" => c.headcount,
      "responded" => c.responded
    }
  end

  defp rsvp_counts_map(_), do: rsvp_counts_map(Autogenesis.Rsvps.counts([]))

  # "12 going" when the page declares no pulse — platform-known data only.
  defp rsvp_headline(build, counts) do
    Autogenesis.Rsvps.headline(counts, Map.get(build, :capacity))
  rescue
    _ -> nil
  end

  @doc """
  The /share/ics URL ANYONE may use for a build, or nil.

  Only an event anyone with the link can open has one (`ShareController.
  share_view/2`). On a private event the unsigned link was a 404 – on the
  RSVP snackbar, the details sheet and in every change email – so there it is
  nil, and each admitted viewer gets their own signed link from
  `GuestPrivacy.ics_url_for/2` instead (PRODUCT-FLOW "Invite links that don't
  quite work"). nil too when the event has nothing to put on a calendar.
  """
  def ics_url(build) do
    if Map.get(build, :visibility) == "link", do: ics_base(build)
  end

  @doc "The calendar URL before any visibility or viewer rule: nil only with no calendar shape."
  def ics_base(build) do
    if Autogenesis.EventIcs.render(build) do
      AutogenesisWeb.Endpoint.url() <> "/share/ics/#{Map.get(build, :share_token) || build.id}.ics"
    end
  rescue
    _ -> nil
  end

  @doc """
  The invite text for a build: the owner's custom line when set, else the
  per-lifecycle default. Single-build paths only (two Store reads + one
  owner lookup).
  """
  def share_text(build) do
    case custom_share_text(build.id) do
      text when is_binary(text) ->
        text

      _ ->
        host =
          case build.owner_id && Autogenesis.Accounts.get_user(build.owner_id) do
            %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
            _ -> nil
          end

        Autogenesis.ShareCopy.invite_text(
          build,
          host,
          pulse_text(build, :fetch) || rsvp_headline(build, Autogenesis.Rsvps.counts(build.id)),
          # FACTS-HANDOFF §2: the host's own line about the event, which until
          # now the invite was the only thing that could not see.
          Autogenesis.Pitch.of(build)
        )
    end
  rescue
    _ -> Autogenesis.ShareCopy.invite_text(build, nil, nil)
  end

  defp custom_share_text(build_id) do
    case Autogenesis.Sandbox.Store.get_raw(build_id, "share_text", nil) do
      %{"text" => t} when is_binary(t) and t != "" -> t
      _ -> nil
    end
  end

  def full_state(
        %{
          build: build,
          ast: ast,
          state: state,
          versions: versions,
          latest_index: idx,
          effects: effects
        } = result
      ) do
    %{
      build: build_detail(build),
      ast: ast,
      state: state,
      # Which surface namespace `state` belongs to ("internal" |
      # "external") — the client keys its per-surface state cache off this.
      # Present on every load_state result; "internal" for legacy callers.
      surface: Map.get(result, :surface, "internal"),
      # Per-client defaults extracted from on_mount's $local writes. The
      # client seeds only keys it doesn't already have (drafts survive).
      initial_local: Map.get(result, :initial_local, %{}),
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
      latest_index: idx,
      effects: effects(effects)
    }
  end

  # The wire shape of a pending clarification: everything EXCEPT the server-only
  # "resume" args (user_context may carry coords; attachments carry upload keys).
  def public_pending_question(nil), do: nil
  def public_pending_question(%{} = q), do: Map.delete(q, "resume")
  def public_pending_question(_), do: nil

  defp build_status(build) do
    case build.raw_code do
      nil -> "generating"
      "" -> "generating"
      "bad_code" -> "failed"
      _ -> "ready"
    end
  end

  # one_effect(_) -> nil for unknown tuples, so serialize-and-drop bugs surface
  # as nils in the reply. Filter them: a nil entry crashes/skips client-side and
  # tells nobody, which is exactly the drift this list already shipped once —
  # see the start_timer note below.
  def effects(effects) when is_list(effects),
    do: effects |> Enum.map(&one_effect/1) |> Enum.reject(&is_nil/1)

  def effects(_), do: []

  # The executor emits a 4-TUPLE ({:start_timer, action_id, ms, ticks_remaining})
  # since the durable tick budget landed. This clause matched only the
  # pre-budget 3-tuple, so every start_timer fired from a BUTTON (the
  # dispatch_action ack path, which serializes through here) fell through to
  # one_effect(_) -> nil and the client never scheduled the tick — stopwatches
  # only appeared to work from on_mount, where build_channel's push path
  # (effect_event/effect_payload) had been updated to the 4-tuple. The 3-tuple
  # clause stays as a fallback for any legacy emitter. ticks_remaining rides
  # along so the client can skip scheduling a dispatch the server would refuse.
  defp one_effect({:start_timer, action_id, ms, remaining}),
    do: %{type: "start_timer", action_id: action_id, interval_ms: ms, ticks_remaining: remaining}

  defp one_effect({:start_timer, action_id, ms}),
    do: %{type: "start_timer", action_id: action_id, interval_ms: ms}

  defp one_effect({:stop_timer, action_id}),
    do: %{type: "stop_timer", action_id: action_id}

  defp one_effect({:haptic, pattern}),
    do: %{type: "haptic", pattern: pattern}

  defp one_effect(:scroll_to_top),
    do: %{type: "scroll_to_top"}

  defp one_effect({:scroll_to, anchor}),
    do: %{type: "scroll_to", anchor: anchor}

  defp one_effect({:toast, message, variant}),
    do: %{type: "toast", message: message, variant: variant}

  # Toast with an action button (e.g. "Undo"). opts carries action_label/
  # action_id/action_payload; the client renders a SnackBarAction that dispatches.
  defp one_effect({:toast, message, variant, opts}) when is_map(opts),
    do:
      Map.merge(%{type: "toast", message: message, variant: variant}, %{
        action_label: opts["action_label"],
        action_id: opts["action_id"],
        action_payload: opts["action_payload"]
      })

  defp one_effect({:copy, text}),
    do: %{type: "copy", text: text}

  defp one_effect({:open_url, url}),
    do: %{type: "open_url", url: url}

  defp one_effect({:navigate, screen, params}),
    do: %{type: "navigate", screen: screen, params: params}

  defp one_effect({:export, filename, content}),
    do: %{type: "export", filename: filename, content: content, mime: "text/csv"}

  defp one_effect({:share_sheet, text, url}),
    do: %{type: "share_sheet", text: text, url: url}

  defp one_effect({:celebrate, style}),
    do: %{type: "celebrate", style: style}

  # CAPABILITY LAYER (Phase 5): a resolved mediated capability (pay/contact/…)
  # carries its full client map already (string keys). Pass it through.
  defp one_effect({:capability, m}) when is_map(m), do: m

  defp one_effect(_), do: nil

  # ---- lifecycle rail projection (events pivot: time shapes) ---------------
  # The ISO date a page is counting toward, or nil when it has none (the rail
  # docks those rows under Today instead of placing them). Server-computed so
  # cadence math exists once — the client never reimplements Cadence. UTC
  # "today" is the anchor: a rail that is a few hours ahead for a viewer near
  # the date line self-corrects on the next fetch, which is cheaper than
  # per-viewer projection on a list payload.
  # ROUNDS-PLAN §1: ONE projection for every consumer (Autogenesis.Occurrence)
  # — the stored date, the host's moved next occurrence, or the cadence's
  # own day. A goal param that parses as a date is a deadline and earns a
  # river position; a numeric target does not (the row docks with progress).
  defp lifecycle_next(build), do: Autogenesis.Occurrence.next_iso(build)

  # ROUND-DAY-PLAN — the three facts a day that is not fixed needs on the
  # client, projected here so no client works a round out:
  #   day_by      "guests" | "host" where a day is still open, nil elsewhere
  #   day_tba     "week" | "month" (a series' open round with no day yet),
  #               "date" (a one-off its host will announce), nil
  #   round_ends  ISO last day of that open round – where the rail places the
  #               row ("THIS WEEK"), since it has no day of its own to sit on
  defp round_starts(build) do
    case Autogenesis.Occurrence.tba_window(build) do
      {first, _last} -> Date.to_iso8601(first)
      _ -> nil
    end
  end

  defp round_ends(build) do
    case Autogenesis.Occurrence.tba_window(build) do
      {_first, last} -> Date.to_iso8601(last)
      _ -> nil
    end
  end

  defp off_dates(build) do
    today = Date.to_iso8601(Date.utc_today())
    build |> Map.get(:skipped_dates) |> List.wrap() |> Enum.filter(&(is_binary(&1) and &1 >= today)) |> Enum.sort()
  end

  # MULTIDAY-PLAN §2. The span as the app reads it, so no client compares
  # dates:
  #   last_day     ISO last day of a several-day event; nil = one day
  #   span_day     [n, of] on a day inside a several-day event ("Day 2 of
  #                3"); nil outside it or on a one-day event
  #   range_label  "Fri, Oct 3 – Sun, Oct 5"; nil on a one-day event, whose
  #                clients already format their single date
  #   over         the platform's "has it happened?" – PagePhase's `after`,
  #                which knows a trip is not over on day two. The rail and
  #                the memories wall read THIS instead of comparing the start
  #                date against today.
  defp span_day(build) do
    # In the EVENT's day, not UTC (audit review, Sep 19 2026): this is what the
    # rail prints, and it used to roll over at UTC midnight while the event's
    # own page counted from the device – so a Friday evening in Chicago read
    # "Day 2 of 3" on one surface and "Day 1 of 3" on the other.
    case Autogenesis.Occurrence.day_of_span(build, Autogenesis.Occurrence.event_today(build)) do
      {n, of} -> [n, of]
      _ -> nil
    end
  end

  defp range_label(build) do
    if Autogenesis.Occurrence.multi_day?(build), do: Autogenesis.Occurrence.range_words(build)
  end

  # Nominal composition sizes. The client draws both with BoxFit.cover, so
  # these set the artwork's PROPORTIONS, not its resolution — an SVG has none.
  @motif_bg_size 1200

  @doc """
  The artwork payload for one event: every surface composed, role names intact.

  PUBLIC because the PREVIEWS need the same thing. A template preview and a
  public-build preview both render the page through the ordinary renderer, and
  both were sending everything about the event except the picture at the top of
  it — so a host chose a template from a gallery card that had artwork and a
  preview that did not. One composition, three doors.

  Takes anything that answers `Map.get/2` for the motif fields, which is what
  lets the template preview hand it a template rather than a build.
  """
  def motif_map(build) do
    with %{} = raw <- Map.get(build, :motif),
         {:ok, spec} <- Autogenesis.Motif.parse(raw) do
      # EVENT-IMAGE-PLAN §3 — the variant sets both how loud the hero is and
      # what SHAPE it is composed in, and the drawn height travels with it: a
      # composition whose proportions disagree with the box the client draws it
      # into is cropped by BoxFit, and nobody can see why.
      variant = Autogenesis.Motif.variant_for(build)
      {hero_w, hero_h, _drawn} = Autogenesis.Motif.hero_geometry(variant)

      background =
        Autogenesis.Motif.svg_for(spec, :background, @motif_bg_size, @motif_bg_size, variant)

      hero = Autogenesis.Motif.svg_for(spec, :hero, hero_w, hero_h, variant)
      motion = Autogenesis.Motif.motion_for(spec, variant)

      if is_nil(background) and is_nil(hero) and variant not in ["none", "photo"] do
        nil
      else
        # The palettes travel with the artwork: role names resolve from the
        # client's own DesignTokens, but a motif's OWN colors are its own, and
        # the client picks the light or dark set by the brightness it is
        # actually rendering in.
        #
        # An event set to "none" still sends this map with both surfaces empty.
        # The artwork is not gone, it is put away — and the host needs
        # something to switch back FROM.
        %{
          "id" => spec["id"],
          "background" => background,
          "hero" => hero,
          # MOTION-PLAN §11 — the figure on its own, for the effect layer, and
          # HOW this drawing moves. Both are properties of the DRAWING; whether
          # an event runs them is `theme.motion`, which the client reads from
          # its own tokens. nil for every motif that declares no motion, which
          # is most of them and all of the ones on disk before this shipped.
          # EVENT-PAGE-PLAN §2: Bold moves by default (Motif.motion_for/2).
          "effect" => if(motion, do: Autogenesis.Motif.svg_for(spec, :effect, 200, 200, variant)),
          # The banner's figure on its own, whole, at its own proportions –
          # the client fits the one closest to the banner's shape and draws
          # no tile behind it (Motif.hero_figures/2). `hero` stays for a
          # motif with no figure, and for an app from before this.
          "figures" => Autogenesis.Motif.hero_figures(spec, variant),
          "motion" => motion,
          "display" => Autogenesis.Motif.display_for(spec, build),
          # What the host set (size, place, tilt), for Make it yours' rows.
          "display_style" => Autogenesis.Motif.Display.sanitize_style(Map.get(build, :motif_display_style)),
          "palette" => spec["palette"] || %{},
          "palette_dark" => spec["palette_dark"] || %{}
        }
      end
    else
      _ -> nil
    end
  rescue
    e ->
      require Logger
      Logger.warning("Motif serialize failed for build #{Map.get(build, :id)}: #{inspect(e)}")
      nil
  end

  @doc """
  MOTION-PLAN §11 — the page ground, or nil for a flat page.

  A thin door on `Autogenesis.Ground.for_build/1`, wrapped the same way
  `motif_map/1` is: the ground is DECORATION, so a build whose theme or cover
  is half-written renders without it rather than failing to serialize at all.
  """
  def ground_map(build) do
    Autogenesis.Ground.for_build(build)
  rescue
    e ->
      require Logger
      Logger.warning("Ground serialize failed for build #{Map.get(build, :id)}: #{inspect(e)}")
      nil
  end

  defp lifecycle_label(build), do: Autogenesis.Occurrence.label(build)

  # The cached pulse text (Autogenesis.Pulse). Batch callers hand the
  # prefetched Store row in; :fetch reads it inline (1 query, single-build
  # paths only).
  defp pulse_text(build, :fetch),
    do: pulse_text(build, Autogenesis.Sandbox.Store.get_raw(build.id, "pulse", nil))

  defp pulse_text(_build, %{"text" => text}) when is_binary(text), do: text
  defp pulse_text(_build, _), do: nil

  # ============================================================================
# NOTES
# ============================================================================
# collaborator_count is queried per-build via Sandbox.collaborator_count/1.
# For a 50-item Your-apps list that's 50 extra COUNT queries per call.
# That's fine today, but if list_builds gets called frequently on big
# accounts, denormalize: add a `collaborator_count` integer column to
# `builds` and maintain it via increment/decrement in
# Sandbox.invite_collaborator and Sandbox.remove_collaborator.
# ============================================================================

end
