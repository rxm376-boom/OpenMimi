defmodule Autogenesis.Care do
  @moduledoc """
  CARE-PLAN §3d — DELIVERY and the one extension of "Mimi proposes, the
  host sends".

  THE DIGEST. The LifecycleSweeper runs the watchers daily inside the
  window (d-7 → wrap). Every concern at `:attention` or above that the
  hosts have not been told about — or whose severity ROSE since — goes into
  ONE push per event per day (`kind: "concerns"`, opens the desk). What was
  told is remembered per concern id with its severity in the `watch_fired`
  Store row (the `lifecycle_fired` pattern), so a 70% forecast re-fires a
  50% one and a wobble inside a band does not.

  "LET MIMI HANDLE IT" — per FAMILY toggles the owner sets on the desk
  (`auto_care` Store row), modelled on auto-chase. Default OFF.

    * weather   → when a weather/heat/air concern appears, Mimi says so
                  ITSELF, in its own name ("Mimi · for <host>"): a message
                  in the group chat when the chat is a discussion, else a
                  blast to everyone. Information only — moving the time
                  is a `:details` proposal to the host, never Mimi's call.
    * coverage  → when a need has nothing on the bring list, Mimi asks
                  the group in the HOST's approved words (a template
                  approved once; `{item}` is the dish — "a vegetarian
                  main"). Never names a guest.
    * questions → reserved (a host-approved FAQ Mimi may answer from);
                  not built in this pass.

  Every autonomous send is logged (`AutomationLog` kind "care", shown on
  the desk as "Mimi told the group about the rain at 9:12"), sent at most
  once per concern id, and the owner gets a quiet in-app line about it.
  """

  require Logger

  alias Autogenesis.{ActionExecutor, EventBrief, HostNotify, Sandbox, Watchers}

  @fired_key "watch_fired"
  @settings_key "auto_care"
  @families ~w(weather coverage)
  @template_max 280
  @default_template "Still need someone to bring {item} – can you grab it? Label it and you're a hero."

  # ── settings ───────────────────────────────────────────────────────────────

  @doc "The families a host can hand to Mimi."
  def families, do: @families

  @doc "Mimi's own coverage words (WORDS-PLAN reads them as the default)."
  def default_template, do: @default_template

  @doc "The desk's view of the toggles."
  def settings_for(build) do
    id = Map.get(build, :id)

    stored =
      case is_integer(id) && Sandbox.Store.get_raw(id, @settings_key, nil) do
        %{} = m -> m
        _ -> %{}
      end

    %{
      "weather" => stored["weather"] == true,
      "coverage" => stored["coverage"] == true,
      "coverage_template" => stored["coverage_template"] || @default_template,
      "default_template" => @default_template,
      "log" => recent_log(id)
    }
  rescue
    _ -> %{"weather" => false, "coverage" => false, "coverage_template" => @default_template, "default_template" => @default_template, "log" => []}
  end

  @doc "Owner-set toggles: %{\"weather\" => bool, \"coverage\" => bool, \"coverage_template\" => str}."
  def set(build, params) when is_map(params) do
    current =
      case Sandbox.Store.get_raw(build.id, @settings_key, nil) do
        %{} = m -> m
        _ -> %{}
      end

    template =
      case params["coverage_template"] do
        t when is_binary(t) -> t |> String.trim() |> String.slice(0, @template_max)
        _ -> current["coverage_template"]
      end

    next =
      current
      |> maybe_put("weather", params["weather"])
      |> maybe_put("coverage", params["coverage"])
      |> Map.put("coverage_template", if(template in [nil, ""], do: @default_template, else: template))

    Sandbox.Store.put_quiet(build.id, @settings_key, next)
    {:ok, settings_for(build)}
  end

  defp maybe_put(map, key, v) when is_boolean(v), do: Map.put(map, key, v)
  defp maybe_put(map, _key, _), do: map

  # ── dismissing a concern ───────────────────────────────────────────────────

  @dismissed_key "concern_dismissed"

  @doc """
  DISMISS-AT-SEVERITY (ANNOUNCE-PLAN §4).

  A host could not put a concern down. `watch_fired` stops a concern PUSHING
  twice at the same severity, but the row itself sat on the desk until the
  condition went away on its own — so a host who has decided the rain doesn't
  matter looked at the rain every day until the forecast changed. A desk with
  a row the host has already answered is a desk that stops being read, and a
  badge saying "2 things to sort" stops being true.

  A plain dismiss would lie when things get worse, so this stores the SEVERITY
  it was dismissed at — the same shape, in the same Store neighbourhood, as
  `watch_fired`. Put down at `:attention`, a concern comes back at `:urgent`;
  and a change notice put down ("that didn't need saying") cannot hide the
  NEXT change, whose id carries a different fingerprint.

  It is also the only feedback the manager can have inside the rules: not
  cross-event memory, not a profile fact — just "this host, this event, does
  not care about this".
  """
  def dismissed(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @dismissed_key, nil) do
      %{"by_id" => %{} = m} -> m
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  def dismissed(_), do: %{}

  @doc "Put a concern down at the severity it has now."
  def dismiss(build_id, concern_id, severity) when is_integer(build_id) and is_binary(concern_id) do
    next = Map.put(dismissed(build_id), concern_id, Watchers.rank(severity))
    Sandbox.Store.put_quiet(build_id, @dismissed_key, %{"by_id" => next})
    {:ok, next}
  rescue
    _ -> {:error, :failed}
  end

  def dismiss(_, _, _), do: {:error, :bad_args}

  @doc "Pick it back up (the desk's Undo)."
  def undismiss(build_id, concern_id) when is_integer(build_id) and is_binary(concern_id) do
    next = Map.delete(dismissed(build_id), concern_id)
    Sandbox.Store.put_quiet(build_id, @dismissed_key, %{"by_id" => next})
    {:ok, next}
  rescue
    _ -> {:error, :failed}
  end

  def undismiss(_, _), do: {:error, :bad_args}

  @doc """
  Drop the concerns this host has put down, unless they have got worse. Pure
  when given the map, so the desk and the digest share ONE rule — they
  diverged over phase suppression once already, and that cost a push about a
  row the desk then refused to show.
  """
  def undismissed(concerns, %{} = dismissed_map) do
    Enum.reject(concerns, fn c ->
      Watchers.rank(c.severity) <= Map.get(dismissed_map, c.id, -1)
    end)
  end

  def undismissed(concerns, build_id) when is_integer(build_id),
    do: undismissed(concerns, dismissed(build_id))

  def undismissed(concerns, _), do: concerns

  # ── the daily sweep ────────────────────────────────────────────────────────

  @doc """
  Should the manager think about this event today?

  THE BUG THIS FIXES. `sweep/2` had exactly two callers: the undated pass
  (SKELETON §3, decision/drive only) and `refresh_conditions/2`, which sits
  inside `Conditions.in_window?/2`. That predicate answers the WEATHER
  question — is the date close enough to forecast — and it was answering
  "does the manager run" too. So a dated event more than seven days out had
  no manager at all: no digest, no autonomous acting, nothing, until d-7.
  The most ordinary event on the platform, a dinner six weeks away, had one
  week of manager at the end of its life and silence before it.

  The tell that this was an accident rather than a design: `quiet_since` is
  written for `days > 1 and days <= 14` and could never fire above 7.

  THE FIX is that the manager is awake for the event's whole life and each
  WATCHER keeps its own window, which is where those decisions already
  lived. The conditions readers still gate on `in_window?` (there is no
  forecast for a party six weeks out, and `Conditions.weather/2` returns nil
  outside the window anyway). `asks` still waits for the last week unless
  the question is required. `watch_fired` still means a concern only pushes
  when its severity rises, so widening the window does not widen the noise.

  The one bound is the tail: after the event the manager has
  `Watchers.closing_days/0` days to say how it went, and then stops for
  good. A page that speaks up a fortnight later has lost track of the event
  rather than kept track of it.
  """
  def due?(build, today \\ Date.utc_today()) do
    # ANNOUNCE-PLAN §3: a called-off event needs no manager. Nothing is left
    # to organise, and a forecast for a party that is not happening is the
    # kind of line that makes a host stop trusting the rest of them.
    cond do
      Autogenesis.Announce.cancelled?(build) ->
        false

      # SERIES-END §2: a series that has run its course needs no manager
      # either, and the `nil -> true` below is exactly why it has to be said
      # here. That clause means "undated, so always due" — an ongoing page
      # with no terminus. A finished series ALSO has no next occurrence, and
      # without this it would inherit "always due" and be swept forever.
      Autogenesis.Occurrence.ended?(build, today) ->
        # ...with the SAME tail every other event gets. Standing down the
        # instant the last meeting passes is what left a finished series with
        # no last word at all: the concern was computed on the desk and never
        # delivered, which is the exact failure the dated tail below exists to
        # prevent. Measured from the last MEETING, since days_to_go is nil.
        case Autogenesis.Occurrence.last_occurrence(build) do
          %Date{} = last -> Date.diff(today, last) <= Watchers.closing_days()
          _ -> false
        end

      # MULTIDAY-PLAN §2: the tail is measured from the LAST day, so a week
      # away keeps its manager all week and for the same days after.
      # `days_to_end` is days-to-go on a one-day event.
      true ->
        case Autogenesis.Conditions.days_to_go(build, today) do
          nil ->
            true

          n when n >= 0 ->
            true

          n ->
            past = Autogenesis.Occurrence.days_to_end(build, today) || n
            past >= -Watchers.closing_days() or orders_owed?(build, past)
        end
    end
  rescue
    _ -> false
  end

  # WALKS-37-40-PLAN §4: a shop with orders nobody marked paid keeps its
  # manager – and so its Needs you row on the home – past the closing days,
  # until they are ticked or `orders_tail/0` days have gone. A string test
  # first, so no other event decodes anything.
  @orders_tail 30

  @doc "How many days after a sale its unpaid orders keep the manager awake."
  def orders_tail, do: @orders_tail

  defp orders_owed?(%{raw_code: raw, id: id}, past) when is_binary(raw) and is_integer(id) do
    past >= -@orders_tail and String.contains?(raw, "\"checkout\"") and
      (case Jason.decode(raw) do
         {:ok, %{} = ast} ->
           state = Autogenesis.Sandbox.Store.get_raw(id, "app_state", nil) || Map.get(ast, "state") || %{}
           (Autogenesis.Orders.unpaid(ast, state, id) || 0) > 0

         _ ->
           false
       end)
  rescue
    _ -> false
  end

  defp orders_owed?(_, _), do: false

  @doc """
  Run the watchers for a build on `today` (the owner's day): act on what the
  host handed to Mimi, then digest the rest to the hosts. Returns
  %{acted: [ids], told: [ids]}.
  """
  def sweep(build, today \\ Date.utc_today()) do
    if swept_today?(build.id, today) do
      %{acted: [], told: []}
    else
      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(today)})
      do_sweep(build, today)
    end
  end

  defp swept_today?(build_id, today) do
    build_id |> Sandbox.Store.get_raw("care_swept", nil) |> swept_on?(today)
  rescue
    _ -> false
  end

  @doc """
  Has a `care_swept` row already been stamped for `today`? Over the row, not
  the build, so the LifecycleSweeper can read the stamp for a whole batch in
  one query and skip the events already done — which is every event on all
  but one of the day's 96 runs. `sweep/2` still asks for itself.
  """
  def swept_on?(%{"for" => d}, %Date{} = today), do: d == Date.to_iso8601(today)
  def swept_on?(_, _), do: false

  defp do_sweep(build, today) do
    {facts, concerns, fired, settings} = read(build, today)

    # Shape proposals are :info (never a push) but still run by themselves
    # when handed over, so they ride the fresh set on their own family.
    fresh =
      Enum.filter(concerns, fn c ->
        (Watchers.rank(c.severity) >= 1 or c.family == "shape") and
          Watchers.rank(c.severity) > Map.get(fired, c.id, -1)
      end)

    # CHECKBACK-PLAN §3: three ways out, not two. `told` is what the host is
    # pushed about. `missed` is an act the host HANDED OVER that did not
    # happen — it failed, or one of its own guards (one page change a day,
    # never on the day of) said not today. A missed concern must not be
    # stamped as fired below, or the one case where Mimi was supposed to
    # handle it is the one case nobody ever hears about again.
    {acted, told, missed} =
      Enum.reduce(fresh, {[], [], []}, fn c, {acted, told, missed} ->
        cond do
          not handled_by_mimi?(c, settings) ->
            {acted, [c.id | told], missed}

          # ASSISTANT-BLUEPRINT §4.2: an act that reaches people is QUEUED, not
          # run – the host sees it in Coming up and it goes at its time
          # (`Autogenesis.Intents`, `Autogenesis.Pacing`). The real-time lane
          # (`act_now/1`) has usually queued it already, and a second queue of
          # the same act is a no-op on its key.
          queued?(c) ->
            case queue(build, c, settings, facts) do
              :ok -> {[c.id | acted], told, missed}
              _ -> {acted, told, [c.id | missed]}
            end

          true ->
            case act(build, c, settings, facts) do
              :ok -> {[c.id | acted], told, missed}
              _ -> {acted, told, [c.id | missed]}
            end
        end
      end)

    told = Enum.reject(told, fn id -> Enum.any?(fresh, &(&1.id == id and &1.family == "shape")) end)

    # ALERTS-PLAN §2: the room gets the forecast as a bare FACT, and only when
    # Mimi did not already put its own warmer, drafted sentence there. Both
    # would be the same news twice in one room. This is the rule the whole
    # section rests on seen from the other side: a host who handed the weather
    # over gets the words Mimi wrote, and everyone else gets the fact instead
    # of nothing.
    room_conditions(build, facts, fresh, told)

    if told != [] do
      # WHAT NEEDS THE HOST, APART FROM WHAT IS ONLY NEWS (WALK-LOG journey 3).
      # The brief says "N things need you", and it was counting Mimi's hello –
      # a row with nothing to do – so three new events made "7 things need
      # you" while the bell's strip beside it said 3. A concern with no
      # proposal is a note: it still reaches the host, and is never counted.
      {needs, notes} =
        fresh
        |> Enum.filter(&(&1.id in told))
        |> Enum.split_with(&(get_in(&1, [:proposal, :kind]) != :none))

      titles = needs |> Enum.map(& &1.title) |> Enum.take(3)

      # THE SENTENCE ONLY. The event's name was prefixed here to make up for
      # a push whose title and body were the same string; `HostNotify` puts
      # the name in the push's TITLE now, and the in-app row has always drawn
      # it in its own chip — so this line was the name's third appearance.
      # ASSISTANT-BLUEPRINT §3.8: ONE MORNING MESSAGE PER HOST. The digest is
      # left for the host's brief (`Workers.HostBrief`), which gathers every
      # event swept this morning into one push – a host with four events used
      # to get four. A single thing to decide still opens that decision.
      Sandbox.Store.put_quiet(build.id, "digest_pending", %{
        "for" => Date.to_iso8601(today),
        "titles" => titles,
        "notes" => notes |> Enum.map(& &1.title) |> Enum.take(3),
        "concern" => if(match?([_], needs), do: hd(needs).id)
      })

      [build.owner_id | Sandbox.cohost_user_ids(build.id)]
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()
      |> Enum.each(&Autogenesis.Workers.HostBrief.enqueue(&1, today))
    end

    # Spent = the host now knows, or Mimi handled it. A missed one is left
    # unstamped on purpose: that IS the retry, and it is the only thing that
    # brings a refused page proposal or a failed blast back tomorrow.
    spent = Enum.reject(fresh, fn c -> c.id in missed end)

    unless spent == [] do
      Sandbox.Store.put_quiet(build.id, @fired_key, %{
        "by_id" => Enum.reduce(spent, fired, fn c, acc -> Map.put(acc, c.id, Watchers.rank(c.severity)) end)
      })
    end

    # The bell's open-decisions strip: what this event would put in front of
    # the host today, for a host who has not opened its desk – counted by the
    # desk's own function, so the two can never disagree (UX-AUDIT-11 M2).
    # LAST, after every act and write above, so what Mimi queued is in Coming
    # up rather than counted as waiting; it reads the event afresh for that
    # reason, outside the read half's scope.
    AutogenesisWeb.BuildChannel.Mimi.refresh_needs(build, today)

    %{acted: Enum.reverse(acted), told: Enum.reverse(told), missed: Enum.reverse(missed)}
  rescue
    e ->
      Logger.warning("Care.sweep failed for build #{build.id}: #{Exception.message(e)}")
      %{acted: [], told: []}
  end

  # THE READ HALF, UNDER ONE READ SCOPE. The brief, the watchers, the phase
  # rule, the dismissals and the manager's settings each read what they need
  # for themselves — right for each alone, and once a day per event it was the
  # build row five times (page tree included), `app_state` twice, the guest
  # list three times: ~42 queries an event. The desk solved the same shape the
  # same way (`Autogenesis.ReadScope`).
  #
  # Primed with the row the sweeper already loaded, so the build is not read
  # at all. The scope CLOSES before anything acts: the act half runs verbs,
  # blasts and page changes, and must never read a snapshot its own writes
  # cannot reach — which is why LifecycleSweeper refuses a scope around the
  # whole sweep. The one write in here is the brief caching the day's
  # `conditions` row, and it goes through `Sandbox.Store`, which forgets the
  # key it writes.
  defp read(build, today) do
    Autogenesis.ReadScope.run(fn ->
      Autogenesis.ReadScope.prime({:build, build.id}, build)

      facts = EventBrief.build(build.id, today: today)
      # The desk's phase rule, applied here too: a push about a concern the
      # desk then refuses to show is worse than either behaviour alone. This
      # started mattering when the sweep reached undated events, where
      # "always_on" suppresses everything but shape proposals.
      concerns =
        Watchers.concerns(facts, build, today)
        |> EventBrief.visible_concerns(build, facts, today)
        # ANNOUNCE-PLAN §4: a concern the host has put down is not pushed
        # either. The desk applies the same rule — a digest about a row the
        # desk refuses to show is the exact failure the phase rule above was
        # written to stop.
        |> undismissed(build.id)

      fired = fired_map(build.id)
      # MANAGER-PLAN §1: the master "Let Mimi act" switch gates every family;
      # weather/coverage keep their own rows underneath it.
      settings = Autogenesis.Manager.settings_for(build)

      {facts, concerns, fired, settings}
    end)
  end

  defp fired_map(build_id) do
    case Sandbox.Store.get_raw(build_id, @fired_key, nil) do
      %{"by_id" => %{} = m} -> m
      _ -> %{}
    end
  end

  defp handled_by_mimi?(%{family: "weather", proposal: %{kind: k}}, settings) when k in [:chat, :blast],
    do: Autogenesis.Manager.acts?(settings, "weather")

  defp handled_by_mimi?(%{family: "coverage", proposal: %{kind: :blast}}, settings),
    do: Autogenesis.Manager.acts?(settings, "coverage")

  # THE PLAN FOR TOMORROW (Sep 17 2026): the roundup's own drafted words, to
  # the people coming – only once the host handed the family over.
  defp handled_by_mimi?(%{family: "roundup", proposal: %{kind: :blast, draft: draft}}, settings)
       when is_binary(draft) and draft != "",
       do: Autogenesis.Manager.acts?(settings, "roundup")

  # ASSISTANT-BLUEPRINT §3.2: the jobs whose act is a message with its words
  # already written (from `Words`) – the maybes, the lift ask, the target-met
  # thanks.
  defp handled_by_mimi?(%{family: f, proposal: %{kind: :blast, draft: draft}}, settings)
       when f in ["maybes", "transport", "met"] and is_binary(draft) and draft != "",
       do: Autogenesis.Manager.acts?(settings, f)

  # A VERB THAT SPEAKS NEEDS WORDS, and this is the one proposal that can
  # arrive without them: `answer_question` carries the row it answers whether
  # or not the details could answer it, because the desk row is still a door
  # the host types into. Care has no typist. Without this clause the sweep
  # would call the verb with no text every night, fail, and bring the same
  # concern back tomorrow — a silent retry loop around a question only a
  # person can answer. (FACTS-HANDOFF §3.)
  defp handled_by_mimi?(%{proposal: %{kind: :act, verb: "answer_question", args: args}}, _settings)
       when not is_map_key(args, "text"),
       do: false

  # MANAGER-PLAN §2: a verb proposal runs by itself when its family is
  # handed over AND the verb is auto-eligible (set_when never is).
  defp handled_by_mimi?(%{family: family, proposal: %{kind: :act, verb: verb}}, settings),
    do: Autogenesis.Manager.acts?(settings, family) and Autogenesis.Manager.auto_eligible?(verb)

  # MANAGER-PLAN §3: a tidy runs by itself under "shape · tidy", at most one
  # page change a day, never on the day of the event. SO DOES AN :add, under
  # "shape · add" — both sub-switches default ON, and what keeps a page from
  # changing by itself is the MASTER switch ("let Mimi shape the page"), which
  # is off until the owner turns it on (Manager.settings_for/1). The line here
  # used to say an add never runs by itself, which the clause below has not
  # been true of since MANAGER-PLAN shipped; corrected Sep 10 2026 rather
  # than left, because a false comment sitting on a gate is worse than none.
  defp handled_by_mimi?(%{family: "shape", proposal: %{kind: :tidy}}, settings),
    do: Autogenesis.Manager.shapes?(settings, "tidy")

  defp handled_by_mimi?(%{family: "shape", proposal: %{kind: :add}}, settings),
    do: Autogenesis.Manager.shapes?(settings, "add")

  defp handled_by_mimi?(_, _), do: false

  # ── the real-time lane and the queue (ASSISTANT-BLUEPRINT §4.2, §4.4) ───────

  @doc """
  THE LANE (`Workers.MimiLane`): something on the event changed, so look for
  acts the host handed to Mimi and queue them. Queues only – nothing is sent
  here, and nothing is pushed to the host except the heads-up for a newly
  queued act. The digest stays in `sweep/2`, once a day.
  """
  def act_now(build) do
    today = Autogenesis.OwnerClock.today(build)

    if Autogenesis.Announce.cancelled?(build) or not due?(build, today) do
      :ok
    else
      {facts, concerns, _fired, settings} = read(build, today)
      Autogenesis.Answers.ensure_matches(build, Map.get(facts, :open_questions, []))

      concerns
      |> Enum.filter(&(Watchers.rank(&1.severity) >= 1 and queued?(&1) and handled_by_mimi?(&1, settings)))
      |> Enum.each(&queue(build, &1, settings, facts))

      :ok
    end
  rescue
    e ->
      Logger.warning("Care.act_now failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      :ok
  end

  # What goes through the queue: every act that reaches people. Page changes
  # keep their own rules (one a day, never on the day, always with an Undo),
  # and the change notice has its own settle-then-send worker
  # (`Workers.AnnounceAuto`), which asks the queue's gate before it sends.
  defp queued?(%{family: f}) when f in ["shape", "announce"], do: false
  defp queued?(%{proposal: %{kind: k}}) when k in [:tidy, :add], do: false
  defp queued?(_), do: true

  @doc "The key an act of this concern holds in the queue."
  def intent_key(%{id: id}), do: "concern:" <> id
  def intent_key(id) when is_binary(id), do: "concern:" <> id

  @doc false
  # Queue one handed-over concern. `:ok` once it is in the queue in any state
  # – a stopped or already-sent act is the host's answer, not a failure.
  def queue(build, c, settings, facts) do
    d = describe(build, c, settings, facts)
    measure = Autogenesis.Checkback.stamp([c.family | List.wrap(Map.get(c.proposal, :verb))], facts)

    attrs = %{
      key: intent_key(c),
      job: c.family,
      title: d.title,
      words: d.words,
      editable: d.editable,
      audience: d.audience,
      recipients: d.recipients,
      verb: d.verb,
      args: d.args,
      concern_id: c.id,
      due_at: Autogenesis.Pacing.due_at(build, c.family),
      measure: measure
    }

    case Autogenesis.Intents.hold(build, attrs) do
      {:new, row} ->
        heads_up(build, row)

        Autogenesis.Funnel.track("mimi_intent_held", %{
          user_id: build.owner_id,
          build_id: build.id,
          props: %{"job" => c.family, "hold_min" => Autogenesis.Pacing.of(c.family).hold}
        })

        :ok

      {:known, _row} ->
        :ok

      _ ->
        :error
    end
  end

  # THE HEADS-UP: the host hears that a send is coming, with the one popup that
  # can stop or change it. Only for a real hold – an approved answer going out
  # in two minutes is not worth a buzz, and the host hears after, in Done.
  @doc false
  def heads_up(build, row) do
    pace = Autogenesis.Pacing.of(row.job)

    if pace.hold >= 10 or is_integer(pace.slot) do
      line = heads_up_line(build, row)

      HostNotify.hosts(build, line, %{
        "kind" => "intent_held",
        "open" => "decision",
        "intent" => row.id
      })

      # §3.6 APPROVE FROM ANYWHERE: a host no push can reach hears it by email,
      # with a signed link to stop it or send it now.
      email_heads_up(build, row, line)
    end

    :ok
  rescue
    _ -> :ok
  end

  defp email_heads_up(build, row, line) do
    [build.owner_id | Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.reject(&Autogenesis.Reach.push?/1)
    |> Enum.each(fn uid ->
      case Autogenesis.Repo.get(Autogenesis.Accounts.User, uid) do
        %Autogenesis.Accounts.User{email: email} when is_binary(email) and email != "" ->
          url = AutogenesisWeb.DecisionController.url_for(build.id, row.id, uid)

          Autogenesis.Accounts.UserNotifier.deliver_notification(
            email,
            "#{build.title || "Your event"}: Mimi will send something",
            email_heads_up_body(row, line),
            nil,
            build: build,
            why: :host,
            from_mimi: true,
            button: {"Stop it or send it now", url}
          )

        _ ->
          :ok
      end
    end)
  rescue
    _ -> :ok
  end

  defp email_heads_up_body(%{verb: "agent_message"}, line), do: line
  defp email_heads_up_body(row, line), do: line <> "\n\n“" <> String.slice(row.words || "", 0, 400) <> "”"

  defp heads_up_line(build, %{verb: "agent_message"} = row) do
    local = Autogenesis.OwnerClock.now_local(build, row.due_at)
    "#{row.audience} · Sending #{Calendar.strftime(local, "%a %d %b at %H:%M")}. Stop, edit or send now.
#{row.words}"
  end

  defp heads_up_line(build, row) do
    at =
      case row.due_at do
        %DateTime{} = d ->
          local = Autogenesis.OwnerClock.now_local(build, d)

          case Autogenesis.ShareCopy.time_phrase(Calendar.strftime(local, "%H:%M"), nil) do
            t when is_binary(t) -> " at " <> t
            _ -> ""
          end

        _ ->
          ""
      end

    "Mimi will send “#{String.slice(row.title || "a message", 0, 70)}”#{at} – tap to stop or change it."
  rescue
    _ -> "Mimi has something to send – tap to see it first."
  end

  @doc """
  What a queued act says, to whom, and whether its words are one message the
  host can change. The SAME text `execute/5` sends when nobody edits it, so
  Coming up shows exactly what will go.
  """
  def describe(build, c, _settings, facts) do
    p = c.proposal
    base = %{title: c.title, words: nil, editable: true, audience: nil, recipients: nil, verb: Map.get(p, :verb), args: Map.get(p, :args) || %{}}

    case {c.family, p} do
      {"weather", %{kind: :chat, draft: d}} ->
        %{base | words: d, audience: "the group chat"}

      {"weather", %{kind: :blast, draft: d}} ->
        %{base | words: d, audience: "everyone"}

      {"coverage", _} ->
        template = settings_for(build)["coverage_template"] || @default_template
        %{base | words: String.replace(template, "{item}", coverage_item(c)), audience: "everyone"}

      {_, %{kind: :blast, draft: d} = p} when is_binary(d) ->
        %{base | words: d, audience: audience_word(p[:audience]), recipients: audience_count(p[:audience], facts)}

      {_, %{kind: :act, verb: v, args: args}} when v in ["post_chat", "answer_question"] ->
        %{base | words: args["text"], audience: if(v == "post_chat", do: "the group chat", else: "on the event, under the question")}

      {_, %{kind: :act, verb: "send_blast", args: args}} ->
        keys = List.wrap(args["keys"])

        %{base |
          words: args["text"],
          audience:
            if(keys != [],
              do: "#{length(keys)} #{if length(keys) == 1, do: "person", else: "people"}",
              else: audience_word(args["audience"])
            ),
          recipients: if(keys != [], do: length(keys), else: audience_count(args["audience"], facts))}

      {_, %{kind: :act, verb: "admit_next"}} ->
        line = Autogenesis.Words.text(build, "waitlist.admitted", Autogenesis.GuestConfirm.fact_vars(build))
        %{base | words: line, editable: false, audience: "the next person waiting", recipients: 1}

      {_, %{kind: :act, verb: "nudge_send", args: %{"people" => people}}} ->
        lines = Enum.map(people, fn p -> "#{p["name"] || "Someone"}: #{p["text"]}" end)

        %{base |
          words: Enum.join(lines, "\n"),
          editable: false,
          audience: "#{length(people)} people, each their own line",
          recipients: length(people)}

      {_, %{kind: :act, verb: "call_off"}} ->
        %{base | words: "Calls it off, as you set, and tells everyone.", editable: false, audience: "everyone"}

      _ ->
        base
    end
  end

  defp audience_word(a) when a in ["coming", "going"], do: "everyone coming"
  defp audience_word("maybe"), do: "the maybes"
  defp audience_word("not_responded"), do: "whoever hasn't answered"
  # Walk, Journey 35: Coming up said "everyone" over a send to the unpaid only.
  defp audience_word("unpaid"), do: "whoever hasn't paid"
  defp audience_word("unconfirmed"), do: "whoever hasn't said since the date moved"
  defp audience_word("waitlist"), do: "the waitlist"
  defp audience_word(_), do: "everyone"

  defp audience_count(a, facts) when a in ["coming", "going"], do: get_in(facts, [:counts, :going])
  defp audience_count("maybe", facts), do: get_in(facts, [:counts, :maybe])
  defp audience_count("not_responded", facts), do: Map.get(facts, :not_responded)
  defp audience_count(_, _), do: nil

  @doc """
  RUN ONE QUEUED ACT (`Workers.IntentRunner`), after asking again whether it
  is still wanted – the queue's whole promise is that a send which stopped
  being right while it waited does not go:

    * the event is still on;
    * the concern is still there (the seat is still open, nobody claimed the
      dessert in the meantime);
    * the job is still handed over.

  Anything else and the row is marked skipped, with the reason Done shows.
  """
  def run_intent(%Autogenesis.Intents.Intent{} = row, now \\ DateTime.utc_now()) do
    build = Sandbox.get_build(row.build_id)

    cond do
      is_nil(build) ->
        skip(row, nil, "The event is gone")

      Autogenesis.Announce.cancelled?(build) ->
        skip(row, build, "The event was called off")

      is_nil(row.concern_id) ->
        run_direct(build, row)

      true ->
        today = Autogenesis.OwnerClock.today(build, now)
        {facts, concerns, _fired, settings} = read(build, today)

        case Enum.find(concerns, &(&1.id == row.concern_id)) do
          nil ->
            skip(row, build, "No longer needed")

          c ->
            if handled_by_mimi?(c, settings),
              do: run_concern(build, row, c, settings, facts),
              else: skip(row, build, "You took the job back")
        end
    end
  rescue
    e ->
      Logger.warning("Care.run_intent #{row.id} failed: #{Exception.message(e)}")
      Autogenesis.Intents.mark(row, "failed", %{result: "Something went wrong – it didn't go"})
      :error
  end

  # A queued act with no concern behind it: an answer in the chat from the
  # host's saved answers (`answer_in_chat/3`). Still wanted when the job is
  # still Mimi's and the question is still in the chat.
  defp run_direct(build, %{verb: "agent_message"} = row), do: Autogenesis.AgentEvents.Host.deliver(build, row)

  defp run_direct(build, row) do
    cond do
      not Autogenesis.Manager.handed_over?(build, row.job) ->
        skip(row, build, "You took the job back")

      is_integer((row.args || %{})["reply_to"]) and is_nil(Autogenesis.BuildMessages.get_live(build.id, row.args["reply_to"])) ->
        skip(row, build, "The question was taken down")

      row.verb == "post_chat" and is_binary(row.words) ->
        c = %{id: row.key, family: row.job, title: row.title}

        case post_chat_msg(build, row.words, c, %{}, true) do
          {:ok, msg_id} ->
            now = DateTime.utc_now() |> DateTime.truncate(:second)
            Autogenesis.Intents.mark(row, "sent", %{sent_at: now, result: "Answered in the chat", args: Map.put(row.args || %{}, "message_id", msg_id)})
            Autogenesis.Funnel.track("answer_used", %{user_id: build.owner_id, build_id: build.id, props: %{"surface" => "chat"}})
            :ok

          _ ->
            Autogenesis.Intents.mark(row, "failed", %{result: "It didn't go"})
            :error
        end

      true ->
        skip(row, build, "Nothing to send")
    end
  end

  @doc """
  A guest asked in the chat and one of the host's saved answers answers it:
  queue Mimi's reply (`Workers.AnswerMatch`). Only while the questions job is
  on Handle it – the chat is where the host already reads the question.
  """
  def answer_in_chat(build, msg_id, answer_id) when is_integer(msg_id) and is_binary(answer_id) do
    with true <- Autogenesis.Manager.handed_over?(build, "questions"),
         %{} = msg <- Autogenesis.BuildMessages.get_live(build.id, msg_id),
         text when is_binary(text) <- Enum.find_value(Autogenesis.Answers.approved(build), &if(&1["id"] == answer_id, do: &1["text"])) do
      words = Autogenesis.Words.text(build, "questions.answer", %{"answer" => text})

      Autogenesis.Intents.hold(build, %{
        key: "answer:chat:#{msg_id}",
        job: "questions",
        title: "Answer “#{String.slice(to_string(Map.get(msg, :body)), 0, 60)}”",
        words: words,
        editable: true,
        audience: "the group chat",
        verb: "post_chat",
        args: %{"reply_to" => msg_id, "answer_id" => answer_id},
        due_at: Autogenesis.Pacing.due_at(build, "questions")
      })

      :ok
    else
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  defp run_concern(build, row, c, settings, facts) do
    bid = Autogenesis.SentMessages.new_id()
    words = if(row.edited and is_binary(row.words), do: row.words)

    case execute(build, c, settings, facts, words: words, broadcast_id: bid, quiet: true) do
      {:ok, extra} ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        fields =
          %{sent_at: now, broadcast_id: extra[:broadcast_id], result: extra[:summary]}
          |> then(fn f -> if extra[:args], do: Map.put(f, :args, Map.merge(row.args || %{}, extra[:args])), else: f end)

        Autogenesis.Intents.mark(row, "sent", fields)
        mark_told(build, c.id, Watchers.rank(c.severity))

        Autogenesis.Funnel.track("mimi_intent_sent", %{
          user_id: build.owner_id,
          build_id: build.id,
          props: %{"job" => c.family, "auto" => true, "recipients" => row.recipients || 0, "edited" => row.edited}
        })

        :ok

      :tell ->
        mark_told(build, c.id, Watchers.rank(c.severity))
        skip(row, build, "Nobody left to send it to")

      _ ->
        Autogenesis.Intents.mark(row, "failed", %{result: "It didn't go – it's back on your desk"})
        :error
    end
  end

  defp skip(row, build, reason) do
    Autogenesis.Intents.mark(row, "skipped", %{result: reason})

    if build do
      Autogenesis.Funnel.track("mimi_intent_skipped", %{
        user_id: build.owner_id,
        build_id: build.id,
        props: %{"job" => row.job, "reason" => reason}
      })
    end

    :skipped
  end

  @doc """
  Stamp a concern as dealt with at `rank` (default: the top), so the digest
  does not push it again – after Mimi sent it, or after the host stopped it.
  """
  def mark_told(build, concern_id, rank \\ 2) when is_binary(concern_id) do
    fired = fired_map(build.id)
    Sandbox.Store.put_quiet(build.id, @fired_key, %{"by_id" => Map.put(fired, concern_id, max(rank, Map.get(fired, concern_id, -1)))})
    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Send one concern's act NOW – in `opts[:words]` when the host rewrote it,
  else in its own. `{:ok, %{broadcast_id:, summary:, args:}}` | `:tell` |
  `:error`. The same senders as ever: nothing here can do what a host's tap
  cannot.
  """
  def execute(build, c, settings, facts, opts \\ []) do
    d = describe(build, c, settings, facts)
    words = opts[:words] || d.words
    bid = opts[:broadcast_id]
    quiet? = opts[:quiet] == true
    p = c.proposal

    case {c.family, p} do
      {"weather", %{kind: :chat}} ->
        case post_chat_msg(build, words, c, facts, quiet?) do
          {:ok, msg_id} -> {:ok, %{summary: "Told the group in the chat", args: %{"message_id" => msg_id}}}
          _ -> :error
        end

      {"weather", %{kind: :blast}} ->
        blast_ok(blast(build, words, "everyone", c, "Mimi · for #{host_name(build)}", facts, bid, quiet?), bid, "Sent everyone a heads-up")

      {"coverage", _} ->
        blast_ok(
          blast(build, words, "everyone", c, "#{build.title} – from #{host_name(build)} (sent by Mimi)", facts, bid, quiet?),
          bid,
          "Asked everyone"
        )

      # ASKING-PLAN §3: the plan for tomorrow CARRIES the countdown's "is
      # tomorrow" for the people coming – it says when, where and what's
      # still needed, so the plain line would be the same news twice. The
      # sweeper holds that line until after this one's moment and stands it
      # down for the people coming when this went (`carried_eve?/2`).
      {"roundup", %{kind: :blast} = p} when is_binary(words) ->
        audience = p[:audience] || "coming"

        result =
          blast_ok(
            blast(build, words, audience, c, "#{build.title || "Your event"} – from #{host_name(build)} (sent by Mimi)", facts, bid, quiet?),
            bid,
            "Sent to #{audience_word(audience)}"
          )

        if match?({:ok, _}, result), do: carry_eve(build, facts)
        result

      {_, %{kind: :blast} = p} when is_binary(words) ->
        audience = p[:audience] || "everyone"

        blast_ok(
          blast(build, words, audience, c, "#{build.title || "Your event"} – from #{host_name(build)} (sent by Mimi)", facts, bid, quiet?),
          bid,
          "Sent to #{audience_word(audience)}"
        )

      # A post to the chat keeps its message id, so Done's Fix can edit it.
      {_, %{kind: :act, verb: "post_chat"}} when is_binary(words) ->
        case post_chat_msg(build, words, c, facts, quiet?) do
          {:ok, msg_id} -> {:ok, %{summary: "Posted in the chat: “#{String.slice(words, 0, 80)}”", args: %{"message_id" => msg_id}}}
          _ -> :error
        end

      {_, %{kind: :act, verb: verb, args: args}} ->
        args =
          (args || %{})
          |> Map.put("written_by", "mimi")
          |> then(fn a -> if is_binary(words) and d.editable and Map.has_key?(a, "text"), do: Map.put(a, "text", words), else: a end)
          |> then(fn a -> if verb == "send_blast" and bid, do: Map.put(a, "broadcast_id", bid), else: a end)

        measure = Autogenesis.Checkback.stamp([c.family, verb], facts)

        case Autogenesis.Manager.run(build, verb, args, concern: c.id, auto: true, measure: measure, notify: not quiet?) do
          {:ok, summary} -> {:ok, %{broadcast_id: if(verb == "send_blast", do: bid), summary: summary}}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  # The plan for tomorrow went: the countdown's day-before line for the
  # people coming is carried (read back by `carried_eve?/2`).
  defp carry_eve(build, facts) do
    case Map.get(facts, :next_date) do
      %Date{} = day -> Sandbox.Store.put_quiet(build.id, "eve_carried", %{"date" => Date.to_iso8601(day)})
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  @doc """
  ASKING-PLAN §3: did the plan for tomorrow already carry the day-before line
  for the event on `day`?
  """
  def carried_eve?(build_id, %Date{} = day) when is_integer(build_id) do
    match?(%{"date" => iso} when is_binary(iso), Sandbox.Store.get_raw(build_id, "eve_carried", nil)) and
      Sandbox.Store.get_raw(build_id, "eve_carried", nil)["date"] == Date.to_iso8601(day)
  rescue
    _ -> false
  end

  def carried_eve?(_, _), do: false

  defp blast_ok(:ok, bid, summary), do: {:ok, %{broadcast_id: bid, summary: summary}}
  defp blast_ok(other, _bid, _summary), do: other

  # ── acting ─────────────────────────────────────────────────────────────────

  @doc """
  Do a concern's proposal without a tap – only for a family the host handed
  over, and only what is NOT queued (`queued?/1`): a page change, or a verb
  act. Anything that reaches people goes through the queue and is sent by
  `execute/5` at its time (ASSISTANT-BLUEPRINT §4.2); the direct-send clauses
  for the weather, the coverage ask, the plan for tomorrow and the chase were
  removed when nothing could reach them any more (UX-AUDIT-11 L5).
  """
  def act(build, %{proposal: %{kind: :tidy} = p}, _settings, facts) do
    today = owner_today(facts)

    cond do
      shaped_today?(build.id, today) -> :skip
      on_the_day?(facts) -> :skip
      # The same guard the add below has: a tidy written live under an open
      # draft would be overwritten by that draft's Save (UX-AUDIT-11 H1).
      Autogenesis.Builds.Draft.active?(build.id) -> :skip
      true ->
        case Autogenesis.Shape.apply_tidy(build, %{"nid" => p.nid, "prop" => p.prop, "value" => p.value}, auto: true) do
          {:ok, _} ->
            Sandbox.Store.put_quiet(build.id, "shape_day", %{"for" => Date.to_iso8601(today)})
            :ok

          _ ->
            :error
        end
    end
  end

  # MANAGER-PLAN §3: an add. IN THE BACKGROUND LANE since Sep 17 2026 (owner:
  # "the edits coming from the desk should definitely happen in the
  # background") — `AdditionRunner.start/4` with `auto: true`, the same lane a
  # host's tap uses: it shows on the desk while it builds, splices one block
  # instead of replanning the page, and its landing is logged with an Undo
  # that takes out that block (AdditionRunner's note_auto_add). A request too
  # big for the lane still goes to the full evolve, with the manager's marks.
  # One page change a day; never on the day.
  #
  # The paragraph below was written for the evolve and still holds for the
  # escalated case; for the lane, a failure is RECORDED (a failed pending row
  # on the desk), and ShapeCheck's question — did a "manager_shape" row land —
  # is answered by note_auto_add the same way.
  #
  # CHECKBACK-PLAN §3: the dispatch cannot know whether it worked, and the
  # failure is SILENT rather than loud. A give-up ends in :evolution_failed —
  # finalize_evolution/3 catches the "__build_failed__" sentinel, so the live
  # page is left exactly as it was, which is the right behaviour and is why
  # this needs no protecting. But it raises nothing, so Oban's three attempts
  # never engage; note_manager_add/2 runs only on :evolution_persisted, so no
  # row is written; and the client's evolution_failed handler only clears a
  # spinner an automatic add never set. Nobody is watching. So the attempt is
  # recorded on `shape_day` and Workers.ShapeCheck asks ten minutes later
  # whether a page change actually arrived.
  def act(build, %{proposal: %{kind: :add} = p}, _settings, facts) do
    today = owner_today(facts)

    cond do
      shaped_today?(build.id, today) -> :skip
      on_the_day?(facts) -> :skip
      Autogenesis.Builds.Draft.active?(build.id) -> :skip
      true ->
        # Stamp first so a slow evolve cannot be queued twice by two sweeps.
        # `tries` counts DISPATCHES of this card, never page changes — a
        # dispatch that landed nothing changed nothing, which is why the
        # follow-up may re-dispatch inside the same day this guard closes.
        at = DateTime.utc_now() |> DateTime.truncate(:second)

        Sandbox.Store.put_quiet(build.id, "shape_day", %{
          "for" => Date.to_iso8601(today),
          "card" => p.card,
          "at" => DateTime.to_iso8601(at),
          "tries" => 1
        })

        case Autogenesis.Workers.AdditionRunner.start(build, p.card, build.owner_id, auto: true) do
          {:ok, _record} ->
            Autogenesis.Workers.ShapeCheck.arm(build.id, p.card, at, 1)
            :ok

          # Too many adds already building, or a card that no longer exists:
          # not today. The day is not spent on an add that never started.
          _ ->
            Sandbox.Store.put_quiet(build.id, "shape_day", %{})
            :skip
        end
    end
  end

  def act(build, %{proposal: %{kind: :act, verb: verb, args: args}} = c, _settings, facts) do
    measure = Autogenesis.Checkback.stamp([c.family, verb], facts)

    # The words in a verb proposal are the watcher's own, so an act Care runs
    # by itself is Mimi speaking — declared here rather than in Manager, which
    # serves three doors and cannot know.
    args = Map.put(args || %{}, "written_by", "mimi")

    case Autogenesis.Manager.run(build, verb, args, concern: c.id, auto: true, measure: measure) do
      {:ok, _} -> :ok
      _ -> :error
    end
  end

  def act(_build, _c, _settings, _facts), do: :skip

  # "Never on the day" (MULTIDAY-PLAN §2): on ANY day of the event – the page
  # is in people's hands from the first morning to the last. A one-day event's
  # span is its day, so this is `days_to_go == 0` there, as it always was.
  @doc false
  def on_the_day?(facts) do
    days = Map.get(facts, :days_to_go)

    ends =
      case Map.fetch(facts, :days_to_end) do
        {:ok, n} when is_integer(n) -> n
        _ -> days
      end

    is_integer(days) and days <= 0 and is_integer(ends) and ends >= 0
  end

  # THE HOST'S DAY, off the facts the sweep was run for. This read
  # `Date.utc_today()`, while the sweep that called it runs on the owner's
  # day – so for a host west of UTC, "one page change a day" rolled over in
  # their afternoon and allowed two in one evening.
  defp owner_today(facts) do
    case Map.get(facts, :today) do
      %Date{} = d -> d
      _ -> Date.utc_today()
    end
  end

  # One page change a day. Read in two places (tidy and add) and it was
  # written out twice; the second copy is how the two guards drift.
  defp shaped_today?(build_id, today) do
    case Sandbox.Store.get_raw(build_id, "shape_day", nil) do
      %{"for" => d} -> d == Date.to_iso8601(today)
      _ -> false
    end
  end

  # The numbers behind whichever weather concern fired, in the room's own
  # words. Nothing here reads the concern's TEXT — that text is a draft in
  # Mimi's voice and putting it in the room untapped is the one thing §2.1
  # does not allow.
  # MULTIDAY-PLAN §2: a several-day event's concern carries the reading for
  # the day it is about (`:reading`), so the room names Sunday when Sunday is
  # the wet one; otherwise the headline forecast, as before.
  defp room_conditions(build, facts, fresh, told) do
    case Enum.find(fresh, &(&1.family == "weather" and &1.id in told)) do
      nil ->
        :ok

      c ->
        reading = Map.get(c, :reading) || get_in(facts, [:conditions, "weather"]) || %{}
        Autogenesis.Room.say(build, "conditions", weather_fact(reading))
    end

    :ok
  rescue
    _ -> :ok
  end

  defp weather_fact(%{"precip_chance" => p} = w) when is_number(p) and p >= 50,
    do: %{rain_chance: round(p), day: w["date"]}

  defp weather_fact(%{"high" => high} = w) when is_number(high),
    do: %{high: round(high), unit: w["unit"] || "°F", day: w["date"]}

  defp weather_fact(_), do: %{}

  defp coverage_item(%{id: "coverage:" <> _ = id}) do
    "coverage:" <> key = Watchers.base_id(id)

    thing =
      case key do
        "vegetarian" -> "a vegetarian dish"
        "vegan" -> "a vegan dish"
        "gluten_free" -> "a gluten-free dish"
        "dairy_free" -> "a dairy-free dish"
        "nut_allergy" -> "a nut-free dish"
        "halal" -> "a halal dish"
        "kosher" -> "a kosher dish"
        other -> "a #{String.replace(other, "_", " ")} dish"
      end

    thing
  end

  defp coverage_item(_), do: "a dish"

  # The message id comes back so a queued post can be corrected afterwards
  # (Done's Fix edits the chat row in place).
  defp post_chat_msg(build, text, c, facts, quiet?) do
    case Autogenesis.BuildMessages.post_as_mimi(build.id, text) do
      {:ok, msg} ->
        log(build, c, "chat", text, Autogenesis.Checkback.stamp([c.family], facts), quiet?)
        {:ok, Map.get(msg, :id)}

      _ ->
        :error
    end
  end

  # `bid` ties the in-app copies to the send so Done's Fix can correct them
  # (`SentMessages.edit_sent_by_mimi/3`); `quiet?` leaves out the after-push
  # when the host already had the heads-up for this send.
  defp blast(build, text, audience, c, subject, facts, bid, quiet?) do
    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "care"
    }

    ActionExecutor.execute(
      %{
        "type" => "notify_all",
        "message" => text,
        "audience" => audience,
        "subject" => subject,
        # Care only ever sends a watcher's own draft, and only for a family
        # the host handed over. Both halves make it Mimi's.
        "written_by" => "mimi",
        "broadcast_id" => bid
      },
      %{},
      context
    )

    log(build, c, "blast", text, Autogenesis.Checkback.stamp([c.family], facts), quiet?)

    Autogenesis.Funnel.track("blast_sent", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"audience" => audience, "channels" => "in_app,push,email", "suggested" => true, "auto" => true, "family" => c.family, "lifecycle" => build.lifecycle || ""}
    })

    :ok
  rescue
    e ->
      Logger.warning("Care: blast failed for build #{build.id}: #{Exception.message(e)}")
      :error
  end

  # CHECKBACK-PLAN §1: `measure` is what this act was FOR and what that fact
  # read at the time — %{} when there is nothing countable, which is most of
  # them. It rides the detail map this row already writes, so nothing new is
  # stored and nothing is ever written back.
  defp log(build, c, channel, text, measure, quiet?) do
    Autogenesis.AutomationLog.record("care", %{
      build_id: build.id,
      user_id: build.owner_id,
      detail:
        Map.merge(
          %{"concern" => c.id, "family" => c.family, "channel" => channel, "title" => c.title, "message" => String.slice(text, 0, 300)},
          measure || %{}
        )
    })

    unless quiet? do
      HostNotify.hosts(build, "Mimi #{if(channel == "chat", do: "told the group in the chat", else: "sent a heads-up")}: #{c.title}", %{
        "kind" => "care_sent",
        "open" => "desk",
        "concern" => c.id
      })
    end
  rescue
    _ -> :ok
  end

  # The desk's "Mimi told the group about the rain at 9:12" lines.
  defp recent_log(build_id) when is_integer(build_id) do
    Autogenesis.AutomationLog.recent(build_id, "care", 5)
    |> Enum.map(fn e ->
      %{
        "at" => e.inserted_at && to_string(e.inserted_at),
        "title" => get_in(e.detail, ["title"]),
        "channel" => get_in(e.detail, ["channel"]),
        "message" => get_in(e.detail, ["message"])
      }
    end)
  rescue
    _ -> []
  end

  defp recent_log(_), do: []

  defp host_name(build) do
    case Autogenesis.Repo.get(Autogenesis.Accounts.User, build.owner_id) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> "the host"
    end
  rescue
    _ -> "the host"
  end
end
