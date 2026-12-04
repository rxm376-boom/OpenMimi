defmodule Autogenesis.EventContext do
  @moduledoc """
  PHASE-PLAN §3 tail: the event's own facts, as `$context.event`, SERVER-SIDE.

  THE ASYMMETRY THIS CLOSES. `$context.event` was a client-only projection,
  built in `BuildChannelService.eventContext` and injected into the renderer's
  merged state. So a page could BIND `$context.event.address` in the UI and
  could not READ it in an action: `fetch_data` executes on the server, whose
  `$context` carried the caller, the roles and the capability booleans and no
  event at all. Every `$context.event.*` param resolved to nil, silently — the
  camping-weekend exemplar fetched its forecast for nowhere, which is
  precisely the failure mode a gate-shaped hole produces: nothing errors, the
  answer is just wrong.

  THE GATE COMES WITH IT, and that is the point of putting this in one place.
  A generated action must not become a way to read a street the page is
  deliberately withholding until someone answers. `GuestPrivacy.allowed?/2` is
  the same predicate `gate_detail/3` applies to the payload, and the same
  narrowing: a viewer the gate does not admit keeps the venue NAME and loses
  the street and the coordinates, with `locked` naming the level so a page can
  say "address after you RSVP" rather than show a hole.

  WHAT IS DELIBERATELY NOT HERE. Anything that costs a query. The round and
  the round label need `Epochs.list_snapshots`, and this map is built on every
  join and every dispatch — an action that needs the round can read the state
  the platform mirrors instead. The only read here is the privacy predicate,
  and that one short-circuits entirely on an `open` event, which is the
  default and the common case.

  The shape mirrors the client's projection key for key, because a page author
  reads one doctrine and expects one answer whichever side runs it.
  """

  alias Autogenesis.{Archetype, GuestPrivacy, Occurrence, ShareCopy}

  # THE DECLARED SUBTREE, named once so the doctrine can publish it without
  # retyping it (DOCTRINE-AUDIT §4.4). Split because the doctrine has to say
  # which four depend on the gate: an unadmitted viewer keeps the venue NAME
  # and gets "" / nil for the street and the pin, with `locked` naming the
  # level. `keys_test` holds both lists against what for_build/2 actually
  # returns on an admitted and an unadmitted viewer, so a key added to the map
  # and not to these lists fails rather than going undocumented.
  @declared_keys ~w(title lifecycle date end_date days day_number cadence next_date next_is_override
                    day_by day_tba round_day archetype setting start_time end_time cost currency
                    capacity rsvp_deadline floor venue channel join_service payment payment_required when starts_at
                    phase)

  # `join_url` sits here and `channel` does not, and the split is the point:
  # THAT an event happens on a link is not a secret — it is how somebody
  # decides whether they can come — while the link itself is the door key.
  @gated_keys ~w(address lat lon arrival_note locked locked_line reveal_at join_url join_locked)

  @doc "The ungated `$context.event` keys — every viewer gets these."
  def declared_keys, do: @declared_keys

  @doc "The `$context.event` keys the guest-privacy gate narrows."
  def gated_keys, do: @gated_keys

  @doc "Every key `$context.event` can carry."
  def keys, do: @declared_keys ++ @gated_keys

  @doc """
  The event facts this viewer may read, as a plain string-keyed map for
  `$context.event`. `viewer_key` is the unified member key (an account id as a
  string, or a participant token); nil is an anonymous viewer, who is admitted
  only on an `open` event.
  """
  def for_build(build, viewer_key \\ nil)

  def for_build(%{} = build, viewer_key) do
    loc = location(build)
    admitted? = GuestPrivacy.allowed?(build, viewer_key)

    locked =
      if GuestPrivacy.revealed?(build), do: Map.get(build, :guest_privacy) || "", else: "reveal"

    base = %{
      "title" => Map.get(build, :title) || "",
      "lifecycle" => Map.get(build, :lifecycle) || "",
      # ROUNDS-PLAN §1: the ONE next-occurrence projection, same as the
      # serializer's lifecycle_next — never cadence math done twice.
      "date" => Occurrence.next_iso(build) || "",
      # MULTIDAY-PLAN §3: the LAST day of an event that runs several days, ""
      # on a one-day event, and how many days it runs (1 for one day). The
      # end a trip page used to keep in its own state (`trip_end`,
      # `leave_day`) and that went stale the moment the host moved the trip.
      "end_date" => Occurrence.last_day_iso(build) || "",
      "days" => Occurrence.span_length(build) || 1,
      # WHICH DAY OF IT TODAY IS, in the event's own day – 0 outside the span,
      # 0 on a one-day event. The page used to work this out from the device's
      # clock while the rail printed the server's answer, and the two disagreed
      # every evening west of Greenwich (audit review, Sep 19 2026).
      "day_number" =>
        case Occurrence.day_of_span(build, Occurrence.event_today(build)) do
          {n, _of} -> n
          _ -> 0
        end,
      "cadence" => cadence(build),
      "next_date" => to_string(Map.get(build, :next_date) || ""),
      "next_is_override" => Occurrence.overridden?(build),
      # ROUND-DAY-PLAN: who picks a day that is not fixed ("guests" | "host",
      # "" where the day is fixed), and what is still to be announced –
      # "week" / "month" (a series' open round), "date" (a one-off the host
      # will announce), "" otherwise. A page says "Day to be announced" off
      # these instead of inventing a date.
      "day_by" => Autogenesis.Sandbox.Build.day_by(build) || "",
      "day_tba" => Occurrence.day_tba(build, Occurrence.event_today(build)) || "",
      # The open round's day by its own window – "this month's day",
      # "November's day" (walk, Journey 16) – "" with none.
      "round_day" => Occurrence.round_day(build, Occurrence.event_today(build)) || "",
      "archetype" => Archetype.for_build(build) || "",
      "setting" => Map.get(build, :setting) || "unknown",
      "start_time" => Map.get(build, :start_time) || "",
      "end_time" => Map.get(build, :end_time) || "",
      "cost" => to_string(Map.get(build, :cost_per_person) || ""),
      "currency" => Map.get(build, :cost_currency) || "",
      # SETTINGS-PLAN §4: how the event takes money – "chip_in" or "" – and
      # whether a guest's spot waits for it. The RSVP draws the Chip in button
      # itself; a page reads these to say so, never to build a second one.
      "payment" => Map.get(build, :payment) || "",
      "payment_required" => Autogenesis.Payment.required?(build),
      "capacity" => Map.get(build, :capacity),
      "rsvp_deadline" => Map.get(build, :rsvp_deadline) || "",
      # THE FLOOR (FLOOR-PLAN) — the number under which the host has said it is off, in the
      # event's own units ("10 people", "£800"), or "" for the ordinary event
      # that happens regardless. A PHRASE and not a number on purpose: the page
      # writes "it only runs if 10 of us commit" and must not have to know
      # whether this event counts people or money. The bare number is the
      # platform's and stays there.
      "floor" => Autogenesis.Outcome.floor_phrase(build) || "",
      # The venue NAME survives the gate — the same narrowing gate_detail/3
      # applies, so "The Bell, Friday" reads without giving away the street.
      "venue" => to_string(loc["name"] || ""),
      # VIRTUAL-PLAN §1: where the ATTENDEES are. "" for every event that has
      # not said, so a page that reads it gets the same empty string it would
      # have got before the column existed.
      "channel" => Autogenesis.Channel.of(build) || "",
      # CALLS-PLAN §2.5: WHICH SERVICE the call is on ("Zoom", "Google Meet",
      # "" for one nobody has heard of or no link). Not the door key – that the
      # call is on Zoom is how somebody knows they need Zoom – and the join card
      # can no longer read it off the link, which is now the guest's own Mimi
      # address.
      "join_service" => Autogenesis.JoinLinks.service_name(Autogenesis.Channel.join_url(build)),
      # UX-AUDIT H1: date + time + cadence as ONE line ("Saturday, Oct 12 ·
      # 7 PM"), so a page binds the time instead of never showing it.
      "when" => ShareCopy.when_phrase(build),
      # UX-AUDIT-2 M2: the next start as an instant (ISO, UTC) when the event
      # has a declared clock and a time; "" for a floating time.
      "starts_at" => starts_at(build),
      # Where the event is in its own life – before | during | after – the
      # same answer that picks the page (`PagePhase`), and the key the app's
      # own projection already carried. Here so an ACTION can read it: an
      # auction lot left open across the end took a bid after the event was
      # over (MANUAL-LIFECYCLE-AUDIT F44).
      "phase" => phase(build)
    }

    if admitted? do
      Map.merge(base, %{
        "address" => to_string(loc["address"] || ""),
        "lat" => number(loc["lat"]),
        "lon" => number(loc["lon"]),
        # The gate code travels with the street and never ahead of it.
        "arrival_note" => to_string(Map.get(build, :arrival_note) || ""),
        "locked" => "",
        "locked_line" => "",
        "reveal_at" => "",
        # THE LINK HAS ITS OWN ANSWER even for an admitted viewer, because it
        # carries a floor the street does not: an `open` event admits everybody
        # to the address and still waits for an answer before handing out the
        # door key. Asked through Channel so there is one definition of it.
        "join_url" => Autogenesis.Channel.link_for(build, viewer_key) || "",
        "join_locked" => Autogenesis.Channel.link_locked(build, viewer_key) || ""
      })
    else
      Map.merge(base, %{
        "address" => "",
        "lat" => nil,
        "lon" => nil,
        "arrival_note" => "",
        # The SAME reason gate_detail/3 gives: a pending reveal on an otherwise
        # `open` event is "reveal", never "open" — only one of those is
        # something the viewer can do anything about.
        "locked" => locked,
        "locked_line" => locked_line(locked),
        "reveal_at" => to_string(Map.get(build, :reveal_at) || ""),
        "join_url" => "",
        "join_locked" => Autogenesis.Channel.link_locked(build, viewer_key) || ""
      })
    end
  rescue
    # Never fail a join or a dispatch over the projection: an action reading
    # $context.event on a broken build gets empties, not a crash.
    _ -> %{}
  end

  def for_build(_, _), do: %{}

  defp phase(build) do
    Autogenesis.PagePhase.for_build(build)
  rescue
    _ -> ""
  end

  defp starts_at(build) do
    with %Date{} = d <- Occurrence.next(build),
         %DateTime{} = dt <- Autogenesis.Zone.start_instant(build, d) do
      DateTime.to_iso8601(dt)
    else
      _ -> ""
    end
  end

  defp location(build) do
    case Map.get(build, :location) do
      %{} = l -> l
      _ -> %{}
    end
  end

  # The serializer's `lifecycle_label` ("Weekly · Thu"), which is what the
  # device has always bound here and so what every guest reads. This side
  # said "every Thursday" (the share copy's phrase), so the same binding read
  # one way on the page and another in anything the server filled in. Found
  # by the contract fixtures (Oct 1 2026), which hold the two to one answer.
  defp cadence(build) do
    case Map.get(build, :lifecycle) do
      "recurring" -> Occurrence.label(build) || ""
      _ -> ""
    end
  rescue
    _ -> ""
  end

  # UX-AUDIT M4: the client composes the same sentence in the viewer's own
  # clock (`lockedLine` in event_context.dart). The server has no viewer zone,
  # so a reveal reads without its hour here — only an action ever sees this.
  defp locked_line("rsvp"), do: "The address shows once you answer."
  defp locked_line("approval"), do: "The address shows once the host lets you in."
  defp locked_line("reveal"), do: "The address shows closer to the time."
  defp locked_line(_), do: ""

  defp number(v) when is_number(v), do: v
  defp number(_), do: nil
end
