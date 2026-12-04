defmodule Autogenesis.SetupFacts do
  @moduledoc """
  CREATE-PLAN §1 — THE ONE TABLE OF AN EVENT'S SETUP FACTS.

  NOT `EventFacts`, which is taken and is a different thing: that one is the
  alerts pipeline's flat `event` TOPIC (RUNNING-PLAN §2), the facts a host's
  notification rule can watch. This one is the SETUP question — which facts an
  event of this shape wants, and which of them it still has not got.

  Which facts an event of THIS shape wants, which of them it has, and what to
  call each one. Three readers and no second copy:

    * the wait screen's confirm chips (`facts/1` through the channel),
    * the desk's `details` row (`missing/1`, via `EventBrief`),
    * anything later that wants to ask "is this event set up".

  The rule this module exists for is the one `details_row` already wrote down:
  a concern that can never be resolved trains hosts to ignore the desk, and two
  copies of "does this event want a place" is how a host comes to be nagged for
  something the rail never asked them for. So the predicates here are the
  platform's own — `Archetype.gathers?/1` and the `Channel` pair — lifted out
  of `EventBrief`, never re-derived.

  SHOWN IS NOT THE SAME AS CHASED, and getting that line wrong is how a desk
  becomes noise. FOUR facts are shown and never chased:

    * `name` always HAS a value – a sentence names the event, a template
      copy starts with the template's name.

    * `audience` always HAS a value (a new event is `link` — see
      `Build.default_link_visibility/1`), so there is nothing to be missing.
    * `cost` and `capacity` are absent because most events are free and
      unlimited. "No cost yet" on a potluck is the platform asking a host to
      confirm the ordinary, which is the row `details_row` already refuses to
      be — a concern that can never be RESOLVED trains hosts to ignore the
      desk, and one that is already resolved by doing nothing is the same
      thing wearing a different noun.

  That is the `optional` flag: on the confirm they are chips like any other,
  and `missing/1` never returns them.

  AND A SHAPE CAN ANSWER A QUESTION BY BEING ITS OWN ANSWER: a `tbd` event has
  no day BECAUSE THE GROUP IS PICKING IT, and an `ongoing` one has none because
  there is nothing to count to. Both read as ANSWERED. Chasing them for a date
  would be the platform nagging a host for the thing it just built them a
  DatePoll for.
  """

  alias Autogenesis.{Archetype, Channel, Occurrence, ShareCopy}

  # Order is the reading order on the confirm — the order a person says an
  # event out loud. `audience` is last because it is the only one that is
  # already answered.
  @keys ~w(name when time place link cost capacity audience)

  @names %{
    "name" => "Name",
    "when" => "When",
    "time" => "Start time",
    "place" => "Where",
    "link" => "Link",
    "cost" => "Cost",
    "capacity" => "Spots",
    "audience" => "Who can see it"
  }

  @prompts %{
    "name" => "Name it",
    "when" => "Add a day",
    "time" => "Add a start time",
    "place" => "Add a place",
    "link" => "Add the link",
    "cost" => "Add a cost",
    "capacity" => "Limit the spots",
    "audience" => "Choose who can see it"
  }

  @kinds %{
    "name" => "text",
    "when" => "when",
    "time" => "time",
    "place" => "text",
    "link" => "url",
    "cost" => "money",
    "capacity" => "number",
    "audience" => "choice"
  }

  # Shown on the confirm, never chased by the desk — see the moduledoc.
  @never_chased ~w(name cost capacity audience)

  @audience_options [
    %{"value" => "link", "label" => "Anyone with the link"},
    %{"value" => "invite_only", "label" => "Invite-only"}
  ]

  @doc "Every fact key the platform knows about, in reading order."
  def keys, do: @keys

  @doc """
  The fact keys THIS event should carry. Everything else is not asked for, on
  this surface or any other.
  """
  def wanted(build) do
    gathers? = Archetype.gathers?(build)
    # PAST-PLAN: a record is a memory of a night that happened. Cost, spots and
    # a start time are all questions about attending something, and nobody is
    # attending this.
    retro? = Map.get(build, :retro) == true

    Enum.filter(@keys, fn
      # Not while the page is still being made: the row carries the
      # "Building…" placeholder until the sentence has been read.
      "name" -> Map.get(build, :title) not in [nil, "", "Building…"]
      "when" -> true
      "time" -> not retro? and day_known?(build)
      "place" -> gathers? and Channel.in_person?(build)
      "link" -> not retro? and gathers? and Channel.online?(build)
      "cost" -> not retro? and gathers?
      "capacity" -> not retro? and gathers?
      "audience" -> true
    end)
  end

  @doc """
  Every wanted fact as the client draws it: the raw `value` (so an editor can
  prefill), the human `label` (so nobody formats a date twice), and what to say
  when there is nothing there.

  FORMATTED HERE, NOT ON THE CLIENT, and for the reason the serializer already
  projects `lifecycle_next`: the confirm chip, the desk row and the invite must
  name the same day the same way, and `ShareCopy` is where that is decided.
  """
  def facts(build) do
    Enum.map(wanted(build), &fact(&1, build))
  end

  # ── THE FORM (the wait screen) ────────────────────────────────────────────
  #
  # WAIT-SCREEN FORM (2026-09-13, owner). The create sheet's "Add the details"
  # is gone; the wait screen IS the form, and it opens filled in with what the
  # sentence said. So it carries every declared detail the creation doors
  # accept, grouped the way a person thinks about an event — when, where,
  # who — where `facts/1` carries only the handful a chip strip and the desk
  # should ever show. Same `fact/2` spelling for the keys they share, so a
  # chip and a form row can never describe one fact two ways.
  #
  # Nothing in the extra rows is chased: `missing/1` still reads `facts/1`
  # only, and an unanswered plus-ones question is the ordinary answer.

  # MULTIDAY-PLAN: `last_day` sits right under the day it ends, because "Fri
  # to Sun" is one thought. It and `series_end` are the same column read two
  # ways and never both wanted: one is a dated event's, the other a repeat's.
  @form_groups [
    {"when", ~w(when last_day time series_end rsvp_by)},
    {"where", ~w(channel place address link setting)},
    {"who", ~w(audience plus_ones capacity cost cohosts)}
  ]

  @form_names %{
    "last_day" => "Last day",
    "series_end" => "Runs until",
    "rsvp_by" => "RSVP by",
    "channel" => "How people come",
    "address" => "Address",
    "setting" => "Indoors or out",
    "plus_ones" => "Plus-ones",
    "cohosts" => "Co-hosts"
  }

  @form_prompts %{
    # The empty answer is the ordinary one, said the way the create sheet's
    # own chip says it.
    "last_day" => "One day",
    "series_end" => "No end date",
    "rsvp_by" => "No deadline",
    "channel" => "Choose how people come",
    "address" => "Add the address",
    "setting" => "Choose indoors or out",
    "plus_ones" => "Any plus-ones",
    "cohosts" => "Add a co-host"
  }

  @form_kinds %{
    "last_day" => "date",
    "series_end" => "date",
    "rsvp_by" => "date",
    "channel" => "choice",
    "address" => "text",
    "setting" => "choice",
    "plus_ones" => "choice",
    "cohosts" => "people"
  }

  @form_options %{
    "channel" => [
      %{"value" => "in_person", "label" => "In person"},
      %{"value" => "virtual", "label" => "Online"},
      %{"value" => "hybrid", "label" => "Both"}
    ],
    "setting" => [
      %{"value" => "indoor", "label" => "Indoors"},
      %{"value" => "outdoor", "label" => "Outdoors"},
      %{"value" => "mixed", "label" => "Both"}
    ],
    "plus_ones" => [
      %{"value" => "any", "label" => "Any plus-ones"},
      %{"value" => "0", "label" => "No plus-ones"},
      %{"value" => "1", "label" => "Up to 1"},
      %{"value" => "2", "label" => "Up to 2"}
    ]
  }

  @doc """
  The wait screen's form: every fact this event can take, each tagged with
  its `group`. `cohost_count` is passed in rather than read here, so this
  stays the map-reading module the rest of the file is.
  """
  def form(build, cohost_count \\ 0) do
    base = Map.new(facts(build), &{&1["key"], &1})

    for {group, keys} <- @form_groups,
        key <- keys,
        f <- [base[key] || form_fact(key, build, cohost_count)],
        f != nil,
        do: f |> Map.put("group", group) |> with_end(build)
  end

  # The time row edits a RANGE, so the form hands its editor the end too; the
  # chip's `value` stays the start, which is what every other reader wants.
  defp with_end(%{"key" => "time"} = f, build), do: Map.put(f, "end", Map.get(build, :end_time))
  defp with_end(f, _build), do: f

  defp form_fact(key, build, cohosts) when is_map_key(@form_kinds, key) do
    if form_wanted?(key, build) do
      {value, label} = form_read(key, build, cohosts)

      %{
        "key" => key,
        "shape" => nil,
        "name" => @form_names[key],
        "kind" => @form_kinds[key],
        "value" => value,
        "label" => label,
        "prompt" => @form_prompts[key],
        "optional" => true
      }
      |> then(fn f ->
        case @form_options[key] do
          nil -> f
          opts -> Map.put(f, "options", opts)
        end
      end)
    end
  end

  # `time` and friends that `facts/1` did not want for this event are not
  # form rows either — the form widens the chip set, it never contradicts it.
  defp form_fact(_key, _build, _cohosts), do: nil

  defp form_wanted?(key, build) do
    gathers? = Archetype.gathers?(build)
    retro? = Map.get(build, :retro) == true

    case key do
      # A last day needs a first one. A past event keeps the row: a trip
      # recorded afterwards still ran Friday to Sunday.
      "last_day" -> Map.get(build, :lifecycle) == "dated" and Occurrence.date_of(Map.get(build, :lifecycle_param)) != nil
      "series_end" -> Map.get(build, :lifecycle) == "recurring"
      "rsvp_by" -> not retro? and gathers? and Map.get(build, :lifecycle) in [nil, "dated"]
      "channel" -> not retro? and gathers?
      "address" -> gathers? and Channel.in_person?(build) and not Autogenesis.GroupPicks.place_vote?(build)
      "setting" -> not retro? and gathers? and Channel.in_person?(build)
      "plus_ones" -> not retro? and gathers?
      "cohosts" -> not retro?
    end
  end

  # SAVED through the time shape, like `series_end`: the client sends
  # `{"lifecycle": "dated", "param": <the when value>, "ends_on": <day>}`,
  # and `clear: ["last_day"]` makes it one day again. Read through
  # `Occurrence.last_day/1`, so an end on or before the first day (which the
  # changeset never keeps) can never show here as a span.
  defp form_read("last_day", build) do
    case Occurrence.last_day_iso(build) do
      d when is_binary(d) ->
        days = Occurrence.span_length(build)
        {d, "#{ShareCopy.day_phrase(d) || d} · #{days} days"}

      _ ->
        {nil, nil}
    end
  end

  defp form_read("series_end", build) do
    case Map.get(build, :lifecycle_end) do
      d when is_binary(d) and d != "" -> {d, "Until " <> (ShareCopy.day_phrase(d) || d)}
      _ -> {nil, nil}
    end
  end

  defp form_read("rsvp_by", build) do
    case Map.get(build, :rsvp_deadline) do
      d when is_binary(d) and d != "" -> {d, "By " <> (ShareCopy.day_phrase(d) || d)}
      _ -> {nil, nil}
    end
  end

  defp form_read("channel", build) do
    v = Map.get(build, :channel)
    label = Enum.find_value(@form_options["channel"], &(&1["value"] == v && &1["label"]))
    if label, do: {v, label}, else: {nil, nil}
  end

  defp form_read("address", build) do
    case Map.get(build, :location) do
      %{"address" => a} when is_binary(a) and a != "" -> {a, a}
      _ -> {nil, nil}
    end
  end

  defp form_read("setting", build) do
    v = Map.get(build, :setting)
    label = Enum.find_value(@form_options["setting"], &(&1["value"] == v && &1["label"]))
    if label, do: {v, label}, else: {nil, nil}
  end

  defp form_read("plus_ones", build) do
    case Map.get(build, :plus_ones_max) do
      0 -> {"0", "No plus-ones"}
      1 -> {"1", "Up to 1"}
      n when is_integer(n) and n > 1 -> {Integer.to_string(n), "Up to #{n}"}
      _ -> {"any", "Any plus-ones"}
    end
  end

  defp form_read(key, build, _cohosts) when key != "cohosts", do: form_read(key, build)

  defp form_read("cohosts", _build, n) when is_integer(n) and n > 0,
    do: {Integer.to_string(n), if(n == 1, do: "1 co-host", else: "#{n} co-hosts")}

  defp form_read("cohosts", _build, _), do: {nil, nil}

  @doc """
  The wanted facts with nothing in them, which is exactly what the desk chases.
  `audience` can never appear here.
  """
  def missing(build) do
    for f <- facts(build), is_nil(f["value"]), f["optional"] != true, do: f["key"]
  end

  @doc "Is this event missing anything the desk should ask about?"
  def missing?(build), do: missing(build) != []

  # ── one fact ──────────────────────────────────────────────────────────────

  defp fact(key, build) do
    {value, label} = read(key, build)

    %{
      "key" => key,
      # THE SHAPE RIDES THE `when` FACT, and it has to: the VALUE is the
      # parameter, and a parameter cannot say which control edits it. "daily"
      # is a cadence with no colon in it, and a client guessing from the
      # string's punctuation opens a date picker on a daily standup. nil on
      # every other fact.
      "shape" => if(key == "when", do: Map.get(build, :lifecycle)),
      "name" => @names[key],
      "kind" => @kinds[key],
      "value" => value,
      "label" => label,
      "prompt" => @prompts[key],
      "optional" => key in @never_chased
    }
    |> then(fn f ->
      if key == "audience", do: Map.put(f, "options", @audience_options), else: f
    end)
    |> then(fn f ->
      # CALLS-PLAN §3.2: an empty link says whether Mimi can make the Zoom
      # meeting ("create") or the host needs Zoom first ("connect"). The OWNER's
      # Zoom: this row writes through the owner's facts door.
      if key in ["link", "place"] and is_nil(Channel.join_url(build)),
        do: Map.put(f, "zoom", Autogenesis.Calls.offer(build, Map.get(build, :owner_id))),
        else: f
    end)
    |> where_fact(key, build)
  end

  # THE WHERE EDITOR (owner, Sep 26 2026): the place and the link are one
  # question – where people are – so both chips open one editor (A place ·
  # Online · The group picks), and it prefills from what the event has now.
  # The street and the link ride here because these facts go only to the
  # event's hosts (the chips, the desk's details row). The wait screen's form
  # (`form/2`) keeps its own kinds.
  #
  # The place chip also carries the ONE saved place a sentence might have
  # meant (`SavedPlaces.suggestion/1`), offered as a one-tap choice.
  defp where_fact(f, key, build) when key in ["place", "link"] do
    loc = Map.get(build, :location) || %{}

    where = %{
      "channel" => Map.get(build, :channel) || "",
      "name" => loc["name"] || "",
      "address" => loc["address"] || "",
      "link" => Channel.join_url(build) || "",
      "place_vote" => Autogenesis.GroupPicks.place_vote?(build)
    }

    f = f |> Map.put("kind", "where") |> Map.put("where", where)

    case key == "place" && Autogenesis.SavedPlaces.suggestion(build) do
      %{} = p ->
        Map.put(f, "suggest", %{"id" => p.id, "name" => p.name, "address" => p.address || ""})

      _ ->
        f
    end
  end

  defp where_fact(f, _key, _build), do: f

  # THE NAME (owner, Sep 26 2026): every event has one – a template copy
  # starts with the template's – so it is always answered, and here so a host
  # can change it where they change everything else about the event.
  defp read("name", build) do
    case Map.get(build, :title) do
      t when is_binary(t) and t != "" -> {t, t}
      _ -> {nil, nil}
    end
  end

  defp read("when", build) do
    case {Map.get(build, :lifecycle), Map.get(build, :lifecycle_param)} do
      {"dated", p} when is_binary(p) and p != "" ->
        {p, ShareCopy.day_phrase(p) || p}

      {"recurring", p} when is_binary(p) and p != "" ->
        {p, Occurrence.label(build) || ShareCopy.cadence_phrase(p) || p}

      # THE SHAPE IS THE ANSWER. A non-nil value keeps these off `missing/1`.
      # …and a day the HOST will announce is not the group's (ROUND-DAY-PLAN):
      # it said "The group picks the day" on an event nobody was voting on.
      {"tbd", _} ->
        if Autogenesis.Sandbox.Build.host_announces?(build),
          do: {"tbd", "Date to be announced"},
          else: {"tbd", "The group picks the day"}

      _ ->
        {nil, nil}
    end
  end

  defp read("time", build) do
    case Map.get(build, :start_time) do
      t when is_binary(t) and t != "" ->
        {t, ShareCopy.time_phrase(t, Map.get(build, :end_time)) || t}

      _ ->
        {nil, nil}
    end
  end

  defp read("place", build) do
    case Map.get(build, :location) do
      %{"name" => n} when is_binary(n) and n != "" ->
        {n, n}

      _ ->
        # THE SHAPE IS THE ANSWER, the same move `tbd` makes for the day: a
        # place the group is voting on is answered, and chasing it would nag
        # the host for the thing the page's vote is already settling.
        if Autogenesis.GroupPicks.place_vote?(build),
          do: {"vote", "The group picks"},
          else: {nil, nil}
    end
  end

  defp read("link", build) do
    case Channel.join_url(build) do
      url when is_binary(url) and url != "" -> {url, link_label(url)}
      _ -> {nil, nil}
    end
  end

  defp read("cost", build) do
    case Map.get(build, :cost_per_person) do
      nil ->
        {nil, nil}

      amount ->
        {amount_string(amount),
         ShareCopy.cost_phrase(amount, Map.get(build, :cost_currency)) || amount_string(amount)}
    end
  end

  defp read("capacity", build) do
    case Map.get(build, :capacity) do
      n when is_integer(n) and n > 0 -> {Integer.to_string(n), "#{n} spots"}
      _ -> {nil, nil}
    end
  end

  defp read("audience", build) do
    v = Map.get(build, :visibility) || "link"

    label =
      case v do
        "private" -> "Invite-only"
        "domain" -> Autogenesis.DomainDoor.label(Map.get(build, :door_domain))
        # "hidden" is the profile rung and never reaches an event's confirm;
        # naming it "Anyone with the link" would be a false statement, so the
        # fall-through says the true thing for the rung an event can be on.
        _ -> "Anyone with the link"
      end

    # The DECLARED spelling, not the stored rung: this value round-trips
    # straight back through `declared_facts/1`, which speaks invite_only.
    {declared_audience(v), label}
  end

  defp declared_audience("private"), do: "invite_only"
  # TEAMS-PLAN §1: round-trips as itself, or a confirm would open the door.
  defp declared_audience("domain"), do: "domain"
  defp declared_audience(_), do: "link"

  # A START TIME IS A FACT ABOUT A DAY, so it is not asked for until there is
  # one. The old row on the desk gated only on the SHAPE, which meant a host
  # who had said "it repeats" and nothing else was asked for the day, the time
  # and the place in one breath — three blanks where the honest ask is one, and
  # the other two follow from it.
  defp day_known?(build) do
    Map.get(build, :lifecycle) in ["dated", "recurring"] and
      match?({v, _} when not is_nil(v), read("when", build))
  end
  # The column is a Decimal and prints as "10.00". `value` is what PREFILLS the
  # editor, so it has to be the number a person would type back — the label is
  # where the currency and the "a head" live.
  defp amount_string(v) do
    s = to_string(v)

    if String.contains?(s, ".") do
      s |> String.replace(~r/0+$/, "") |> String.replace(~r/\.$/, "")
    else
      s
    end
  end

  # The HOST of the link, not the link: a join URL is 80 characters of query
  # string and a chip is one line. "zoom.us" is the whole of what a host is
  # checking when they glance at it.
  defp link_label(url) do
    case URI.parse(url) do
      %URI{host: h} when is_binary(h) and h != "" -> String.replace_prefix(h, "www.", "")
      _ -> String.slice(url, 0, 28)
    end
  end
end
