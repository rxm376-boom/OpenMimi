defmodule Autogenesis.Plan do
  @moduledoc """
  COMING UP and DONE – the desk's two new tabs (ASSISTANT-BLUEPRINT §3.3,
  Sep 21 2026).

  ## Coming up

  Two kinds of line, because a forecast can change and a promise cannot:

    * **dated** – what WILL go unless something changes, with its time, its
      words and who gets it: Mimi's queued acts (`Autogenesis.Intents`), the
      countdown and the chase moments (projected by the sweeper's own pure
      pieces, `LifecycleSweeper.upcoming/3`), a change notice that is
      settling, the plan for tomorrow, and the host's own scheduled messages.
      Each carries what the host may do to it: stop it (this once), change
      its words, send it now, or undo a stop.
    * **if** – what only happens if something happens, with no date: a seat
      opening, a dish dropped, rain in the forecast, a question Mimi has an
      answer for. One line per job that is on, saying what Mimi does then.

  ## Done

  What Mimi sent, when, to whom, and – where the platform can count an
  answer – what came of it ("3 answered since", never "that worked";
  `Autogenesis.Checkback`). Anything she said that reached people's inboxes
  or the chat can be corrected (`fixable`).

  Nothing here decides or sends. It reads the queue, the engines' own
  projections and the jobs' positions.
  """

  require Logger

  alias Autogenesis.{Intents, Manager, OwnerClock}
  alias Autogenesis.Workers.LifecycleSweeper

  @window_days 14

  @doc """
  Coming up for a build: `%{\"dated\" => [...], \"if\" => [...]}`.

  `opts`: `:now` (a fixed clock, for tests and the replay), `:window_days`
  (default 14) and `:viewer` (the host looking – a host's own scheduled
  message is theirs to change, a co-host's only to stop; nil treats every
  one as somebody else's). PLAY-IT-THROUGH-PLAN §3.2: the replay is THIS computation over
  a longer window, not a copy of it, so Coming up and the replay cannot
  disagree about what goes out.
  """
  def coming(build, facts, jobs, opts \\ []) do
    now = Keyword.get(opts, :now) || DateTime.utc_now() |> DateTime.truncate(:second)
    window = Keyword.get(opts, :window_days, @window_days)
    overlay = Intents.overlay(build.id)
    today = OwnerClock.today(build, now)

    held = Enum.map(Intents.held(build.id), &held_line(&1))

    scheduled =
      build
      |> LifecycleSweeper.upcoming(today, window)
      |> Enum.map(&scheduled_line(build, &1, facts, overlay, now))

    dated =
      (held ++ scheduled ++ announce_line(build, overlay, now) ++ soon_lines(build, now, window) ++
         projected(build, facts, jobs, today, now, MapSet.new(held, & &1["job"]), window) ++
         stopped_lines(overlay, held ++ scheduled) ++ host_lines(build, now, Keyword.get(opts, :viewer)) ++
         page_lines(build.id, now, window))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1["key"])
      |> Enum.sort_by(& &1["at"])
      |> Enum.map(&Map.put(&1, "always", "edit" in (&1["can"] || []) and always?(&1)))
      |> Enum.map(&Map.put(&1, "who", who(&1["audience"], facts, get_in(&1, ["args", "keys"]))))

    %{"dated" => dated, "if" => if_lines(jobs, build)}
  rescue
    _ -> %{"dated" => [], "if" => []}
  end

  # A queued act: Mimi decided, it goes at its time unless stopped – or at the
  # time the host moves it to ("move").
  defp held_line(i) do
    Intents.json(i)
    |> Map.merge(%{"by" => "mimi", "can" => if(i.editable, do: ~w(stop edit move send_now), else: ~w(stop move send_now))})
  end

  # A countdown line or a chase moment, overlaid with anything the host
  # already said about it.
  defp scheduled_line(build, u, facts, overlay, now) do
    at =
      case OwnerClock.at(build, u.date, u.minute, now) do
        %DateTime{} = t -> if DateTime.compare(t, now) == :lt, do: now, else: t
        _ -> now
      end

    base = %{
      "key" => u.key,
      "id" => nil,
      "job" => u.job,
      "kind" => "scheduled",
      "state" => "planned",
      "title" => scheduled_title(u),
      "words" => u.title,
      "edited" => false,
      "editable" => true,
      "audience" => Map.get(u, :audience) || if(u.job == "chase", do: "whoever hasn't answered", else: arc_audience(u.moment)),
      # ASKING-PLAN: which message an ask speaks in, so "Always say it this
      # way" keeps the words for THAT moment.
      "words_id" => Map.get(u, :words_id),
      "recipients" => if(u.job == "chase", do: Map.get(facts, :not_responded), else: get_in(facts, [:counts, :going])),
      "at" => DateTime.to_iso8601(at),
      "by" => if(u.job == "chase", do: "mimi", else: "countdown"),
      # Only the day before and the day itself carry them
      # (`LifecycleSweeper.place_suffix/3`, `time_suffix/2`): the week-out line
      # and the wrap go as written, and the Words sheet already shows that.
      "note" => if(u.job == "arc" and u.moment in ~w(d0 d1), do: "Mimi adds the time and place.", else: nil),
      "moment" => u.moment,
      # UX-AUDIT-12 M2 (owner, Sep 26 2026): every one of Mimi's messages can
      # go on another day and at another time – kept relative to the event
      # (`MessageTimes`) – and a moved one can go back to Mimi's own.
      "moved" => Map.get(u, :moved) == true,
      "can" => ~w(stop edit move) ++ if(Map.get(u, :moved) == true, do: ["unmove"], else: [])
    }

    case Map.get(overlay, u.key) do
      %{state: "stopped"} = i -> Map.merge(base, stopped_overlay(i))
      %{state: "held", edited: true} = i -> Map.merge(base, %{"id" => i.id, "words" => i.words, "edited" => true})
      _ -> base
    end
  end

  # DAYS-AND-SLOTS-PLAN §B9: each person's own reminder before their own time
  # (the shift, the slot) – one line per time, saying how many hear it and
  # what one of them reads. Its words and how long before are the "arc.soon"
  # message's own (the words sheet); it goes with the countdown's switch.
  defp soon_lines(build, now, window) do
    with true <- Autogenesis.Running.arc_on?(build.id),
         true <- Autogenesis.Words.on?(build, "arc.soon"),
         raw when is_binary(raw) <- Map.get(build, :raw_code),
         true <- String.contains?(raw, "\"at\"") or String.contains?(raw, "SlotBoard") do
      lead = Autogenesis.MessageTimes.lead(Autogenesis.MessageTimes.get(build.id))
      local_now = OwnerClock.now_local(build, now)

      build
      |> Autogenesis.Claims.items()
      |> Autogenesis.Commitments.due_soon(local_now, window * 24 * 60)
      |> Enum.group_by(& &1.at)
      |> Enum.flat_map(fn {at, people} ->
        send_local = NaiveDateTime.add(at, -lead * 60, :second)

        case OwnerClock.to_utc(build, send_local, now) do
          %DateTime{} = send_at ->
            send_at = if DateTime.compare(send_at, now) == :lt, do: now, else: send_at
            n = length(people)

            [
              %{
                "key" => "soon:" <> NaiveDateTime.to_iso8601(at),
                "id" => nil,
                "job" => "arc",
                "kind" => "scheduled",
                "state" => "planned",
                "title" => "Before their own time",
                "words" => Autogenesis.Commitments.soon_message(build, hd(people)),
                "edited" => false,
                "editable" => false,
                "audience" => if(n == 1, do: "1 person, about their own", else: "#{n} people, each about their own"),
                "words_id" => "arc.soon",
                "recipients" => n,
                "at" => DateTime.to_iso8601(DateTime.truncate(send_at, :second)),
                "by" => "countdown",
                "note" => nil,
                "moment" => "soon",
                "moved" => false,
                "can" => []
              }
            ]

          _ ->
            []
        end
      end)
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  # A stopped line keeps the host's words, and says they are theirs (WALK-LOG
  # journey 3): stopping an edited countdown used to relabel it "the
  # countdown", and "Send it after all" then turned it back into "your words".
  defp stopped_overlay(i) do
    edited = Map.get(i, :edited) == true and is_binary(Map.get(i, :words))

    %{"id" => i.id, "state" => "stopped", "can" => ~w(resume)}
    |> then(&if(edited, do: Map.merge(&1, %{"words" => i.words, "edited" => true}), else: &1))
  end

  defp scheduled_title(%{job: "chase", moment: "last"}), do: "The last call to whoever hasn't answered"
  defp scheduled_title(%{job: "chase"}), do: "An ask to whoever hasn't answered"
  defp scheduled_title(%{title: t}) when is_binary(t), do: t
  defp scheduled_title(_), do: "The countdown"

  defp arc_audience("wrap"), do: "everyone who was part of it"
  defp arc_audience(_), do: "everyone coming"

  # The change notice, settling after the host's last edit (only when Mimi
  # sends it – otherwise it is the host's Needs-you row).
  defp announce_line(build, overlay, now) do
    with true <- Autogenesis.Announce.auto?(build),
         %{draft: draft} = pending when is_binary(draft) <- Autogenesis.Announce.pending(build),
         key when is_binary(key) <- Autogenesis.Announce.intent_key(pending) do
      at =
        case Autogenesis.Announce.last_change_at(build.id) do
          %DateTime{} = t -> DateTime.add(t, Autogenesis.Announce.auto_delay_s(), :second)
          _ -> now
        end

      at = if DateTime.compare(at, now) == :lt, do: now, else: at

      base = %{
        "key" => key,
        "id" => nil,
        "job" => "announce",
        "kind" => "scheduled",
        "state" => "planned",
        "title" => "What changed",
        "words" => draft,
        "edited" => false,
        "editable" => true,
        "audience" => "everyone on the event",
        "recipients" => pending[:count],
        "at" => DateTime.to_iso8601(DateTime.truncate(at, :second)),
        "by" => "mimi",
        "note" => "Waits a few minutes after your last edit, so several changes are one message.",
        "can" => ~w(stop edit)
      }

      case Map.get(overlay, key) do
        %{state: "stopped"} = i -> [Map.merge(base, stopped_overlay(i))]
        %{state: "held", edited: true} = i -> [Map.merge(base, %{"id" => i.id, "words" => i.words, "edited" => true})]
        _ -> [base]
      end
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  # The plan for tomorrow and the reminders for what people took on, on a
  # dated event where Mimi sends them: they are decided the day before, from
  # how things stand then, so until then there are no words to show.
  defp projected(build, facts, jobs, today, now, queued_jobs, window) do
    days = Map.get(facts, :days_to_go)

    if is_integer(days) and days >= 1 and days <= window do
      eve = Date.add(today, days - 1)

      [
        {"roundup", "The plan for tomorrow", "everyone coming", 17 * 60},
        {"nudge", "A reminder to each person bringing something", "each person, their own line", 17 * 60 + 5}
      ]
      # Once the day comes and Mimi has written it, the queued act is the line.
      |> Enum.filter(fn {job, _, _, _} -> position(jobs, job) == "handle" and not MapSet.member?(queued_jobs, job) end)
      |> Enum.map(fn {job, title, audience, minute} ->
        at = OwnerClock.at(build, eve, minute, now)
        at = if DateTime.compare(at, now) == :lt, do: now, else: at

        %{
          "key" => "projected:#{job}:#{eve}",
          "id" => nil,
          "job" => job,
          "kind" => "projected",
          "state" => "planned",
          "title" => title,
          "words" => nil,
          "note" => "Mimi writes it the day before, from how things stand then.",
          "edited" => false,
          "editable" => false,
          "audience" => audience,
          "recipients" => if(job == "roundup", do: get_in(facts, [:counts, :going])),
          "at" => DateTime.to_iso8601(at),
          "by" => "mimi",
          "can" => []
        }
      end)
    else
      []
    end
  end

  # A queued act the host stopped, still ahead of its time: shown, with Undo.
  defp stopped_lines(overlay, shown) do
    keys = MapSet.new(shown, & &1["key"])
    now = DateTime.utc_now()

    overlay
    |> Map.values()
    |> Enum.filter(fn i ->
      i.state == "stopped" and i.kind == "held" and not MapSet.member?(keys, i.key) and
        match?(%DateTime{}, i.due_at) and DateTime.compare(i.due_at, now) == :gt
    end)
    |> Enum.map(fn i -> Intents.json(i) |> Map.merge(%{"by" => "mimi", "can" => ~w(resume)}) end)
  end

  # The hosts' own "send later" messages – the composer's, and the ones
  # scheduled from the chat (owner, Sep 25 2026). The WRITER's, so everything
  # a host can do to their own words is theirs: change them, change WHEN,
  # send it now, delete it. They go out under the writer's name, so a co-host
  # may only stop one (and undo that) – never put words or a moment in
  # somebody else's mouth. The line says who wrote it.
  defp host_lines(build, now, viewer) do
    rows = Autogenesis.ScheduledMessages.list(build.id)
    names = writer_names(rows, build)

    for m <- rows do
      at =
        case m.at do
          %DateTime{} = t ->
            t

          _ ->
            case Autogenesis.ScheduledMessages.due_local(m, build) do
              %NaiveDateTime{} = l -> OwnerClock.to_utc(build, l, now)
              _ -> nil
            end
        end

      if at do
        chat? = m.channel == "chat"
        writer = m.sender_id || build.owner_id
        mine? = not is_nil(viewer) and to_string(writer) == to_string(viewer)
        on? = is_nil(m.cancelled_at)

        %{
          "key" => "send:#{m.id}",
          "id" => m.id,
          "job" => "yours",
          "kind" => "yours",
          # Where it lands: "chat" (posted in the event's chat, as the host)
          # or "alerts" (each person's Alerts).
          "channel" => m.channel || "alerts",
          "state" => if(is_nil(m.cancelled_at), do: "planned", else: "stopped"),
          "title" => String.slice(m.message, 0, 80),
          "words" => m.message,
          "edited" => false,
          "editable" => mine?,
          "audience" => if(chat?, do: "the group chat", else: audience_of_host(m.audience)),
          "recipients" => nil,
          "at" => DateTime.to_iso8601(DateTime.truncate(at, :second)),
          "by" => if(mine?, do: "you", else: "host"),
          "by_name" => if(mine?, do: nil, else: Map.get(names, writer)),
          "can" =>
            case {mine?, on?} do
              {true, true} -> ~w(stop edit move send_now delete)
              {true, false} -> ~w(resume edit move delete)
              {false, true} -> ~w(stop)
              {false, false} -> ~w(resume)
            end
        }
      end
    end
  rescue
    _ -> []
  end

  # THE PAGE'S OWN SENDS (walk, Journey 36): the Meal Train's morning check
  # went out daily while Coming up said "Nothing scheduled yet". The next time
  # each of the page's schedules speaks – one line each, not one a day (the
  # replay draws every one) – in the words it would send now
  # (`Automations.fires_between/3`). Paused and edited in the automation's own
  # page, so the line itself offers nothing.
  @doc "Upcoming eligible page sends, shared by the desk and home Rundown."
  def page_lines(build_id, now, window \\ @window_days) do
    build_id
    |> Autogenesis.Automations.fires_between(now, DateTime.add(now, window * 86_400, :second))
    |> Enum.filter(&(&1.audience in ["guests", "you"]))
    |> Enum.uniq_by(& &1.id)
    |> Enum.map(fn f ->
      at = DateTime.to_iso8601(f.at)

      %{
        "key" => "#{f.id}:#{at}",
        "id" => nil,
        "job" => "page",
        "kind" => "page",
        "state" => "planned",
        "title" => f.summary || "Built into your event",
        "words" => f.message || f.summary,
        "edited" => false,
        "editable" => false,
        "audience" => if(f.audience == "you", do: "you", else: "the people it names"),
        "recipients" => nil,
        "at" => at,
        "by" => "event",
        "note" => "Built into your event when you described it.",
        "can" => []
      }
    end)
  rescue
    _ -> []
  end

  # Who wrote each scheduled message, by name, for a co-host's view of it.
  defp writer_names(rows, build) do
    rows
    |> Enum.map(&(&1.sender_id || build.owner_id))
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Map.new(fn id ->
      case Autogenesis.Repo.get(Autogenesis.Accounts.User, id) do
        %Autogenesis.Accounts.User{} = u -> {id, Autogenesis.Accounts.User.signature_name(u)}
        _ -> {id, nil}
      end
    end)
  end

  defp audience_of_host("going"), do: "everyone coming"
  defp audience_of_host("not_responded"), do: "whoever hasn't answered"
  defp audience_of_host(_), do: "everyone"

  # ── the whole run (PLAY-IT-THROUGH-PLAN, Sep 21 2026) ─────────────────────

  @doc """
  "HOW YOUR EVENT RUNS" – everything that reaches anybody without a tap, from
  the day the event was made to the day it lands in Memories, plus the phases
  the page moves through. What the replay draws.

  NOT A NEW ENGINE (RUNNING-PLAN). Every line here is read from what already
  decides it: what went (`Intents.sent/2`), what will go (`coming/4` stretched
  to the wrap), the page's own schedules (`Automations.fires_between/3`), the
  phases (`PagePhase.for_build/2`, day by day). The only thing invented is the
  EXAMPLE CROWD (`Autogenesis.ExampleCrowd`) that places the sends which only
  happen if people do something, and those lines say so ("example").

  Every guest-facing line carries `looks` – the push and the email as the
  platform's own wording functions produce them (`Notifications.push_face/3`,
  `email_subject/2`), so the replay shows the words that go out.

  `opts`: `:now`, `:user_id` (whose "changed since you last looked" this is;
  nil skips it), `:remember` (write the seen-copy; the channel passes true on
  open), `:needs` (how many Needs-you rows are open, for `calm`), `:alerts`
  (the host's own alert rows, for the if-only list).
  """
  def run(build, facts, jobs, opts \\ []) do
    now = Keyword.get(opts, :now) || DateTime.utc_now() |> DateTime.truncate(:second)
    today = OwnerClock.today(build, now)

    if Autogenesis.Attendance.retro?(build) do
      %{"available" => false}
    else
      {shaped, example_date?} = run_shape(build, today)

      case LifecycleSweeper.run_anchor(shaped, today) do
        {%Date{} = event_date, last_day} -> run_for(build, shaped, example_date?, event_date, last_day, facts, jobs, now, today, opts)
        _ -> %{"available" => false}
      end
    end
  rescue
    e ->
      Logger.warning("Plan.run failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      %{"available" => false}
  end

  @doc """
  How many days ahead the replay reaches from today – never less than Coming
  up's own window. The controls on a line (`BuildChannel.Mimi.line/4`) look it
  up across this, because the replay shows lines past the desk's fortnight
  and "That's already gone." on a message three weeks out is a lie
  (WALK-LOG journey 7).
  """
  def run_window(build, now \\ nil) do
    now = now || DateTime.utc_now() |> DateTime.truncate(:second)
    today = OwnerClock.today(build, now)
    {shaped, _} = run_shape(build, today)

    case LifecycleSweeper.run_anchor(shaped, today) do
      {%Date{} = event_date, last_day} -> max(Date.diff(Date.add(last_day || event_date, 3), today), @window_days)
      _ -> @window_days
    end
  rescue
    _ -> @window_days
  end

  # A date still being picked replays against an EXAMPLE day three weeks out
  # (§6), so the host sees the run their event will have once they pick one.
  defp run_shape(%{lifecycle: "tbd"} = build, today),
    do: {%{build | lifecycle: "dated", lifecycle_param: Date.to_iso8601(Date.add(today, 21))}, true}

  defp run_shape(build, _today), do: {build, false}

  defp run_for(build, shaped, example_date?, event_date, last_day, facts, jobs, now, today, opts) do
    made = made_day(build, today)
    wrap_day = Date.add(last_day || event_date, 1)
    to_day = Date.add(wrap_day, 2)
    window = max(Date.diff(to_day, today), 0)
    from_dt = OwnerClock.at(shaped, made, 0, now)
    to_dt = OwnerClock.at(shaped, to_day, 23 * 60 + 59, now)
    name = Autogenesis.Notifications.event_name(build) || "Your event"

    coming = coming(shaped, facts, jobs, now: now, window_days: window, viewer: Keyword.get(opts, :user_id))

    sent =
      build.id
      |> Intents.sent(80)
      |> Enum.map(&Intents.json/1)
      |> Enum.filter(fn i -> after?(i["sent_at"], from_dt) end)
      |> Enum.map(&Map.merge(&1, %{"at" => &1["sent_at"], "state" => "sent", "by" => sent_by(&1)}))

    # Held (Mimi decided) and planned (the countdown will) both GO unless
    # somebody stops them; a stopped line is shown as stopped.
    # The page's own sends are drawn below, every one in its lane (`autos`);
    # Coming up's next-of-each line would be the first of them twice.
    planned =
      (coming["dated"] || [])
      |> Enum.reject(&(&1["job"] == "page"))
      |> Enum.map(&Map.put(&1, "state", if(&1["state"] == "stopped", do: "stopped", else: "planned")))

    guest_lines =
      (sent ++ planned)
      |> Enum.reject(&is_nil(&1["at"]))
      |> Enum.map(&Map.put(&1, "lane", "guests"))
      |> Enum.map(&with_looks(&1, shaped, event_date, name, facts))

    heads_ups = Enum.flat_map(guest_lines, &heads_up(&1, build, name))

    autos =
      build.id
      |> Autogenesis.Automations.fires_between(later(now, from_dt), to_dt)
      |> Enum.flat_map(&auto_line(&1, name))

    crowd = Autogenesis.ExampleCrowd.for(build, facts)
    {examples, unplaced} = example_lines(jobs, planned, crowd, made, event_date, shaped, now, to_dt, name)

    phases = phase_band(shaped, made, to_day)
    marks = phase_marks(phases, shaped, now)

    items =
      (guest_lines ++ heads_ups ++ autos ++ examples ++ marks)
      |> Enum.uniq_by(& &1["key"])
      |> Enum.sort_by(&(&1["at"] || ""))
      |> Enum.map(&Map.put(&1, "label", label(shaped, &1["at"], now)))

    {items, gone} = seen(build, items, shaped, now, opts)

    guests = Enum.count(items, &(&1["lane"] == "guests" and &1["state"] in ["sent", "planned"]))
    you = Enum.count(items, &(&1["lane"] == "you" and &1["state"] in ["sent", "planned"]))
    maybe = Enum.count(items, &(&1["state"] == "example"))
    # WHAT WAITS ON THE HOST NOW, and what MIGHT (owner, Sep 21 2026: "13
    # things" counted every Ask-me example as a certain ask and turned the
    # reassurance into an alarm). Only the first decides `calm`.
    asks = Keyword.get(opts, :needs) || 0
    maybe_asks = Enum.count(items, &(&1["state"] == "example" and &1["lane"] == "you"))

    # COMPONENT-CONTRACT-PLAN §1: two pages – or one, when the event has no
    # Memories page to switch to.
    tabs = if(memories_page?(build), do: Autogenesis.PagePhase.pages(), else: ["before"])

    %{
      "available" => true,
      "event_name" => name,
      "example_date" => example_date?,
      "made" => Date.to_iso8601(made),
      "event_day" => Date.to_iso8601(event_date),
      "last_day" => last_day && Date.to_iso8601(last_day),
      "from" => DateTime.to_iso8601(from_dt),
      "to" => DateTime.to_iso8601(to_dt),
      "now" => DateTime.to_iso8601(now),
      "phases" => phases,
      "tabs" => tabs,
      "items" => items,
      "gone" => gone,
      "if_only" => unplaced ++ alert_if_lines(Keyword.get(opts, :alerts) || []),
      "totals" => %{
        "guests" => guests,
        "you" => you,
        "maybe" => maybe,
        # The pages the host sees switch – the tabs, not the timeline's bands
        # (WALK-LOG journey 7: "3 phases" beside two pages, where the day
        # mirrors Beforehand; and still "3" with the layout switched off).
        "phases" => if(length(tabs) > 1, do: length(tabs), else: 0),
        "memory_at" => DateTime.to_iso8601(OwnerClock.at(shaped, wrap_day, 12 * 60, now)),
        "memory_label" => day_label(wrap_day)
      },
      # §3.7: "Nothing else needs you" only when it is true.
      "calm" => asks == 0,
      "asks" => asks,
      "maybe_asks" => maybe_asks
    }
  end

  defp made_day(build, today) do
    made =
      case Map.get(build, :inserted_at) do
        %NaiveDateTime{} = n -> OwnerClock.today(build, DateTime.from_naive!(n, "Etc/UTC"))
        %DateTime{} = d -> OwnerClock.today(build, d)
        _ -> today
      end

    if Date.compare(made, today) == :gt, do: today, else: made
  end

  # How a guest-facing line LOOKS when it lands: the push and the email, from
  # the same wording functions the senders use. A countdown line is the whole
  # sentence the sweep builds (the opening plus the time, the plan, the photo
  # ask and the place), as somebody admitted and coming reads it – and the day
  # before, with their own "You're bringing" when anybody has taken something on.
  defp with_looks(%{"words" => w} = line, build, event_date, name, facts) when is_binary(w) and w != "" do
    {body, as} =
      case line do
        %{"job" => "arc", "key" => "arc:" <> stamped} ->
          full = LifecycleSweeper.preview_line(build, stamped, event_date, w, true)
          moment = stamped |> String.split(":", parts: 2) |> hd()

          case moment == "d1" and Autogenesis.Words.on?(build, "arc.commitments") and not Autogenesis.Manager.handed_over?(build, "nudge") and first_commitment(facts, build) do
            own when is_binary(own) -> {full <> " " <> own, "Someone coming who's bringing something"}
            _ -> {full, "Someone who's coming"}
          end

        %{"job" => "chase"} ->
          {w, "Someone who hasn't answered"}

        _ ->
          {w, nil}
      end

    Map.put(line, "looks", %{
      "push" => Autogenesis.Notifications.push_face(body, body, name),
      "email" => %{"from" => "Mimi", "subject" => Autogenesis.Notifications.email_subject(body, name, body), "preview" => String.slice(body, 0, 140)},
      "as" => as
    })
  end

  defp with_looks(line, _build, _event_date, _name, _facts),
    do: Map.put(line, "looks", %{"pending" => "Mimi writes this the day before, from how things stand then."})

  defp first_commitment(facts, build) do
    facts
    |> Autogenesis.Commitments.people()
    |> Enum.find_value(&Autogenesis.Commitments.own_line(&1, build))
  rescue
    _ -> nil
  end

  # THE HOST'S OWN HEADS-UP at each countdown moment (`suggest_blast`): the
  # same opening the guests get, pushed to the hosts with the offer to say
  # something themselves. The day before and the wrap, it is the brief instead
  # when the brief has anything to say.
  defp heads_up(%{"job" => "arc", "key" => "arc:" <> stamped, "at" => at} = line, build, name) do
    moment = stamped |> String.split(":", parts: 2) |> hd()

    case LifecycleSweeper.suggestion_for(moment, build.title) do
      {headline, _prefill} ->
        [
          %{
            "key" => "you:arc:" <> stamped,
            "job" => "heads_up",
            "lane" => "you",
            # The heads-up comes even when the guests' line was stopped.
            "state" => if(line["state"] == "sent", do: "sent", else: "planned"),
            "title" => "Your heads-up",
            "words" => headline,
            "audience" => "you",
            "by" => "mimi",
            "at" => at,
            "note" => if(moment in ~w(d1 wrap), do: "When there's news, this becomes one line on where things stand.", else: nil),
            "looks" => %{"push" => Autogenesis.Notifications.push_face(name, headline, name), "as" => "You"},
            "can" => []
          }
        ]

      _ ->
        []
    end
  end

  defp heads_up(_line, _build, _name), do: []

  # One of the page's own schedules, at one of its times. Only the ones that
  # reach somebody.
  defp auto_line(%{audience: aud} = f, name) when aud in ["guests", "you"] do
    words = f.message || f.summary
    at = DateTime.to_iso8601(f.at)

    [
      %{
        "key" => "#{f.id}:#{at}",
        "job" => "page",
        "lane" => aud,
        "state" => "planned",
        "title" => f.summary || "Built into your event",
        "words" => words,
        "audience" => if(aud == "you", do: "you", else: "the people it names"),
        "by" => "your event",
        "at" => at,
        "note" => "Built into your event when you described it.",
        "looks" => if(is_binary(words), do: %{"push" => Autogenesis.Notifications.push_face(words, words, name)}, else: nil),
        "can" => []
      }
    ]
  end

  defp auto_line(_, _), do: []

  # ONLY IF IT HAPPENS, placed where the example crowd would make it happen.
  # `{job, days before the day | {:made, days after made}, minute}`. A line
  # that would land in the past is not placed (an example of what already did
  # not happen says nothing). The asks are never here: they are DATED
  # (ASKING-PLAN), in Coming up with the countdown.
  @example_at %{
    "maybes" => {:before, 3, 10 * 60},
    "coverage" => {:before, 4, 10 * 60},
    "weather" => {:before, 2, 9 * 60},
    "transport" => {:before, 3, 11 * 60},
    "asks" => {:before, 5, 10 * 60},
    "guests" => {:before, 5, 11 * 60},
    "questions" => {:made, 3, 15 * 60},
    "waitlist" => {:before, 6, 12 * 60},
    "met" => :met,
    "shortfall" => {:before, 2, 12 * 60}
  }

  defp example_lines(jobs, _planned, crowd, made, event_date, build, now, to_dt, name) do
    Enum.reduce(if_lines(jobs, build), {[], []}, fn l, {placed, unplaced} ->
      day =
        case Map.get(@example_at, l["job"]) do
          {:made, n, m} -> {Date.add(made, n), m}
          {:before, n, m} -> {Date.add(event_date, -n), m}
          :met -> met_day(build, crowd, made)
          _ -> nil
        end

      at = with {%Date{} = d, m} <- day, do: OwnerClock.at(build, d, m, now)

      cond do
        match?(%DateTime{}, at) and DateTime.compare(at, now) == :gt and DateTime.compare(at, to_dt) != :gt ->
          lane = if l["position"] == "handle", do: "guests", else: "you"

          line = %{
            "key" => "example:" <> l["job"],
            "job" => l["job"],
            "lane" => lane,
            "state" => "example",
            "title" => l["when"],
            "words" => l["then"],
            "audience" => if(lane == "you", do: "you", else: example_audience(l["job"])),
            "recipients" => example_count(l["job"], crowd),
            "by" => "mimi",
            "at" => DateTime.to_iso8601(at),
            "note" => "Only if it happens – shown with example guests.",
            "looks" =>
              if(lane == "you",
                do: %{"push" => Autogenesis.Notifications.push_face(name, "#{l["when"]} – #{lower_first(l["then"])}", name), "as" => "You"},
                else: nil
              ),
            "can" => []
          }

          {[line | placed], unplaced}

        true ->
          {placed, [%{"job" => l["job"], "when" => l["when"], "then" => l["then"], "position" => l["position"]} | unplaced]}
      end
    end)
    |> then(fn {p, u} -> {Enum.reverse(p), Enum.reverse(u)} end)
  end

  # "Mimi asks you first" inside a sentence: only the first letter drops, so
  # Mimi keeps her capital (a whole-string downcase wrote "mimi").
  defp lower_first(<<"Mimi", _::binary>> = s), do: s
  defp lower_first(<<c::utf8, rest::binary>>), do: String.downcase(<<c::utf8>>) <> rest
  defp lower_first(s), do: s

  # UX-AUDIT-11 L2: this read `build.goal_target`, which is not a field (it is
  # the PAGE's state key), so the line was never placed. The host's number is
  # `outcome_target`, a string, read the way the met watcher measures it. Only
  # a HEADCOUNT can be placed: the example crowd says yes, it never pays, so a
  # money target stays "only if it happens".
  defp met_day(build, crowd, made) do
    n = if Autogenesis.Outcome.kind_for(build) == "headcount", do: Autogenesis.Outcome.target_number(build)

    case n do
      n when is_integer(n) and n > 0 ->
        case Autogenesis.ExampleCrowd.day_reaching(crowd, n) do
          d when is_integer(d) -> {Date.add(made, d), 14 * 60}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp example_audience("maybes"), do: "the maybes"
  defp example_audience("waitlist"), do: "the next person waiting"
  defp example_audience("questions"), do: "on the event, under the question"
  defp example_audience(_), do: "everyone coming"

  defp example_count("maybes", c), do: c.maybes
  defp example_count("waitlist", _), do: 1
  defp example_count(_, _), do: nil

  # The host's own alerts have no time of their own – they fire on a fact.
  # A PAUSED one stays in the list, saying so (owner, Sep 25 2026: pausing an
  # alert "doesn't seem to reflect that in preview" – it only vanished from a
  # folded count, which read as nothing having happened).
  defp alert_if_lines(alerts) do
    for a <- alerts, is_map(a) do
      paused? = a["enabled"] == false
      then = if a["kind"] == "alert", do: "Mimi tells you", else: "It runs by itself"

      %{
        "job" => "alert",
        "when" => a["title"],
        "then" => if(paused?, do: "Paused – it won't run until you turn it back on", else: then),
        "position" => "you",
        "paused" => paused?
      }
    end
  end

  # THE PHASE BAND, one reading per day from the function the page itself is
  # laid out by – so the band cannot disagree with what the page does. A phase
  # is a DAY in the event's own clock, never an hour.
  defp phase_band(build, from, to) do
    # An event with no Memories page keeps showing Plans after it is over.
    memories? = memories_page?(build)

    from
    |> Date.range(to)
    |> Enum.map(fn day ->
      page = Autogenesis.PagePhase.page_for(build, today: day)
      {day, if(page == "after" and not memories?, do: "before", else: page)}
    end)
    |> Enum.chunk_by(&elem(&1, 1))
    |> Enum.map(fn chunk ->
      {first, phase} = hd(chunk)
      {last, _} = List.last(chunk)
      %{"phase" => phase, "from" => Date.to_iso8601(first), "to" => Date.to_iso8601(last), "label" => range_label(first, last)}
    end)
  end

  defp phase_marks(phases, build, now) do
    phases
    |> Enum.drop(1)
    |> Enum.map(fn %{"phase" => p, "from" => from} ->
      at = OwnerClock.at(build, Date.from_iso8601!(from), 0, now)

      %{
        "key" => "phase:" <> p <> ":" <> from,
        "job" => "phase",
        "lane" => "page",
        "state" => if(DateTime.compare(at, now) == :gt, do: "planned", else: "sent"),
        "title" => "The event switches to " <> phase_word(p),
        "words" => nil,
        "phase" => p,
        "by" => "the event",
        "at" => DateTime.to_iso8601(at),
        "note" => "By itself – nothing is sent.",
        "can" => []
      }
    end)
  end

  # The page's name as the edit-mode tab says it (COMPONENT-CONTRACT-PLAN §1).
  defp phase_word(p), do: Autogenesis.EventPages.label(p) || p

  # ── changed since you last looked (§3.5) ──────────────────────────────────

  defp seen(build, items, shaped, now, opts) do
    case Keyword.get(opts, :user_id) do
      uid when is_integer(uid) ->
        key = "run_seen:#{uid}"
        prev = (Autogenesis.Sandbox.Store.get_raw(build.id, key, nil) || %{})["items"]

        snapshot =
          for i <- items, i["lane"] != "page", into: %{} do
            {i["key"], %{"at" => i["at"], "words" => i["words"], "audience" => i["audience"], "title" => i["title"], "label" => i["label"]}}
          end

        if Keyword.get(opts, :remember) == true,
          do: Autogenesis.Sandbox.Store.put(build.id, key, %{"items" => snapshot, "at" => DateTime.to_iso8601(now)})

        case prev do
          %{} = prev when map_size(prev) > 0 ->
            marked = Enum.map(items, &mark_change(&1, prev, shaped, now))

            gone =
              for {k, p} <- prev, not Map.has_key?(snapshot, k), after?(p["at"], now) do
                %{"key" => k, "title" => p["title"], "label" => p["label"]}
              end

            {marked, gone}

          _ ->
            {items, []}
        end

      _ ->
        {items, []}
    end
  rescue
    _ -> {items, []}
  end

  defp mark_change(%{"lane" => "page"} = i, _prev, _b, _now), do: i

  defp mark_change(i, prev, build, now) do
    case Map.get(prev, i["key"]) do
      nil ->
        if i["state"] == "sent", do: i, else: Map.put(i, "changed", "New since you last looked")

      p ->
        cond do
          p["at"] != i["at"] and is_binary(p["at"]) -> Map.put(i, "changed", "Moved from #{label(build, p["at"], now)} to #{label(build, i["at"], now)}")
          p["words"] != i["words"] and is_binary(i["words"]) -> Map.put(i, "changed", "New words")
          p["audience"] != i["audience"] and is_binary(i["audience"]) -> Map.put(i, "changed", "Now goes to #{i["audience"]}")
          true -> i
        end
    end
  end

  # ── small readers ──────────────────────────────────────────────────────────

  defp after?(iso, %DateTime{} = t) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, d, _} -> DateTime.compare(d, t) != :lt
      _ -> false
    end
  end

  defp after?(_, _), do: false

  defp later(a, b), do: if(DateTime.compare(a, b) == :gt, do: a, else: b)

  @wd ~w(Mon Tue Wed Thu Fri Sat Sun)
  @mo ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  # "Tue Nov 17, 9:30 AM", in the event's own clock.
  defp label(build, iso, _now) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, d, _} ->
        local = OwnerClock.now_local(build, d)
        "#{day_label(NaiveDateTime.to_date(local))}, #{clock(local.hour, local.minute)}"

      _ ->
        nil
    end
  end

  defp label(_, _, _), do: nil

  defp day_label(%Date{} = d),
    do: "#{Enum.at(@wd, Date.day_of_week(d) - 1)} #{Enum.at(@mo, d.month - 1)} #{d.day}"

  defp range_label(a, a), do: day_label(a)
  defp range_label(a, b), do: "#{day_label(a)} – #{day_label(b)}"

  defp clock(h, m) do
    suffix = if h >= 12, do: "PM", else: "AM"
    h12 = case rem(h, 12) do
      0 -> 12
      n -> n
    end

    if m == 0, do: "#{h12} #{suffix}", else: "#{h12}:#{String.pad_leading(Integer.to_string(m), 2, "0")} #{suffix}"
  end

  # ── if it happens ─────────────────────────────────────────────────────────

  # {job, when, what Mimi does on Handle it, what she does on Ask me}
  @if_table [
    {"waitlist", "A seat opens", "The next person waiting is let in, 10 minutes after you're told", "Mimi asks you before letting the next person in"},
    {"coverage", "Nobody's taken something on the list", "Mimi asks the group to cover it", "Mimi asks you first, with the words ready"},
    {"weather", "Rain or heat is forecast for the day", "Mimi tells everyone", "Mimi asks you first, with the words ready"},
    {"questions", "Someone asks something you've answered before", "Mimi answers with your words", "Mimi gets your answer ready for you to send"},
    {"announce", "You change the day, time or place", "Mimi tells everyone, a few minutes after your last edit", "Mimi reminds you to tell everyone"},
    {"maybes", "Several people are still maybe, a few days out", "Mimi asks them to decide", "Mimi asks you first, with the words ready"},
    {"transport", "People need a lift and nobody's offered", "Mimi asks who's driving", "Mimi asks you first, with the words ready"},
    {"asks", "People haven't answered one of your questions", "Mimi asks exactly those people", "Mimi asks you first, with the words ready"},
    {"guests", "Someone's bringing guests without names", "Mimi asks them for the names", "Mimi asks you first, with the words ready"},
    {"met", "You hit your number", "Mimi thanks the people who got you there", "Mimi asks you first, with the words ready"},
    {"shortfall", "It's still short on the day you set", "Mimi calls it off and tells everyone", "Mimi asks you first"}
  ]

  defp if_lines(jobs, build) do
    ast = decode_ast(build)

    for {job, cond_text, handle, ask} <- @if_table,
        pos = position(jobs, job),
        pos in ["handle", "ask"],
        happens?(job, build, ast) do
      %{"job" => job, "when" => cond_text, "then" => if(pos == "handle", do: handle, else: ask), "position" => pos}
    end
  end

  # ONLY WHAT CAN HAPPEN ON THIS EVENT (walk, Journey 36: a porch drop-off
  # meal train listed lifts, maybes, rain and guests without names). A job
  # whose trigger the event has no way to meet – no lifts asked, no cap, not
  # outdoors – stays on in its own page, and off this list. The rest (a
  # question, a change of plan, a goal) can happen on any event.
  # A reader that cannot answer keeps the line – never the reason Coming up
  # goes blank.
  defp happens?(job, build, ast) do
    can_happen?(job, build, ast) != false
  rescue
    _ -> true
  end

  defp can_happen?("transport", _build, ast), do: Autogenesis.Transport.asked?(ast)
  defp can_happen?("guests", _build, ast), do: Autogenesis.Guests.asked?(Autogenesis.Guests.mode(ast))
  defp can_happen?("maybes", _build, ast), do: Autogenesis.Rsvps.event_rsvp_node(ast) != nil
  defp can_happen?("asks", _build, ast), do: Autogenesis.Asks.asked?(ast)
  defp can_happen?("coverage", _build, ast), do: Autogenesis.Claims.declared?(ast)
  defp can_happen?("weather", build, _ast), do: Autogenesis.Conditions.outdoors?(build)

  defp can_happen?("waitlist", build, _ast),
    do: is_integer(Map.get(build, :capacity)) or Autogenesis.PerDay.capacities(build) != %{}

  defp can_happen?(_job, _build, _ast), do: true

  defp decode_ast(%{raw_code: json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode_ast(_), do: %{}

  defp position(jobs, job) do
    case Enum.find(jobs, &(&1["id"] == "watch:" <> job)) do
      %{"position" => p} -> p
      _ -> nil
    end
  end

  # ── done ──────────────────────────────────────────────────────────────────

  @doc """
  What went out: every send from Mimi's queue and every scheduled send she
  made, newest first, with what came of it where that can be counted, the
  page changes she made by herself (they carry their own Undo) – and every
  message a HOST sent (MESSAGES-PLAN, owner Sep 25 2026: "sent messages live
  in Done", with who sent them; the composer's own "What you've sent" is
  gone). `viewer_id` decides which host sends can be fixed here: only the
  sender's own (`SentMessages.edit/4`).
  """
  def done(build, facts, viewer_id \\ nil, limit \\ 30) do
    hosts = host_sends(build, viewer_id, limit)
    by_host = MapSet.new(hosts, & &1["broadcast_id"])

    sent =
      build.id
      |> Intents.sent(limit)
      # A desk "Do it" records its act as sent so Mimi does not queue it
      # again, and it is ALSO the host's send below: one row, the host's.
      |> Enum.reject(&(is_binary(&1.broadcast_id) and MapSet.member?(by_host, &1.broadcast_id)))
      |> Enum.map(fn i ->
        Intents.json(i)
        |> Map.put("measured", Autogenesis.Checkback.line(i.measure || %{}, facts))
        |> Map.put("by", if(i.job == "arc", do: "countdown", else: "mimi"))
      end)

    log = Autogenesis.Running.log(build.id, max(limit, 20))

    # WHAT THE EVENT ITSELF SENT (walk, Journey 36): the Meal Train's "your
    # meal is tomorrow" went to a neighbour while Done said "Nothing yet".
    # The page's own schedules, reminders and triggers, each run once, with
    # the words it ran with. Nothing to fix here – they are the page's.
    page =
      log
      |> Enum.filter(&(&1["kind"] in ["scheduled_run", "reminder_fire", "trigger_run"] and &1["ok"]))
      |> Enum.map(fn e ->
        %{
          "key" => "page:" <> to_string(e["at"]),
          "job" => "page",
          "state" => "sent",
          "title" => e["summary"],
          "sent_at" => e["at"],
          "by" => "event",
          "fixable" => false
        }
      end)

    shaped =
      log
      |> Enum.filter(&(&1["kind"] == "manager_shape"))
      |> Enum.map(fn e ->
        %{
          "key" => "shape:" <> to_string(e["at"]),
          "job" => "shape",
          "state" => "sent",
          "title" => e["summary"],
          "sent_at" => e["at"],
          "undo" => e["undo"],
          "by" => "mimi",
          "fixable" => false
        }
      end)

    (sent ++ shaped ++ page ++ Enum.map(hosts, &Map.delete(&1, "broadcast_id")))
    |> Enum.sort_by(&to_string(&1["sent_at"]), :desc)
    |> Enum.take(limit)
  rescue
    _ -> []
  end

  # Every message a host sent on this event (the composer, a desk "Do it", a
  # "Later" when it went) – the one log, `AutomationLog` "broadcast" rows –
  # shaped as a Done line: "Sent by Sam". The id is "sent:<broadcast id>",
  # which `BuildChannel.Mimi.fix/4` routes to the sender's own edit.
  defp host_sends(build, viewer_id, limit) do
    rows = Autogenesis.AutomationLog.list_build_broadcasts(build.id, limit)
    names = sender_names(rows)

    for r <- rows do
      detail = r["detail"] || %{}
      bid = detail["broadcast_id"]
      sender = r["user_id"]
      name = Map.get(names, sender) || "A host"
      you? = is_integer(viewer_id) and sender == viewer_id

      %{
        "id" => if(is_binary(bid), do: "sent:" <> bid),
        "key" => "sent:" <> to_string(bid || r["id"]),
        "job" => "host_send",
        "kind" => "host",
        "state" => "sent",
        "title" => "Message to " <> audience_phrase(detail["scope"]),
        "words" => detail["message"],
        "edited" => is_binary(detail["edited_at"]),
        "audience" => detail["scope"],
        "sent_at" => iso_any(r["sent_at"]),
        "result" => if(you?, do: "Sent by you", else: "Sent by #{name}"),
        "by" => "host",
        "by_name" => name,
        "fixable" => you? and is_binary(bid),
        "broadcast_id" => bid
      }
    end
  rescue
    _ -> []
  end

  defp sender_names(rows) do
    ids = rows |> Enum.map(& &1["user_id"]) |> Enum.filter(&is_integer/1) |> Enum.uniq()

    Map.new(ids, fn id ->
      case Autogenesis.Repo.get(Autogenesis.Accounts.User, id) do
        %Autogenesis.Accounts.User{} = u -> {id, Autogenesis.Accounts.User.signature_name(u)}
        _ -> {id, nil}
      end
    end)
  end

  defp iso_any(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp iso_any(%NaiveDateTime{} = d), do: NaiveDateTime.to_iso8601(d) <> "Z"
  defp iso_any(other), do: other

  # Who a host's message went to, in the desk's words.
  defp audience_phrase(scope) do
    case scope do
      "going" -> "who's going"
      "maybe" -> "the maybes"
      "coming" -> "who's coming"
      "not_responded" -> "who hasn't answered"
      "not_voted" -> "who hasn't voted"
      # The day the vote picked, to the people who voted (the date lock-in).
      "voters" -> "who voted"
      "not_voted_place" -> "who hasn't voted on the place"
      "waitlist" -> "the waitlist"
      "unpaid" -> "who hasn't paid"
      "unconfirmed" -> "who hasn't said since the move"
      "no" -> "who can't make it"
      "came" -> "who came"
      "members" -> "the people with Mimi"
      "guests" -> "the guests who came by the link"
      "selected" -> "some guests"
      _ -> "everyone"
    end
  end

  @doc """
  The handling card at the top of the desk: how many jobs Mimi does herself,
  how many she asks about first, and whether everything she can do is hers.
  """
  def handling(jobs) do
    act = Enum.filter(jobs, &("handle" in (&1["positions"] || [])))
    handle = Enum.count(act, &(&1["position"] == "handle"))
    ask = Enum.count(act, &(&1["position"] == "ask"))

    %{"handle" => handle, "ask" => ask, "off" => length(act) - handle - ask, "all" => act != [] and Enum.all?(act, &(&1["position"] == "handle"))}
  end

  @doc """
  May a line's rewrite become this event's own words for that message ("Always
  say it this way")? Only where the message has ONE set of words to keep: the
  chase, a countdown line, and the jobs with a message in `Words` ("<job>.ask").
  """
  def always?(%{"job" => "chase"}), do: true
  def always?(%{"job" => "arc"}), do: true
  def always?(%{"job" => job}) when is_binary(job), do: Autogenesis.Words.entry(job <> ".ask") != nil
  def always?(_), do: false

  @doc """
  WHO A MESSAGE REACHES, BY NAME (desk-drafts: "To Priya, Jon, Ama and Lee",
  "See who"): `%{"names" => [...], "more" => n}` or nil when the platform
  cannot say who (everyone on the event, a private line per person). From the
  audience word the line already carries, or from the exact people an act
  names. Capped at 60, like every list on the desk.
  """
  def who(audience, facts, keys \\ nil)

  def who(_audience, facts, [_ | _] = keys) do
    names = Map.get(facts, :names) || %{}
    cap(Enum.map(keys, &(Map.get(names, &1) || Map.get(names, to_string(&1)) || "Guest")))
  end

  def who(audience, facts, _keys) do
    people = Map.get(facts, :people_by_answer) || %{}

    case audience do
      a when a in ["everyone coming", "going", "coming"] -> cap(people["going"] || [])
      a when a in ["the maybes", "maybe"] -> cap(people["maybe"] || [])
      a when a in ["whoever hasn't answered", "not_responded"] -> cap(Enum.map(Map.get(facts, :outstanding) || [], &(Map.get(&1, :name) || "Guest")))
      _ -> nil
    end
  end

  defp cap([]), do: nil
  defp cap(names), do: %{"names" => Enum.take(names, 60), "more" => max(length(names) - 60, 0)}

  @doc false
  def act_families, do: Manager.act_families()

  defp memories_page?(build) do
    case Jason.decode(Map.get(build, :raw_code) || "") do
      {:ok, %{} = ast} -> Autogenesis.EventPages.after?(ast)
      _ -> false
    end
  rescue
    _ -> false
  end

  # WHO SENT IT (walk, Journey 15): Done read "Let Sam Rivera in off the
  # waitlist · You sent it · by Mimi" – the host's own tap on a desk row is
  # recorded under Mimi's act ("You sent it", BuildChannel's desk act), so it
  # is the host's row, not Mimi's.
  defp sent_by(%{"job" => "arc"}), do: "countdown"
  defp sent_by(%{"result" => "You sent it"}), do: "you"
  defp sent_by(_), do: "mimi"

end
