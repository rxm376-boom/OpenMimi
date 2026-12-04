defmodule Autogenesis.Room do
  @moduledoc """
  ALERTS-PLAN §2 — THE EVENT'S OWN VOICE IN THE GROUP CHAT.

  Three surfaces answer three questions: the group chat answers WHAT HAPPENED
  TO US, the bolt answers WHAT REACHED ME, the desk answers WHAT NEEDS DOING.
  A fact belongs to exactly one of them, and this module owns the first.

  ## The rule

  Deterministic platform facts post themselves; anything a model wrote needs a
  tap. Neither rule the pivot holds firm is weakened by that. Nothing in the
  room answers back, so there is still no interlocutor. And "a guest only ever
  gets host-approved words" protects against a model's JUDGEMENT reaching
  guests unread — a fact the page already shows carries none.

  The precedent is the COUNTDOWN, not `Announce`. Announce's words are
  deterministic but the host still taps Send; the arc is the thing that
  already reaches guests untapped, with one switch and no approval, and
  `ArchiveActivity` already rides that switch. So the room's kinds are switch
  rows in "Runs by itself" beside it, and not a new settings screen.

  ## Identical for every reader, which is a hard rule

  No per-user copy, ever: not a personalised suffix, not "only you can see
  this". A message in a shared room whose text differs per reader destroys the
  room's contract — nobody can tell what anybody else saw — and identical text
  is what makes host-approved words auditable. That is why nothing here takes
  a viewer, and why anything that would need a per-person sentence is not a
  room message at all.

  ## THE ADMISSION TEST for the table below

  A kind may enter the room only if a guest could already read the same fact
  off the page they are on, under the gates that page applies. That is the
  invariant, and it is stronger than a headcount floor: `GuestPrivacy` leaves
  COUNTS visible at every level and takes NAMES away, so an aggregate is
  admissible and "waiting on Ana" is a desk row for ever. Nothing here ever
  takes a name — `line/2`'s arguments are numbers, dates and the page's own
  declared strings, which is the shape of the guard rather than a promise
  about it.

  The `floor` in the table is therefore a NOISE control, not the privacy rule.
  On an event with four people the room is redundant more often than it is
  useful, and a room nobody reads is worse than a room that says less.

  ## Two entry points, and the difference matters

    * `say/3` — a fact that HAPPENED. The caller hands it over at the moment
      it happened and it posts. Used by the change notice, a date locked in, a
      round opening, photos landing.
    * `signal/2` — a count that SETTLED. Debounced per build and kind, and the
      job then reads the number from whoever owns it. Somebody claiming six
      things is one thing that happened, and ten RSVPs in a minute is one
      count.

  Either way this module is a POSTER, not a watcher. It never re-derives a
  fact: `Announce` owns the words for a change, `ArchiveActivity` owns the
  photo delta and the stamp behind it, `Rsvps` owns the counts. A second
  derivation of any of those is how a counted announcement comes to sit one
  number behind itself for ever, which this codebase has paid for once
  already.

  ## What is NOT here, and why

  ALERTS-PLAN §2.3 lists `agenda` among the eligible kinds and it is not in
  the table. The platform has no signal for "the running order changed" — the
  agenda is a POINTER into the tree, so the only way to notice would be to
  hash it on every swap and keep the hash, which is the second derivation of
  somebody else's fact that this module refuses everywhere else. The agenda
  already reaches guests through the day-of push and the .ics, which own it.
  When the tree grows an honest change signal, this is a table row and a
  clause.

  ## The room is its own ledger

  Dedup and the daily cap read `build_messages`, not a Store row. Every post
  carries a `marker` naming the exact fact it announced, so "has this been
  said" is a question about the room. Four once-only mechanisms already exist
  in this codebase and are on record as drifting; this is deliberately not the
  fifth.
  """

  require Logger

  alias Autogenesis.{Announce, BuildMessages, Claims, Rsvps, Sandbox}

  @off_key "room_off"

  # A hard cap per day, for §2.5's reason: a room nobody reads is worse than a
  # room that says less. `capped: false` exempts the change notice, because an
  # event that moved twice and was then called off has to be able to say so.
  @daily_cap 6

  # ── the eligibility table ──────────────────────────────────────────────────
  #
  # A per-KIND decision, made once, here, read by the poster AND by the tests —
  # never per event and never in prose. `title`/`detail`/`cadence` are the
  # host's switch row in "Runs by itself".
  @kinds [
    {"announce",
     %{
       guest: "Mimi posts in the chat when the plan changes – a new time, a new place, or it being called off.",
       title: "Changes to the plan, in the chat",
       detail: "When you move it, re-venue it or call it off, the room gets the new answer.",
       cadence: "when the plan changes",
       floor: 0,
       pausable: false,
       capped: false,
       sent_elsewhere: true
     }},
    {"poll",
     %{
       guest: "Mimi says so in the chat when the date is settled.",
       title: "The date, once it's settled",
       detail: "When you lock a date in, the room hears it.",
       cadence: "at lock-in",
       floor: 0,
       pausable: true,
       capped: true
     }},
    {"rsvp",
     %{
       guest: "Mimi marks the round numbers in the chat – the last spot, and the night answers close.",
       title: "How the numbers are going",
       detail: "Round numbers only – the tenth yes, the last spot, the night answers close.",
       cadence: "as people answer",
       floor: 4,
       pausable: true,
       capped: true
     }},
    {"claims",
     %{
       guest: "Mimi says in the chat what's left on the bring list, and when it's all spoken for.",
       title: "How the list is going",
       detail: "What's left to bring as the list empties, and the moment it's all spoken for.",
       cadence: "as the list empties",
       floor: 3,
       pausable: true,
       capped: true
     }},
    {"conditions",
     %{
       guest: "Mimi posts the forecast in the chat when it's close and worth knowing.",
       title: "The forecast, in the chat",
       detail: "Rain or heat on the day, once it's close enough to be worth knowing.",
       cadence: "in the last few days",
       floor: 2,
       pausable: true,
       capped: true,
       sent_elsewhere: true
     }},
    {"archive",
     %{
       guest: "Mimi says in the chat when photos land afterwards.",
       title: "Photos landing",
       detail: "Tells the room when pictures arrive afterwards.",
       cadence: "after it's over",
       floor: 2,
       pausable: true,
       capped: true,
       sent_elsewhere: true
     }},
    {"epochs",
     %{
       guest: "Mimi says in the chat when a new round opens.",
       title: "A new round",
       detail: "Says so in the room when the next round opens.",
       cadence: "at each rollover",
       floor: 0,
       pausable: true,
       capped: true
     }}
  ]

  @doc "Every kind the room may speak, in the order a host reads them."
  def kinds, do: Enum.map(@kinds, fn {k, _} -> k end)

  @doc "The table itself, for `Running` and for the tests that hold it."
  def table, do: @kinds

  @doc """
  What this event's room will say, IN THE READER'S OWN TERMS — the kinds that
  are on and relevant here, as sentences addressed to somebody who is coming
  rather than to the host running it.

  Two voices, ONE table. The host's row says "if you move it or re-venue it,
  Mimi tells you the guests are still holding the old answer"; the guest's says
  "Mimi posts it here when the plan changes". Keeping them in the same entry is
  what stops the two descriptions of one behaviour drifting apart, which is the
  failure the reminders row was.
  """
  def guest_lines(build) do
    over = overrides(build_id(build))

    @kinds
    |> Enum.reject(fn {kind, _} -> irrelevant?(kind, build) end)
    |> Enum.filter(fn {kind, _} -> enabled?(over, kind) end)
    |> Enum.map(fn {kind, meta} -> %{"id" => "room:" <> kind, "detail" => meta.guest} end)
  end

  @doc "Is this kind switched on for this build? Table default, then the host's override."
  def on?(build, kind) when is_binary(kind) do
    enabled?(overrides(build_id(build)), kind)
  end

  def on?(_, _), do: false

  @doc """
  Has the news behind this kind already reached people by another route?
  Then its room line is the chat's copy of it, and `ChatDelivery` must not
  push or mail it a second time (two carriers, every effect twice). Every
  other kind IS the notification – the one delivery rule (owner, Sep 19
  2026): a push with the app, an email without.

    * `announce`   – `Announce` sends the change to everyone first.
    * `archive`    – `ArchiveActivity` tells everyone who was coming.
    * `conditions` – posted only after Care's weather heads-up went out.
  """
  def sent_elsewhere?(kind) when is_binary(kind) do
    case List.keyfind(@kinds, kind, 0) do
      {_, meta} -> Map.get(meta, :sent_elsewhere, false)
      nil -> false
    end
  end

  def sent_elsewhere?(_), do: false

  @doc """
  Switch one kind on or off. `announce` refuses, for the same reason its
  watcher family does: it exists so the platform cannot be silently wrong, and
  a host turning it off is asking not to have their guests told the plan moved.
  """
  def set_on(build_id, kind, enabled) when is_integer(build_id) and is_binary(kind) and is_boolean(enabled) do
    cond do
      not known?(kind) ->
        {:error, :unknown_row}

      not pausable?(kind) ->
        {:error, :not_pausable}

      true ->
        next = Map.put(overrides(build_id), kind, enabled)
        Sandbox.Store.put_quiet(build_id, @off_key, %{"kinds" => next})
        {:ok, %{"id" => "room:" <> kind, "enabled" => enabled}}
    end
  end

  def set_on(_, _, _), do: {:error, :bad_args}

  # ── the two entry points ───────────────────────────────────────────────────

  @doc """
  A fact that HAPPENED. Posts now, or does nothing at all — every caller is a
  write path that must not care whether the room was interested.
  """
  def say(build, kind, fact \\ %{})

  def say(build_id, kind, fact) when is_integer(build_id) do
    say(Sandbox.get_build!(build_id), kind, fact)
  rescue
    _ -> :ok
  end

  def say(%{id: id} = build, kind, fact) when is_integer(id) and is_binary(kind) do
    with true <- eligible?(build, kind),
         {marker, text} when is_binary(text) <- line(build, kind, fact),
         false <- BuildMessages.room_said?(id, marker) do
      post(build, kind, marker, text)
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.warning("Room.say #{kind} failed: #{Exception.message(e)}")
      :ok
  end

  def say(_, _, _), do: :ok

  @doc """
  A count that SETTLED. Debounced per build and kind; the job reads the number
  from whoever owns it and decides whether it crossed anything worth saying.

  Best-effort by construction — a failed enqueue costs a sentence, never
  correctness.
  """
  def signal(build, kind) when is_binary(kind) do
    case build_id(build) do
      nil -> :ok
      id -> Autogenesis.Workers.Room.signal(id, kind)
    end

    :ok
  end

  def signal(_, _), do: :ok

  @doc """
  A write landed. Turns the channel's own tag into whichever settling kind it
  bears on, so the choke point does not have to know the room's vocabulary and
  the room does not have to be signalled from thirty-five call sites.

  Both settling kinds share one debounce key per build, so a write path that
  signals twice for the same fact costs nothing.
  """
  def touched(build_id, :rsvp_changed), do: signal(build_id, "rsvp")
  def touched(build_id, :app_state_changed), do: signal(build_id, "claims")
  def touched(_, _), do: :ok

  @doc "The debounced half of `signal/2`. Called by the worker, and by tests directly."
  def settle(build_id, kind) when is_integer(build_id) and is_binary(kind) do
    say(build_id, kind, settled_fact(Sandbox.get_build!(build_id), kind))
  rescue
    e ->
      Logger.warning("Room.settle #{kind} failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def settle(_, _), do: :ok

  # ── the words ──────────────────────────────────────────────────────────────

  @doc """
  The marker and the sentence for one fact, or nil when there is nothing to
  say. Public because this is what the tests hold: every sentence the room can
  utter is reachable from here without a database.

  `announce` is the ONE kind whose words arrive with the fact. Announce owns
  the phrasing of a change — it is the same sentence the notice carries — and
  a second rendering of "what changed" here would be exactly the duplicate
  derivation the rest of this module refuses.
  """
  # The crossings. Five is the first number that means anything socially, and
  # above a hundred the room has better things to say.
  @going_marks [5, 10, 25, 50, 100]
  @spot_marks [1, 3, 5]

  def line(kind, fact), do: line(nil, kind, fact)

  @doc """
  `line/2` in THIS event's words (WORDS-PLAN) — the host can change every
  sentence below per event; the MARKER is the platform's and never moves, so
  changing the words can never make the room say a fact twice. `build` nil
  reads Mimi's defaults, which is what the pure tests hold.
  """
  def line(_build, "announce", %{summary: summary, marker: marker})
      when is_binary(summary) and summary != "" and is_binary(marker),
      do: {marker, summary}

  # MULTIDAY-PLAN §5: a weekend that won is said as the weekend ("Fri, Oct 2
  # – Sun, Oct 4"), read off the build the lock-in just wrote.
  def line(build, "poll", %{date: date}) when is_binary(date) and date != "" do
    said =
      if Autogenesis.Occurrence.multi_day?(build),
        do: Autogenesis.Occurrence.range_words(build),
        else: Announce.long_date(date)

    {"poll:date:" <> date, words(build, "room.poll.date", %{"date" => said})}
  end

  def line(build, "rsvp", %{deadline: date}) when is_binary(date) and date != "",
    do: {"rsvp:deadline:" <> date, words(build, "room.rsvp.deadline")}

  def line(build, "rsvp", %{closed: date}) when is_binary(date) and date != "",
    do: {"rsvp:closed:" <> date, words(build, "room.rsvp.closed")}

  # ROUND NUMBERS ONLY, which is what keeps this from being a scoreboard. The
  # crossing is the fact; the running total is on the page and always was.
  def line(build, "rsvp", %{going: n, spots_left: left}) when is_integer(n) do
    cond do
      left == 0 -> {"rsvp:full", words(build, "room.rsvp.full")}
      is_integer(left) and left in @spot_marks -> {"rsvp:spots:#{left}", spots_line(build, left)}
      true -> going_line(build, n)
    end
  end

  def line(build, "claims", %{open: 0, total: total} = f) when is_integer(total) and total > 0,
    do: {"claims:full:#{total}", words(build, "room.claims.full", %{"list" => list_word(f)})}

  # KEYED ON THE NUMBER, not on the day. A daily line would narrate a list that
  # has not moved for a week; this speaks once per step down and then stops, so
  # the room follows the list emptying rather than reciting it.
  def line(build, "claims", %{open: open} = f) when is_integer(open) and open > 0,
    do: {"claims:left:#{open}", claims_line(build, open, list_word(f))}

  def line(build, "conditions", %{rain_chance: chance, day: day})
      when is_integer(chance) and chance >= 50 and is_binary(day),
      do: {"conditions:rain:" <> day, words(build, "room.conditions.rain", %{"chance" => chance})}

  # HOT, not merely a temperature. `Care.weather_fact/1` hands over any high
  # when rain is unlikely, so an air-quality concern on a 21°C day used to post
  # "It's going to be hot – 21°C on the day." The threshold is the heat
  # watcher's own (32°C / 90°F).
  def line(build, "conditions", %{high: high, unit: unit, day: day})
      when is_integer(high) and is_binary(unit) and is_binary(day) do
    if hot?(high, unit),
      do: {"conditions:heat:" <> day, words(build, "room.conditions.heat", %{"high" => "#{high}#{unit}"})},
      else: nil
  end

  def line(build, "archive", %{added: added, total: total}) when is_integer(added) and added > 0 and is_integer(total),
    do: {"archive:#{total}", archive_line(build, added)}

  # The round's own name — "Week 3", "Month 2" — which the page and the
  # rollover already use; this line alone said "Round" for every cadence.
  def line(build, "epochs", %{round: round}) when is_integer(round) and round > 0,
    do:
      {"epochs:#{round}",
       words(build, "room.epochs", %{"round" => round, "round_label" => round_label(build)})}

  def line(_, _, _), do: nil

  # nil when the host switched this line off on its own (Sep 17 2026); `say/3`
  # then posts nothing.
  defp words(build, id, vars \\ %{}) do
    if Autogenesis.Words.on?(build, id), do: Autogenesis.Words.text(build, id, vars)
  end

  defp going_line(build, n) do
    if n in @going_marks do
      {"rsvp:going:#{n}", words(build, "room.rsvp.going", %{"count" => n})}
    else
      nil
    end
  end

  defp spots_line(build, 1), do: words(build, "room.rsvp.spots.one")
  defp spots_line(build, n), do: words(build, "room.rsvp.spots.many", %{"count" => n})

  defp claims_line(build, 1, list), do: words(build, "room.claims.left.one", %{"list" => list})
  defp claims_line(build, n, list), do: words(build, "room.claims.left.many", %{"count" => n, "list" => list})

  # The list by its own name when the page has one list with a name that
  # reads in a sentence ("Marshal posts"); a section titled with a question
  # ("What are you bringing?") or several lists are "the list".
  defp list_word(%{list: name}) when is_binary(name) and name != "" do
    if String.ends_with?(name, "?"), do: "the list", else: name
  end

  defp list_word(_), do: "the list"

  defp archive_line(build, 1), do: words(build, "room.archive.one")
  defp archive_line(build, n), do: words(build, "room.archive.many", %{"count" => n})

  defp hot?(high, unit) do
    if String.upcase(unit) =~ "F", do: high >= 90, else: high >= 32
  end

  defp round_label(nil), do: "Round"

  defp round_label(build) do
    Autogenesis.Occurrence.round_label(build)
  rescue
    _ -> "Round"
  end

  # ── what a settled count actually is ───────────────────────────────────────

  defp settled_fact(build, "rsvp") do
    rows = Rsvps.list(build.id)
    counts = Rsvps.counts(rows)
    capacity = Map.get(build, :capacity)
    # A seat a chip-in is holding is taken, as everywhere else (Rsvps.held_in/2).
    taken = counts.headcount + Rsvps.held_in(build, rows)

    %{
      going: counts.headcount,
      spots_left: if(is_integer(capacity) and capacity > 0, do: max(capacity - taken, 0), else: nil)
    }
  end

  defp settled_fact(build, "claims") do
    # The bring lists the page declares – never an appointment board's open
    # slots (DAYS-AND-SLOTS-PLAN §B8), which are not "left to bring".
    items = build |> Claims.items() |> Enum.reject(&(Map.get(&1, :board?) == true))

    names = items |> Enum.map(&Map.get(&1, :list_name)) |> Enum.uniq()
    %{open: Claims.open_count(items), total: length(items), list: if(match?([n] when is_binary(n), names), do: hd(names))}
  end

  defp settled_fact(_build, _kind), do: %{}

  # ── the gate ───────────────────────────────────────────────────────────────

  # Everything that has to be true before a sentence exists, in the order that
  # costs least. A cancelled event goes silent on everything but the notice
  # that called it off, which is the same rule the countdown follows.
  defp eligible?(build, kind) do
    known?(kind) and
      (kind == "announce" or not Announce.cancelled?(build)) and
      on?(build, kind) and audience(build) >= floor_for(kind) and
      (not capped?(kind) or under_cap?(build.id))
  end

  defp post(build, kind, marker, text) do
    case BuildMessages.post_as_mimi(build.id, text,
           kind: BuildMessages.room_kind(kind),
           meta: %{"marker" => marker}
         ) do
      {:ok, _} ->
        # ITS OWN KIND, so `Running.log/2` can tie the entry back to the row
        # that produced it. Filing this under "care" would have landed it on
        # whichever watcher family the detail named, and the room has none.
        Autogenesis.AutomationLog.record("room", %{
          build_id: build.id,
          user_id: Map.get(build, :owner_id),
          detail: %{"message" => text, "kind" => kind}
        })

        :ok

      other ->
        other
    end
  rescue
    e ->
      Logger.warning("Room.post #{kind} failed: #{Exception.message(e)}")
      :ok
  end

  defp under_cap?(build_id) do
    since = DateTime.utc_now() |> DateTime.add(-24 * 3600, :second)
    BuildMessages.room_count_since(build_id, since) < @daily_cap
  rescue
    _ -> false
  end

  defp audience(build), do: Announce.audience_size(build)

  # ── table reads ────────────────────────────────────────────────────────────

  @doc """
  The switch rows for `Autogenesis.Running`. `log_index` is the caller's
  already-built map of last runs per row id, so eight rows do not make eight
  queries.
  """
  def rows(build, log_index \\ %{}) do
    # ONE read of the host's overrides for the whole list. `on?/2` fetches them
    # itself, which is right for a single decision at post time and wrong here
    # — eight rows would be eight queries on every desk load.
    over = overrides(build_id(build))

    @kinds
    |> Enum.reject(fn {kind, _} -> irrelevant?(kind, build) end)
    |> Enum.map(fn {kind, meta} ->
      %{
        id: "room:" <> kind,
        kind: :room,
        author: :platform,
        title: meta.title,
        detail: meta.detail,
        cadence: meta.cadence,
        # Every one of these is a sentence in the room, which is the one place
        # every guest reads. There is no room kind whose audience is the host.
        audience: :guests,
        acts?: false,
        enabled: enabled?(over, kind),
        pausable: meta.pausable,
        last_run: Map.get(log_index, "room:" <> kind)
      }
    end)
  end

  # A kind with nothing to say on THIS event is not a row a host should have to
  # read past — the same test `Running.irrelevant?/3` applies to the watcher
  # families, and the same rule: the event's own shape, never a setting, since
  # "off" is information and a paused kind still shows.
  defp irrelevant?("epochs", build), do: Map.get(build, :lifecycle) != "recurring"
  # The date lock-in is posted only while the date is being decided; on a
  # dated event it was a row (and a guest's promise) about nothing (WALK-LOG
  # journeys 3 and 4). It comes back if the event goes back to undecided.
  defp irrelevant?("poll", build), do: Map.get(build, :lifecycle) != "tbd"
  defp irrelevant?("conditions", build), do: Map.get(build, :setting) == "indoor"
  defp irrelevant?(_, _), do: false

  # The table default, then the host's override. ONE rule, read by the single
  # decision at post time and by the whole list at once.
  defp enabled?(overrides, kind) do
    case overrides do
      %{^kind => flag} when is_boolean(flag) -> flag
      _ -> known?(kind)
    end
  end

  defp meta_for(kind) do
    Enum.find_value(@kinds, fn {k, m} -> if k == kind, do: m end)
  end

  defp known?(kind), do: meta_for(kind) != nil
  defp pausable?(kind), do: meta_for(kind) |> then(fn m -> m != nil and m.pausable end)
  defp capped?(kind), do: meta_for(kind) |> then(fn m -> m == nil or m.capped end)
  defp floor_for(kind), do: meta_for(kind) |> then(fn m -> if m, do: m.floor, else: 9_999 end)

  defp overrides(nil), do: %{}

  defp overrides(build_id) do
    case Sandbox.Store.get_raw(build_id, @off_key, nil) do
      %{"kinds" => %{} = kinds} -> kinds
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp build_id(%{id: id}) when is_integer(id), do: id
  defp build_id(id) when is_integer(id), do: id
  defp build_id(_), do: nil
end
