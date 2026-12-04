defmodule Autogenesis.AutoChase do
  @moduledoc """
  ASKING-PLAN — Mimi asks the people who haven't answered, at the moments that
  fit the event (`Autogenesis.AskSchedule`), in the event's words (`Words`
  "ask.*"), in the host's name.

  ## One way of asking (owner, Sep 25 2026)

  This module used to be the opt-in "Let Mimi chase": ONE approved wording at
  fixed moments (a week out, two days before the deadline, the day before),
  handed to Mimi like any job. Beside it, the countdown asked the same people
  "… is a week away – are you coming?" and "… is tomorrow – are you coming?"
  on every event with an RSVP, on by default. Two engines, one question,
  sometimes the same morning. They are one now:

    * the ASKS are part of THE COUNTDOWN (owner, Sep 25 2026: "why do we
      have a separate job when the countdown does that job?") – one job for
      the messages as the day gets closer, on by default, paused with it, and
      each line with its own switch (`Words` "off", the same one every
      countdown line has). Not a "let Mimi act" family: the words are the
      event's own lines, which the host reads and edits like every other
      message, so there is nothing left to approve once;
    * WHEN is `AskSchedule` – no model;
    * WHAT is the Words entries `ask.early|halfway|last`, their vote
      versions and the place vote's, voiced for the event by `VoicePass`.

  ## The place vote asks too (owner, Sep 25 2026)

  "Make place poll designed after date poll." While the group picks the
  place, the people who haven't voted on it are asked on the date vote's rule
  (`AskSchedule.place_inputs/3`), in the place's own lines (`ask.place.*`).
  ONE MESSAGE A MOMENT still holds: on a day both the event's ask and the
  place's are due, somebody owed both gets one message – the event's ask with
  the place's line under it – and counts one send against the cap
  (`send_together/4`).

  ## The line this keeps

  Guests never receive words the host could not read first: every ask is a
  Words line (the jobs sheet shows it, Coming up shows each send with Stop and
  Edit), no model is in the loop at send time, it goes only to people who
  haven't answered (and the maybes, on the last call), capped at two per
  person in any seven days, and it stops the moment somebody answers. Every
  delivery carries "Mimi, for <host>".

  ## The row (Store "auto_chase")

      %{"shift" => %{moment => %{"before"|"after" => n}},
        "had" => iso date, "since" => iso date}

  Which asks are OFF is not on this row: it is each ask's own line switched
  off in `Words` (`effective_row/3` reads it back as `"off"` for the schedule),
  so the words sheet and "When Mimi asks" are one switch, not two.

  `had` caches the day guests first had the event (set once, never cleared);
  `since` is where a new round or a locked-in date restarts the runway. Rows
  written before this plan also hold `"on"`, `"template"` and `"moments"`:
  only `"template"` is still read, as the host's words for the three asks
  when they wrote their own (`legacy_words/1`).

  Sends are stamped in the LifecycleSweeper's lifecycle_fired set
  (`stamp/2`), and per-person send times live in `"auto_chase_sent"` so the
  cap survives restarts. A new round of a series starts from zero
  (`reset/2`, called by `Epochs.rollover`).
  """

  require Logger

  alias Autogenesis.{ActionExecutor, AskSchedule, Repo, Rsvps, Sandbox, Words}

  @per_person_cap 2
  @window_days 7

  # Mimi's own chase words before this plan – still recognised so a host who
  # never changed them is not mistaken for one who wrote their own.
  @old_default "Quick one – are you coming? Tap to answer, so we know who to expect."

  def per_person_cap, do: @per_person_cap
  def window_days, do: @window_days

  # ── the setting ───────────────────────────────────────────────────────────

  @doc "The stored row, or nil."
  def get(build_id) when is_integer(build_id) do
    build_id |> Sandbox.Store.get_raw("auto_chase", nil) |> from_row()
  rescue
    _ -> nil
  end

  def get(_), do: nil

  @doc "`get/1` over a row the caller already read (the sweeper batches it)."
  def from_row(%{} = m), do: m
  def from_row(_), do: nil

  @doc """
  Is asking on for this event? The countdown is not paused (the asks are part
  of it). Default yes.
  """
  def on?(build_id) when is_integer(build_id), do: Autogenesis.Running.arc_on?(build_id)
  def on?(_), do: false

  @doc """
  The row the schedule reads, with `"off"` filled in from the asks' own
  switches for this kind of ask – the RSVP's lines, or the vote's.
  """
  def effective_row(build, row, kind) do
    off = for m <- AskSchedule.moments(), not Words.on?(build, words_id(m, kind)), do: m
    Map.put(row || %{}, "off", off)
  end

  @doc """
  The host's hand on the timing, from the channel: `"off"` (moments switched
  off) and `"shift"` (moments moved). Validated against the schedule's own
  shapes; everything else on the row is kept.
  """
  def set(build, params) when is_map(params) do
    row = get(build.id) || %{}

    # A moment off is EVERY one of its lines off – the RSVP's, the vote's and
    # the place's – so the host's "no early ask" holds whichever question the
    # event is asking.
    case params do
      %{"off" => off} when is_list(off) ->
        Words.set_switches(build, for(m <- AskSchedule.moments(), kind <- [:rsvp, :vote, :place], into: %{}, do: {words_id(m, kind), m not in off}))

      _ ->
        :ok
    end

    shift = AskSchedule.shifts(%{"shift" => Map.get(params, "shift", Map.get(row, "shift", %{}))})
    next = row |> Map.delete("off") |> Map.put("shift", shift)
    Sandbox.Store.put_quiet(build.id, "auto_chase", next)
    {:ok, next}
  end

  def set(_, _), do: {:error, "That didn't come through."}

  @doc """
  The runway restarts here – a new round, or a date that was just locked in.
  Written by `reset/2` and by `Sandbox.set_lifecycle/4` on a tbd event
  becoming dated.
  """
  def mark_since(build_id, %Date{} = day) when is_integer(build_id) do
    row = get(build_id) || %{}
    Sandbox.Store.put_quiet(build_id, "auto_chase", Map.put(row, "since", Date.to_iso8601(day)))
    :ok
  rescue
    _ -> :error
  end

  def mark_since(_, _), do: :ok

  @doc """
  The place's asks count from here – the day the platform put a place vote
  on the page (`GroupPicks.sync/3`), so a vote that opens a week after the
  invitations still gets its early ask.
  """
  def mark_place_since(build_id, %Date{} = day) when is_integer(build_id) do
    row = get(build_id) || %{}
    Sandbox.Store.put_quiet(build_id, "auto_chase", Map.put(row, "place_since", Date.to_iso8601(day)))
    :ok
  rescue
    _ -> :error
  end

  def mark_place_since(_, _), do: :ok

  @doc """
  THE DAY GUESTS FIRST HAD THE EVENT: the first open by somebody outside the
  hosts, the first email invitation, or the first in-app invitation – the
  earliest. Cached on the row once found (it can only ever be that day), nil
  while nobody has it.
  """
  def first_had(build, row \\ nil) do
    row = row || get(Map.get(build, :id)) || %{}

    case row do
      %{"had" => iso} when is_binary(iso) ->
        Autogenesis.Occurrence.date_of(iso)

      _ ->
        case earliest_had(build) do
          %Date{} = d ->
            if is_integer(Map.get(build, :id)),
              do: Sandbox.Store.put_quiet(build.id, "auto_chase", Map.put(row, "had", Date.to_iso8601(d)))

            d

          _ ->
            nil
        end
    end
  rescue
    _ -> nil
  end

  defp earliest_had(build) do
    id = Map.get(build, :id)

    opened = to_date(Map.get(build, :first_outside_open_at))

    # ONE ROUND TRIP, not three (walk, Oct 1 2026): this runs for every event
    # nobody has yet on every sweep (the cache below only fills once someone
    # does), and three queries per such event was the bulk of a sweep's log.
    # The third is a guest with an account already on the event (not a
    # co-host): they had it too, whichever door they came in by.
    invited =
      if is_integer(id) do
        %{rows: [[participant, app, member]]} =
          Repo.query!(
            """
            SELECT
              (SELECT min(inserted_at) FROM participants WHERE build_id = $1 AND token LIKE 'pending:%'),
              (SELECT min(inserted_at) FROM invites WHERE build_id = $1),
              (SELECT min(inserted_at) FROM collaborators WHERE build_id = $1 AND cohost = false)
            """,
            [id]
          )

        [to_date(participant), to_date(app), to_date(member)]
      else
        []
      end

    [opened | invited]
    |> Enum.filter(&match?(%Date{}, &1))
    |> Enum.min_by(&Date.to_gregorian_days/1, fn -> nil end)
  end

  defp to_date(%DateTime{} = dt), do: DateTime.to_date(dt)
  defp to_date(%NaiveDateTime{} = n), do: NaiveDateTime.to_date(n)
  defp to_date(_), do: nil

  # ── what goes, and when ───────────────────────────────────────────────────

  @doc "The Words id a moment speaks in."
  def words_id(moment, :vote), do: "ask.vote." <> moment
  def words_id(moment, :place), do: "ask.place." <> moment
  def words_id(moment, _), do: "ask." <> moment

  @doc """
  The stamp one ask fires under (and the Intents key Coming up shows it by):
  `"chase:<moment>:<anchor>"`, `"chase:vote_<moment>:<anchor>"` for a vote,
  `"chase:place_<moment>:<anchor>"` for the place vote.
  The anchor is answer-by (the start on an open-ended vote), so an event that
  moves gets a fresh last call and a moment already sent never goes twice.
  """
  def stamp(%{moment: m, kind: kind}, inputs) do
    anchor = inputs[:answer_by] || inputs.start
    prefix =
      case kind do
        :vote -> "vote_"
        :place -> "place_"
        _ -> ""
      end

    "chase:#{prefix}#{m}:#{Date.to_iso8601(anchor)}"
  end

  @doc "The moment and kind back from a stamp (Coming up's Keep-it-this-way)."
  def parse_stamp("chase:vote_" <> rest), do: with([m | _] <- String.split(rest, ":"), do: {m, :vote})
  def parse_stamp("chase:place_" <> rest), do: with([m | _] <- String.split(rest, ":"), do: {m, :place})
  def parse_stamp("chase:" <> rest), do: with([m | _] <- String.split(rest, ":"), do: {m, :rsvp})
  def parse_stamp(_), do: nil

  @doc """
  The asks due on `today`, as `[%{moment:, kind:, stamp:, date:}]` – the
  schedule's day for each moment equal to today and not yet fired. `inputs`
  is `AskSchedule.inputs/3`'s answer (nil asks nobody).
  """
  def due(nil, _row, _today, _fired), do: []

  def due(inputs, row, %Date{} = today, fired) do
    inputs
    |> AskSchedule.plan(row || %{})
    |> Enum.filter(&(&1.date == today))
    |> Enum.map(&Map.put(&1, :stamp, stamp(&1, inputs)))
    |> Enum.reject(&MapSet.member?(fired, &1.stamp))
  end

  @doc """
  What an ask says for this event: its Words line with the facts filled in
  (`{title}`, and `{closes}` on the last call – "RSVPs close tomorrow", "it's
  tomorrow", "voting closes tomorrow").
  """
  def line(build, %{moment: m, kind: kind}, inputs) do
    Words.text(build, words_id(m, kind), vars(build, m, kind, inputs))
  end

  @doc false
  def vars(build, moment, kind, inputs) do
    %{"title" => presence(Map.get(build, :title)) || "the event", "closes" => closes(build, moment, kind, inputs)}
  end

  defp closes(_build, "last", :vote, %{answer_by: %Date{}}), do: "voting closes tomorrow"
  defp closes(_build, "last", :vote, _), do: nil

  # The place's last ask comes the day before its answer-by: the event's day,
  # or the RSVP deadline when there is one.
  defp closes(build, "last", :place, %{answer_by: %Date{} = by}) do
    if Autogenesis.Occurrence.next(build, by) == by, do: "it's tomorrow", else: "we settle it tomorrow"
  end

  defp closes(_build, "last", :place, _), do: nil

  defp closes(build, "last", _kind, %{answer_by: %Date{} = by}) do
    deadline =
      case Map.get(build, :rsvp_deadline) do
        d when is_binary(d) -> Autogenesis.Occurrence.date_of(String.slice(d, 0, 10))
        _ -> nil
      end

    cond do
      deadline == by -> "RSVPs close tomorrow"
      Autogenesis.Occurrence.next(build, by) == by -> "it's tomorrow"
      # A trip's answer-by is a week before it leaves (`AskSchedule.answer_by/3`).
      true -> "places get sorted this week"
    end
  end

  defp closes(_, _, _, _), do: nil

  @doc "The words a host wrote for the chase before this plan, or nil."
  def legacy_words(%{"template" => t}) when is_binary(t) do
    case String.trim(t) do
      "" -> nil
      @old_default -> nil
      w -> w
    end
  end

  def legacy_words(_), do: nil

  # ── the send ──────────────────────────────────────────────────────────────

  @doc """
  Send one ask. `ask` is `%{moment:, kind:}`; `words` the sentence (the
  host's Coming-up edit, or `line/3`); `opts[:broadcast_id]` ties the in-app
  copies to Done's Fix.

  WHO: the people who haven't answered (on a vote: haven't voted; on the
  place vote: haven't voted on the place) who are still under the cap of two
  in any seven days, reachable, and – on a repeat – have not looked since the
  last ask. The LAST CALL of an RSVP ask reaches the maybes too, as the
  countdown's day-before line did. Returns `{:ok, reached}`, `:capped` when
  there was nobody left to send to, or `:error`.
  """
  def send(build, %{moment: moment, kind: kind} = ask, words, opts \\ []) do
    {audience, waiting} = waiting(build, ask)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    sends = recent_sends(build.id, now)
    {waiting, targets} = targets(build, waiting, sends)

    if targets == [] do
      capped(build, moment, waiting, sends)
    else
      deliver(build, kind, words, audience, targets, Keyword.get(opts, :broadcast_id))
      record(build, moment, targets, sends, now, words)
      {:ok, length(targets)}
    end
  rescue
    e ->
      Logger.warning("AutoChase: send failed for build #{build.id}: #{Exception.message(e)}")
      :error
  end

  @doc """
  ONE MESSAGE A MOMENT, WITH THE PLACE (owner, Sep 25 2026). The event's ask
  (`main`, an RSVP or a date vote) and the place vote's ask (`place`) due the
  same day, each `{ask, words}`: somebody owed both gets ONE message – the
  event's words, then the place's line under them – and one send against the
  cap; everybody else gets their own ask alone. `opts[:broadcast_ids]` maps
  each ask's stamp to its broadcast id (the joint message is the main ask's).

  Returns `[{ask, result}]` for the two, each result as `send/4`'s, `reached`
  counting everybody who got that ask's words, alone or together.
  """
  def send_together(build, {main, main_words}, {place, place_words}, opts \\ []) do
    {main_audience, main_waiting} = waiting(build, main)
    {place_audience, place_waiting} = waiting(build, place)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    sends = recent_sends(build.id, now)
    {main_waiting, main_targets} = targets(build, main_waiting, sends)
    {place_waiting, place_targets} = targets(build, place_waiting, sends)
    bids = Keyword.get(opts, :broadcast_ids, %{})

    both = Enum.filter(main_targets, &(&1 in place_targets))
    main_only = main_targets -- both
    place_only = place_targets -- both

    if main_only != [], do: deliver(build, main.kind, main_words, main_audience, main_only, bids[main.stamp])
    if both != [], do: deliver(build, main.kind, main_words <> "\n\n" <> place_words, main_audience, both, bids[main.stamp])
    if place_only != [], do: deliver(build, :place, place_words, place_audience, place_only, bids[place.stamp])

    reached = Enum.uniq(main_targets ++ place_targets)
    if reached != [], do: record(build, main.moment, reached, sends, now, main_words)

    if both != [] do
      Autogenesis.Funnel.track("ask_joined", %{
        user_id: build.owner_id,
        build_id: build.id,
        props: %{"moment" => main.moment, "place_moment" => place.moment, "kind" => Atom.to_string(main.kind), "joined" => length(both)}
      })
    end

    result = fn targets, waiting, moment ->
      if targets == [], do: capped(build, moment, waiting, sends), else: {:ok, length(targets)}
    end

    [{main, result.(main_targets, main_waiting, main.moment)}, {place, result.(place_targets, place_waiting, place.moment)}]
  rescue
    e ->
      Logger.warning("AutoChase: joint send failed for build #{build.id}: #{Exception.message(e)}")
      [{main, :error}, {place, :error}]
  end

  # WHO AN ASK MAY STILL REACH: `{waiting, targets}` – the waiting keys less
  # the hosts and the named guests nobody can reach, and the targets among
  # them under the cap, reachable, and not somebody who looked since the last
  # ask without answering.
  defp targets(build, waiting, sends) do
    sent = Map.new(sends, fn {k, times} -> {k, length(times)} end)
    delegated = Autogenesis.AgentEvents.MessageQuota.chase_history(build.id)
    hosts = MapSet.new(Rsvps.host_keys(build))

    # UX-AUDIT-4 M4: a guest the HOST put on the list by name with no working
    # address is nobody an ask can reach – no device ever held that token – so
    # spending their two-a-week on them would make "reached" a lie.
    unreachable_named =
      build.id
      |> Autogenesis.Participants.list_joined()
      |> Enum.filter(&(Autogenesis.Sandbox.Participant.named?(&1) and not Autogenesis.Sandbox.Participant.reachable?(&1)))
      |> MapSet.new(& &1.token)

    waiting = waiting |> Enum.reject(&MapSet.member?(hosts, &1)) |> Enum.reject(&MapSet.member?(unreachable_named, &1))

    account_ids =
      waiting
      |> Enum.flat_map(fn k ->
        case Integer.parse(k) do
          {n, ""} -> [n]
          _ -> []
        end
      end)

    # NOBODY WE CANNOT REACH – the cap is spent on attempts, so two asks down
    # a dead channel would use somebody up without a word leaving. ON A
    # REPEAT, NOBODY WHO HAS ALREADY LOOKED: they opened something about this
    # event since the last ask and still haven't answered – they have decided
    # not to decide, and a second push is nagging. A read stands somebody
    # down; an unread never concludes they do not know (`Reach`'s asymmetry).
    unreachable = account_ids |> Autogenesis.Reach.unreachable_of() |> MapSet.new(&to_string/1)

    looked =
      case last_sent_at(build.id) do
        %DateTime{} = since ->
          repeat = Enum.filter(account_ids, &(Map.get(sent, to_string(&1), 0) >= 1))
          (repeat -- Autogenesis.Reach.unseen_since(build.id, repeat, since)) |> MapSet.new(&to_string/1)

        _ ->
          MapSet.new()
      end

    targets =
      waiting
      |> Enum.filter(&Autogenesis.AgentEvents.MessageQuota.remaining_for_chase?(delegated, &1, Map.get(sends, &1, [])))
      |> Enum.reject(&MapSet.member?(unreachable, &1))
      |> Enum.reject(&MapSet.member?(looked, &1))

    {waiting, targets}
  end

  defp capped(build, moment, waiting, sends) do
    if waiting != [] do
      sent = Map.new(sends, fn {k, times} -> {k, length(times)} end)

      Autogenesis.Funnel.track("chase_capped", %{
        user_id: build.owner_id,
        build_id: build.id,
        props: %{"moment" => moment, "waiting" => length(waiting), "at_cap" => Enum.count(waiting, &(Map.get(sent, &1, 0) >= @per_person_cap))}
      })
    end

    :capped
  end

  # `only_keys` IS the audience: never empty (the callers check – an empty
  # list would widen to everyone). An RSVP ask goes out as "everyone"
  # narrowed to exactly these people, because the last call's maybes are not
  # "not_responded"; it carries the invitation's answer buttons.
  defp deliver(build, kind, words, audience, targets, broadcast_id) do
    host = Autogenesis.Attribution.host_name(build)

    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "auto_chase"
    }

    ActionExecutor.execute(
      %{
        "type" => "notify_all",
        "written_by" => "mimi",
        "message" => words,
        "audience" => audience,
        "only_keys" => targets,
        "answer_buttons" => kind == :rsvp,
        "broadcast_id" => broadcast_id,
        "subject" => Words.text(build, "chase.subject", %{"title" => build.title, "host" => host || "the host"})
      },
      %{},
      context
    )
  end

  # Each person reached counts one send, however many asks the message held.
  defp record(build, moment, targets, sends, now, words) do
    stamp = DateTime.to_iso8601(now)
    updated = Enum.reduce(targets, sends, fn k, acc -> Map.update(acc, k, [stamp], &[stamp | &1]) end)
    Sandbox.Store.put_quiet(build.id, "auto_chase_sent", %{"sends" => updated, "at" => stamp})

    Autogenesis.AutomationLog.record("auto_chase", %{
      build_id: build.id,
      user_id: build.owner_id,
      detail: %{"moment" => moment, "reached" => length(targets), "message" => String.slice(words, 0, 200)}
    })
  end

  # {audience, keys waiting for this ask}. A date vote's ask goes to who
  # hasn't voted in the DAY votes; the place's has its own (owner, Sep 25
  # 2026), so neither asks somebody about the vote they already did.
  defp waiting(build, %{kind: :vote}) do
    {"not_voted", Rsvps.not_picked_day_keys(build.id)}
  end

  defp waiting(build, %{kind: :place}) do
    {"not_voted_place", Rsvps.not_voted_place_keys(build.id)}
  end

  defp waiting(build, %{moment: moment}) do
    base = Rsvps.chase_keys(build.id)
    maybes = if moment == "last", do: Enum.map(Rsvps.member_keys(build.id, "maybe"), &to_string/1), else: []
    {"everyone", Enum.uniq(base ++ maybes)}
  end

  @doc """
  A new round of a series asks everybody again, so its asks start from zero
  and its runway from today. Called by `Epochs.rollover/3` beside the answers
  it clears.
  """
  def reset(build_id, today \\ nil) do
    Sandbox.Store.put_quiet(build_id, "auto_chase_sent", %{})
    mark_since(build_id, today || Date.utc_today())
    :ok
  rescue
    _ -> :error
  end

  @doc """
  Each person's asks inside the window ending at `now`, newest first:
  `%{key => [iso, ...]}`. Pure over the stored row, for the tests.

  A row written before the window existed holds bare `"counts"` and one `"at"`
  for the latest send. Those counts are read as that many sends AT that moment –
  the most any of them can be recent – so an old event neither loses its cap
  the day this shipped nor keeps it for longer than a week.
  """
  def sends_in_window(row, %DateTime{} = now) do
    cutoff = DateTime.add(now, -@window_days * 86_400, :second)

    raw =
      case row do
        %{"sends" => %{} = m} ->
          m

        %{"counts" => %{} = c} = r ->
          at = Map.get(r, "at")

          if is_binary(at),
            do: Map.new(c, fn {k, n} -> {k, List.duplicate(at, if(is_integer(n) and n > 0, do: n, else: 0))} end),
            else: %{}

        _ ->
          %{}
      end

    raw
    |> Enum.map(fn {k, times} ->
      {k,
       times
       |> List.wrap()
       |> Enum.filter(fn t ->
         with true <- is_binary(t), {:ok, dt, _} <- DateTime.from_iso8601(t) do
           DateTime.compare(dt, cutoff) == :gt
         else
           _ -> false
         end
       end)}
    end)
    |> Enum.reject(fn {_k, times} -> times == [] end)
    |> Map.new()
  end

  @doc """
  When `key` was last asked about this event, or nil – read by the RSVP path
  to count answers that came within two days of an ask (ASKING-PLAN §7).
  """
  def last_asked(build_id, key) when is_integer(build_id) do
    with %{"sends" => %{} = sends} <- Sandbox.Store.get_raw(build_id, "auto_chase_sent", nil),
         [latest | _] <- List.wrap(Map.get(sends, to_string(key))),
         {:ok, dt, _} <- DateTime.from_iso8601(latest) do
      dt
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def last_asked(_, _), do: nil

  defp recent_sends(build_id, now) do
    build_id |> Sandbox.Store.get_raw("auto_chase_sent", nil) |> sends_in_window(now)
  end

  defp last_sent_at(build_id) do
    with %{"at" => at} when is_binary(at) <- Sandbox.Store.get_raw(build_id, "auto_chase_sent", nil),
         {:ok, dt, _} <- DateTime.from_iso8601(at) do
      dt
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp presence(s) when is_binary(s) and s != "", do: s
  defp presence(_), do: nil
end
