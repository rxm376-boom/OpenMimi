defmodule Autogenesis.StandingRsvps do
  @moduledoc """
  UX-AUDIT-3 M6 — "EVERY WEEK": A STANDING YES ON A SERIES (owner, Sep 19 2026).

  A series' rounds reset everyone's answer (`Epochs.rollover/3`), which is
  right for the headcount and wrong for the regulars: the same fifteen people
  who come every Thursday had to open the event and tap Going every week, and
  the host's desk opened every Friday on "15 haven't answered".

  So a guest on a recurring event can answer **every week** (every day, every
  month – the cadence's own word, drawn by the app). A standing yes is carried
  into each new round as "going", with the plus-ones and the host's approval it
  had last round. It never stops them answering for one round: "can't" this
  week is this week's answer, and next round they are going again. Turning it
  off is the guest's; taking a regular who has drifted away off the event is the
  host's (owner: "a host can always remove them"), and leaving or being removed
  ends it (`forget/2`).

  Kept in one Store row per event – a set of member keys – because it is a fact
  about the SERIES, not about any round's answer: the RSVP rows are cleared at
  every rollover, and this is what survives it.

  ## DORMANCY (UX-AUDIT-7 H3)

  A standing yes converted a fact the platform once knew ("Priya said yes this
  week") into an assumption it could not check, and then stated the assumption
  as an answer for ever. The host paid for it twice – in money, catering for a
  headcount with four people in it who stopped coming in February, and in
  seats, because a carried Going holds a place on a capped event ahead of
  people who answered for themselves this round.

  That last part is not a judgment call: it is the platform asserting a fact it
  has no evidence for. So after a run of rounds in which a regular never once
  opened the event (`Autogenesis.LastSeen`, and the door counts as opening it),
  the standing yes goes DORMANT. Nobody is removed, nothing is decided:

    * they stay a member and stay a regular, in their place in line;
    * the platform simply stops writing their Going, so the headcount and the
      cap are made of answers somebody actually gave;
    * they get one line – `round.regular_dormant` – and ONE TAP puts them back;
    * opening the event at any point wakes them by itself, at the next roll.

  Whether they should still be ON the event is the HOST's decision and stays
  the host's (owner, Sep 19 2026). This is the other half: not deciding for
  them, and not speaking for somebody we have not heard from either.

  THE FLOOR IS IN TIME AS WELL AS IN ROUNDS – four rounds and never sooner than
  three weeks – so a daily standup does not lapse somebody over a holiday. And
  an event with no attendance history yet never fires: the first review writes
  the window and counts nothing, because "we were not watching" is not a miss.
  """

  require Logger

  alias Autogenesis.Sandbox

  @store_key "rsvp_standing"

  # The attendance run beside the standing set: when the last review ran, each
  # regular's current run of unseen rounds, and who is currently dormant.
  @watch_key "rsvp_standing_watch"

  # Four rounds, and never sooner than three weeks (UX-AUDIT-7 H3).
  @dormant_after 4
  @dormant_floor_days 21

  @doc "The member keys with a standing yes on this event."
  def keys(build_id), do: build_id |> ordered() |> MapSet.new()

  @doc """
  The same keys IN THE ORDER THEY TOOK "EVERY WEEK" (UX-AUDIT-5 L3) – the
  order a full round seats them in. Rows written before the order was kept
  were stored sorted; they read back in that order, which is as fair as any.
  """
  def ordered(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @store_key, nil) do
      %{"keys" => keys} when is_list(keys) -> keys |> Enum.map(&to_string/1) |> Enum.uniq()
      _ -> []
    end
  rescue
    _ -> []
  end

  def ordered(_), do: []

  @doc "Does this person have a standing yes here?"
  def on?(build_id, key) when is_integer(build_id) and not is_nil(key),
    do: MapSet.member?(keys(build_id), to_string(key))

  def on?(_, _), do: false

  @doc """
  Set or clear a standing yes. Only a recurring event can hold one – there is
  no "every week" on a one-off – so anything else is `{:error, :not_a_series}`.
  """
  def set(%{id: build_id, lifecycle: "recurring"}, key, on?) when is_boolean(on?) and not is_nil(key) do
    key = to_string(key)
    now = ordered(build_id)
    # A new regular joins the END of the line; saying it again keeps their place.
    next = if on?, do: (if key in now, do: now, else: now ++ [key]), else: List.delete(now, key)

    if next != now, do: put(build_id, next)

    # UX-AUDIT-7 H3: saying it again is the ONE TAP that ends dormancy. It runs
    # even when the list did not change, because a dormant regular is already
    # on it – the tap is them answering the question, not rejoining.
    if on?, do: wake(build_id, key)

    :ok
  end

  def set(%{id: _}, _key, _on?), do: {:error, :not_a_series}

  # ── who is still coming (UX-AUDIT-7 H3) ────────────────────────────────────

  @doc """
  Is this person's standing yes dormant – carried for a run of rounds in which
  they never once opened the event, so the platform stopped stating it for
  them? They are still a regular; see the moduledoc.
  """
  def dormant?(build_id, key) when is_integer(build_id) and not is_nil(key),
    do: MapSet.member?(dormant(build_id), to_string(key))

  def dormant?(_, _), do: false

  @doc "Every dormant standing yes on this event, as a MapSet of member keys."
  def dormant(build_id) when is_integer(build_id) do
    case watch(build_id) do
      %{"dormant" => keys} when is_list(keys) -> MapSet.new(keys, &to_string/1)
      _ -> MapSet.new()
    end
  end

  def dormant(_), do: MapSet.new()

  @doc """
  Their tap: the standing yes is stated again from the next round, and the run
  of unseen rounds starts over. Idempotent, and safe on somebody who was never
  dormant.
  """
  def wake(build_id, key) when is_integer(build_id) and not is_nil(key) do
    key = to_string(key)
    row = watch(build_id)

    next =
      row
      |> Map.put("dormant", List.delete(dormant_list(row), key))
      |> Map.put("runs", Map.delete(runs(row), key))

    if next != row, do: Sandbox.Store.put_quiet(build_id, @watch_key, next)
    :ok
  rescue
    _ -> :ok
  end

  def wake(_, _), do: :ok

  # `runs_for/1` lived here and is gone with the desk row it fed (owner,
  # Sep 19 2026): how long a regular has gone without opening the event is
  # something they did with a MESSAGE, and no host surface may read it. See
  # the note in `watchers.ex`. The run itself is still kept and still decides
  # dormancy - the platform declining to write an answer it cannot stand
  # behind, which is about our data and never reported to anybody.

  # THE REVIEW, run once per rollover from `carry/2` and nowhere else.
  #
  # For every regular: did `Autogenesis.LastSeen` record them opening the event
  # during the round that just closed? Seen resets the run to nothing and lifts
  # dormancy by itself – nobody has to notice they came back. Unseen extends
  # the run, and a run that is long enough in ROUNDS and in TIME goes dormant.
  #
  # The window is the last review, not the round's own dates, so it stays
  # correct when a host rolls early, rolls late or skips a week. The FIRST
  # review on an event has no window at all and therefore counts nothing: an
  # event that predates this table must not lapse its whole roster at once.
  defp review(build_id, standing) do
    row = watch(build_id)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    window = parse_at(Map.get(row, "at"))
    stamps = Autogenesis.LastSeen.map(build_id, standing)
    was = dormant_list(row)
    previous = runs(row)

    next_runs =
      Enum.reduce(standing, %{}, fn key, acc ->
        seen = Map.get(stamps, key)

        cond do
          # No window yet: start watching, hold everybody at zero.
          is_nil(window) ->
            acc

          is_struct(seen, DateTime) and DateTime.compare(seen, window) != :lt ->
            acc

          true ->
            run = Map.get(previous, key, %{})
            n = (Map.get(run, "n") || 0) + 1
            since = Map.get(run, "since") || DateTime.to_iso8601(window)
            Map.put(acc, key, %{"n" => n, "since" => since})
        end
      end)

    now_dormant =
      next_runs
      |> Enum.filter(fn {_key, %{"n" => n, "since" => since}} -> dormant_run?(n, since, now) end)
      |> Enum.map(fn {key, _} -> key end)

    Sandbox.Store.put_quiet(build_id, @watch_key, %{
      "at" => DateTime.to_iso8601(now),
      "runs" => next_runs,
      "dormant" => now_dormant
    })

    out = MapSet.new(now_dormant)
    {out, MapSet.difference(out, MapSet.new(was))}
  rescue
    e ->
      Logger.warning("StandingRsvps.review failed for build #{build_id}: #{Exception.message(e)}")
      {MapSet.new(), MapSet.new()}
  end

  defp dormant_run?(n, since, now) when is_integer(n) and n >= @dormant_after do
    case DateTime.from_iso8601(since || "") do
      {:ok, at, _} -> DateTime.diff(now, at, :day) >= @dormant_floor_days
      _ -> false
    end
  end

  defp dormant_run?(_, _, _), do: false

  defp watch(build_id) do
    case Sandbox.Store.get_raw(build_id, @watch_key, nil) do
      %{} = row -> row
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp runs(%{"runs" => %{} = runs}), do: runs
  defp runs(_), do: %{}

  defp migrate_watch(build_id, old_key, new_key) do
    row = watch(build_id)
    old_runs = runs(row)

    next =
      case Map.fetch(old_runs, old_key) do
        {:ok, run} -> Map.put(row, "runs", old_runs |> Map.delete(old_key) |> Map.put(new_key, run))
        :error -> row
      end

    out = dormant_list(row)

    next =
      if old_key in out,
        do: Map.put(next, "dormant", out |> List.delete(old_key) |> Kernel.++([new_key]) |> Enum.uniq()),
        else: next

    if next != row, do: Sandbox.Store.put_quiet(build_id, @watch_key, next)
    :ok
  rescue
    _ -> :ok
  end

  defp dormant_list(%{"dormant" => keys}) when is_list(keys), do: Enum.map(keys, &to_string/1)
  defp dormant_list(_), do: []

  defp parse_at(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp parse_at(_), do: nil

  # ONE LINE, ONE TAP, and only on the round they go quiet. The words are the
  # host's to rewrite like every other guest-facing sentence, and "off" means
  # the platform stops writing their answer without saying anything – which is
  # a defensible thing for a host to choose.
  defp tell_dormant(build, keys) do
    if keys != [] and Autogenesis.Words.on?(build, "round.regular_dormant") do
      line = Autogenesis.Words.text(build, "round.regular_dormant", %{"title" => build.title || "the event"})

      Enum.each(keys, fn key ->
        case Integer.parse(key) do
          {uid, ""} -> Autogenesis.HostNotify.user(uid, build, line, %{"kind" => "round_dormant", "open" => "event"})
          _ -> Autogenesis.GuestConfirm.send(build, key, "round", text: line)
        end
      end)
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "They left, or a host took them off: a standing yes goes with them."
  def forget(build_id, key) when is_integer(build_id) and not is_nil(key) do
    now = ordered(build_id)
    next = List.delete(now, to_string(key))
    if next != now, do: put(build_id, next)
    # And so does what we noticed about them: somebody who is no longer a
    # regular must not come back months later carrying an old run of misses.
    wake(build_id, key)
    :ok
  end

  def forget(_, _), do: :ok

  @doc "The same person under a new key (a device claim, an account merge) – in the same place in line."
  def migrate(build_id, old_key, new_key) when is_integer(build_id) do
    now = ordered(build_id)
    old_key = to_string(old_key)
    new_key = to_string(new_key)

    if old_key in now do
      now
      |> Enum.map(&if(&1 == old_key, do: new_key, else: &1))
      |> Enum.uniq()
      |> then(&put(build_id, &1))

      # The attendance run follows the person, not the key. Without this, a
      # device claim or an account merge read as a regular who had never been
      # seen at all, and started them on a fresh run of misses.
      migrate_watch(build_id, old_key, new_key)
    end

    :ok
  end

  def migrate(_, _, _), do: :ok

  @doc """
  A NEW ROUND OPENED: every standing yes becomes this round's "going". Called
  by `Epochs.rollover/3` right after it clears the answers, with last round's
  rows (`previous`: member_key => %{plus_ones, approval}) so a regular keeps
  their +1 and a host's approval stands. Somebody the host DECLINED last round
  is not carried – that was the host's word on them. Returns how many.
  """
  #
  # UX-AUDIT-5 L3 – THE CAP HOLDS. A regular's "can't this week" keeps them a
  # regular and frees their seat for somebody else, who may then take "every
  # week" too; a host may lower the cap. So a round can open with more
  # standing yeses than seats, and carrying all of them read "12 of 10" with
  # nobody told. Regulars are seated in the order they took "every week"
  # until the party no longer fits; the rest go to the front of the waitlist
  # (they join the end of a page-kept list, which the platform does not
  # reorder) and hear "full this time – you're first in line". Their
  # standing yes stands for the round after. The epochs rollover calls this AFTER it
  # empties last round's platform waitlist, so "front" is literal there.
  #
  # UX-AUDIT-7 H3 – AND A CARRIED GOING NEEDS SOMEBODY BEHIND IT. The review
  # runs first and reads `Autogenesis.LastSeen`: a regular who has not opened
  # the event for a run of rounds goes DORMANT, and a dormant standing yes is
  # not written. They stay a regular and stay in their place in line; the
  # platform has simply stopped answering on their behalf, and one tap starts
  # it again. See the moduledoc for why this half is not the host's call.
  def carry(build_id, previous \\ %{}) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    cap = if is_integer(build.capacity) and build.capacity > 0, do: build.capacity
    standing = ordered(build_id)
    {dormant, newly_dormant} = review(build_id, standing)

    {carried, overflow, _seats} =
      standing
      |> Enum.reject(&MapSet.member?(dormant, &1))
      |> Enum.reject(fn key -> match?(%{"approval" => "declined"}, Map.get(previous, key)) end)
      |> Enum.reject(&Autogenesis.EventBans.banned?(build_id, &1))
      |> Enum.reduce({0, [], 0}, fn key, {n, over, seats} ->
        prev = Map.get(previous, key, %{})
        plus = prev["plus_ones"] || 0

        if cap && seats + 1 + plus > cap do
          {n, [key | over], seats}
        else
          # UX-AUDIT-3: A ROUND IS NOT A WAY PAST THE HOST'S GATE. Only an
          # approval the host actually gave carries; on an event that lets
          # people in one by one, everybody else starts this round waiting
          # again. Without the second clause a guest who was PENDING came back
          # with no approval at all, which `Rsvps.admitted?/1` reads as let in,
          # so from round two they were counted, addressed and listed as going.
          attrs =
            %{"status" => "going", "plus_ones" => plus}
            |> then(fn a ->
              cond do
                prev["approval"] == "approved" -> Map.put(a, "approval", "approved")
                # D6: a host's pick by name is in, round after round.
                Autogenesis.GuestPrivacy.approval?(build) and Autogenesis.GuestPrivacy.invited_by_host?(build, key) ->
                  Map.put(a, "approval", "approved")
                Autogenesis.GuestPrivacy.approval?(build) -> Map.put(a, "approval", "pending")
                true -> a
              end
            end)

          case Autogenesis.Rsvps.set(build_id, key, attrs, "standing") do
            {:ok, _} -> {n + 1, over, seats + 1 + plus}
            _ -> {n, over, seats}
          end
        end
      end)

    overflow = Enum.reverse(overflow)
    if overflow != [], do: seat_overflow(build, overflow)

    # Told ONCE, on the round they go quiet – in the order they took "every
    # week", so it reads the same way the seating does.
    tell_dormant(build, Enum.filter(standing, &MapSet.member?(newly_dormant, &1)))

    if newly_dormant != MapSet.new() do
      Autogenesis.Funnel.track("standing_dormant", %{
        user_id: build.owner_id,
        build_id: build.id,
        props: %{"people" => MapSet.size(newly_dormant), "regulars" => length(standing)}
      })
    end

    carried
  rescue
    e ->
      Logger.warning("StandingRsvps.carry failed for build #{build_id}: #{Exception.message(e)}")
      0
  end

  defp seat_overflow(build, keys) do
    ast =
      case Jason.decode(build.raw_code || "") do
        {:ok, %{} = a} -> a
        _ -> %{}
      end

    # Every page with an Rsvp has a waitlist (the platform keeps one when the
    # page names none), and a regular can only exist on a page with an Rsvp.
    coll = Autogenesis.Rsvps.waitlist_collection(ast) || Autogenesis.Rsvps.platform_waitlist()
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    Enum.each(keys, fn key ->
      Autogenesis.Collections.insert(build.id, coll, %{
        "id" => Ecto.UUID.generate(),
        "note" => "",
        "customer_token" => key,
        "created_at" => now
      })
    end)

    if Autogenesis.Words.on?(build, "round.regular_full") do
      line = Autogenesis.Words.text(build, "round.regular_full", %{"title" => build.title || "the event"})

      Enum.each(keys, fn key ->
        case Integer.parse(key) do
          {uid, ""} -> Autogenesis.HostNotify.user(uid, build, line, %{"kind" => "round_full", "open" => "event"})
          _ -> Autogenesis.GuestConfirm.send(build, key, "round", text: line)
        end
      end)
    end

    Autogenesis.Funnel.track("standing_overflow", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"people" => length(keys), "platform_waitlist" => coll == Autogenesis.Rsvps.platform_waitlist()}
    })

    :ok
  end

  defp put(build_id, keys) when is_list(keys),
    do: Sandbox.Store.put_quiet(build_id, @store_key, %{"keys" => keys})
end
