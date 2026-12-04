defmodule Autogenesis.Outcome do
  @moduledoc """
  SKELETON §6: what DONE looks like for an event, and how far off it is.

  THE PROBLEM. The pitch says the assistant works "toward the outcome". No
  field named one, so every judgement the manager made was really a
  judgement about NOISE: `Watchers.headline/2` says "On track" when no
  watcher is complaining, which is not the same sentence at all — a
  fundraiser at 12% of its target with three days left has nothing to
  complain about and is not on track. This gives the manager something to
  aim at.

  THE VOCABULARY is closed and, more importantly, every kind is measurable
  from facts the PLATFORM ALREADY OWNS. That constraint is what keeps this
  from becoming a second pulse: an outcome the page has to cooperate with
  would be declared wrong, or not at all, on most events.

    ready     the day arrives with everything in place — everyone has
              answered, the details are filled in, nothing is still
              unclaimed. The default for a gathering, a day_of and a trip,
              and the answer to "what about an event that is just waiting
              for the day": readiness IS the outcome there, and it is worth
              measuring, because "nobody has told them where it is" is the
              way a simple event actually fails.
    headcount N people there. Read off the RSVP, so it needs no page
              cooperation at all. Target from `outcome_target`, falling
              back to the declared capacity.
    amount    a number reached — money raised, signups collected. Read from
              the leading number of the declared `pulse`, which is already
              the page's own headline stat.
    decided   a choice locked in, optionally by a date. Read from the
              lifecycle leaving `tbd`, or from the declared poll having a
              clear leader.
    kept      it is still happening — the only honest outcome for a series
              or a log. Read from the round and from how long it has been
              quiet.

  A nil `outcome_kind` falls back to `default_for/1` on the archetype, so
  every event has an outcome whether or not anyone answered the question.

  READING IS ALL OF IT, WITH ONE EXCEPTION (STATS-PLAN §2.1). The projection
  above is host-facing — it reaches the desk and the brief and never the page.
  So a page asked to show progress toward the goal could not: the host's
  declared finish line lives in a build column the tree cannot see. The
  `goal` lifecycle even told the builder to "seed it into state as a number",
  which bakes a SECOND copy of the target that stops moving the moment the
  host edits it, and then disagrees with everything the manager says on the
  same screen.

  `mirror_goal/2` closes that, and only that: the host's target number,
  written into the one state key the page names in `"goal_target"`. The page
  keeps computing its own progress from its own running total — one fact, one
  route — and now measures it against the platform's number instead of a
  guess. Nothing else here writes.
  """

  alias Autogenesis.Sandbox.Build

  @doc "The kinds, for chips and validation."
  def kinds, do: Build.valid_outcome_kinds()

  @labels %{
    "ready" => "Ready on the day",
    "headcount" => "People there",
    "amount" => "A number reached",
    "decided" => "A decision made",
    "kept" => "Kept going"
  }

  # SAID AS AN AIM, never as a fact (WALK-LOG journey 3). Mimi's hello shows
  # this on a young event's desk, and "Everyone has answered, knows where to
  # go…" read to the host as a report on their event – on the same desk that
  # said the address was missing.
  @questions %{
    "ready" => "Ready means everyone has answered, knows where to go, and what needed bringing is covered.",
    "headcount" => "The aim is enough people actually coming.",
    "amount" => "The aim is the total getting where it needs to be.",
    "decided" => "The aim is the group settling it.",
    "kept" => "The aim is that it keeps happening and doesn't go quiet."
  }

  def label(kind), do: Map.get(@labels, kind)
  def question(kind), do: Map.get(@questions, kind)

  @doc "The outcome a shape implies when nobody has declared one."
  # `drive` HAD AN ENTRY HERE ("amount") and the shape is gone (UX-AUDIT-9,
  # Sep 20 2026). The KIND stays — it is one of the five and nothing about it
  # was tied to the shape, because `kind_for/1` reads the DECLARED kind first
  # and only falls back to a shape's default. So a fundraiser is a dated
  # gathering that declares `outcome_kind: "amount"`, and the floor, the
  # shortfall watcher, the pulse and `goal_target` all read it unchanged.
  # What no longer happens is a shape silently implying money.
  def default_for("decision"), do: "decided"
  def default_for("series"), do: "kept"
  def default_for("log"), do: "kept"
  def default_for("gathering"), do: "ready"
  def default_for("day_of"), do: "ready"
  def default_for("trip"), do: "ready"
  def default_for(_), do: nil

  @doc "The kind in force for a build: declared, else the shape's default."
  def kind_for(build) do
    case Map.get(build, :outcome_kind) do
      k when is_binary(k) and k != "" -> k
      _ -> default_for(Autogenesis.Archetype.for_build(build))
    end
  end

  @doc """
  How the event is doing against its outcome:

      %{kind, line, at, of, pct, met?, floor, short?}

  `line` is the host-facing sentence and is the only part anything should
  render. `at`/`of`/`pct` are nil for kinds that have no number. Returns nil
  when there is no outcome to read (no archetype, no declared kind).

  THE FLOOR (FLOOR-PLAN) rides here rather than in a reader of its own because it is the
  same question this map already answers, asked at the other end: `met?` is
  "did we get what we hoped for", `short?` is "did we fall under the line
  where it happens at all". One map, so the sweeper, the watcher, the brief
  and the page cannot each work out a different answer -- and the two kinds
  that carry a number (headcount, amount) get it identically, which is why
  the cancel rule is written once and not per kind.
  """
  def progress(build, facts) do
    case kind_for(build) do
      nil -> nil
      kind -> kind |> read(build, facts || %{}) |> with_floor(build, kind)
    end
  rescue
    _ -> nil
  end

  defp with_floor(%{} = out, build, kind) do
    f = floor_for(build, kind)
    at = Map.get(out, :at)

    Map.merge(out, %{floor: f, short?: not is_nil(f) and is_number(at) and at < f})
  end

  defp with_floor(other, _build, _kind), do: other

  @doc """
  The number below which this event does not happen, or nil.

  ONLY on the two kinds that measure with a number. `ready` counts a checklist
  (a floor under it means nothing), and `decided`/`kept` carry no number at
  all -- so a floor typed onto one of those is ignored rather than obeyed,
  which is the safe direction for a field whose whole job is calling things
  off.
  """
  def floor_number(build), do: floor_for(build, kind_for(build))

  defp floor_for(build, kind) when kind in ~w(headcount amount),
    do: number(Map.get(build, :outcome_floor))

  defp floor_for(_build, _kind), do: nil

  @doc """
  The floor in the event's own units -- "8 people", "£800" -- or nil.

  The kind decides the units and the kind lives here, so nothing downstream
  has to know that a headcount counts and an amount is money. Same reason
  `line` exists: one module renders these numbers.
  """
  def floor_phrase(build) do
    case {floor_number(build), kind_for(build)} do
      {nil, _} -> nil
      {n, "amount"} -> cash(n, Map.get(build, :cost_currency))
      {1, _} -> "1 person"
      {n, _} -> "#{n} people"
    end
  end

  @doc """
  What is still needed to clear the floor, in the event's units, or nil when
  the floor is already met.
  """
  def gap_phrase(build, facts) do
    out = progress(build, facts)

    with %{short?: true, floor: f, at: at} <- out, true <- is_number(at) do
      case kind_for(build) do
        "amount" -> cash(f - at, Map.get(build, :cost_currency))
        _ -> if f - at == 1, do: "1 more person", else: "#{f - at} more people"
      end
    else
      _ -> nil
    end
  end

  @doc """
  WHEN the floor is judged -- the moment after which falling short means it is
  off. `nil` when the event has no such moment, and then nothing is ever
  cancelled automatically however the floor is set.

  An event with guests answers by its `rsvp_deadline`, which is the one place
  this is asked. (A second clause read a `goal` drive's own deadline out of
  `lifecycle_param`, and went with the shape -- UX-AUDIT-9, Sep 20 2026. A
  fundraiser now has a DAY, and the floor is judged by the same RSVP deadline
  every other event uses.)
  """
  def decide_by(build), do: iso_date(Map.get(build, :rsvp_deadline))

  defp iso_date(v) when is_binary(v) and v != "" do
    case Date.from_iso8601(String.slice(v, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp iso_date(_), do: nil

  # ── ready: a checklist, not a number ───────────────────────────────────────

  defp read("ready", build, facts) do
    # Phrased as what is still MISSING, because that is the sentence the host
    # needs — "the details aren't set" is actionable, "the details are set"
    # negated into a list is not English.
    checks =
      [
        {"some people haven't answered", Map.get(facts, :not_responded, 0) == 0 and roster?(facts)},
        {"the details aren't set", details_set?(build, facts)},
        {"things are still unclaimed", Map.get(facts, :unclaimed, []) == []}
      ] ++ asks_check(facts)

    done = Enum.count(checks, fn {_, ok} -> ok end)
    total = length(checks)
    missing = checks |> Enum.reject(fn {_, ok} -> ok end) |> Enum.map(&elem(&1, 0))

    line =
      case missing do
        [] -> "Ready"
        [one] -> "Nearly there – #{one}"
        _ -> "#{done} of #{total} ready"
      end

    %{kind: "ready", line: line, at: done, of: total, pct: pct(done, total), met?: missing == []}
  end

  # ── headcount: straight off the RSVP ───────────────────────────────────────

  defp read("headcount", build, facts) do
    going = get_in(facts, [:counts, :going]) || 0
    target = number(Map.get(build, :outcome_target)) || Map.get(build, :capacity)

    line =
      cond do
        is_nil(target) and going == 0 -> "Nobody's answered yet"
        is_nil(target) -> "#{going} coming"
        true -> "#{going} of #{target} coming"
      end

    %{kind: "headcount", line: line, at: going, of: target, pct: pct(going, target), met?: met?(target && going >= target)}
  end

  # ── amount: the page's own headline number ────────────────────────────────

  defp read("amount", build, facts) do
    pulse = Map.get(facts, :pulse)
    # DECLARED FIRST, scraped second. `outcome_source` names the page's own
    # running number; before it existed the only way to get one was to regex the
    # rendered pulse TEXT, which made a fundraiser's outcome depend on the word
    # order of a sentence the model wrote ("1240 of 2000" reads right, "2000
    # target, 1240 in" reads backwards) and on the pulse existing at all. The
    # fallback stays for every event built before the declaration.
    at = number(Map.get(facts, :amount_at)) || number_in(pulse)
    target = number(Map.get(build, :outcome_target))
    money = Map.get(build, :cost_currency)

    line =
      cond do
        is_binary(pulse) and pulse != "" and target && at -> "#{pulse} · #{pct(at, target)}% of the way"
        is_binary(pulse) and pulse != "" -> pulse
        target && at -> "#{cash(at, money)} of #{cash(target, money)}"
        target -> "Target #{cash(target, money)} – nothing counted yet"
        true -> "No number on this one yet"
      end

    %{kind: "amount", line: line, at: at, of: target, pct: pct(at, target), met?: met?(target && at && at >= target)}
  end

  # ── decided: is it settled ────────────────────────────────────────────────

  defp read("decided", build, facts) do
    settled? = Map.get(build, :lifecycle) not in [nil, "tbd"]
    # Several votes may be open (COMPONENT-CONTRACT-PLAN §3b); the decision is
    # read off the one that settles something, else the busiest.
    lead = facts |> Map.get(:polls) |> Autogenesis.Poll.lead()
    leader = lead && lead.leader
    tie? = lead != nil and lead.tie? == true

    line =
      cond do
        settled? -> "Settled"
        leader && not tie? -> "#{leader.label} is ahead – lock it in when you're happy"
        leader && tie? -> "It's level – needs a tiebreak"
        true -> "Still open, nobody has voted"
      end

    %{kind: "decided", line: line, at: nil, of: nil, pct: nil, met?: settled?}
  end

  # ── kept: is it still alive ───────────────────────────────────────────────

  defp read("kept", build, facts) do
    quiet = Map.get(facts, :quiet_days)
    round = Map.get(facts, :round)
    # The page's word, else the cadence's – one word for a round everywhere.
    label = Autogenesis.Occurrence.round_label(build, Map.get(facts, :round_label))

    # SERIES-END §2: a series that reached its declared last day KEPT — that
    # is the whole of what "kept" asks. Without this the quiet clock keeps
    # running against a finished series and it reads "Quiet for 61 days",
    # met?: false, forever: the platform calling a success a failure because
    # nobody turned up to a thing that was over.
    if Autogenesis.Occurrence.ended?(build) do
      line =
        if is_integer(round) and round > 1,
          do: "Ran its course – #{round} #{String.downcase(label)}s",
          else: "Ran its course"

      %{kind: "kept", line: line, at: nil, of: nil, pct: nil, met?: true}
    else
      line =
        cond do
          is_integer(quiet) and quiet >= 14 -> "Quiet for #{quiet} days"
          is_integer(round) and round > 1 -> "#{label} #{round} · still going"
          is_integer(quiet) and quiet >= 7 -> "Quiet for #{quiet} days"
          true -> "Still going"
        end

      %{kind: "kept", line: line, at: nil, of: nil, pct: nil, met?: is_nil(quiet) or quiet < 14}
    end
  end

  defp read(_, _, _), do: nil

  # ── helpers ────────────────────────────────────────────────────────────────

  # An event with nobody on it yet is not "ready" for having no unanswered
  # guests — it has no guests.
  # ASKS-PLAN §1: a REQUIRED question nobody has answered is a thing the host
  # is still waiting on, so it belongs in the same checklist. Only required
  # ones, and only when the page asks any — otherwise every event in the
  # product would grow a fourth check it can never fail.
  defp asks_check(facts) do
    required = Enum.filter(Map.get(facts, :asks, []) || [], & &1["required"])

    if required == [] do
      []
    else
      keys = MapSet.new(required, & &1["key"])
      owing = Map.get(facts, :asks_owing, []) || []
      outstanding = Enum.any?(owing, &MapSet.member?(keys, &1.key))

      [{"some questions aren't answered", not outstanding}]
    end
  end

  # `target && going >= target` is nil, not false, when there is no target —
  # falsy in Elixir, so nothing here misbehaved, but this map crosses to the
  # client (`desk_from` serialises it under "outcome") where nil arrives as
  # null and a boolean was promised. Same class as PHASE-PLAN §4's rule that
  # a `false` must be STORED rather than left absent: an answer of "no" is
  # not the same value as no answer.
  defp met?(v), do: v == true

  defp roster?(facts), do: (get_in(facts, [:counts, :responded]) || 0) > 0

  defp details_set?(build, facts) do
    when? = Map.get(facts, :when_line) not in [nil, ""] or Map.get(build, :start_time) not in [nil, ""]
    where? = Map.get(build, :location) not in [nil, ""] or Map.get(facts, :details_line) not in [nil, ""]
    when? and where?
  end

  defp number(v) when is_integer(v), do: v
  defp number(v) when is_float(v), do: round(v)

  defp number(v) when is_binary(v) do
    case Integer.parse(String.replace(String.trim(v), ~r/[^\d.\-]/, "")) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp number(_), do: nil

  # The leading number of a pulse line ("£320 of £500 raised" -> 320).
  defp number_in(s) when is_binary(s) do
    case Regex.run(~r/(\d[\d,]*)/, s) do
      [_, digits] -> number(String.replace(digits, ",", ""))
      _ -> nil
    end
  end

  defp number_in(_), do: nil

  defp pct(_at, nil), do: nil
  defp pct(nil, _of), do: nil
  defp pct(_at, 0), do: nil
  defp pct(at, of) when is_integer(at) and is_integer(of), do: min(round(at / of * 100), 999)
  defp pct(_, _), do: nil
  # ── the goal mirror (STATS-PLAN §2.1) ──────────────────────────────────────

  @doc """
  The bare top-level state key an AST names in `"goal_target"`, or nil.

  One key, one grammar: a bare seeded key, the same spelling `headcount_target`
  and `date_target` use. A `$state.` prefix is tolerated and stripped; a path
  is not a key and is refused.
  """
  def goal_target(%{"goal_target" => t}) when is_binary(t) do
    key = t |> String.trim() |> String.replace_prefix("$state.", "")
    if key != "" and not String.contains?(key, "."), do: key, else: nil
  end

  def goal_target(_), do: nil

  @doc """
  The bare top-level state key an AST names in `"outcome_source"` — the page's
  own running number for an `amount` event — or nil.

  NOT a `*_target`, and the name is the point: every `*_target` in this platform
  is a key the PLATFORM WRITES (the headcount, the needs counts, the locked
  date, the host's goal). This one is read. The amount raised belongs to the
  page — it is a sum over the page's own pledges — and the platform only needs
  to be told which key holds it.

  One grammar, the same as every target: a bare seeded key, no path, the
  `$state.` prefix tolerated because half the corpus writes it.
  """
  def amount_source(%{"outcome_source" => t}) when is_binary(t) do
    key = t |> String.trim() |> String.replace_prefix("$state.", "")
    if key != "" and not String.contains?(key, "."), do: key, else: nil
  end

  def amount_source(_), do: nil

  # Money when the event declares a currency, a plain grouped number when it
  # does not. Never a guessed symbol: "$2,000" on a British fundraiser is a
  # wrong fact about money, and worse than no symbol at all.
  defp cash(n, currency) when is_integer(n) or is_float(n),
    do: Autogenesis.Money.format(n, currency)

  defp cash(n, _), do: to_string(n)

  @doc """
  The NUMBER the host declared as this event's finish line, or nil.

  IDENTICAL to what `read/3` measures against, deliberately: `outcome_target`
  ("£500" reads as 500), falling back to the declared capacity for a headcount
  event, which is the same fallback the headcount reading makes. A mirrored
  target that differed from the measured one would be the exact defect this
  exists to remove.
  """
  def target_number(build) do
    case number(Map.get(build, :outcome_target)) do
      n when is_integer(n) ->
        n

      _ ->
        case kind_for(build) do
          "headcount" -> number(Map.get(build, :capacity))
          _ -> nil
        end
    end
  end

  @doc """
  Put the host's target into a state map at the page's declared `"goal_target"`
  key. Pure, and the FIRST of the two ways the number lands: `Builds.load_state`
  calls it inside the mount writer, in the same breath as the seed-date
  expansion and `on_mount`, so a page renders its real target on the very first
  paint with no extra write and nothing to keep in sync.

  Unchanged when nothing is declared, when the key is not seeded, or when the
  host named no target — the page's own seeded default stands. The platform
  has nothing to say there, and blanking the page would be worse than saying
  nothing.
  """
  def apply_goal_target(state, ast, build) when is_map(state) do
    key = goal_target(ast)

    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    case {is_binary(key) and key in seeded, target_number(build)} do
      {true, n} when is_integer(n) -> Map.put(state, key, n)
      _ -> state
    end
  rescue
    _ -> state
  end

  def apply_goal_target(state, _ast, _build), do: state

  @doc """
  The SECOND way: rewrite the target in a build's LIVE state, on the given
  surface(s), through the owner-context executor — the same path the DatePoll
  lock-in and the headcount mirror use. Called from the persist path and from
  `Sandbox.set_event_details/2`, so a host moving the goalposts moves the page.

  A build with no state row yet is left alone ON PURPOSE. Materializing the
  row here would freeze the AST seed BEFORE `load_state` expands its date
  macros, and `load_state` merges the seed UNDER stored state — so
  "$today+3d" would win as a literal and never become a date again. The mount
  applies the target itself (`apply_goal_target/3`), so there is nothing to
  do here until a row exists.

  Best-effort by construction: a mirror failure never fails the write that
  triggered it.
  """
  def mirror_goal(build, surfaces \\ ["internal"])

  def mirror_goal(%Build{} = build, surfaces) do
    ast = decode(Map.get(build, :raw_code))
    key = goal_target(ast)

    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    with true <- is_binary(key) and key in seeded,
         n when is_integer(n) <- target_number(build) do
      action = %{"type" => "update_state", "target" => key, "value_source" => n}

      context = %{
        "caller_id" => Map.get(build, :owner_id),
        "build_id" => Map.get(build, :id),
        "is_owner" => true,
        "automation" => true,
        "suppress_triggers" => true,
        "source" => "outcome",
        "ast" => ast,
        "local_state" => %{}
      }

      Enum.each(Enum.uniq(surfaces), fn surface ->
        result =
          Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
            if map_size(stored) == 0 do
              # No row yet — see the note above. The mount will apply it.
              {stored, :untouched}
            else
              {ns, _effects} =
                Autogenesis.ActionExecutor.execute(
                  action,
                  stored,
                  Map.put(context, "surface", surface)
                )

              {ns, ns}
            end
          end)

        case result do
          {:ok, new_state} when is_map(new_state) ->
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "build_#{build.id}",
              {:app_state_changed, surface, new_state}
            )

          _ ->
            :ok
        end
      end)
    end

    :ok
  rescue
    _ -> :ok
  end

  def mirror_goal(_, _), do: :ok

  defp decode(json) when is_binary(json) and json != "" do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

end
