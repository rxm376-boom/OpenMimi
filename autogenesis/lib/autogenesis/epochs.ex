defmodule Autogenesis.Epochs do
  @moduledoc """
  EVENTS PIVOT (recurring pages): the per-occurrence state contract and its
  archive-and-reset operation ("rounds").

  THE PROBLEM. A recurring page done right keeps only a small rolling window
  in generated `$state` — this week's chapter votes, tonight's headcount —
  because monotonic accumulation on a schema one generation wrote is exactly
  the durability promise the per-build state model cannot make. Doctrine can
  TEACH the rolling window, but nothing could ENFORCE or OPERATE it: which
  keys are per-occurrence and which are durable (the roster, a running tally)
  is knowledge only the AST's author has, and prose is not machine-readable.

  THE CONTRACT. A recurring page declares its per-occurrence keys in a
  top-level `"epochs"` block, structurally a sibling of `"scopes"`:

      "epochs": {
        "state":       ["chapter_votes", "tonight_pick"],
        "collections": ["claims"]
      }

  Everything UNDECLARED is durable — durable is the default, so a page with
  no epochs block behaves exactly as before. `EpochValidator` checks the
  declared names against real state keys / collections at build time.

  THE OPERATION. `rollover/3` — the owner's "start next round" — runs inside
  the build's StateServer (same serialization as every other state write):

    1. snapshot the declared state keys' current values and the declared
       collections' rows into one Store row `"epoch:<surface>:<date>"`;
    2. reset each declared state key to its AST seed (or drop it when the
       AST no longer seeds it — load_state reseeds on next mount);
    3. clear the declared collections;
    4. recompute derived keys and broadcast the new state.

  Snapshots are indexed in the `"epochs_index"` Store row and are KEPT. They
  were runtime state when this was written and were pruned FIFO at 24; they
  are a keepsake now, and the prune did not merely lose them — it silently
  corrupted the round NUMBER, which is derived from the index and is shown to
  people (the round label, the desk, the series goodbye). A weekly reached
  that in six months and a daily in twenty-four days, by itself, because the
  rollover below is automatic. The READ is bounded instead (`history/5` pages,
  newest first), which is where the cost actually was: each snapshot costs two
  Store reads.

  Each index entry carries the round it WAS, stamped at write time, so the
  number never depends on how many entries happen to be in the list. Entries
  written before that stamp fall back to their position, which is the old
  behaviour exactly.

  WHO CALLS IT. The build channel's `epoch_rollover` event (owner-gated) AND
  the LifecycleSweeper at cadence boundaries — automatic is the default
  (`builds.round_reset` "next_day"; "manual" opts out and is the host's own
  switch). Never generated AST logic: the epochs block is a DECLARATION the
  platform acts on, not an action the page can fire — same doctrine as the
  lifecycle field itself.
  """

  require Logger
  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ActionExecutor, Audiences, Builds.StateServer, Collections, Sandbox}

  # The default page of rounds a history read returns, newest first. It was
  # the FIFO cap on how many rounds SURVIVED; now it bounds only what one read
  # costs, which is where the expense always was — two Store reads per round.
  @default_page 24

  @doc """
  The declared epochs block of an AST (or resolved surface tree), normalized
  to `%{"state" => [...], "collections" => [...]}`. nil when the page
  declares none. A bare list is accepted as state keys (the obvious
  shorthand a model will eventually emit).
  """
  def declared(%{"epochs" => block}), do: normalize(block)
  def declared(_), do: nil

  @doc "Does this build's stored AST declare an epochs block (any surface)?"
  def declares?(%{raw_code: raw}) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> declared(resolve_tree(ast, "internal")) != nil
      _ -> false
    end
  rescue
    _ -> false
  end

  def declares?(_), do: false

  @doc """
  DOES THIS EVENT HAVE ROUNDS? Every recurring event does, whatever its page
  declares (UX-AUDIT-3 H2, Sep 19 2026).

  The round's PLATFORM half – who's coming, who checked in, Mimi's chase, the
  round number, the round's memory – is the platform's, so it cannot wait on a
  page declaration. It used to: an event made from a sentence starts from the
  series shell, which deliberately declares no `epochs` block (what the PAGE
  resets is a real decision), and so nothing ever rolled. Week one's answers
  stood for ever, a week-one "no" dropped out of every later reminder, and
  the series never became anybody's memory. The declaration now only says
  what of the PAGE'S OWN state resets too; `rollover/3` runs with
  `undeclared: :platform` wherever this is true.
  """
  def has_rounds?(build) do
    Map.get(build, :lifecycle) == "recurring" or declares?(build)
  end

  defp normalize(list) when is_list(list) do
    normalize(%{"state" => list})
  end

  defp normalize(%{} = block) do
    state = block |> Map.get("state", []) |> Enum.filter(&is_binary/1) |> Enum.uniq()

    collections =
      block |> Map.get("collections", []) |> Enum.filter(&is_binary/1) |> Enum.uniq()

    # ROUNDS-PLAN §2: the page action the platform runs as the round ends,
    # BEFORE the reset — "log tonight's pick", "promote the vote's winner".
    # nil when none.
    on_rollover =
      case Map.get(block, "on_rollover") do
        a when is_binary(a) and a != "" -> a
        _ -> nil
      end

    # The page's own word for a round ("meeting", "night", "week") — the
    # platform's copy ("Meeting 4 · past meetings") follows it; nil = the
    # cadence's default (Occurrence.round_label/1).
    label =
      case Map.get(block, "label") do
        l when is_binary(l) -> l |> String.trim() |> String.slice(0, 20) |> then(&if(&1 == "", do: nil, else: &1))
        _ -> nil
      end

    # A page may reset nothing and only close its round out: a prediction
    # pool keeps every round in its own list and opens the next one itself
    # when the week turns (owner, Oct 12 2026 – the week and the round are
    # one thing).
    #
    # …or reset nothing of its own and only name its rounds: a run club's runs
    # are the host's plan, and "Week 2 · past weeks" is still its word (F78).
    if state == [] and collections == [] and is_nil(on_rollover) and is_nil(label),
      do: nil,
      else: %{"state" => state, "collections" => collections, "on_rollover" => on_rollover, "label" => label}
  end

  @doc """
  The page's declared round noun for a BUILD rather than a tree: "week",
  "session", "match". nil when the page declares no epochs block or no label.

  The archive wants it — "Week 7" is the page's own word for its rounds and
  "Round 7" is the platform's — and every caller that has a build would
  otherwise decode the AST itself to reach `label/1`.
  """
  def label_for(%{raw_code: raw}) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> label(resolve_tree(ast, "internal"))
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def label_for(_), do: nil

  @doc "The page's declared round noun, or nil."
  def label(tree) do
    case declared(tree) do
      %{"label" => l} -> l
      _ -> nil
    end
  end

  @doc "The declared on_rollover action id of an AST (or surface tree), or nil."
  def on_rollover(tree) do
    case declared(tree) do
      %{"on_rollover" => a} -> a
      _ -> nil
    end
  end

  defp normalize(_), do: nil

  @doc """
  Archive the current occurrence and reset for the next one. Owner
  authorization is the CALLER's job (the channel gates before calling).
  Returns {:ok, %{"date" => iso, "state" => [...], "collections" => [...]}}
  or {:error, reason} (:no_epochs when the page declares none).

  Opts (TIME-SHAPE-PLAN §3, a one-day event becoming a series):
    * `:date` — the ISO day the round WAS, instead of today. The day a
      converted event actually happened is round 1's day, not the day the
      host decided to make it repeat.
    * `undeclared: :platform` — close the round even when the page declares
      no epochs block: the platform's own half (the index entry, the RSVP
      snapshot and reset) still runs, the page's state is left alone. Without
      it a page that never declared per-round state could not have a round 1
      at all, and the memory would have nothing to put its first night in.
  """
  def rollover(build_id, surface \\ "internal", opts \\ []) when is_integer(build_id) do
    # ONCE PER OCCURRENCE, WHICHEVER DOOR (audit review, Sep 19 2026). The
    # host's "Start next round" laid no stamp, so the nightly sweep rolled the
    # same occurrence again: a second index entry (an empty round in Past
    # rounds, the counter two ahead) and – because the regulars had just been
    # re-seated – a snapshot that overwrote who really came with the standing
    # yeses. A retried background job did the same. The guard lives at the
    # WRITE rather than at each caller, so the next door inherits it.
    day =
      case Keyword.get(opts, :date) do
        d when is_binary(d) and d != "" -> d
        _ -> covered_iso(build_id)
      end

    if rolled?(build_id, surface, day) do
      {:error, :already_rolled}
    else
      # The day the guard checked is the day the snapshot is filed under.
      do_rollover(build_id, surface, Keyword.put(opts, :date, day))
    end
  end

  # The meeting this round belongs to (`Occurrence.covered/2`), not the day
  # somebody pressed the button.
  defp covered_iso(build_id) do
    build_id |> Sandbox.get_build!() |> Autogenesis.Occurrence.covered() |> Date.to_iso8601()
  rescue
    _ -> Date.to_iso8601(Date.utc_today())
  end

  # WHAT EACH SIGN-UP WAS FOR, KEPT WITH IT (MANUAL-LIFECYCLE-AUDIT F92,
  # Journey 69). A round archives its sign-ups; the things they were for – a
  # kitchen's stations, a club's runs – are the host's plan and stay live, so
  # the archive held "Ellis Chen, Morgan Reed, Ellis Chen" and, once the host
  # reposted next week's roles, three ids that pointed at nothing. Each fill
  # of a claims list now carries its item as it stood when the round closed:
  # the item's words under the pointer's own `item` name ("Allergen lead ·
  # Sun, Oct 25" – what the history reads) and the whole item under `_item`.
  # Neither replaces a field the fill already has.
  defp with_item_words(snapshot, tree, build_id) do
    state = Sandbox.Store.get_raw(build_id, "app_state", nil) || Map.get(tree, "state", %{})

    Enum.reduce(Autogenesis.Claims.declared_specs(tree), snapshot, fn
      %{via: %{source: fills, key: key, match: match}, item: item} = spec, acc when is_map_key(acc, fills) ->
        items =
          for r <- Autogenesis.Claims.item_rows(tree, build_id, state, spec),
              is_map(r),
              into: %{},
              do: {to_string(Map.get(r, match) || ""), r}

        Map.update!(acc, fills, fn rows ->
          Enum.map(rows, fn
            %{} = f ->
              case Map.get(items, to_string(Map.get(f, key) || "")) do
                %{} = it -> f |> Map.put_new(item, item_words(it, spec)) |> Map.put_new("_item", record_words(it))
                _ -> f
              end

            other ->
              other
          end)
        end)

      _spec, acc ->
        acc
    end)
  rescue
    _ -> snapshot
  end

  defp item_words(row, spec) do
    label = Autogenesis.Claims.label_text(Map.get(row, spec.item))

    day =
      case spec[:at] && to_string(Map.get(row, spec.at) || "") do
        <<d::binary-size(10), _::binary>> = v when v != "" ->
          if match?({:ok, _}, Date.from_iso8601(d)), do: Autogenesis.Announce.long_date(d), else: nil

        _ ->
          nil
      end

    [label, day] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
  end

  @rolled_prefix "epoch:rolled:"

  defp rolled_key(surface, date), do: "#{@rolled_prefix}#{surface}:#{date}"

  defp rolled?(build_id, surface, date),
    do: is_map(Sandbox.Store.get_raw(build_id, rolled_key(surface, date), nil))

  defp mark_rolled(build_id, surface, date) do
    Sandbox.Store.put_quiet(build_id, rolled_key(surface, date), %{"at" => DateTime.to_iso8601(DateTime.utc_now())})
    :ok
  rescue
    _ -> :ok
  end

  defp do_rollover(build_id, surface, opts) do
    build = Sandbox.get_build!(build_id)

    with {:ok, ast} <- decode_ast(build.raw_code),
         tree = resolve_tree(ast, surface),
         %{"state" => state_keys, "collections" => coll_names} <- declared_or_error(tree, opts) do
      date =
        case Keyword.get(opts, :date) do
          d when is_binary(d) and d != "" -> d
          _ -> Date.to_iso8601(Date.utc_today())
        end
      seeds = stringify(Map.get(tree, "state", %{}))

      # ROUNDS-PLAN §2: the page's own "close out the round" runs FIRST,
      # while this round's state is still there to read (log tonight's pick
      # to the record, shelve the book with its rating, promote the vote's
      # winner). Owner context, the platform as caller. A failure here
      # never stops the reset (the archive below is the safety net).
      advanced = run_on_rollover(build, tree, surface, date)

      # Collections snapshot BEFORE the state write so a mid-flight crash
      # leaves rows intact (a duplicate snapshot on retry beats a lost one).
      coll_snapshot =
        Map.new(coll_names, fn name -> {name, Collections.list(build_id, name, surface)} end)
        |> with_item_words(tree, build_id)

      result =
        StateServer.update_on(build_id, surface, fn state ->
          # THE ROUND'S NUMBERS GO WITH IT (Journeys 12 and 19: no tally): the
          # host's typed numbers as they stood, read off the page's Numbers
          # rows. Kept on the round, never reset – the host types the next.
          snapshot =
            case round_numbers(tree, state) do
              [] -> Map.take(state, state_keys)
              # Capitalised, so it can never be one of the page's own keys.
              numbers -> state |> Map.take(state_keys) |> Map.put("Numbers", numbers)
            end

          new_state =
            Enum.reduce(state_keys, state, fn key, acc ->
              case Map.fetch(seeds, key) do
                {:ok, seed} -> Map.put(acc, key, seed)
                :error -> Map.delete(acc, key)
              end
            end)
            # Cleared collections' in-state mirrors reset alongside.
            |> then(fn s ->
              Enum.reduce(coll_names, s, fn name, acc ->
                if Map.has_key?(acc, name), do: Map.put(acc, name, []), else: acc
              end)
            end)
            |> ActionExecutor.recompute_derived(tree)

          {new_state, {snapshot, new_state}}
        end)

      with {:ok, {state_snapshot, new_state}} <- result do
        Enum.each(coll_names, fn name -> Collections.replace_all(build_id, name, [], surface) end)

        persist_snapshot(build_id, surface, date, state_snapshot, coll_snapshot)

        if is_list(state_snapshot["Numbers"]) do
          Autogenesis.Funnel.track("round_numbers_kept", %{build_id: build_id, props: %{"count" => length(state_snapshot["Numbers"])}})
        end
        # The occurrence is closed: no second roll of this day, from any door.
        mark_rolled(build_id, surface, date)

        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "build_#{build_id}",
          {:app_state_changed, surface, new_state}
        )

        # HOST-PLAN §1: the RSVP is a platform fact, so it is per ROUND by
        # platform rule — a new round is a new headcount. Cleared here (the
        # answers ride the snapshot's date for the record), the
        # headcount_target mirror re-zeroed, and every open client repainted.
        if surface == "internal" do
          persist_rsvp_snapshot(build_id, date)

          # UX-AUDIT-3 M6: last round's rows, read before they go, so a
          # standing "every week" carries its +1 and the host's approval.
          previous =
            build_id
            |> Autogenesis.Rsvps.list()
            |> Enum.filter(&(&1.item_key in [nil, ""]))
            |> Map.new(&{&1.member_key, %{"plus_ones" => &1.plus_ones || 0, "approval" => &1.approval}})

          Autogenesis.Rsvps.clear_all(build_id)
          # CHECK-IN is per round too: this round's arrivals are kept beside its
          # answers, and the next round starts with nobody here.
          Autogenesis.CheckIns.snapshot_and_clear(build_id, date)
          # Nobody has been asked about THIS round yet, so nobody has used up
          # a nudge on it: Mimi's chase starts from zero with the answers.
          Autogenesis.AutoChase.reset(build_id)
          # The platform-kept waitlist is the round's overflow — it goes with
          # the answers. A page-declared waitlist follows the page's own
          # epochs block, like any collection it owns. UX-AUDIT-3 M6: the
          # people on it were promised "you're #2 in line", so they are TOLD
          # the new round is open instead of silently leaving the line.
          waiting = Autogenesis.Collections.list(build_id, Autogenesis.Rsvps.platform_waitlist())
          Autogenesis.Collections.replace_all(build_id, Autogenesis.Rsvps.platform_waitlist(), [])
          # THE REGULARS SIT DOWN FIRST, and only then is the line told (audit
          # review, Sep 19 2026). Carrying after the clear is deliberate – a
          # regular who does not fit goes to the FRONT of this round's waitlist
          # (UX-AUDIT-5 L3) – but the TELLING used to run before it, so on a
          # series whose regulars fill the cap, last round's waiting people
          # were invited into a round that was already full by the time they
          # opened it. Twice-broken promise; now they hear only if a seat is
          # really there, and otherwise keep their place for the next one.
          Autogenesis.StandingRsvps.carry(build_id, previous)
          tell_waitlist_new_round(build, waiting, round_has_room?(build_id))
          Autogenesis.Rsvps.mirror_headcount(Sandbox.get_build!(build_id), [surface])
          AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:rsvp_changed, build_id})
          # ROUND-DAY-PLAN §3: a series whose guests vote each round's day
          # opens the new round's vote, with the days left in it.
          Autogenesis.GroupPicks.open_round(build_id)

          # ALERTS-PLAN §2: a new round is the clearest "what happened to US" a
          # recurring event has — the answers were just cleared and everybody
          # is being asked again. Internal surface only: a preview rolling over
          # is not an event anybody is in.
          Autogenesis.Room.say(build, "epochs", %{round: round_number(build_id, surface)})
        end

        Autogenesis.AutomationLog.record("epoch_rollover", %{
          build_id: build_id,
          user_id: build.owner_id,
          detail: %{"surface" => surface, "date" => date, "state_keys" => state_keys}
        })

        {:ok, %{"date" => date, "state" => state_keys, "collections" => coll_names, "advanced" => advanced}}
      end
    end
  rescue
    e ->
      Logger.error("Epochs.rollover failed for build #{build_id}: #{Exception.message(e)}")
      {:error, :rollover_failed}
  end

  # ── a round that did not happen (ROUND-DAY-PLAN) ─────────────────────────

  @doc """
  CLOSE A ROUND THAT DID NOT HAPPEN – called off by the host
  (`Autogenesis.RoundOff`), or a floating round that ended with no day set
  (the sweeper). `kind` is "called_off" or "lapsed"; `date` the called-off day,
  or the first day of the round that lapsed.

  The PLATFORM half of a rollover and nothing else. The answers were for a
  night that is not happening, so they clear (the regulars sit down again for
  the next one, as at any new round); Mimi's chase and the check-ins start
  over. The PAGE's own per-round state is left exactly as it is: a book club
  whose meeting was called off still has this month's book and its votes, and
  `on_rollover` – "shelve the book, promote the winner" – is the close of a
  round that happened, so it does not run.

  What is kept is one index entry that says so. It takes no round number, no
  headcount and no window of photographs (`off_entry?/1`), and it is laid
  down once per day whichever door calls it.
  """
  def close_off(build_id, date, kind, note \\ nil)
      when is_integer(build_id) and is_binary(date) and kind in ["called_off", "lapsed"] do
    surface = "internal"

    if rolled?(build_id, surface, date) do
      {:error, :already_rolled}
    else
      build = Sandbox.get_build!(build_id)
      put_off_entry(build_id, surface, date, kind, note)
      mark_rolled(build_id, surface, date)

      previous =
        build_id
        |> Autogenesis.Rsvps.list()
        |> Enum.filter(&(&1.item_key in [nil, ""]))
        |> Map.new(&{&1.member_key, %{"plus_ones" => &1.plus_ones || 0, "approval" => &1.approval}})

      Autogenesis.Rsvps.clear_all(build_id)
      Autogenesis.CheckIns.snapshot_and_clear(build_id, date)
      Autogenesis.AutoChase.reset(build_id)
      # The line was for a night that is not happening. They were told it is
      # off with everyone else; the next round is a new line.
      Autogenesis.Collections.replace_all(build_id, Autogenesis.Rsvps.platform_waitlist(), [])
      Autogenesis.StandingRsvps.carry(build_id, previous)
      Autogenesis.Rsvps.mirror_headcount(Sandbox.get_build!(build_id), [surface])
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:rsvp_changed, build_id})
      Autogenesis.GroupPicks.open_round(build_id)

      Autogenesis.AutomationLog.record("round_off", %{
        build_id: build_id,
        user_id: build.owner_id,
        detail: %{"date" => date, "kind" => kind}
      })

      {:ok, %{"date" => date, "off" => kind}}
    end
  rescue
    e ->
      Logger.error("Epochs.close_off failed for build #{build_id}: #{Exception.message(e)}")
      {:error, :close_failed}
  end

  @doc """
  CALL OFF A ROUND THAT ALREADY CLOSED – the host who forgot, and the record
  that says "12 came" for a night that never happened. The entry for `date`
  becomes a called-off one: it gives its number back (so the rounds after it
  count right), and stops showing a headcount. `{:error, :no_round}` when no
  closed round has that day.
  """
  def mark_off(build_id, date, note \\ nil) when is_integer(build_id) and is_binary(date) do
    entries =
      case Sandbox.Store.get_raw(build_id, "epochs_index", %{}) do
        %{"entries" => e} when is_list(e) -> e
        _ -> []
      end

    if Enum.any?(entries, &(is_map(&1) and &1["date"] == date and &1["surface"] == "internal" and not off_entry?(&1))) do
      entries =
        Enum.map(entries, fn
          %{"date" => ^date, "surface" => "internal"} = e ->
            if off_entry?(e), do: e, else: e |> Map.delete("round") |> Map.merge(%{"off" => "called_off", "note" => note})

          e ->
            e
        end)

      Sandbox.Store.put_quiet(build_id, "epochs_index", %{"entries" => entries})
      :ok
    else
      {:error, :no_round}
    end
  rescue
    _ -> {:error, :no_round}
  end

  @doc "The day of the most recent round that actually closed, as an ISO string, or nil."
  def last_closed_date(build_id, surface \\ "internal") do
    build_id
    |> list_snapshots(surface)
    |> Enum.reject(&off_entry?/1)
    |> List.first()
    |> case do
      %{"date" => d} when is_binary(d) -> d
      _ -> nil
    end
  end

  defp put_off_entry(build_id, surface, date, kind, note) do
    entries =
      case Sandbox.Store.get_raw(build_id, "epochs_index", %{}) do
        %{"entries" => e} when is_list(e) -> e
        _ -> []
      end

    key = "epoch:off:#{surface}:#{date}"

    entry = %{
      "key" => key,
      "surface" => surface,
      "date" => date,
      "off" => kind,
      "note" => note,
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }

    entries = Enum.reject(entries, &(is_map(&1) and &1["key"] == key)) ++ [entry]
    Sandbox.Store.put_quiet(build_id, "epochs_index", %{"entries" => entries})
  end

  @doc """
  The round this event is ON: archived rounds plus the live one. 1 for a page
  with no epochs, whose "round" is simply its life.

  Here rather than copied into each reader: the serializer sends it to the
  client, and the series wrap counts with it. Two copies of this would drift
  the first time the archive gained a cap.
  """
  def round_number(build_id, surface \\ "internal") do
    build_id
    |> list_snapshots(surface)
    |> next_round(surface)
  rescue
    _ -> 1
  end

  @doc """
  Is there anything on the record – a closed round OR a called-off night?
  `round_number/2` cannot say: a called-off night takes no number, so a series
  whose only past is one was still "Round 1", and its record was unreachable
  (WALK, Sep 23 2026).
  """
  def past?(build_id, surface \\ "internal") do
    list_snapshots(build_id, surface) != []
  rescue
    _ -> false
  end

  # The round a NEW snapshot is: one past the highest round the index has
  # seen. Falls back to the count for an index written before rounds were
  # stamped, which is the behaviour those events already had.
  defp next_round(entries, surface) do
    # A round that did not happen (called off, or a floating round whose day
    # was never set) holds no number (ROUND-DAY-PLAN).
    scoped = Enum.filter(entries, &(is_map(&1) and &1["surface"] == surface and not off_entry?(&1)))
    stamped = for e <- scoped, is_integer(e["round"]), do: e["round"]

    case stamped do
      [] -> length(scoped) + 1
      ns -> Enum.max(ns) + 1
    end
  end

  @doc """
  THE ROUNDS AS TIME WINDOWS, oldest first, including the LIVE one.

  `%{"round" => n, "date" => iso_day_or_nil, "from" => %DateTime{} | nil,
  "to" => %DateTime{} | nil}`. `from` is exclusive-of-nothing (nil means "from
  the beginning"), `to` is exclusive (nil means "still running"), so a moment
  belongs to exactly one window and no moment belongs to two.

  This is what lets a memory say which round a photograph is from. Media is
  durable rather than epochal by platform rule ([[the epochs block must not
  declare the memories source]]), so the rows are one pile and the slicing
  happens here, at read time, against the platform's own `created_at`.

  An entry written before rollovers stamped `at` falls back to the START of the
  day it closed on, which is the reading those events already had.
  """
  def windows(build_id, surface \\ "internal") do
    closed =
      build_id
      |> list_snapshots(surface)
      # A round that did not happen closed nothing: its week's photographs
      # belong to the round that did (ROUND-DAY-PLAN).
      |> Enum.reject(&off_entry?/1)
      # list_snapshots is newest-first; windows read oldest-first.
      |> Enum.reverse()
      |> Enum.map(fn e ->
        %{
          "round" => (is_integer(e["round"]) && e["round"]) || nil,
          "date" => e["date"],
          "closed_at" => closed_at(e)
        }
      end)
      |> Enum.filter(& &1["closed_at"])

    {rows, previous} =
      Enum.map_reduce(closed, nil, fn e, prev ->
        {%{"round" => e["round"], "date" => e["date"], "from" => prev, "to" => e["closed_at"]},
         e["closed_at"]}
      end)

    # The round that has not closed yet. It has no snapshot and no date, and it
    # is where every photograph taken since the last rollover belongs.
    live = %{
      "round" => round_number(build_id, surface),
      "date" => nil,
      "from" => previous,
      "to" => nil
    }

    rows ++ [live]
  rescue
    _ -> []
  end

  # The moment a round closed: the stamp when there is one, else the start of
  # the day it closed on.
  defp closed_at(%{"at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp closed_at(%{"date" => date}) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, d} -> DateTime.new!(d, ~T[00:00:00], "Etc/UTC")
      _ -> nil
    end
  end

  defp closed_at(_), do: nil

  @doc """
  Which round a moment falls in, given `windows/2`, or nil when the platform
  cannot date it. A missing label beats a wrong one.
  """
  def round_at(_windows, nil), do: nil

  def round_at(windows, %DateTime{} = at) do
    Enum.find(windows, fn w ->
      after_start = is_nil(w["from"]) or DateTime.compare(at, w["from"]) != :lt
      before_end = is_nil(w["to"]) or DateTime.compare(at, w["to"]) == :lt
      after_start and before_end
    end)
  end

  def round_at(_, _), do: nil

  @doc """
  How many rounds this event has archived. The history reader pages, so a
  client needs this to know there is more behind the page it was given.
  """
  def total(build_id, surface \\ "internal"),
    do: build_id |> list_snapshots(surface) |> Enum.reject(&off_entry?/1) |> length()

  @doc """
  ROUND-DAY-PLAN: an index entry for a round that DID NOT HAPPEN – called off
  by the host, or a floating round that ended with no day set. It is kept (it
  is the record of why there is a gap) and holds no number, no headcount, and
  no window of photographs.
  """
  def off_entry?(%{"off" => kind}) when is_binary(kind), do: true
  def off_entry?(_), do: false

  @doc """
  THE CLOSED ROUNDS AT A GLANCE, from an `epochs_index` row already in hand:
  `%{"count" => n, "date" => iso_day | nil, "at" => iso | nil}` for the
  internal surface, where `date`/`at` are the MOST RECENT closed round's.

  A recurring event is in memories from its first closed round (MEMORIES-PLAN
  §5, owner Sep 16 2026: one tile, the rounds inside it, there while the series
  still runs). The rail lists many builds, so the serializer reads the index
  for all of them in one grouped query (`closed_rounds_for/1`) and hands each
  row here — this never touches the Store itself.

  `count` is `total/2`'s number, read from the same entries. `at` falls back
  to the start of the day it closed on, exactly as `windows/2` reads it.
  """
  def closed_rounds(index_row, surface \\ "internal")

  def closed_rounds(%{"entries" => entries}, surface) when is_list(entries) do
    scoped = Enum.filter(entries, &(is_map(&1) and &1["surface"] == surface and not off_entry?(&1)))

    # The index is appended oldest-first (a same-day re-roll re-appends), so
    # the latest close is the entry with the latest moment rather than simply
    # the last one — an old unstamped entry must not outrank a stamped one.
    latest =
      scoped
      |> Enum.map(&{&1, closed_at(&1)})
      |> Enum.reject(fn {_, at} -> is_nil(at) end)
      |> Enum.max_by(fn {_, at} -> DateTime.to_unix(at) end, fn -> nil end)

    case latest do
      {entry, at} ->
        %{"count" => length(scoped), "date" => entry["date"], "at" => DateTime.to_iso8601(at)}

      nil ->
        %{"count" => length(scoped), "date" => nil, "at" => nil}
    end
  end

  def closed_rounds(_, _), do: %{"count" => 0, "date" => nil, "at" => nil}

  @doc """
  `closed_rounds/2` for a LIST of builds in ONE grouped Store read, and only
  for the recurring ones — nothing else has rounds, and the rail's list is
  mostly not recurring. `%{build_id => summary}`; a build that is not
  recurring is absent.
  """
  def closed_rounds_for(builds) when is_list(builds) do
    ids = for b <- builds, Map.get(b, :lifecycle) == "recurring", do: b.id

    case ids do
      [] ->
        %{}

      ids ->
        rows = Sandbox.Store.get_raw_many(ids, "epochs_index")
        Map.new(ids, fn id -> {id, closed_rounds(Map.get(rows, id))} end)
    end
  rescue
    _ -> %{}
  end

  def closed_rounds_for(_), do: %{}

  @doc """
  IS THIS A SERIES THAT IS STILL RUNNING AND ALREADY A MEMORY — recurring, not
  ended, not called off, with at least one closed round.

  The server's half of the client's `Build.inMemories`. An ended series is
  already a memory by `PagePhase.past?/2`; this is the extra case that rule
  cannot see, because a running series is "during" for as long as it runs.
  One Store read.
  """
  def running_memory?(%{} = build) do
    Map.get(build, :lifecycle) == "recurring" and
      is_nil(Map.get(build, :cancelled_at)) and
      not Autogenesis.Occurrence.ended?(build) and
      total(build.id) > 0
  rescue
    _ -> false
  end

  def running_memory?(_), do: false

  @doc "The snapshot index for a build+surface, newest first: [%{\"key\", \"date\"}]."
  def list_snapshots(build_id, surface \\ "internal") do
    case Sandbox.Store.get_raw(build_id, "epochs_index", %{}) do
      %{"entries" => entries} when is_list(entries) ->
        entries
        |> Enum.filter(&(is_map(&1) and &1["surface"] == surface))
        |> Enum.reverse()

      _ ->
        []
    end
  end

  @doc """
  ROUNDS-PLAN: the archived rounds, newest first, as the "Past rounds" sheet
  shows them. Paged — `:limit` (default #{@default_page}) and `:offset` — because every
  round costs two Store reads and nothing is pruned any more; `total/2` says
  how many there are. Each: %{"round" => n, "date" => iso, "came" => [%{"key",
  "name", "status", "plus_ones"}], "headcount" => n, "state" => %{key =>
  value}, "collections" => %{name => count}}. `names` maps member keys to
  display names (the caller's roster read). `full?` false strips the names
  and the state (a member sees when and how many; hosts see everything).
  """
  def history(build_id, names \\ %{}, full? \\ true, surface \\ "internal", opts \\ []) do
    all = list_snapshots(build_id, surface)
    fill_words = if full?, do: claim_fill_words(build_id), else: %{}
    total = length(all)
    offset = max(Keyword.get(opts, :offset, 0), 0)
    limit = max(Keyword.get(opts, :limit, @default_page), 0)

    all
    |> Enum.drop(offset)
    |> Enum.take(limit)
    |> Enum.with_index(offset)
    |> Enum.map(fn
      # ROUND-DAY-PLAN: the round that did not happen. The day, why, and the
      # host's note – nothing about who had said yes, to anyone.
      {%{"off" => kind, "date" => date} = entry, _i} when is_binary(kind) ->
        %{"round" => nil, "date" => date, "off" => kind, "note" => entry["note"]}

      {%{"key" => key, "date" => date} = entry, i} ->
      row = Sandbox.Store.get_raw(build_id, key, %{})
      rsvps = Sandbox.Store.get_raw(build_id, "epoch:rsvps:#{date}", %{})
      rows = (is_map(rsvps) && List.wrap(rsvps["rows"])) || []
      came = Enum.filter(rows, &(is_map(&1) and &1["status"] in ["going", "maybe"]))

      # F79: the round's sessions and who answered each. A person at two runs
      # is ONE person who came; their event answer, when there is one, wins.
      held = Sandbox.Store.get_raw(build_id, "epoch:sessions:#{date}", %{})
      sessions = (is_map(held) && List.wrap(held["sessions"])) || []
      session_rows = ((is_map(held) && List.wrap(held["rows"])) || []) |> Enum.filter(&is_map/1)
      in_event = MapSet.new(rows, &to_string(&1["member_key"]))

      came =
        came ++
          (session_rows
           |> Enum.filter(&(&1["status"] in ["going", "maybe"] and not MapSet.member?(in_event, to_string(&1["member_key"]))))
           |> Enum.uniq_by(&to_string(&1["member_key"]))
           |> Enum.map(&Map.put(&1, "plus_ones", 0)))

      session_answered =
        session_rows |> Enum.map(&to_string(&1["member_key"])) |> Enum.reject(&MapSet.member?(in_event, &1)) |> Enum.uniq() |> length()

      checked_in = Autogenesis.CheckIns.round_snapshot(build_id, date) || []

      # CHECK-IN ONLY ADDS (UX-AUDIT-6): the going answers, plus whoever the
      # door saw beyond them – the one rule `Attendance` counts a live event by.
      seats = Autogenesis.Attendance.going_seats(came)

      headcount =
        (seats |> Map.values() |> Enum.sum()) + Autogenesis.Attendance.arrivals_beyond_rows(checked_in, seats)

      # Arrivals who had not answered going or maybe join the round's list.
      answered = MapSet.new(came, &to_string(&1["member_key"]))

      came =
        came ++
          (checked_in
           |> Enum.reject(&(is_nil(&1["member_key"]) or MapSet.member?(answered, to_string(&1["member_key"]))))
           |> Enum.uniq_by(&to_string(&1["member_key"]))
           |> Enum.map(&%{"member_key" => &1["member_key"], "status" => "here", "plus_ones" => max((&1["party"] || 1) - 1, 0)}))

      base = %{
        # The round it WAS, not its position in whatever this read returned.
        "round" => (is_integer(entry["round"]) && entry["round"]) || total - i,
        "date" => date,
        "headcount" => headcount,
        "responded" => length(rows) + session_answered,
        # Each session the round held: its words, its day, how many were in
        # (names only for a viewer who may see them, below).
        "sessions" =>
          Enum.map(sessions, fn ses ->
            going = Enum.filter(session_rows, &(&1["item"] == ses["id"] and &1["status"] == "going"))
            base = %{"title" => ses["title"], "date" => ses["date"], "going" => length(going)}
            if full?, do: Map.put(base, "names", Enum.map(going, &Map.get(names, to_string(&1["member_key"]), "Guest"))), else: base
          end),
        "collections" =>
          (is_map(row) && is_map(row["collections"]) && Map.new(row["collections"], fn {n, v} -> {n, length(List.wrap(v))} end)) || %{}
      }

      if full? do
        Map.merge(base, %{
          "came" =>
            Enum.map(came, fn r ->
              %{
                "key" => r["member_key"],
                "name" => Map.get(names, to_string(r["member_key"]), "Guest"),
                "status" => r["status"],
                "plus_ones" => r["plus_ones"] || 0,
                # UX-AUDIT-7 H3: the platform answered for them on a standing
                # "every week". Rounds archived before this was recorded carry
                # no `set_by` and read as an ordinary answer, which is the
                # right default – we genuinely do not know.
                "carried" => r["set_by"] == "standing"
              }
            end),
          "state" => (is_map(row) && is_map(row["state"]) && row["state"]) || %{},
          # WHAT THE ROUND HELD, in its own words (walk, Journey 33): "entrants:
          # 4 entries · results: 3 entries" was all a bar's manager could read
          # of last month's cup – not who played, not who won. The rows of each
          # per-round collection, storage fields left out, for the sheet to
          # name; hosts only, like the state above.
          "records" => round_records(row, fill_words)
        })
      else
        base
      end
    end)
  rescue
    _ -> []
  end

  @record_cap 12

  defp round_records(%{"collections" => colls}, fill_words) when is_map(colls) do
    Map.new(colls, fn {name, rows} ->
      words =
        case Map.get(fill_words, name) do
          {who, item} -> &fill_line(&1, who, item)
          nil -> &record_words/1
        end

      {name, rows |> List.wrap() |> Enum.take(@record_cap) |> Enum.map(words)}
    end)
  end

  defp round_records(_, _), do: %{}

  # WHO TOOK WHAT, AS ONE LINE (MANUAL-LIFECYCLE-AUDIT, seventeenth walk,
  # Journey 75). A kit club's past week read "Red torches – Red torches":
  # the sheet names a record by its first two words, and a restock pledge
  # carried its item twice (its own `item_name`, and the item's words the
  # round kept under the pointer's `item`) ahead of who made it. A fill of a
  # claims list carries the line itself – "Tess Vale – Red torches" – as
  # `_line`, beside its words.
  defp claim_fill_words(build_id) do
    with %{} = build <- Sandbox.get_build(build_id),
         {:ok, %{} = tree} <- Jason.decode(build.raw_code || "") do
      for %{via: %{source: fills, who: who}, item: item} <- Autogenesis.Claims.declared_specs(tree),
          is_binary(fills) and is_binary(who),
          into: %{},
          do: {fills, {who, item}}
    else
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp fill_line(%{} = f, who, item) do
    what =
      [Map.get(f, item), f["item_name"], f["item"]]
      |> Enum.find(&(is_binary(&1) and String.trim(&1) != ""))

    [Map.get(f, who), what]
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.map(&String.trim/1)
    |> Enum.uniq()
    |> Enum.join(" – ")
    |> case do
      "" -> record_words(f)
      line -> f |> record_words() |> Map.put("_line", line)
    end
  end

  defp fill_line(other, _who, _item), do: other

  defp record_words(%{} = r), do: Map.reject(r, fn {k, _} -> storage_field?(to_string(k)) end)
  defp record_words(other), do: other

  defp storage_field?(k),
    do: k in ~w(id user_id created_by member member_key token) or String.ends_with?(k, "_id") or String.ends_with?(k, "_at")

  @doc """
  ONE PAST ROUND, AS ITS MEMORIES PAGE READS IT (COMPONENT-CONTRACT-PLAN §4).

  A series is one tile in the memories gallery; opening a round draws the
  event's Memories page filled from what that round's reset kept: its
  per-round state and the rows of its per-round collections, plus the
  window its photographs fall in (`windows/2`) so the drop can show that
  round's pictures only.

  `full?` is the Past rounds sheet's own gate (hosts, and whoever may see the
  guest list): without it the state and the rows stay home – they can carry
  names – and the page draws with the live event's, which is what that viewer
  already sees. Nil for a date the event never archived.
  """
  def round_view(build_id, date, full? \\ true, surface \\ "internal")

  def round_view(build_id, date, full?, surface) when is_integer(build_id) and is_binary(date) do
    with %{} = entry <- Enum.find(list_snapshots(build_id, surface), &(&1["date"] == date and not off_entry?(&1))) do
      row = Sandbox.Store.get_raw(build_id, entry["key"], %{})
      window = Enum.find(windows(build_id, surface), &(&1["date"] == date)) || %{}

      %{
        "round" => (is_integer(entry["round"]) && entry["round"]) || window["round"],
        "date" => date,
        "from" => iso(window["from"]),
        "to" => iso(window["to"]),
        "state" => if(full? and is_map(row) and is_map(row["state"]), do: row["state"], else: %{}),
        "collections" => if(full? and is_map(row) and is_map(row["collections"]), do: row["collections"], else: %{})
      }
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def round_view(_, _, _, _), do: nil

  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp iso(_), do: nil

  @doc """
  THE REGULARS, ACROSS THE ROUNDS IN HAND (UX-AUDIT-7 H3).

  "Attendance is only legible one round at a time": the Past rounds sheet draws
  each round's list, so seeing a pattern meant comparing four sheets by eye.
  This is the read across them – one line per standing "every week", oldest
  round first:

      %{"key", "name", "dormant", "marks" => ["came" | "carried" | "missed"]}

  `came` is an answer they gave or an arrival the door saw, `carried` is the
  platform writing their Going for them, `missed` is neither. "Priya ·
  ●○○○" answers in a glance what four sheets answer in five minutes.

  PURE OVER THE ROUNDS ALREADY READ, plus one Store read for who the regulars
  are. It takes `history/5`'s own output rather than reading the snapshots
  again, so putting this on the sheet costs a single query however many rounds
  the sheet is showing.
  """
  def regulars_across(build_id, rounds, names \\ %{})

  def regulars_across(build_id, rounds, names) when is_integer(build_id) and is_list(rounds) do
    case Autogenesis.StandingRsvps.ordered(build_id) do
      [] ->
        []

      standing ->
        # `history/5` hands them back newest first; a pattern reads oldest first.
        # A round that did not happen is nobody's miss.
        ordered = rounds |> Enum.reject(&off_entry?/1) |> Enum.reverse()

        Enum.map(standing, fn key ->
          %{
            "key" => key,
            "name" => Map.get(names, to_string(key), "Guest"),
            "marks" => Enum.map(ordered, &mark_for(&1, key))
          }
        end)
    end
  rescue
    _ -> []
  end

  def regulars_across(_, _, _), do: []

  defp mark_for(%{"came" => came}, key) when is_list(came) do
    case Enum.find(came, &(to_string(&1["key"]) == to_string(key))) do
      nil -> "missed"
      %{"carried" => true} -> "carried"
      _ -> "came"
    end
  end

  # A round a member is looking at (`full?` false) carries no names and no
  # list, and neither does one from before the record kept them. Nothing to
  # read is not a miss.
  defp mark_for(_round, _key), do: "unknown"

  # ---- internals -----------------------------------------------------------

  # The declared on_rollover action, through the same serialized writer and
  # owner/automation context the ScheduleRunner uses (a rollover is a
  # platform moment, not a viewer's tap). Runs BEFORE the archive/reset so
  # it can read the round it is closing. Returns the action id that ran,
  # or nil.
  # `date` is the ROUND being closed, as `$action_payload.date` – by the time
  # the round ends, $context.event.date already names the next one, so a page
  # logging "this week's route" had no way to say which week it was (doctrine
  # test, Sep 30 2026).
  defp run_on_rollover(build, tree, surface, date) do
    with action_id when is_binary(action_id) <- Map.get(declared(tree) || %{}, "on_rollover"),
         action when is_map(action) <- get_in(tree, ["actions", action_id]) do
      action = Map.put(action, "payload", %{"date" => date})

      context = %{
        "caller_id" => build.owner_id,
        "build_id" => build.id,
        "ast" => tree,
        "surface" => surface,
        "source" => "rollover",
        "is_owner" => true,
        "automation" => true,
        "suppress_triggers" => true
      }

      result =
        StateServer.update_on(build.id, surface, fn stored ->
          base = if map_size(stored) > 0, do: stored, else: stringify(Map.get(tree, "state", %{}))
          {ns, _effects} = ActionExecutor.execute(action, base, context)
          {ns, _locals} = ActionExecutor.split_local_writes(ns)
          {ns, ns}
        end)

      case result do
        {:ok, new_state} ->
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "build_#{build.id}",
            {:app_state_changed, surface, new_state}
          )

          Autogenesis.AutomationLog.record("epoch_advance", %{
            build_id: build.id,
            user_id: build.owner_id,
            detail: %{"surface" => surface, "action_id" => action_id}
          })

          action_id

        {:error, reason} ->
          Logger.warning("Epochs.on_rollover #{action_id} failed for build #{build.id}: #{inspect(reason)}")
          nil
      end
    else
      _ -> nil
    end
  rescue
    e ->
      Logger.warning("Epochs.on_rollover crashed for build #{build.id}: #{Exception.message(e)}")
      nil
  end

  # UX-AUDIT-3 M6: everyone who was waiting for a spot last round hears the
  # new round is open, in the host's words ("round.waitlist"), the way every
  # notification reaches people: push with the app, email without.
  #
  # UX-AUDIT-4 M1: and first that no spot opened for the round that just
  # ended ("arc.waitlist_closed") – one message, not two, composed by the
  # countdown (`LifecycleSweeper.round_waitlist_line/1`), whose line it is.
  # Is there a seat in the round that just opened, once the regulars have
  # taken theirs? No capacity means there always is.
  defp round_has_room?(build_id) do
    case Sandbox.get_build!(build_id) do
      %{capacity: cap} when is_integer(cap) and cap > 0 ->
        Autogenesis.Rsvps.counts(build_id).headcount < cap

      _ ->
        true
    end
  rescue
    _ -> true
  end

  defp tell_waitlist_new_round(build, rows, room?) when is_list(rows) do
    with true <- rows != [],
         {line, closed?} <- Autogenesis.Workers.LifecycleSweeper.round_waitlist_line(build, room?) do
      keys =
        rows
        |> Enum.map(&to_string(&1["customer_token"] || &1["created_by"] || ""))
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()

      Enum.each(keys, fn key ->
        case Integer.parse(key) do
          {uid, ""} -> Autogenesis.HostNotify.user(uid, build, line, %{"kind" => "round_open", "open" => "event"})
          _ -> Autogenesis.GuestConfirm.send(build, key, "round", text: line)
        end
      end)

      if closed? and keys != [], do: Autogenesis.Workers.LifecycleSweeper.waitlist_closed_sent(build, length(keys), "round")
    end

    :ok
  rescue
    e ->
      Logger.warning("Epochs: waitlist notice failed for build #{build.id}: #{Exception.message(e)}")
      :ok
  end

  defp tell_waitlist_new_round(_build, _rows, _room?), do: :ok

  # The round's answers, kept with the snapshot so "who came last time" is
  # not lost when the platform resets the headcount.
  defp persist_rsvp_snapshot(build_id, date) do
    rows =
      build_id
      |> Autogenesis.Rsvps.list()
      # `approval` rides along (nil on an event that doesn't gate): "who came
      # last round" is read back from here, and a guest the host declined was
      # never in the room, whatever they answered.
      #
      # UX-AUDIT-7 H3: and so does `set_by`, which is how the record can tell a
      # Going somebody gave from one the platform wrote for them on a standing
      # "every week". Without it every round reads the same and the pattern a
      # series host needs to see – four Thursdays of carried yeses – is not in
      # the record at all.
      |> Enum.map(
        &%{
          "member_key" => &1.member_key,
          "status" => &1.status,
          "plus_ones" => &1.plus_ones || 0,
          "approval" => &1.approval,
          "set_by" => &1.set_by
        }
      )

    if rows != [] do
      Sandbox.Store.put_quiet(build_id, "epoch:rsvps:#{date}", %{"rows" => rows})
    end

    persist_sessions_snapshot(build_id, date)
    :ok
  rescue
    _ -> :ok
  end

  # F79 (Journey 63): a page with SESSIONS (an Rsvp "for" each run, paired
  # with the `agenda` pointer) takes its answers per session, and the event's
  # own answer list stays empty – so a week three runs and two runners had
  # read "Nobody answered that week". The round keeps the sessions it held
  # (the schedule's rows dated after the round before and on or before this
  # one) and who answered each, beside its event answers.
  defp persist_sessions_snapshot(build_id, date) do
    sessions = round_sessions(build_id, date)

    if sessions != [] do
      ids = Enum.map(sessions, & &1["id"])

      rows =
        from(r in Autogenesis.Sandbox.Rsvp, where: r.build_id == ^build_id and r.item_key in ^ids)
        |> Autogenesis.Repo.all()
        |> Enum.map(&%{"member_key" => &1.member_key, "status" => &1.status, "plus_ones" => &1.plus_ones || 0, "item" => &1.item_key})

      Sandbox.Store.put_quiet(build_id, "epoch:sessions:#{date}", %{"sessions" => sessions, "rows" => rows})
    end

    :ok
  rescue
    _ -> :ok
  end

  defp round_sessions(build_id, date) do
    build = Sandbox.get_build!(build_id)

    with {:ok, ast} <- decode_ast(build.raw_code),
         %{} = spec <- Autogenesis.Agenda.spec(ast),
         %Date{} = day <- Autogenesis.Occurrence.date_of(date) do
      before =
        list_snapshots(build_id)
        |> Enum.map(&Autogenesis.Occurrence.date_of(&1["date"]))
        |> Enum.filter(&match?(%Date{}, &1))
        |> Enum.filter(&(Date.compare(&1, day) == :lt))
        |> Enum.max(Date, fn -> nil end)

      state = Sandbox.Store.get_raw(build_id, "app_state", nil) || Map.get(ast, "state") || %{}
      state = ActionExecutor.recompute_derived(state, ast)
      rows = List.wrap(Map.get(state, base_of(ast, spec.source)) || Map.get(state, spec.source))
      offset = Autogenesis.Agenda.owner_offset(build_id)

      Enum.flat_map(rows, fn row ->
        with true <- is_map(row) and not is_nil(row["id"]),
             {at, _} <- Autogenesis.Agenda.parse_when(Map.get(row, spec.at), offset) do
          held = if match?(%Date{}, at), do: at, else: NaiveDateTime.to_date(at)

          if Date.compare(held, day) != :gt and (is_nil(before) or Date.compare(held, before) == :gt),
            do: [%{"id" => to_string(row["id"]), "title" => to_string(Map.get(row, spec.title) || ""), "date" => Date.to_iso8601(held)}],
            else: []
        else
          _ -> []
        end
      end)
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  @doc "The state key a derived key is computed from (`runs_sorted` → `runs`); the key itself otherwise."
  def source_of(tree, key) when is_map(tree) and is_binary(key), do: base_of(tree, key)
  def source_of(_tree, key), do: key

  # The state key a derived key is computed from, followed to the end of the
  # chain (`runs_sorted` → `runs_upcoming` → `runs`); the key itself when it
  # is not derived.
  defp base_of(tree, key, depth \\ 0)

  defp base_of(tree, key, depth) when depth < 6 do
    case get_in(tree, ["derived_keys", key, "source"]) do
      src when is_binary(src) and src != "" -> base_of(tree, src, depth + 1)
      _ -> key
    end
  end

  defp base_of(_tree, key, _depth), do: key

  defp decode_ast(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> {:ok, ast}
      _ -> {:error, :bad_ast}
    end
  end

  defp decode_ast(_), do: {:error, :bad_ast}

  # The epochs block reads from the resolved surface tree, falling back to the
  # base — a forked external surface without its own block inherits internal's
  # declaration, which matches how linked surfaces share a state row.
  defp resolve_tree(ast, surface) do
    tree = Audiences.resolve(ast, surface)
    if is_map(tree) and map_size(tree) > 0, do: tree, else: Audiences.base(ast)
  end

  defp declared_or_error(tree, opts) do
    empty = %{"state" => [], "collections" => [], "on_rollover" => nil, "label" => nil}

    case {declared(tree), Keyword.get(opts, :undeclared)} do
      {nil, :platform} ->
        platform_rounds(empty, tree)

      {nil, _} ->
        case platform_rounds(empty, tree) do
          %{"state" => [], "collections" => []} -> {:error, :no_epochs}
          block -> block
        end

      {block, _} ->
        platform_rounds(block, tree)
    end
  end

  @doc """
  WHAT A ROUND RESETS IS THE PLATFORM'S CALL WHERE THE PLATFORM CAN READ IT
  (owner, Oct 2 2026; walk Journeys 12 and 16). Making a volunteer series
  repeat asked the model to declare "the plan for the night" as per-round, so
  it declared the jobs list itself, and Start next month put the template's
  jobs back over the coordinator's own. Two rules, applied to whatever the
  page declared:

    * WHAT GUESTS ADD resets: the fills list of every quota claim (`via.source`
      – the sign-ups against a job, the dishes against a course), declared or
      not;
    * THE HOST'S PLAN never does (`host_plan/1`): a schedule's rows, a
      claim's own list of things to take. The host's single lines may still
      be per-round – this practice's focus, this meeting's prompt (the
      doctrine's "per-round content") – which the host rewrites each time.
  """
  def platform_rounds(%{} = block, tree) do
    host = host_plan(tree)
    fills = guest_fills(tree)
    seeded = Map.keys(Map.get(tree, "state") || %{})

    {fill_state, fill_colls} = Enum.split_with(fills, &(&1 in seeded and not collection?(tree, &1)))

    block
    |> Map.update("state", fill_state, &Enum.uniq(&1 ++ fill_state))
    |> Map.update("collections", fill_colls, &Enum.uniq(&1 ++ fill_colls))
    |> Map.update!("state", &Enum.reject(&1, fn k -> k in host end))
    |> Map.update!("collections", &Enum.reject(&1, fn k -> k in host end))
  end

  @doc """
  The state keys and collections that hold what the HOST wrote on the page:
  every key an inline editor binds (the host's own words), every schedule's
  rows (`HostEditors` "Agenda" sources and the `agenda` pointer), and every
  claim pointer's own list (the jobs, the courses – not who took them).
  """
  def host_written(tree) when is_map(tree) do
    words = Autogenesis.WordsEdit.host_words(tree, %{}) |> Enum.map(&elem(&1, 0))
    # An appointment board's slots are the host's too – the times they set
    # out, not who booked them (MANUAL-LIFECYCLE-AUDIT F35: the salon's copy
    # came back with "No openings yet"). Here and not in `host_plan/1`, which
    # also says what a ROUND keeps; a series' bookings are the round's.
    boards = tree |> Autogenesis.Claims.board_specs() |> Enum.map(& &1.source)
    Enum.uniq(inline_words(tree, words) ++ host_plan(tree) ++ boards ++ host_typed(tree) ++ host_lists(tree) ++ plan_lists(tree))
  rescue
    _ -> []
  end

  def host_written(_), do: []

  # WHAT THE HOST TYPED THROUGH THE PAGE'S OWN FORM (F61, Journey 59). A
  # reading circle's current book is set in a host-only sheet – title,
  # author, pages – and saved whole by an `update_state` from those drafts.
  # It is neither an inline editor nor a schedule, so Run it again left it
  # behind and the copy opened on the template's demo book. The rule, for
  # every page: a seeded state key that a host- or owner-only action writes
  # FROM `$local` drafts is the host's own content. Never a flag a host
  # flips (a ballot's `revealed` is written from no draft), never a list
  # guests write into (a collection), never a key the page resets each
  # round (that starts fresh in a copy as it does in a round).
  defp host_typed(tree) do
    seeded = Map.keys(Map.get(tree, "state") || %{})
    colls = Map.merge(Map.get(tree, "collections") || %{}, Map.get(tree, "schemas") || %{})

    per_round =
      case Map.get(tree, "epochs") do
        %{"state" => l} when is_list(l) -> l
        l when is_list(l) -> l
        _ -> []
      end

    # …and what a host-only action DECLARES as the plan (`"plan": true`): a
    # setting the host sets from a control – a club's weekly target, a
    # budget, a minimum – arrives as the control's value, not from a draft,
    # and looks exactly like a result the host enters (a score, a winner),
    # which a copy must never keep. F67 (Journey 63): Alder Run's 50-mile
    # target came back as the template's 60.
    (Map.get(tree, "actions") || %{})
    |> Enum.filter(fn {_id, a} -> is_map(a) and (a["host_only"] == true or a["owner_only"] == true) end)
    |> Enum.flat_map(fn {_id, a} -> typed_targets(a) ++ if(a["plan"] == true, do: plan_targets(a), else: []) end)
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded and not Map.has_key?(colls, &1) and &1 not in per_round))
  rescue
    _ -> []
  end

  defp typed_targets(%{} = step) do
    own =
      case step do
        %{"type" => "update_state", "target" => target} when is_binary(target) ->
          with key when is_binary(key) <- state_key(target),
               true <- String.contains?(inspect(step["value_source"] || step["value"]), "$local.") do
            [key]
          else
            _ -> []
          end

        _ ->
          []
      end

    nested =
      for k <- ~w(steps on_true on_false), l = step[k], is_list(l), s <- l, t <- typed_targets(s), do: t

    own ++ nested
  end

  defp typed_targets(_), do: []

  defp plan_targets(%{} = step) do
    own =
      case step do
        %{"type" => "update_state", "target" => t} when is_binary(t) ->
          case state_key(t) do
            key when is_binary(key) -> [key]
            _ -> []
          end

        _ ->
          []
      end

    own ++ for(k <- ~w(steps on_true on_false), l = step[k], is_list(l), s <- l, t <- plan_targets(s), do: t)
  end

  defp plan_targets(_), do: []

  # A LIST THE PAGE DECLARES AS ITS PLAN (F67, Journey 71). A choir's
  # songbook is written by the page – add a song, rename it, take it off –
  # so `host_lists/1` rightly leaves it to the event's life, and the copy
  # came back with the band template's songs. The actions that write a
  # list's CONTENT carry `"plan": true`; a seeded `$state` list one of them
  # writes is the host's plan and carries. What only other actions write –
  # a song's progress ("Gig ready") – starts again in the copy
  # (`plan_list_progress/1`). Collections and per-round keys stay out.
  @list_writes ~w(array_add array_push array_update array_set_field array_remove array_upsert)

  defp plan_lists(tree) do
    state = Map.get(tree, "state") || %{}
    colls = Map.merge(Map.get(tree, "collections") || %{}, Map.get(tree, "schemas") || %{})
    per_round = per_round_keys(tree)

    (Map.get(tree, "actions") || %{})
    |> Enum.filter(fn {_id, a} -> is_map(a) and a["plan"] == true end)
    |> Enum.flat_map(fn {_id, a} -> list_steps(a) end)
    |> Enum.map(&state_key(to_string(&1["target"] || "")))
    |> Enum.uniq()
    |> Enum.filter(fn key ->
      is_binary(key) and is_list(Map.get(state, key)) and not Map.has_key?(colls, key) and key not in per_round
    end)
  rescue
    _ -> []
  end

  @doc """
  For each list the page declares as its plan (`plan_lists/1`), the fields
  only non-plan actions write – `%{key => %{field => default}}`, the default
  being what the plan's own add writes there (a new song is "Learning"), or
  nil to leave the field out. Run it again resets them in the copy.
  """
  def plan_list_progress(tree) when is_map(tree) do
    actions = Map.get(tree, "actions") || %{}

    Map.new(plan_lists(tree), fn key ->
      steps = fn plan? ->
        actions
        |> Enum.filter(fn {_id, a} -> is_map(a) and (a["plan"] == true) == plan? end)
        |> Enum.flat_map(fn {_id, a} -> list_steps(a) end)
        |> Enum.filter(&(state_key(to_string(&1["target"] || "")) == key))
      end

      # The content: what the plan's own actions write from what somebody
      # typed. A field the add only fills with a fixed default is not content.
      plan_fields = steps.(true) |> Enum.flat_map(&content_fields/1) |> MapSet.new()

      defaults =
        steps.(true)
        |> Enum.filter(&(&1["type"] in ~w(array_add array_push)))
        |> Enum.flat_map(fn s -> Map.to_list(if(is_map(s["value_source"]), do: s["value_source"], else: %{})) end)
        |> Enum.reject(fn {_f, v} -> is_binary(v) and String.starts_with?(v, "$") end)
        |> Map.new()

      progress =
        steps.(false)
        |> Enum.flat_map(&written_fields/1)
        |> Enum.reject(&MapSet.member?(plan_fields, &1))
        |> Map.new(&{&1, Map.get(defaults, &1)})

      {key, progress}
    end)
    |> Map.reject(fn {_k, v} -> v == %{} end)
  rescue
    _ -> %{}
  end

  def plan_list_progress(_), do: %{}

  defp list_steps(%{"type" => t} = step) when t in @list_writes, do: [step]

  defp list_steps(%{} = step) do
    for k <- ~w(steps on_true on_false), l = step[k], is_list(l), s <- l, x <- list_steps(s), do: x
  end

  defp list_steps(_), do: []

  # The row fields a list step writes, by name. A field named by the payload
  # (`array_set_field` with "$action_payload.field") is every field: unknown.
  defp written_fields(%{"update_payload" => %{} = p}), do: Map.keys(p)
  defp written_fields(%{"type" => "array_set_field", "field" => f}) when is_binary(f), do: if(String.starts_with?(f, "$"), do: [], else: [f])
  defp written_fields(%{"value_source" => %{} = v}), do: Map.keys(v)
  defp written_fields(_), do: []

  defp content_fields(%{"value_source" => %{} = v}),
    do: for({f, x} <- v, is_binary(x) and String.starts_with?(x, "$"), do: f)

  defp content_fields(step), do: written_fields(step)

  defp per_round_keys(tree) do
    case Map.get(tree, "epochs") do
      %{"state" => l} when is_list(l) -> l
      l when is_list(l) -> l
      _ -> []
    end
  end

  # THE LISTS ONLY THE HOST KEEPS (F67, Journey 60). A workshop's "what to
  # bring" is a List over a seeded `$state` array that the host edits in
  # Make it yours, row by row – and nothing on the page ever writes it. The
  # copy came back with the pottery template's kit over a cooking class. The
  # rule, for every page: a seeded list of rows that a List draws (and the
  # host may edit), that no page action writes, is the host's content. A
  # list an action writes – a pool's scored rounds, a log – is the event's
  # life, not its plan; collections and per-round keys stay out as above.
  defp host_lists(tree) do
    state = Map.get(tree, "state") || %{}
    colls = Map.merge(Map.get(tree, "collections") || %{}, Map.get(tree, "schemas") || %{})

    per_round =
      case Map.get(tree, "epochs") do
        %{"state" => l} when is_list(l) -> l
        l when is_list(l) -> l
        _ -> []
      end

    drawn =
      Autogenesis.AstWalker.reduce_nodes(tree, [], fn
        %{"type" => "List", "data_source" => ds} = node, acc when is_binary(ds) ->
          case node["editable"] != false and state_key(ds) do
            key when is_binary(key) -> [key | acc]
            _ -> acc
          end

        _node, acc ->
          acc
      end)

    written = written_keys(Map.get(tree, "actions") || %{}, MapSet.new())

    drawn
    |> Enum.uniq()
    |> Enum.filter(fn key ->
      rows = Map.get(state, key)

      is_list(rows) and rows != [] and Enum.all?(rows, &is_map/1) and not Map.has_key?(colls, key) and
        key not in per_round and not MapSet.member?(written, key)
    end)
  rescue
    _ -> []
  end

  # Every state key any action step names as its `target`, at any depth.
  defp written_keys(%{} = m, acc) do
    acc =
      case Map.get(m, "target") do
        t when is_binary(t) ->
          case state_key(t) do
            key when is_binary(key) -> MapSet.put(acc, key)
            _ -> acc
          end

        _ ->
          acc
      end

    m |> Map.values() |> Enum.reduce(acc, &written_keys/2)
  end

  defp written_keys(l, acc) when is_list(l), do: Enum.reduce(l, acc, &written_keys/2)
  defp written_keys(_, acc), do: acc

  defp state_key("$local." <> _), do: nil
  defp state_key("$state." <> path), do: path |> String.split(".") |> hd()
  defp state_key("$" <> _), do: nil
  defp state_key(path), do: path |> String.split(".") |> hd()

  @doc """
  THE HOST'S PLAN – the lists a round never resets: every schedule's rows
  (`HostEditors` "Agenda" sources and the `agenda` pointer) and every claim
  pointer's own list (the jobs, the courses – not who took them). The walk's
  Journey 16 lost the coordinator's jobs to a round declared over them.
  """
  def host_plan(tree) when is_map(tree) do
    schedules =
      Autogenesis.AstWalker.reduce_nodes(tree, [], fn
        %{"type" => "Agenda"} = node, acc ->
          case Autogenesis.HostEditors.source_key(tree, node) do
            {:ok, key} -> [key | acc]
            _ -> acc
          end

        _node, acc ->
          acc
      end)

    # The schedule's own list AND the list behind it. F78 (Journey 63): a
    # run club's schedule reads `runs_sorted`, a sorted view of `runs`, so
    # `runs` itself was never the host's plan – the page declared it reset
    # weekly, and Start next week took every run still to come with it.
    agenda =
      case Autogenesis.Agenda.spec(tree) do
        %{source: s} -> Enum.uniq([s, base_of(tree, s)])
        _ -> []
      end

    # The list behind a claim pointer too (F67, Journey 77): a repair club's
    # kit is read through `gear_flagged`, a row_compute over the `gear`
    # collection, and the copy came back with no kit at all.
    claim_lists =
      tree
      |> Autogenesis.Claims.declared_specs()
      |> Enum.flat_map(&Enum.uniq([&1.source, base_of(tree, &1.source)]))

    # What a shop sells (`Autogenesis.Stock`): the host's treats and prices.
    # "Run it again" on a bake sale came back with no table at all (WALK-LOG
    # Journey 40, Found broken 8).
    stock = tree |> Autogenesis.Stock.specs() |> Enum.map(& &1.source)

    # And what a pop-up cooks: the menu its checkout prices from (walk Oct 10
    # 2026, F23 – the copy of Ember Kitchen had no dishes).
    menus = Autogenesis.Stock.price_lists(tree)

    Enum.uniq(schedules ++ agenda ++ claim_lists ++ stock ++ menus)
  rescue
    _ -> []
  end

  def host_plan(_), do: []

  # Text a host retypes in place. F67 (Journey 65): a Text whose whole content
  # is one `$state` key ("$state.club_tagline") is tap-to-edit in Make it
  # yours, the same as an EditInline, but only the EditInline counted – the
  # club's new tagline came back as the template's in the copy. A key holding
  # text that no page action writes is the host's words.
  @bound_text_types ~w(Text Heading Overline Markdown)

  defp inline_words(tree, words) do
    written = written_keys(Map.get(tree, "actions") || %{}, MapSet.new())

    Autogenesis.AstWalker.reduce_nodes(tree, words, fn
      %{"type" => "EditInline"} = node, acc ->
        case node["value"] || node["bind"] do
          "$state." <> key -> [key |> String.split(".") |> hd() | acc]
          _ -> acc
        end

      %{"type" => type, "content" => "$state." <> key}, acc when type in @bound_text_types ->
        if Regex.match?(~r/^[A-Za-z0-9_]+$/, key) and is_binary(get_in(tree, ["state", key])) and
             not MapSet.member?(written, key),
           do: [key | acc],
           else: acc

      # A page header's words, slot by slot (F67, Journey 77): Mend's
      # overline read "THE SKI WEEKEND" again in its copy – the header's
      # `overline` is bound to `trip_name`, which the host had retyped.
      %{"type" => "PageHeader"} = node, acc ->
        for slot <- ~w(overline title subtitle),
            "$state." <> key <- [node[slot]],
            Regex.match?(~r/^[A-Za-z0-9_]+$/, key),
            is_binary(get_in(tree, ["state", key])),
            not MapSet.member?(written, key),
            reduce: acc,
            do: (a -> [key | a])

      _node, acc ->
        acc
    end)
  end

  @doc """
  The repair half of the rule above: an `epochs` block (base or a surface's)
  loses every entry that names something the host wrote, and a block left
  declaring nothing goes. Mechanical, so a generation never pays a fix pass
  for it; `EpochValidator` still refuses it in a template.
  """
  def strip_host_written(%{} = ast) do
    ast = strip_tree(ast)

    case Map.get(ast, "audiences") do
      %{} = forks -> Map.put(ast, "audiences", Map.new(forks, fn {k, t} -> {k, if(is_map(t), do: strip_tree(t), else: t)} end))
      _ -> ast
    end
  end

  def strip_host_written(ast), do: ast

  defp strip_tree(tree) do
    case Map.get(tree, "epochs") do
      nil ->
        tree

      raw ->
        host = host_plan(tree)
        block = if is_list(raw), do: %{"state" => raw}, else: raw

        if is_map(block) do
          keep = fn _key -> fn list -> if is_list(list), do: Enum.reject(list, &(&1 in host)), else: list end end
          cleaned = block |> Map.update("state", [], keep.("state")) |> Map.update("collections", [], keep.("collections"))

          # A block that names only the round's own word ("week") keeps it.
          if cleaned["state"] == [] and cleaned["collections"] == [] and is_nil(cleaned["on_rollover"]) and
               not (is_binary(cleaned["label"]) and cleaned["label"] != ""),
            do: Map.delete(tree, "epochs"),
            else: Map.put(tree, "epochs", cleaned)
        else
          tree
        end
    end
  end

  # The fills lists of the page's quota claims: who signed up for what.
  defp guest_fills(tree) do
    tree
    |> Autogenesis.Claims.declared_specs()
    |> Enum.flat_map(fn
      %{via: %{source: s}} when is_binary(s) and s != "" -> [s]
      _ -> []
    end)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  defp collection?(tree, name) do
    Map.has_key?(Map.get(tree, "collections") || %{}, name) or
      Map.has_key?(Map.get(tree, "schemas") || %{}, name)
  end

  defp persist_snapshot(build_id, surface, date, state_snapshot, coll_snapshot) do
    key = "epoch:#{surface}:#{date}"

    Sandbox.Store.put_quiet(build_id, key, %{
      "surface" => surface,
      "date" => date,
      "state" => state_snapshot,
      "collections" => coll_snapshot
    })

    index =
      case Sandbox.Store.get_raw(build_id, "epochs_index", %{}) do
        %{"entries" => entries} when is_list(entries) -> entries
        _ -> []
      end

    # Same-day re-roll replaces its entry (the Store row already upserted) and
    # KEEPS its round number, because a host who rolled twice in one day has
    # not run two rounds.
    {replaced, entries} = Enum.split_with(index, &(is_map(&1) and &1["key"] == key))

    round =
      case replaced do
        [%{"round" => n} | _] when is_integer(n) -> n
        _ -> next_round(entries, surface)
      end

    # `at` is the EXACT moment the round closed, beside the day it closed on.
    # MEMORIES-PLAN §4/§5: a round memory has to say which photos belong to it,
    # and the only honest boundary is when the rollover actually ran — a host
    # who rolls at 8pm has a whole day of that round's pictures behind them.
    # `date` stays exactly what it was (it is half a Store key); an older entry
    # with no `at` falls back to the start of its day, which is the reading
    # those events already had.
    entries =
      entries ++
        [
          %{
            "key" => key,
            "surface" => surface,
            "date" => date,
            "round" => round,
            "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
          }
        ]

    # NOTHING IS PRUNED. This row is the only record that the round happened,
    # and a keepsake that deletes itself after two years is not one. The read
    # is what got bounded (history/5 pages).
    #
    # The growth is one entry of roughly 70 bytes per round in a single Store
    # row: a weekly for five years is ~18 KB, read by the history sheet and by
    # round_number. If that ever stops being true the index becomes a table,
    # which is the memories surface's problem rather than this function's.
    Sandbox.Store.put_quiet(build_id, "epochs_index", %{"entries" => entries})
  end

  @doc """
  The host's typed numbers on the page, as the round closes: `["Volunteers
  42", "Bags 18"]`, one per Numbers row item or Big number whose value is the
  page's own words (`$state.<key>`) – never a counted one, which the round's
  own records already hold. An untouched "0" is not a tally.
  """
  def round_numbers(tree, state) when is_map(state) do
    tree
    |> numbers_in()
    |> Enum.flat_map(fn {label, value} ->
      shown_label = read_words(label, state)
      shown_value = read_words(value, state)

      if shown_label != "" and shown_value not in ["", "0"],
        do: ["#{shown_label} #{shown_value}"],
        else: []
    end)
    |> Enum.uniq()
    |> Enum.take(12)
  end

  def round_numbers(_, _), do: []

  defp numbers_in(%{"type" => "StatRow", "items" => items}) when is_list(items),
    do: for(%{} = it <- items, bound?(it["value"]) and is_nil(it["source"]), do: {it["label"] || it["title"], it["value"]})

  defp numbers_in(%{"type" => "Stat", "value" => v} = node) when is_binary(v) do
    if bound?(v) and is_nil(node["source"]), do: [{node["label"], v}], else: []
  end

  defp numbers_in(%{} = node),
    do: Enum.flat_map(node, fn {k, v} -> if k in ["actions", "state", "theme"], do: [], else: numbers_in(v) end)

  defp numbers_in(list) when is_list(list), do: Enum.flat_map(list, &numbers_in/1)
  defp numbers_in(_), do: []

  defp bound?("$state." <> key), do: key != "" and not String.contains?(key, ".")
  defp bound?(_), do: false

  defp read_words("$state." <> key, state), do: state |> Map.get(key) |> words_of()
  defp read_words(v, _), do: words_of(v)

  defp words_of(v) when is_binary(v), do: String.trim(v)
  defp words_of(v) when is_number(v), do: to_string(v)
  defp words_of(_), do: ""

  defp stringify(%{} = map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp stringify(_), do: %{}
end
