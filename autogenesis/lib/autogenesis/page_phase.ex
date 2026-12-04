defmodule Autogenesis.PagePhase do
  @moduledoc """
  PHASE-PLAN §1: the page follows the day.

  THE PROBLEM. `EventBrief` has been phase-aware since the pivot — the desk
  knows an event is three days out, or happening now, or over. The PAGE, the
  thing every guest actually looks at, never moved: a wedding shows the run
  of show three months early and the RSVP block on the morning of; a potluck
  shows "what are you bringing?" to someone standing in the kitchen. The
  event moves through its whole life and the page it lives on does not.

  THE SHAPE OF THE ANSWER, and the three calls behind it:

    * The BUILDER does not do this. Phase-awareness is a READ over the tree
      the platform already understands (component types plus the `agenda` /
      `claims` / `poll` pointers), so `ai.ex` is untouched and every page
      ever generated gets it. If it were the builder's job, every generation
      would get it wrong differently and no old page would ever have it.

    * Sections are REARRANGED, never replaced. Replacing means generating UI
      at runtime, which breaks the doctrine outright and makes edit mode
      meaningless. A section is `lead`, `normal` or `folded` — folded being a
      one-line header the viewer taps open. Everything stays reachable.

    * It is computed PER REQUEST, exactly like `lifecycle_next`: no AST
      rewrite, no draft, no version churn, no job. The page turns over on its
      own, on builds that shipped months ago, and edit mode keeps editing the
      real tree in its real declared order.

  ## The page's phases

  Coarser than the desk's eight, because a viewer needs three states:
  `before` (it has not happened), `during` (the day itself, the current
  round, the days away) and `after`.

  ## What a section is FOR

  A section carries a SET of phases, not one. That is the one place this
  deviates from the plan as written, and the plan's own worked example is
  why: a potluck's bring list is claimed BEFORE and read ON THE DAY, while
  its RSVP is answered before and stale after that. With one label per
  section there is no way to fold the RSVP on the night and keep the menu —
  which is the example §1f uses to describe the feature. So `classify/1`
  returns a phase set; the weight is still a pure function of that set and
  the page's phase, with no scoring.

  `always` is the set of all three: it never moves.

  ## Two guards, both load-bearing

    * NOTHING FOLDS UNLESS SOMETHING LEADS. If no section belongs to the
      phase the page is in, `weights/2` returns `%{}` and the page renders
      exactly as it does today. This is what keeps the projection inert on
      the pages it has nothing useful to say about, rather than folding a
      simple page down to its header.

    * NEVER FOLD THE ONLY THING A VIEWER CAN ACT ON. A guest who cannot find
      the RSVP because the platform decided it was yesterday's news is a
      worse outcome than a static page.
  """

  alias Autogenesis.{Archetype, AstRoots, Claims, Occurrence}

  @page_phases ~w(before during after)

  # How many days past its start a trip stays `during` when the page declares
  # no agenda to read an end from. A long weekend is the honest default.
  @default_trip_days 2

  @doc "The three page phases."
  def phases, do: @page_phases

  # ══ the page's phase ══════════════════════════════════════════════════════

  @doc """
  Where the event is in its own life: `"before" | "during" | "after"`.

  Options:

    * `:today`    the viewer's day (defaults to UTC today);
    * `:last_day` a trip's final day, when the caller already knows it —
      otherwise read from the declared agenda, otherwise the start plus
      #{@default_trip_days} days.

  `:met?` WAS AN OPTION HERE, for a drive whose target the caller knew was
  reached, and it went with the `drive` shape (UX-AUDIT-9, Sep 20 2026). No
  caller ever passed it — the serializer could not afford to, since reading it
  would have meant assembling the whole `EventBrief` facts map on every
  `build_detail`. An event's phase is a fact about its DAY, which is the thing
  every remaining shape has.
  """
  def for_build(build, opts \\ [])

  def for_build(%{} = build, opts) do
    # THE EVENT'S OWN DAY (audit review, Sep 19 2026). Measured in UTC, "has it
    # happened" was wrong for half the world for part of every day: in Sydney a
    # Friday event read "not over" until 10 AM Saturday, so it sat under TODAY
    # on the rail, kept Add to calendar and withheld the wrap.
    today = Keyword.get(opts, :today) || Occurrence.event_today(build)
    archetype = Archetype.for_build(build)
    days = days_to_go(build, today)

    cond do
      # `log` HAD A CLAUSE HERE and it is the reason the shape is gone
      # (AFTER-PLAN, Sep 17 2026): a log was pinned to "during" forever — no
      # before, no after — so it could never reach the one phase this platform
      # sells. Nothing replaces it. A standing page with a rhythm is a series
      # and follows the cadence maths below like any other.

      # Still being decided — there is no day yet to be on the far side of.
      # Once the poll locks in, the lifecycle leaves "tbd" and the date maths
      # below take over, which is exactly what lock-in is for.
      archetype == "decision" and (Map.get(build, :lifecycle) == "tbd" or is_nil(days)) ->
        "before"

      # `drive` HAD A CLAUSE HERE and the shape is gone (UX-AUDIT-9, owner,
      # Sep 20 2026). It read the target instead of the day, and a drive with
      # no deadline therefore matched neither branch and sat on "before" for
      # ever: no during, no after, no wrap, and no place in the memory
      # gallery. That is the clearest statement of why the shape went. A
      # fundraiser is now a DATED event with an "amount" outcome and follows
      # the date maths below like any other occasion.

      # MULTIDAY-PLAN §2: ANY event with a declared last day – a festival or a
      # wedding weekend as much as a trip – is "during" on every one of its
      # days and "after" from the day after the last. This was the trip-only
      # clause below, keyed on the occasion when the fact is about time.
      is_integer(days) and days <= 0 and Occurrence.multi_day?(build) ->
        if Occurrence.over?(build, today), do: "after", else: "during"

      # A trip with NO declared end (every trip made before the pass, and
      # one whose host never said) keeps its guess: the agenda's last day, or
      # the start plus @default_trip_days.
      #
      # Never a REPEAT (MANUAL-LIFECYCLE-AUDIT F59, Journey 77): a kit list
      # turned into a weekly repair club kept its trip shape, and this guess
      # held its moved last Saturday "during" – taking Goings – two days past
      # the 2 AM end the host set. A repeat ends at its own last meeting, by
      # the clauses below.
      archetype == "trip" and Map.get(build, :lifecycle) != "recurring" and is_integer(days) and days <= 0 ->
        if past_last_day?(build, today, opts), do: "after", else: "during"

      # SERIES-END §2: a repeat that has run its course is AFTER — the last
      # meeting has happened and there is no next one. Must sit above the
      # clause below, which reads "no day" as "simply running" and would
      # otherwise hold a finished series on "during" forever.
      Autogenesis.Occurrence.ended?(build, today) ->
        "after"

      # Undated and unshaped: something that is simply running.
      is_nil(days) ->
        "during"

      days > 0 ->
        "before"

      # THE END TIME ENDS IT (owner, Oct 9 2026; the manual-lifecycle walk):
      # a 4–6 PM workshop sat in its before page – RSVP and all – until
      # midnight. A one-day event that says when it ends is over when that
      # time has passed on its own clock.
      days == 0 ->
        if ended_today?(build, today, opts), do: "after", else: "during"

      true ->
        "after"
    end
  rescue
    _ -> "before"
  end

  def for_build(_, _), do: "before"

  # Only a one-day dated event with an end time later than its start (an
  # 8 PM–1 AM party ends tomorrow, which the date maths already handle), and
  # only when the day asked about IS the event's today – a caller asking
  # about another day gets the day's answer, as before. `:now` is for tests.
  #
  # A SERIES' LAST MEETING ends the same way (MANUAL-LIFECYCLE-AUDIT, Oct 12
  # 2026): the final Monday of a weekly club sat on its plans page until
  # midnight. Only the last one – an ordinary meeting's end leads to the next.
  defp ended_today?(build, today, opts) do
    now = Keyword.get(opts, :now) || Occurrence.event_now(build)

    with true <- one_last_day?(build, today),
         false <- Occurrence.multi_day?(build),
         %Time{} = ends <- clock(Map.get(build, :end_time)),
         true <- NaiveDateTime.to_date(now) == today,
         true <- ends_after_start?(clock(Map.get(build, :start_time)), ends) do
      Time.compare(NaiveDateTime.to_time(now), ends) != :lt
    else
      _ -> false
    end
  end

  defp one_last_day?(build, today) do
    case Map.get(build, :lifecycle) do
      "dated" -> true
      "recurring" -> Occurrence.last_occurrence(build) == today
      _ -> false
    end
  end

  defp ends_after_start?(nil, _ends), do: true
  defp ends_after_start?(%Time{} = starts, ends), do: Time.compare(ends, starts) == :gt

  defp clock(v) when is_binary(v) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})/, String.trim(v)) do
      [_, h, m] -> with({:ok, t} <- Time.new(String.to_integer(h), String.to_integer(m), 0), do: t, else: (_ -> nil))
      _ -> nil
    end
  end

  defp clock(_), do: nil

  @doc """
  Is the event over?

  ARCHIVE-PLAN §4.2. The same reading this module already makes, published as
  a predicate so nothing has to re-derive it — which matters because the two
  places that ask are not otherwise near each other: the page ranks its
  sections by it, and `Rsvps.open?/2` stops taking answers by it.

  It is deliberately NOT `today > the start date`. A three-day trip is not
  over on day one (`past_last_day?/3` reads the declared agenda), a series is
  over when its clamp runs out rather than when its end date passes, and a
  drive is measured against its target. Every one of those is already decided
  above; a second date comparison somewhere else would get all four wrong.
  """
  # `today` nil means the event's own day (`for_build/2`), never UTC's: an
  # 8 PM party in Chicago is past midnight UTC while it is still going.
  def past?(build, today \\ nil), do: for_build(build, today: today) == "after"

  defp days_to_go(build, today) do
    case Occurrence.next(build, today) do
      %Date{} = d -> Date.diff(d, today)
      _ -> nil
    end
  end

  defp past_last_day?(build, today, opts) do
    last =
      Keyword.get(opts, :last_day) || agenda_last_day(build) ||
        case Occurrence.next(build, today) do
          %Date{} = d -> Date.add(d, @default_trip_days)
          _ -> nil
        end

    case last do
      %Date{} = d -> Date.compare(today, d) == :gt
      _ -> false
    end
  end

  # The declared agenda's furthest day — a trip that says when it ends.
  defp agenda_last_day(build) do
    Autogenesis.Agenda.items(build)
    |> Enum.map(&to_date(&1.at))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      dates -> Enum.max(dates, Date)
    end
  rescue
    _ -> nil
  end

  defp to_date(%Date{} = d), do: d
  defp to_date(%NaiveDateTime{} = n), do: NaiveDateTime.to_date(n)
  defp to_date(_), do: nil

  # ══ what each section is for ══════════════════════════════════════════════

  @doc """
  Every top-level section of every screen, mapped to the set of page phases
  it belongs to: `%{nid => ["before", "during"]}`.

  A declared `"phase"` on the node wins. Otherwise the set is inferred from
  what the section CONTAINS — the component types plus the page's declared
  pointers — which is what makes this work on pages built before any of it
  existed. Anything unrecognised is `always` and never moves.
  """
  def classify(ast) when is_map(ast) do
    pointers = pointers(ast)

    ast
    |> AstRoots.roots()
    |> Enum.flat_map(&top_level(&1))
    |> Enum.reduce(%{}, fn {node, index}, acc ->
      case node["nid"] do
        nid when is_binary(nid) and nid != "" -> Map.put(acc, nid, phases_of(node, index, pointers))
        _ -> acc
      end
    end)
  end

  def classify(_), do: %{}

  defp top_level(%{"children" => children}) when is_list(children),
    do: children |> Enum.filter(&is_map/1) |> Enum.with_index()

  defp top_level(_), do: []

  # Each pointer as the SET of state names that read it: its own list, the
  # bring list's claims list (`via`), and every derived key built from either,
  # however many hops down. WALK-LOG journey 6: matched on the list's name
  # alone, the gathering shell's bring list – drawn through `items_flagged`,
  # with the claims under it read from `brings` – was "always", so the day
  # after Taco Night it still led with "Still needed 4" and claim buttons.
  defp pointers(ast) do
    derived = derived_sources(ast)
    # Every declared list (DAYS-AND-SLOTS-PLAN §B7: a page may have several).
    claims = Claims.declared_specs(ast)

    %{
      claims: reach(Enum.flat_map(claims, &[spec_source(&1), spec_source(&1[:via])]), derived),
      agenda: reach([spec_source(Autogenesis.Agenda.spec(ast))], derived),
      poll: reach([spec_source(Autogenesis.Poll.spec(ast))], derived),
      opens: opens(ast)
    }
  end

  # action id -> the state names the screen it opens reads. WALK-LOG journey
  # 6: the gathering shell's "Edit the list" is a loose button whose action
  # opens the list's own screen, so it read as "always" and stayed on the
  # page after the list had folded away. A block that opens a screen about
  # the bring list is about the bring list.
  defp opens(ast) do
    screens = if is_map(ast["screens"]), do: ast["screens"], else: %{}

    for {id, %{"type" => "navigate", "screen" => screen}} <- Map.get(ast, "actions") || %{},
        is_map(screens[screen]),
        into: %{},
        do: {id, sources_in(screens[screen])}
  rescue
    _ -> %{}
  end

  # A loose BUTTON only: a section or the opening banner that happens to hold
  # one is read by what it shows, never by where one of its buttons goes.
  defp opened_sources(%{"type" => "Button"} = node, opens) when map_size(opens) > 0 do
    node
    |> action_ids()
    |> Enum.reduce(MapSet.new(), fn id, acc -> MapSet.union(acc, Map.get(opens, id, MapSet.new())) end)
  end

  defp opened_sources(_node, _opens), do: MapSet.new()

  defp action_ids(%{} = node) do
    own = if is_binary(node["action_id"]), do: [node["action_id"]], else: []
    own ++ Enum.flat_map(Map.values(node), &action_ids/1)
  end

  defp action_ids(list) when is_list(list), do: Enum.flat_map(list, &action_ids/1)
  defp action_ids(_), do: []

  defp spec_source(%{source: s}) when is_binary(s) and s != "", do: s
  defp spec_source(_), do: nil

  # derived key -> the state names its spec reads.
  defp derived_sources(ast) do
    case ast["derived_keys"] do
      derived when is_map(derived) ->
        Map.new(derived, fn {key, spec} ->
          srcs = if is_map(spec), do: [spec["source"], spec["lookup_source"]] ++ List.wrap(spec["sources"]), else: []
          {key, Enum.filter(srcs, &is_binary/1)}
        end)

      _ ->
        %{}
    end
  end

  # The roots plus every derived key reading one of them, to a fixpoint.
  # Bounded by the number of derived keys, so a cycle cannot loop.
  defp reach(roots, derived) do
    roots = roots |> Enum.reject(&is_nil/1) |> MapSet.new()
    if MapSet.size(roots) == 0, do: nil, else: grow(roots, derived, map_size(derived))
  end

  defp grow(set, _derived, 0), do: set

  defp grow(set, derived, budget) do
    more = for {key, srcs} <- derived, Enum.any?(srcs, &MapSet.member?(set, &1)), into: set, do: key
    if MapSet.size(more) == MapSet.size(set), do: set, else: grow(more, derived, budget - 1)
  end

  defp reads?(_sources, nil), do: false
  defp reads?(sources, names), do: not MapSet.disjoint?(sources, names)

  # The page's own chrome. Never moves, whatever it happens to contain — a
  # header with a countdown in it is still the header.
  @chrome ~w(PageHeader Toolbar NavBar Tabs TabView StickyBar Fab Breadcrumbs Sidebar Drawer)

  # Read on the day and only on the day.
  #
  # NOT NextUp (Sep 14 2026). It sat here, so a series' "Next practice" block
  # folded to the bottom of its own page two days out — the one moment the
  # answer to "when is the next one?" matters most. It is the event's WHEN,
  # read in every phase, so it has no entry in any list: a section holding
  # only a NextUp falls through to "always", and a section holding it beside
  # something more specific (an Rsvp, an Agenda) still reads as that thing.
  # The renderer keeps a leading NextUp in place (`_phaseOrder`).
  @during ~w(Agenda DayStrip IntervalTimer Timer Scoreboard SlotBoard Bracket StatusFlow)

  # The wrap-up.
  @after_ ~w(Settlement Reviews)

  # Filled AT the event and looked at afterwards.
  @during_after ~w(PhotoGallery PhotoDrop StickerWall Collage Guestbook)

  # Answered in advance.
  @before ~w(Rsvp DatePoll Countdown Waitlist ContactCapture)

  defp phases_of(node, index, pointers) do
    case declared(node) do
      nil -> inferred(node, index, pointers)
      set -> set
    end
  end

  defp declared(%{"phase" => p}) when is_binary(p) do
    case p do
      "always" -> @page_phases
      v -> if v in @page_phases, do: [v], else: nil
    end
  end

  defp declared(%{"phase" => list}) when is_list(list) do
    case Enum.filter(list, &(&1 in @page_phases)) do
      [] -> nil
      set -> Enum.sort(set)
    end
  end

  defp declared(_), do: nil

  # Precedence, not accumulation: a section is the most specific thing in it.
  # A section holding both an Agenda and an Rsvp is a badly shaped page, and
  # leading with the schedule is the better of the two readings.
  defp inferred(node, _index, pointers) do
    types = types_in(node)
    sources = MapSet.union(sources_in(node), opened_sources(node, Map.get(pointers, :opens, %{})))

    cond do
      any?(types, @chrome) -> @page_phases
      any?(types, @during) -> ["during"]
      reads?(sources, pointers.agenda) -> ["during"]
      any?(types, @after_) -> ["after"]
      any?(types, @during_after) -> ["after", "during"]
      # The bring list: claimed before, read on the day. Both, which is the
      # whole reason a section carries a set.
      reads?(sources, pointers.claims) -> ["before", "during"]
      # ARCHIVE-PLAN §2.1: THE NODE DOES TWO JOBS. `Rsvp` sat under @before,
      # which was true when an RSVP was a thing you answered beforehand - but
      # the same node also draws the ROSTER, which is exactly what somebody
      # opens a finished event for ("they want to stalk the guestlist"). One
      # classification cannot rank both: folding sinks the roster, leading
      # re-offers a control for an event that has happened. So the two halves
      # separate - the section reads before AND after, and the ANSWER half
      # stands down on its own once the event is over (`Rsvps.open?/2`), which
      # leaves `show_list` as all that is left of the node on an after page.
      roster?(node) -> ["after", "before"]
      any?(types, @before) -> ["before"]
      reads?(sources, pointers.poll) -> ["before"]
      true -> @page_phases
    end
  end

  defp any?(types, list), do: Enum.any?(list, &MapSet.member?(types, &1))

  @doc """
  When a section holding ONE component of this type would lead: a phase set,
  or nil when the type says nothing about time (it reads in every phase).

  AI-DOOR-PLAN: this is how an IDEA knows its phase. A capability card names
  the component it adds, and the card's phase is the reading this module will
  give the section it lands in – read from the same lists, so the Ideas list
  and the page cannot disagree about when a thing matters.
  """
  def phases_for_type(type) when is_binary(type) do
    types = MapSet.new([type])

    cond do
      any?(types, @chrome) -> nil
      any?(types, @during) -> ["during"]
      any?(types, @after_) -> ["after"]
      any?(types, @during_after) -> ["after", "during"]
      any?(types, @before) -> ["before"]
      true -> nil
    end
  end

  def phases_for_type(_), do: nil

  # An Rsvp that draws the list. `show_list` DEFAULTS TO TRUE (the platform
  # draws the roster without the page asking), so only an explicit `false`
  # takes it back - which is also the one case where there is nothing left to
  # read afterwards.
  defp roster?(%{} = node) do
    if node["type"] == "Rsvp" do
      node["show_list"] != false
    else
      node |> Map.values() |> Enum.any?(&roster?/1)
    end
  end

  defp roster?(list) when is_list(list), do: Enum.any?(list, &roster?/1)
  defp roster?(_), do: false

  # ── subtree reads ─────────────────────────────────────────────────────────

  @doc false
  def types_in(node), do: collect(node, MapSet.new(), :type)

  @doc false
  def sources_in(node), do: collect(node, MapSet.new(), :source)

  defp collect(%{} = node, acc, mode) do
    acc =
      case mode do
        :type ->
          case node["type"] do
            t when is_binary(t) -> MapSet.put(acc, t)
            _ -> acc
          end

        :source ->
          Enum.reduce(node, acc, fn {k, v}, a -> add_source(k, v, a) end)
      end

    node
    |> Map.values()
    |> Enum.reduce(acc, &collect(&1, &2, mode))
  end

  defp collect(list, acc, mode) when is_list(list),
    do: Enum.reduce(list, acc, &collect(&1, &2, mode))

  defp collect(_, acc, _), do: acc

  # A state key is referenced either bare (`data_source`, `collection`) or
  # through a binding (`"$state.blocks"`, `"$state.blocks.length"`).
  defp add_source(k, v, acc) when is_binary(v) and v != "" do
    # The binding is read first: a `data_source` written "$state.brings" used
    # to be kept whole, so it matched no pointer (WALK-LOG journey 6).
    cond do
      String.starts_with?(v, "$state.") -> MapSet.put(acc, v |> String.slice(7..-1//1) |> String.split(".") |> hd())
      k in ~w(data_source collection source items_source) -> MapSet.put(acc, v)
      true -> acc
    end
  end

  defp add_source(_, _, acc), do: acc

  # ══ which page shows (COMPONENT-CONTRACT-PLAN §1–§3, Sep 24 2026) ════════
  #
  # An event has TWO PAGES, each its own screen (`EventPages`): Plans
  # (`before`) and Memories (`after`). The event's own moment still has three
  # values – `for_build/2` above, read by words such as a shell's "It's
  # today" – but the day itself is not a page: it shows Plans (owner, Sep 24:
  # a third page confused more than it helped). A called-off event stays on
  # Plans (`page_of/2`).
  #
  # WHAT WENT (owner, Sep 24): the platform no longer folds, leads or ranks
  # sections by phase when a page is viewed. The content reading above
  # (`classify/1`) survives for one job: telling which page a NEW block
  # belongs on when nobody said (`EventPages.page_for_node/2`).

  @pages ~w(before after)

  @doc "The two pages an event has."
  def pages, do: @pages

  @doc """
  The page a viewer sees: "before" | "after". The day itself is Before; After
  once the event is over. There is no switch (owner, Sep 25 2026): every
  event shows its Memories page once it is over; a tree without one keeps
  drawing Plans (the renderer's fallback, `EventPages.screen_for/2`).
  """
  def page_for(build, opts \\ []) do
    page_of(build, for_build(build, opts))
  end

  @doc """
  The page for a moment already worked out – `page_for/2` without re-reading
  the date. A called-off event never turns to Memories (UX-AUDIT-12 M6): it
  did not happen, so it has nothing to remember, and its Plans page is where
  the called-off notice stands.
  """
  def page_of(build, "after") do
    if called_off?(build), do: "before", else: "after"
  end

  def page_of(_build, _moment), do: "before"

  defp called_off?(%{cancelled_at: at}) when not is_nil(at), do: true
  defp called_off?(_), do: false

  @doc """
  The phase set one top-level block's CONTENT reads as – the pre-pick's
  source (`EventPages.page_for_node/2`). Same reading as `classify/1`, for a node the
  caller holds rather than one found in the tree.
  """
  def phases_for_node(ast, node) when is_map(node) do
    phases_of(node, 0, pointers(if is_map(ast), do: ast, else: %{}))
  rescue
    _ -> @page_phases
  end

  def phases_for_node(_, _), do: @page_phases

  # ══ the whole projection, for the serializer ══════════════════════════════

  @doc """
  Everything the client needs about pages, in one call so the serializer
  decodes the tree once: `%{phase:, page:, section_roles:, host_tabs:}`.

    * `phase` – the event's own moment (before | during | after), for words;
    * `page` – which page shows (before | after); the renderer draws that
      page's screen (`EventPages.screen_for/2`);
    * `host_tabs` – the edit-mode tabs, one per page.
  """
  def project(build, raw \\ nil, opts \\ []) do
    phase = for_build(build, opts)
    page = page_of(build, phase)
    ast = decode(raw || Map.get(build, :raw_code))

    %{
      phase: phase,
      page: page,
      # OCCASION-PLAN §1: what each section is ABOUT (the jump bar).
      section_roles: Autogenesis.SectionRole.classify(ast),
      # A PAST EVENT HAS NO PLANS (owner, Sep 27 2026): it was added after it
      # happened, so its host edits the Memories page and nothing else.
      host_tabs: if(Autogenesis.Attendance.retro?(build), do: ["after"], else: @pages)
    }
  rescue
    _ ->
      %{phase: "before", page: "before", section_roles: %{}, host_tabs: @pages}
  end

  defp decode(%{} = ast), do: ast

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
