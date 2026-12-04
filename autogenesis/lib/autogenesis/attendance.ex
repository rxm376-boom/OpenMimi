defmodule Autogenesis.Attendance do
  @moduledoc """
  WHO WAS THERE — the one reader, and the one place the answer differs for an
  event that was added after it happened (PAST-PLAN §3).

  For an ordinary event the RSVP is the record: people answered, some of them
  came, and "going + maybe" is the best account of the night anybody has.

  FOR A RETRO EVENT IT IS THE GUEST LIST, because nobody RSVPs to last
  Saturday. The host records the dinner, invites the six people who were at it,
  and the invite IS the confirmation they were there — her rule, and the reason
  it has to be a different read is that the RSVP table is EMPTY on these events.
  Before this, a retro event's memory said "0 people" and drew no name chips:
  the memory unit blank on the one axis it exists to record.

  ONE READER, BRANCHING ON RETRO — never a branch per surface. `Archive.memory`
  draws the count and the chips, the album footer draws the count, and the Rsvp
  component's roster draws the list; three readings of "who was there" is how
  three surfaces come to disagree about one night. Same argument as
  `Memories.spec_for/2` and the brief's one photo count.

  A LINK GUEST GETS ON THE LIST BY ACTING, not by being asked. An account's
  first identity-bearing act puts it on the list as somebody who took part
  (`Sandbox.record_participation/2` – on the list, not a member), and
  `memory_add` now calls it like every other one — so somebody who opens the
  link and drops a photo is on the roster, and under the rule above that is the
  same as saying they were there. No "Were you there?" surface exists, on
  purpose: the act is a better answer than a question about the act.

  CHECK-IN ONLY EVER ADDS (owner, UX-AUDIT-6, Sep 19 2026 – reversing Sep
  17's "check-in beats both"). Most hosts never scan anybody, and a host who
  starts at the door often gives up after the first few, so the check-in list
  is never the whole of who came. It adds: somebody checked in who answered
  maybe, never answered, or said no was there; a walk-in was there; a party
  that arrived bigger than it answered counts as it arrived. It never takes
  anybody away – a going answer nobody scanned still came.

  `retro?/1` is this module's other job, and the column's one reader. It is
  read here, by the two photo asks (PAST-PLAN §5) and by the copy tense — and
  it is deliberately tolerant of a map without the key, because the watchers
  are handed a synthetic four-key build.
  """

  @doc """
  Was this event added AFTER it happened?

  A different question from "has its date passed", which is `PagePhase.past?/2`.
  Most past events on the platform were ordinary events that happened; these
  were never anything else.
  """
  def retro?(build) when is_map(build), do: Map.get(build, :retro) == true
  def retro?(_), do: false

  @doc """
  The member keys of the people who were there.

  Ordinary event: the admitted going and maybe answers, which is what this
  surface has always read – plus everybody checked in at the door (check-in
  only ever adds, see the moduledoc).

  RETRO: the guest list (`Rsvps.roster_keys/1` — the owner, the collaborators
  and the joined named guests, the same population `roster_members/1` builds
  the roster from), MINUS anyone the host recorded a "no" for.

  THE EXCEPTION IS THE POINT. "Everyone invited was there" is the rule, but
  `set_member_rsvp` is the honest tool a host already has for "she didn't
  actually come" (MEMORIES-PLAN §5), and a blanket roster read would silently
  overrule it — putting a name back into the memory of a night after the host
  had deliberately taken it out. So an explicit "no" wins over the rule, and
  nothing else has to: a going or maybe row belongs to somebody who is on the
  roster anyway.
  """
  def keys(build) when is_map(build) do
    case Map.get(build, :id) do
      id when is_integer(id) ->
        answered =
          cond do
            retro?(build) ->
              absent = MapSet.new(Autogenesis.Rsvps.member_keys(id, "no"), &to_string/1)

              id
              |> Autogenesis.Rsvps.roster_keys()
              |> Enum.map(&to_string/1)
              |> Enum.reject(&MapSet.member?(absent, &1))

            # The door was kept: it is the record (`door_kept?/1`).
            door_kept?(id) ->
              []

            true ->
              Autogenesis.Rsvps.member_keys(id, "going") ++
                Autogenesis.Rsvps.member_keys(id, "maybe")
          end

        # CHECK-IN ONLY ADDS: an arrival is on the list whatever they
        # answered. Walk-ins with no email have no key; they count in
        # `count/2` and are named in `names/1`.
        there = Enum.map(answered, &to_string/1) ++ Enum.map(Autogenesis.CheckIns.keys(id), &to_string/1)

        # UX-AUDIT-6 M1: a plus-one with their own record came with whoever
        # brought them (no seat of their own – `count/2` already has them in
        # the bringer's party).
        (there ++ Autogenesis.Companions.riding(id, there))
        |> Enum.uniq()

      _ ->
        []
    end
  rescue
    _ -> []
  end

  def keys(_), do: []

  @doc """
  The people who said they are NOT coming, as member-key strings — the one
  answer to "who told us no", read by everything that must stop treating a
  "no" as a guest (UX-AUDIT-2 H4): the countdown and the wrap, the Memories
  wall, a public memory and the friends' alert.

  An arrival beats the answer. Somebody who said no and was checked in at the
  door came, whatever they said a week before, so a check-in takes them back
  out of this set. Everything else about them — their row, the host's count of
  "no"s — is untouched; this is only who the platform stops writing to and
  stops remembering as there.
  """
  def declined_keys(build_or_id) do
    id = if is_map(build_or_id), do: Map.get(build_or_id, :id), else: build_or_id

    # The EVENT's answer only (item_key ""): a "no" to one session of a series
    # is not a no to the series.
    if is_integer(id),
      do: Map.get(declined_many([id]), id, MapSet.new()),
      else: MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  @doc """
  `declined_keys/1` for many events at once – `%{build_id => MapSet}` – for
  the surfaces that list events (the Memories wall, a public profile), where a
  query per event would be one per tile.
  """
  def declined_many(build_ids) when is_list(build_ids) do
    ids = build_ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids == [] do
      %{}
    else
      no = Autogenesis.Rsvps.keys_by_status_many(ids, "no")

      Map.new(ids, fn id ->
        set = Map.get(no, id, MapSet.new())

        set =
          if MapSet.size(set) > 0 and Autogenesis.CheckIns.used?(id),
            do: MapSet.difference(set, MapSet.new(Autogenesis.CheckIns.keys(id), &to_string/1)),
            else: set

        {id, set}
      end)
    end
  rescue
    _ -> %{}
  end

  @doc """
  UX-AUDIT-4 M1 — WHERE EACH PERSON STANDS, for the countdown.

  The countdown used to cut only the hosts and the "no"s, so a full supper
  club's waitlisted guest got "is today at 7 · 12 Main St" and reasonably
  believed they had a seat, and somebody who never answered was asked for
  "the photos you took". Every line the countdown sends now reads this and
  speaks to each person where they stand:

    * `going` – admitted going answers, plus everybody checked in at the door
      (an arrival beats any answer, `declined_keys/1`'s rule);
    * `waitlist` – `%{key => position}`, the place in line the page shows
      them (the same numbering as the Waitlist's own "you're #2");
    * `pending` – asked to join and the host has not let them in yet;
    * `out` – said no, or the host turned them down: they hear nothing;
    * everybody else on the event (a maybe, or nobody answered) is what is
      left, and is never listed – the countdown reaches them by leaving the
      others out.

  `split?` is false where the event never asks: a page with no RSVP, no
  answers and nobody waiting, where everybody on it is simply in – and a
  RECORD, where nobody RSVPs to last Saturday and the guest list is the
  attendance (this module's own rule). Those keep the countdown they always
  had: everyone but the hosts and the "no"s.

  Precedence, for the one person who is somehow two of these: an arrival or a
  yes first, then the line, then the host's approval. Never raises.
  """
  def standing(build) when is_map(build) do
    id = Map.get(build, :id)
    declined = declined_keys(build)

    if is_integer(id) and not retro?(build) do
      ast = decode_ast(Map.get(build, :raw_code))
      rows = Autogenesis.Rsvps.list(id)

      checked =
        if Autogenesis.CheckIns.used?(id),
          do: MapSet.new(Autogenesis.CheckIns.keys(id), &to_string/1),
          else: MapSet.new()

      key = &to_string(&1.member_key)

      going =
        rows
        |> Enum.filter(&(&1.status == "going" and Autogenesis.Rsvps.admitted?(&1)))
        |> MapSet.new(key)
        |> MapSet.union(checked)

      # UX-AUDIT-6 M1: a plus-one with their own record stands where their
      # bringer stands.
      going = MapSet.union(going, MapSet.new(Autogenesis.Companions.riding(id, MapSet.to_list(going))))

      # The host turned them away: as final as their own "no".
      refused = rows |> Enum.filter(&(&1.approval == "declined")) |> MapSet.new(key)
      out = declined |> MapSet.union(refused) |> MapSet.difference(checked)

      # WALKS-37-40-PLAN §3: somebody who took something on and never
      # answered is HELPING – the marshal who isn't running hears race day
      # with the runners. Only the ones with no answer of their own: a maybe
      # holding a dish stays a maybe.
      answered_any = MapSet.new(rows, key)

      going =
        build
        |> Autogenesis.Helping.keys()
        |> MapSet.reject(&(MapSet.member?(answered_any, &1) or MapSet.member?(out, &1)))
        |> MapSet.union(going)

      waitlist =
        case Autogenesis.Rsvps.waitlist_collection(ast) do
          nil ->
            %{}

          coll ->
            id
            |> Autogenesis.Rsvps.waitlist_rows(coll)
            |> Enum.with_index(1)
            |> Enum.reduce(%{}, fn {r, i}, acc ->
              case to_string(r["customer_token"] || r["created_by"] || "") do
                "" -> acc
                k -> Map.put_new(acc, k, i)
              end
            end)
            |> Map.reject(fn {k, _} -> MapSet.member?(going, k) or MapSet.member?(out, k) end)
        end

      pending =
        rows
        |> Enum.filter(&(&1.approval == "pending" and &1.status != "no"))
        |> MapSet.new(key)
        |> MapSet.difference(going)
        |> MapSet.difference(out)
        |> MapSet.reject(&Map.has_key?(waitlist, &1))

      asks? = Autogenesis.Rsvps.event_rsvp_node(ast) != nil

      %{
        split?: asks? or rows != [] or waitlist != %{},
        going: going,
        waitlist: waitlist,
        pending: pending,
        out: out
      }
    else
      whole(declined)
    end
  rescue
    _ -> whole(declined_keys(build))
  end

  def standing(_), do: whole(MapSet.new())

  # Everybody on the event is in (see `standing/1`): the countdown as it was.
  defp whole(out), do: %{split?: false, going: MapSet.new(), waitlist: %{}, pending: MapSet.new(), out: out}

  defp decode_ast(json) when is_binary(json) and json != "" do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode_ast(_), do: %{}

  @doc """
  How many were there.

  `counts` is the RSVP counts map the caller already holds, passed IN rather
  than re-read — the memory payload computes it for other reasons and two reads
  of one table in one request is two chances to disagree. On a retro event the
  map is all zeroes and is ignored.
  """
  def count(build, counts) when is_map(build) do
    id = Map.get(build, :id)

    cond do
      # The guest list, arrivals included (`keys/1`), plus the walk-ins' parties.
      retro?(build) ->
        walk_ins =
          if is_integer(id),
            do: id |> Autogenesis.CheckIns.list() |> Enum.filter(&is_nil(&1.member_key)) |> Enum.map(& &1.party) |> Enum.sum(),
            else: 0

        length(keys(build)) + walk_ins

      # The door was kept: everybody it saw, parties and walk-ins included.
      is_integer(id) and door_kept?(id) ->
        id |> Autogenesis.CheckIns.list() |> Enum.map(&max(&1.party || 1, 1)) |> Enum.sum()

      is_integer(id) ->
        Map.get(counts || %{}, :headcount, 0) + arrivals_beyond(id)

      true ->
        Map.get(counts || %{}, :headcount, 0)
    end
  end

  def count(_, counts), do: Map.get(counts || %{}, :headcount, 0)

  @doc """
  WHEN THE DOOR WAS KEPT, THE DOOR IS THE RECORD (owner, Oct 2 2026; walk
  Journey 15). "Check-in only adds" (UX-AUDIT-6) was right for the host who
  scans the first few and gives up – but on a night the door really was kept,
  How it went said "5 came" when four had, and Run it again's "people who
  came" invited a guest who said yes and never turned up. So the rule turns
  on how the door was used: once it has seen most of the going
  answers – more than half of them – it is the record of who came; at half
  or less, a going answer nobody scanned still came, exactly as before.
  """
  def door_kept?(build_id) when is_integer(build_id) do
    checked = build_id |> Autogenesis.CheckIns.keys() |> MapSet.new(&to_string/1)
    going = build_id |> Autogenesis.Rsvps.member_keys("going") |> Enum.map(&to_string/1)
    seen = Enum.count(going, &MapSet.member?(checked, &1))

    Autogenesis.CheckIns.used?(build_id) and (going == [] or seen * 2 > length(going))
  rescue
    _ -> false
  end

  def door_kept?(_), do: false

  @doc """
  The people who said they were going and the kept door never saw: `0` unless
  `door_kept?/1`. How it went says it beside who came ("4 came · 1 said yes
  but didn't come").
  """
  def no_shows(build_id) when is_integer(build_id) do
    if door_kept?(build_id) do
      checked = build_id |> Autogenesis.CheckIns.keys() |> MapSet.new(&to_string/1)

      build_id
      |> Autogenesis.Rsvps.member_keys("going")
      |> Enum.map(&to_string/1)
      |> Enum.reject(&MapSet.member?(checked, &1))
      |> Enum.reject(&(&1 in Autogenesis.Rsvps.host_keys(build_id)))
      |> length()
    else
      0
    end
  rescue
    _ -> 0
  end

  def no_shows(_), do: 0

  @doc """
  CHECK-IN ONLY ADDS, as a number: the people the door saw beyond the going
  headcount. A walk-in's whole party; a checked-in maybe, no or never-answered
  guest's whole party; a going party that arrived bigger than it answered, the
  difference. A going answer nobody scanned is still counted – by the
  headcount this is added to. 0 when nobody was checked in.
  """
  def arrivals_beyond(build_id) when is_integer(build_id) do
    case Autogenesis.CheckIns.list(build_id) do
      [] ->
        0

      arrivals ->
        arrivals_beyond_rows(
          Enum.map(arrivals, &%{"member_key" => &1.member_key, "party" => &1.party}),
          going_seats(Autogenesis.Rsvps.list(build_id))
        )
    end
  rescue
    _ -> 0
  end

  def arrivals_beyond(_), do: 0

  @doc """
  The same sum over plain rows – arrivals as `%{"member_key", "party"}` and a
  `%{key => seats}` map of the going answers – so an archived round, which
  keeps both as snapshots, is counted by the one rule.
  """
  def arrivals_beyond_rows(arrivals, seats) when is_list(arrivals) and is_map(seats) do
    arrivals
    |> Enum.map(fn a ->
      party = max(a["party"] || 1, 1)

      case a["member_key"] do
        nil -> party
        k -> max(party - Map.get(seats, to_string(k), 0), 0)
      end
    end)
    |> Enum.sum()
  end

  @doc "`%{key => seats}` for the admitted going answers to the EVENT (not one session)."
  def going_seats(rows) when is_list(rows) do
    rows
    |> Enum.filter(fn r ->
      status = Map.get(r, :status) || Map.get(r, "status")
      approval = Map.get(r, :approval) || Map.get(r, "approval")
      item = Map.get(r, :item_key) || Map.get(r, "item_key") || ""
      status == "going" and approval not in ["pending", "declined"] and item == ""
    end)
    |> Map.new(fn r ->
      key = Map.get(r, :member_key) || Map.get(r, "member_key")
      plus = Map.get(r, :plus_ones) || Map.get(r, "plus_ones") || 0
      {to_string(key), 1 + plus}
    end)
  end

  @doc """
  Their names, in no particular order, with anything unresolved dropped.

  The CALLER decides whether names may be shown at all — `GuestPrivacy` is a
  per-viewer gate and this module has no viewer. Returning names to a surface
  that has not asked the gate is exactly the leak `EventBrief` is full of.
  """
  def names(build) when is_map(build) do
    id = Map.get(build, :id)

    # Everybody on the list who came (answers plus arrivals), then the
    # walk-ins by what the host typed at the door.
    walk_ins =
      if is_integer(id),
        do: id |> Autogenesis.CheckIns.list() |> Enum.filter(&is_nil(&1.member_key)) |> Enum.map(& &1.name),
        else: []

    (rsvp_names(build, id) ++ walk_ins) |> Enum.reject(&(is_nil(&1) or &1 == ""))
  rescue
    _ -> []
  end

  def names(_), do: []

  defp rsvp_names(build, id) do
    keys = keys(build)
    resolved = Autogenesis.Rsvps.member_names(id, keys)

    keys
    |> Enum.map(&to_string/1)
    |> Enum.uniq()
    |> Enum.map(&Map.get(resolved, &1))
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
  end
end
