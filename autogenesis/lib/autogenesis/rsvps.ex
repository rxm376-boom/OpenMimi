defmodule Autogenesis.Rsvps do
  @moduledoc """
  HOST-PLAN §1 — the RSVP primitive. The response is the one audience fact
  the platform was blind to; every "run itself" feature reads it from here:
  the rail subtitle, the share card, the Blast's `going | maybe |
  not_responded` audiences, the .ics attendee line, the sweeper's chase
  nudge, the manager's brief.

  Rules (platform doctrine):
    * server-owned — a page never computes or stores an RSVP; it reads the
      `rsvp` payload the channel ships and fires the reserved `rsvp_*`
      events (the DatePoll pattern applied to the response);
    * one row per (build, member) — the member key is the unified id the
      roster already uses (account id string | participant token);
    * only the member themselves or a HOST (owner / co-host) may write it
      — `set/4` enforces the caller; the channel enforces identity.

  Pure helpers (`counts/1`, `headline/1`, `summarize/2`) take the rows so
  the readers can be tested without a database.
  """

  import Ecto.Query, warn: false
  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.{Build, Rsvp}

  @doc "Maximum plus-ones that the event's RSVP can hold, including its team size."
  def plus_cap(build, team_size) do
    case {team_size, build.plus_ones_max} do
      {size, _} when is_integer(size) -> size - 1
      {_, limit} when is_integer(limit) and limit >= 0 -> min(limit, Rsvp.plus_ones_hard_cap())
      _ -> Rsvp.plus_ones_hard_cap()
    end
  end

  # GOOD-CASE §1: `coming` is going ∪ maybe. It exists because the audience a
  # message about the PLAN wants is "the people who will be there", and neither
  # single status is that: `going` alone drops the person on the fence, who is
  # exactly who a clear "6pm at Maya's, we still need a dessert" tips into
  # coming. Named to match `EventBrief.coming_rows/1`, where the same set has
  # always been called that internally.
  # UX-AUDIT-3 M7: `unpaid` – going, admitted, and not ticked paid by a host.
  # UX-AUDIT-5 M2: `unconfirmed` – going or maybe, answered before the day
  # moved, and not since (`DayMove.unconfirmed_keys/1`, one query).
  # UX-AUDIT-5 M3: `not_voted` – on a date-to-be-picked event, the guest list
  # minus who has picked days (`not_voted_keys/1`).
  # UX-AUDIT-6 M7: where people STAND, not whether they have an account –
  # `no` (Can't make it), `waitlist` (still waiting for a spot) and `came`
  # (once it has happened: the answers plus the door's arrivals, `Attendance`).
  # `not_voted_place` (owner, Sep 25 2026): who hasn't voted on the place –
  # the place vote's own asks and its desk Nudge; never on the host's list.
  @audiences ~w(going maybe coming not_responded unpaid unconfirmed not_voted not_voted_place no waitlist came)

  # UX-AUDIT-9 L2 — how many NAMES a people list in the join payload carries.
  #
  # Fifty is chosen to be past every event that reads its guest list as a
  # LIST — a dinner, a band practice, a book club, a birthday — so the cap is
  # invisible on the events where seeing every name at once is the point, and
  # bites only where the page was already drawing a wall of names nobody
  # scrolls. Rows keep their insertion order (oldest answer first), so this
  # takes the first fifty to answer rather than an arbitrary fifty.
  #
  # The COUNTS beside these lists are aggregates over the whole row set and
  # stay exact. See `payload/5`.
  @list_cap 50

  @doc "The Blast audiences the RSVP fact adds (platform-only, never generatable)."
  def audiences, do: @audiences

  @doc "How many names a people list in the join payload carries at most."
  def list_cap, do: @list_cap

  @doc """
  EVERY audience a send to the roster may name – the one list the host's
  composer (`broadcast_notification`), the Manager's `send_blast` and the
  executor's `notify_all` all check against. Before it existed each kept its
  own copy, two of them without `coming`, and quietly turned it into everyone.
  """
  def blast_audiences, do: ~w(everyone members guests) ++ @audiences

  @doc """
  Resolve a declared send audience. Absent (nil or "") is everyone, which is
  what every caller that names none has always meant. A named audience off the
  list is `:unknown` – and an unknown audience NEVER widens: the callers send
  nothing rather than guess.
  """
  def blast_audience(a) when a in [nil, ""], do: {:ok, "everyone"}

  def blast_audience(a) when is_binary(a) do
    if a in blast_audiences(), do: {:ok, a}, else: :unknown
  end

  def blast_audience(_), do: :unknown

  # ── reads ──────────────────────────────────────────────────────────────────

  @doc "The EVENT's RSVP rows for a build (item_key \"\"), oldest answer first."
  def list(build_id) when is_integer(build_id) do
    Autogenesis.ReadScope.fetch({:rsvps, build_id}, fn ->
      from(r in Rsvp, where: r.build_id == ^build_id and r.item_key == "", order_by: [asc: r.inserted_at])
      |> Repo.all()
    end)
  end

  def list(_), do: []

  @doc "ROUNDS-PLAN (sessions): every per-session row for a build, oldest first."
  def list_items(build_id) when is_integer(build_id) do
    from(r in Rsvp, where: r.build_id == ^build_id and r.item_key != "", order_by: [asc: r.inserted_at])
    |> Repo.all()
  end

  def list_items(_), do: []

  @doc "The caller's own row for the event (or for a session), or nil."
  def get(build_id, member_key, item_key \\ "")

  def get(build_id, member_key, item_key) when is_integer(build_id) and is_binary(member_key) do
    Repo.get_by(Rsvp, build_id: build_id, member_key: member_key, item_key: item_key || "")
  end

  def get(build_id, member_key, item_key) when is_integer(member_key),
    do: get(build_id, Integer.to_string(member_key), item_key)

  def get(_, _, _), do: nil

  @doc """
  `%{going, maybe, no, headcount, responded}` for a build (one query).
  `headcount` = going + their plus-ones — the number a host actually plans
  around.
  """
  def counts(build_id) when is_integer(build_id), do: build_id |> list() |> counts()

  def counts(rows) when is_list(rows) do
    Enum.reduce(
      rows,
      %{going: 0, maybe: 0, no: 0, headcount: 0, responded: 0, pending: 0},
      fn r, acc ->
        acc = %{acc | responded: acc.responded + 1}

        # An answer the host hasn't admitted yet holds no seat; a declined
        # one never will. Both still count as "responded" (don't chase them).
        case {Map.get(r, :approval), r.status} do
          {"pending", _} ->
            %{acc | pending: acc.pending + 1}

          {"declined", _} ->
            acc

          {_, "going"} ->
            %{acc | going: acc.going + 1, headcount: acc.headcount + 1 + (r.plus_ones || 0)}

          {_, "maybe"} ->
            %{acc | maybe: acc.maybe + 1}

          {_, "no"} ->
            %{acc | no: acc.no + 1}

          _ ->
            acc
        end
      end
    )
  end

  def counts(_), do: %{going: 0, maybe: 0, no: 0, headcount: 0, responded: 0, pending: 0}

  @doc """
  Batch counts for a list of build ids — ONE grouped query, the same
  anti-flood shape as `Sandbox.collaborator_counts/1`. `%{build_id => counts}`;
  ids with no answers are absent (callers default to `counts([])`).
  """
  def counts_for_builds([]), do: %{}

  def counts_for_builds(build_ids) when is_list(build_ids) do
    # The platform waitlist's people have answered too (`responded_keys/1`):
    # one grouped read for the rail, so "3 · 2 to answer" stops counting the
    # runner who is first in line (WALK-LOG Journey 38, Found broken 8).
    waiting =
      from(c in Autogenesis.Sandbox.CollectionRecord,
        where: c.build_id in ^build_ids and c.surface == "internal" and c.collection == ^platform_waitlist(),
        group_by: c.build_id,
        select: {c.build_id, count(c.id)}
      )
      |> Repo.all()

    # The EVENT's answers, as `counts/1` reads them. F79 (Journey 63): the
    # rail also counted every session row, so two runners answering three
    # runs read "5 going" beside a desk that said both had not answered.
    from(r in Rsvp,
      where: r.build_id in ^build_ids and r.item_key == "",
      group_by: [r.build_id, r.status, r.approval],
      select: {r.build_id, r.status, r.approval, count(r.id), sum(r.plus_ones)}
    )
    |> Repo.all()
    |> then(&(&1 ++ Enum.map(waiting, fn {bid, n} -> {bid, :waiting, nil, n, 0} end)))
    |> Enum.reduce(%{}, fn {bid, status, approval, n, plus}, acc ->
      c = Map.get(acc, bid, %{going: 0, maybe: 0, no: 0, headcount: 0, responded: 0, pending: 0})
      c = %{c | responded: c.responded + n}

      c =
        case {approval, status} do
          {"pending", _} -> %{c | pending: c.pending + n}
          {"declined", _} -> c
          {_, "going"} -> %{c | going: c.going + n, headcount: c.headcount + n + to_int(plus)}
          {_, "maybe"} -> %{c | maybe: c.maybe + n}
          {_, "no"} -> %{c | no: c.no + n}
          _ -> c
        end

      Map.put(acc, bid, c)
    end)
  end

  @doc """
  HOW MANY PEOPLE COULD ANSWER — the account audience plus the joined
  participants. The number every "N still to answer" is measured against.

  ONE DEFINITION, and `EventBrief`'s desk reads it too: the desk chases the
  people who have not answered and the home rail counts them, and a card that
  says two are outstanding beside a desk that chases three is the kind of
  disagreement nobody ever tracks down.
  """
  def roster_size(build) when is_map(build), do: roster_size(Map.get(build, :id))

  def roster_size(build_id) when is_integer(build_id), do: length(roster_keys(build_id))

  def roster_size(_), do: 0

  @doc """
  THE GUEST LIST as member keys — account ids as strings (the owner included,
  which is what `audience_user_ids/1` returns), then the tokens of joined named
  guests. The shape `member_names/2` resolves.

  `roster_size/1` is `length/1` of this, so the population the desk counts and
  the population `Autogenesis.Attendance` names cannot diverge (PAST-PLAN §3,
  where the guest list IS the attendance record on an event added after it
  happened). Not uniq'd across the two sources: each is distinct within itself,
  and uniq here would silently change a count that has been right since it was
  written.
  """
  def roster_keys(build) when is_map(build), do: roster_keys(Map.get(build, :id))

  def roster_keys(build_id) when is_integer(build_id) do
    accounts = build_id |> Autogenesis.Sandbox.audience_user_ids() |> Enum.map(&to_string/1)
    participants = build_id |> Autogenesis.Participants.list_joined() |> Enum.map(& &1.token)
    accounts ++ participants
  rescue
    _ -> []
  end

  def roster_keys(_), do: []

  @doc """
  Batch `roster_size/1` — TWO grouped queries for the whole list, the same
  anti-flood shape as `counts_for_builds/1`. `%{build_id => size}`.

  Takes BUILDS rather than ids because the owner is part of the roster and
  only the row knows who that is. A build with no owner contributes nobody,
  which is the honest answer for the handful of rows that have none.

  It counts what `roster_size/1` counts, by SQL instead of by two list reads
  — the same relationship `Sandbox.collaborator_count/1` has with
  `collaborator_counts/1`, and for the same reason: the rail paints nine rows
  and eighteen round trips is the flood this shape exists to stop. A test
  pins the two against each other.
  """
  def roster_sizes([]), do: %{}

  def roster_sizes(builds) when is_list(builds) do
    ids = Enum.map(builds, &Map.get(&1, :id)) |> Enum.reject(&is_nil/1)
    accounts = Autogenesis.Sandbox.audience_counts(ids)
    guests = Autogenesis.Participants.joined_counts(ids)

    Map.new(builds, fn b ->
      id = Map.get(b, :id)
      owner = if Map.get(b, :owner_id), do: 1, else: 0
      {id, owner + Map.get(accounts, id, 0) + Map.get(guests, id, 0)}
    end)
  rescue
    _ -> %{}
  end

  @doc """
  THE ROSTER AS THE RAIL COUNTS IT (Sep 23 2026): `roster_sizes/1`, less
  each event's HOST until the host has answered it themselves.

  The walk found a brand-new event's own card saying "1 to answer", and the
  one was the host. A host's own event is not a question they owe an answer
  to, so the rail's "to answer" is the guests'. A host who does RSVP is
  counted like anyone (their answer is in `responded`, so the arithmetic
  stays whole). `roster_sizes/1` itself is unchanged: the desk, attendance
  and the brief still count the host as on the list, which they are.

  One more grouped read beside `roster_sizes/1`'s two. Pass `sizes` when the
  caller already has them – the rail does, because the date-poll progress
  line beside it keeps the FULL roster (a host votes on their own poll).
  """
  def rail_rosters(builds, sizes \\ nil)

  def rail_rosters([], _sizes), do: %{}

  def rail_rosters(builds, sizes) when is_list(builds) do
    sizes = sizes || roster_sizes(builds)

    owners =
      Enum.flat_map(builds, fn b ->
        case {Map.get(b, :id), Map.get(b, :owner_id)} do
          {id, owner} when is_integer(id) and not is_nil(owner) -> [{id, to_string(owner)}]
          _ -> []
        end
      end)

    # THE CO-HOSTS TOO (walk, Journey 14): a co-host is a host, and the
    # home card said "2 to answer" about the dinner's own co-host. One read
    # for every card on the rail.
    ids = Enum.map(owners, &elem(&1, 0))

    cohosts =
      if ids == [] do
        []
      else
        from(c in Autogenesis.Sandbox.Collaborator,
          where: c.build_id in ^ids and c.cohost == true and not is_nil(c.user_id),
          select: {c.build_id, c.user_id}
        )
        |> Repo.all()
        |> Enum.map(fn {bid, uid} -> {bid, to_string(uid)} end)
      end

    hosts = Enum.uniq(owners ++ cohosts)

    answered =
      if hosts == [] do
        MapSet.new()
      else
        from(r in Rsvp,
          where: r.build_id in ^ids and r.member_key in ^Enum.uniq(Enum.map(hosts, &elem(&1, 1))),
          select: {r.build_id, r.member_key}
        )
        |> Repo.all()
        |> MapSet.new()
      end

    waiting_hosts = Enum.frequencies_by(Enum.reject(hosts, &MapSet.member?(answered, &1)), &elem(&1, 0))

    Map.new(sizes, fn {id, n} -> {id, max(n - Map.get(waiting_hosts, id, 0), 0)} end)
  rescue
    _ -> %{}
  end

  @doc """
  How many of the roster have not answered at all — `roster_size` minus the
  people who have, floored at zero.

  GUEST-SAFE BY CONSTRUCTION, which is why the home rail may carry it: it is
  an aggregate over two numbers a guest can already read off the page. Names
  are a different question with a different gate (`roster_mode/3`), and
  nothing here can leak one.
  """
  def outstanding(roster_size, %{responded: responded}) when is_integer(roster_size),
    do: max(roster_size - responded, 0)

  def outstanding(_, _), do: 0

  @doc """
  The VIEWER's own answers across a list of builds, one query — for the home
  rail ("You're going · +1" / "Not going"). %{build_id => %Rsvp{}}; a build
  the viewer never answered is absent. Declined-by-host rows are returned
  too (the viewer sees their answer, not the host's decision — the rail
  copy keeps that quiet, as the Rsvp component does).
  """
  def mine_for_builds([], _key), do: %{}

  def mine_for_builds(build_ids, key) when is_list(build_ids) and (is_binary(key) or is_integer(key)) do
    key = to_string(key)

    from(r in Rsvp, where: r.build_id in ^build_ids and r.member_key == ^key)
    |> Repo.all()
    |> Map.new(&{&1.build_id, &1})
  end

  def mine_for_builds(_, _), do: %{}

  defp to_int(nil), do: 0
  defp to_int(%Decimal{} = d), do: Decimal.to_integer(Decimal.round(d))
  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: round(n)
  defp to_int(_), do: 0

  @doc """
  The rail/card fallback headline when a page declares no `pulse`:
  "12 going" · "12 going · 3 maybe" · "2 going · 4 spots left" (with a
  capacity). nil when nobody has answered yet — silence beats "0 going".
  """
  def headline(counts, capacity \\ nil)

  def headline(%{going: 0, maybe: 0}, _capacity), do: nil

  def headline(%{going: going, maybe: maybe, headcount: headcount} = _counts, capacity) do
    parts = [
      if(going > 0, do: "#{headcount} going"),
      if(maybe > 0, do: "#{maybe} maybe"),
      spots_left_phrase(capacity, headcount)
    ]

    parts |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  def headline(_, _), do: nil

  @doc "\"4 spots left\" / \"Full\" for a capped event, nil when uncapped."
  def spots_left_phrase(capacity, headcount) when is_integer(capacity) and capacity > 0 do
    case capacity - headcount do
      n when n <= 0 -> "Full"
      1 -> "1 spot left"
      n -> "#{n} spots left"
    end
  end

  def spots_left_phrase(_, _), do: nil

  @doc "Member keys with the given status (for the Blast audience filters) – admitted answers only."
  def member_keys(build_id, status) when status in ~w(going maybe no) do
    from(r in Rsvp,
      where: r.build_id == ^build_id and r.status == ^status and (is_nil(r.approval) or r.approval == "approved"),
      select: r.member_key
    )
    |> Repo.all()
  end

  @doc """
  `member_keys/2` for many events in ONE query: `%{build_id => MapSet}` of
  admitted answers with that status. Events with none are absent.
  """
  def keys_by_status_many(build_ids, status) when is_list(build_ids) and status in ~w(going maybe no) do
    ids = Enum.filter(build_ids, &is_integer/1)

    if ids == [] do
      %{}
    else
      from(r in Rsvp,
        where:
          r.build_id in ^ids and r.item_key == "" and r.status == ^status and
            (is_nil(r.approval) or r.approval == "approved"),
        select: {r.build_id, r.member_key}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {id, keys} -> {id, MapSet.new(keys)} end)
    end
  end

  @doc """
  PEOPLE groups the roster by answer: `%{member_key => %{"rsvp" => status,
  "plus_ones" => n}}` for the event's own rows.

  An admitted answer shows as itself. An answer still waiting on the host
  (guest_privacy "approval") is the HOST's to see, as "pending"; to anyone
  else that person has simply not answered yet. A declined one shows to
  nobody. Pure over the rows so the rule can be pinned without a database.
  """
  def statuses(rows, host?) when is_list(rows) do
    for %Rsvp{} = r <- rows, r.item_key in [nil, ""], reduce: %{} do
      acc ->
        cond do
          admitted?(r) ->
            Map.put(acc, r.member_key, %{"rsvp" => r.status, "plus_ones" => r.plus_ones || 0})

          host? and r.approval == "pending" ->
            Map.put(acc, r.member_key, %{"rsvp" => "pending", "plus_ones" => r.plus_ones || 0})

          true ->
            acc
        end
    end
  end

  @doc "Does this row hold an admitted answer (no gate, or approved)?"
  def admitted?(%Rsvp{approval: a}), do: a in [nil, "approved"]
  def admitted?(_), do: false

  @doc """
  THE PEOPLE WHO SAID NO – every answer they gave on this event is "no" (on a
  multi-day event, no to every day they answered). The event's chat goes quiet
  for them by itself (`ChatDelivery`, owner Sep 25 2026): they stay in the
  chat and can read it, and the moment they change their answer it reaches
  them again – there is nothing to switch back. The hosts are never in it.
  """
  def declined_keys(build) do
    build_id = if is_map(build), do: Map.get(build, :id), else: build
    hosts = MapSet.new(host_keys(build))

    from(r in Rsvp,
      where: r.build_id == ^build_id,
      group_by: r.member_key,
      having: fragment("bool_and(? = 'no')", r.status),
      select: r.member_key
    )
    |> Repo.all()
    |> Enum.reject(&MapSet.member?(hosts, &1))
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  @doc """
  Member keys that have answered at all (so not_responded = roster minus
  these). Joining the waitlist IS an answer – "I want to come" – so the
  people waiting are in it: a waitlisted runner sat under "No answer" with a
  Nudge, and in "2 haven't answered" on the card that also said "1 waiting"
  (WALK-LOG Journey 38, Found broken 7).
  """
  def responded_keys(build_id) do
    answered = from(r in Rsvp, where: r.build_id == ^build_id, select: r.member_key) |> Repo.all()
    build = Autogenesis.Sandbox.get_build(build_id)
    # WALKS-37-40-PLAN §3: so is taking something on – the marshal who isn't
    # running is helping, not someone who never answered.
    helping = if build, do: build |> Autogenesis.Helping.holders() |> Map.keys(), else: []
    Enum.uniq(answered ++ waiting_keys(build || build_id) ++ helping)
  end

  @doc """
  THE LINE COMES FIRST (WALK-LOG Journey 38, Found broken 2). How many people
  wait for the whole event AHEAD of `member_key` – everyone in line when they
  are not in it. A spot that opens is theirs before it is a newcomer's: a
  runner dropped out, the card said "1 spot left · 1 waiting", and somebody
  who had never been in line took it with Going, while the runner first in
  line was told on race morning she was still #1. Somebody waiting only for
  certain days is left to the days' own check.
  """
  def waiting_ahead(build_id, ast, member_key) when is_integer(build_id) and is_map(ast) do
    case waitlist_collection(ast) do
      nil ->
        0

      coll ->
        key = to_string(member_key)

        build_id
        |> waitlist_rows(coll)
        |> Enum.filter(&(Autogenesis.DayCapacity.waited_days(&1) == []))
        |> Enum.map(&to_string(&1["customer_token"] || &1["created_by"] || ""))
        |> Enum.take_while(&(&1 != key))
        |> length()
    end
  rescue
    _ -> 0
  end

  def waiting_ahead(_, _, _), do: 0

  @doc "The member keys on the event's waitlist (the page's own or the platform's)."
  def waiting_keys(build_id) when is_integer(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = build -> waiting_keys(build)
      _ -> []
    end
  end

  def waiting_keys(%{id: build_id, raw_code: raw}) when is_integer(build_id) do
    with {:ok, %{} = ast} <- Jason.decode(raw || ""),
         coll when is_binary(coll) <- waitlist_collection(ast) do
      build_id
      |> waitlist_rows(coll)
      |> Enum.map(&to_string(&1["customer_token"] || &1["created_by"] || ""))
      |> Enum.reject(&(&1 == ""))
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  def waiting_keys(_), do: []

  @doc """
  The hosts as member keys – the owner and the co-hosts. A host's own
  answer on their own event is noise, so nothing that counts or chases "who
  hasn't answered" includes them (UX-AUDIT-2 H3: the desk said "1 hasn't
  answered" about the host, and the auto-chase chased them).
  """
  # A build in hand is never re-read for its owner: the desk and the sweeper
  # pass the row they already have.
  def host_keys(%{id: id, owner_id: owner}) when is_integer(id) do
    ([owner] ++ Autogenesis.Sandbox.cohost_user_ids(id))
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.map(&to_string/1)
  rescue
    _ -> []
  end

  def host_keys(build_id) when is_integer(build_id) do
    case Repo.one(from b in Build, where: b.id == ^build_id, select: %{id: b.id, owner_id: b.owner_id}) do
      %{} = build -> host_keys(build)
      _ -> []
    end
  end

  def host_keys(_), do: []

  @doc """
  UX-AUDIT-2 H3 — WHO A CHASE IS FOR: everyone on the guest list who has not
  answered, PLUS the email invitees who have not opened their invitation
  (`Unopened.email_invitees/1`, reached through the participant path with
  their claim-code link), MINUS the hosts. The one population behind the
  "not_responded" blast audience, the host's Nudge and the automatic chase,
  so "Nudge them" reaches the people the host means.
  """
  def chase_keys(build_id) when is_integer(build_id) do
    responded = MapSet.new(responded_keys(build_id))
    build_id |> chaseable() |> Enum.reject(&MapSet.member?(responded, &1))
  rescue
    _ -> []
  end

  def chase_keys(_), do: []

  @doc """
  EVERYBODY A CHASE MAY REACH WHO HAS NOT ANSWERED, BY NAME.

  THE ONE DEFINITION of "hasn't answered" (UX-AUDIT-8 M1). It lived in
  `EventBrief` alone, so the DESK read it and `payload/5` – what the RSVP
  block, the composer, the chase sheet and the chat's audience picker all
  read – kept its own arithmetic over the roster. The two disagreed in both
  directions at once: the roster counts the HOST and their co-hosts, whom no
  chase ever mails, and it cannot see the people whose invitation is still
  unopened, whom every chase does. A host reading "4 haven't answered" could
  tap Nudge and reach two – two of the four were themselves, and the two most
  in need of chasing were in the send and not in the number.

  The number is not a label. It is the host's decision about whether chasing
  is worth doing, and it is the reach printed on the Send button beside it.

  Same list, same count, same send: `chase_keys/1` is the key-only reading of
  this function for the send path, `payload/5` counts it, and the desk names
  it. `answered` is the keys that have answered at all, which every caller
  already holds – so this adds no read to a caller that has the rows.
  """
  def outstanding_people(build, answered, members \\ nil) do
    build_id = build.id
    answered = if is_struct(answered, MapSet), do: answered, else: MapSet.new(answered || [])
    known = known_people(build, members)
    hosts = MapSet.new(host_keys(build))

    # AND THE PEOPLE WHOSE INVITATION IS STILL UNOPENED (audit review, Sep 19
    # 2026). They are on no roster – `list_joined/1` excludes the "pending:"
    # rows deliberately – while `chase_keys/1`, what the Nudge beside the
    # number actually sends to, has always reached them through
    # `Unopened.email_invitees/1`. So an imported list read "12 haven't
    # answered · Nudge" and mailed 142.
    #
    # AND THE UNSUBSCRIBED ARE IN IT (owner, Sep 19 2026): an opt-out is a
    # guest's own decision applied at the SEND, never a subtraction from a list
    # the host reads.
    #
    # `Participants.list/1` reads through an open ReadScope, so on the join
    # path - where `roster_members/1` has already asked for it - this is free.
    #
    # The NAMES here never reach a guest (`GuestPrivacy` strips the list and
    # leaves the count), which is what lets an invitee's own address stand in
    # for a name they have not given yet.
    unopened =
      build_id
      |> Autogenesis.Participants.list()
      |> Enum.filter(fn p ->
        is_binary(p.token) and String.starts_with?(p.token, "pending:") and
          is_binary(p.email) and p.email != "" and
          is_nil(p.email_failed_at)
      end)
      |> Enum.map(&%{key: to_string(&1.token), name: blank_to_nil(&1.name) || blank_to_nil(&1.email) || "Invited"})

    # The waitlist is an answer (`responded_keys/1`). Read off the build in
    # hand – the sweep hands this the row and must not read it again.
    waiting = MapSet.new(waiting_keys(build))
    # WALKS-37-40-PLAN §3: and so is something they took on (`Helping`).
    helping = Autogenesis.Helping.keys(build)

    (known ++ unopened)
    |> Enum.reject(
      &(MapSet.member?(answered, &1.key) or MapSet.member?(hosts, &1.key) or MapSet.member?(waiting, &1.key) or
          MapSet.member?(helping, &1.key))
    )
    |> Enum.uniq_by(& &1.key)
  rescue
    _ -> []
  end

  # Everybody on the guest list, by name.
  #
  # `members` IS that population, already read: a caller holding the roster -
  # `payload/5` builds it one line earlier - hands it over instead of making
  # the same two reads again, which is what keeps this affordable on the RSVP
  # WRITE path, where every change broadcasts a fresh payload and no ReadScope
  # is open to absorb them. It is a shortcut to the same rows and never a
  # second definition: `audience_user_ids/1` (behind the roster) and
  # `list_collaborator_users/1` (behind the read) are both owner +
  # collaborators.
  #
  # WHO THE HOSTS ARE IS NOT TAKEN FROM IT. The roster carries `is_owner` and
  # `is_cohost`, and reading them here would make the one subtraction that
  # matters depend on the SHAPE OF A CALLER'S MAP - a caller that builds the
  # list by hand, as two tests and `settle_up` do, would silently put the host
  # back in the number. `host_keys/1` is the platform's answer and the only one
  # `chase_keys/1` uses, so it is the one used here; `cohost_user_ids/1` reads
  # through an open ReadScope, so on the join path it costs nothing.
  defp known_people(_build, members) when is_list(members),
    do: Enum.map(members, &%{key: to_string(&1["user_id"]), name: &1["signature_name"] || "Guest"})

  defp known_people(build, _members) do
    build_id = build.id

    accounts =
      build_id
      |> Autogenesis.Sandbox.list_collaborator_users()
      |> Enum.map(&%{key: to_string(&1.id), name: Autogenesis.Accounts.User.signature_name(&1)})

    guests =
      build_id
      |> Autogenesis.Participants.list_joined()
      |> Enum.map(&%{key: to_string(&1.token), name: Map.get(&1, :signature_name) || &1.name || "Guest"})

    accounts ++ guests
  end

  defp blank_to_nil(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s
    end
  end

  defp blank_to_nil(_), do: nil

  @doc """
  UX-AUDIT-5 M3 – the same population as `chase_keys/1`, minus the people who
  have already voted rather than minus the people who answered the RSVP.
  On a date-to-be-picked event the vote IS the answer, so this is who "7
  haven't picked" means and who its Nudge – and Mimi's chase – reaches.

  EVERY OPEN VOTE (MESSAGES-PLAN, Sep 25 2026): the date, this round's day
  or the place – whichever the platform is running (`Scheduling.
  open_votes_voters/2`). Somebody who has not voted in one of them is who
  "haven't voted" means; with none open it is nobody.
  """
  def not_voted_keys(build_id) when is_integer(build_id) do
    case Autogenesis.Scheduling.open_votes_voters(Autogenesis.Sandbox.get_build!(build_id)) do
      [] ->
        []

      sets ->
        not_voted_keys(build_id, voted_everywhere(sets))
    end
  rescue
    _ -> []
  end

  def not_voted_keys(_), do: []

  # Who voted in EVERY open vote – everybody else has one still to do.
  defp voted_everywhere([first | rest]), do: Enum.reduce(rest, first, &MapSet.intersection/2)

  defp vote_possible?(build) do
    Map.get(build, :lifecycle) == "tbd" or Autogenesis.GroupPicks.round_vote?(build) or
      Autogenesis.GroupPicks.place_vote?(build)
  rescue
    _ -> false
  end

  # nil when no vote is open; else how many haven't voted.
  defp open_not_voted(build) do
    case Autogenesis.Scheduling.open_votes_voters(build) do
      [] -> nil
      sets -> length(not_voted_keys(build.id, voted_everywhere(sets)))
    end
  rescue
    _ -> nil
  end

  @doc """
  WHO HASN'T VOTED ON THE PLACE, while the group picks it (owner, Sep 25
  2026: the place vote asks like the date vote) – the chase population minus
  the place's voters. `[]` when no place vote is open.
  """
  def not_voted_place_keys(build_id) when is_integer(build_id) do
    case Autogenesis.Scheduling.place_vote_voters(Autogenesis.Sandbox.get_build!(build_id)) do
      %MapSet{} = voters -> not_voted_keys(build_id, voters)
      _ -> []
    end
  rescue
    _ -> []
  end

  def not_voted_place_keys(_), do: []

  @doc """
  Who hasn't voted in the DAY votes (the date, this round's day) – what the
  date vote's asks reach. `[]` when neither is open.
  """
  def not_picked_day_keys(build_id) when is_integer(build_id) do
    case Autogenesis.Scheduling.day_votes_voters(Autogenesis.Sandbox.get_build!(build_id)) do
      [] -> []
      sets -> not_voted_keys(build_id, voted_everywhere(sets))
    end
  rescue
    _ -> []
  end

  def not_picked_day_keys(_), do: []

  @doc "`not_voted_keys/1` for a caller already holding the voters (the desk)."
  def not_voted_keys(build_id, %MapSet{} = voters) when is_integer(build_id) do
    build_id |> chaseable() |> Enum.reject(&MapSet.member?(voters, &1))
  rescue
    _ -> []
  end

  # Everybody a chase may reach: the guest list, plus the email invitees who
  # never opened their invitation, minus the hosts.
  defp chaseable(build_id) do
    hosts = MapSet.new(host_keys(build_id))

    accounts = Autogenesis.Sandbox.list_collaborator_users(build_id) |> Enum.map(&to_string(&1.id))
    tokens = Autogenesis.Participants.list_joined(build_id) |> Enum.map(& &1.token)
    unopened = Autogenesis.Unopened.email_invitees(build_id) |> Enum.map(& &1.token)

    (accounts ++ tokens ++ unopened)
    |> Enum.uniq()
    |> Enum.reject(&MapSet.member?(hosts, &1))
  end

  @doc """
  Is the event still taking answers?

  Closed by the host's switch, the deadline passing (owner's day), the event
  being called off, a series running its course, or the event having simply
  HAPPENED — see `close_reason/2`, which is the one place all five live.

  Capacity is separate and deliberately not here: a "no"/"maybe" is still
  accepted at a full event (only "going" fills spots), which `full?/2`
  distinguishes for the channel.
  """
  def open?(%Build{} = build, today \\ nil) do
    is_nil(close_reason(build, today))
  end

  @doc """
  WHY it is closed: `"cancelled" | "ended" | "over" | "deadline" | "host"`, or
  nil while it is open.

  One function rather than a predicate plus a guess, because the page has to
  SAY something — "RSVPs closed at the deadline" was shown for every reason
  there is, including to a guest of an event that simply happened and never
  had a deadline at all. Same argument as `details.locked` reporting whether
  it is the gate or a pending reveal holding the address.

  Ordered by which fact is most worth telling somebody. A host who closed
  answers a week ago AND whose event has since happened is told the event has
  happened, because that is the more useful of two true things.
  """
  def close_reason(%Build{} = build, today \\ nil) do
    # The event's own day, like the page: in UTC an evening event in the
    # Americas stopped taking answers while it was still going.
    today = today || Autogenesis.Occurrence.event_today(build)

    cond do
      # ANNOUNCE-PLAN §3: a called-off event takes no more answers. Not a
      # separate switch — the host's `rsvp_closed` stays exactly as they left
      # it, so putting the event back on reopens whatever was true before.
      not is_nil(build.cancelled_at) ->
        "cancelled"

      # SERIES-END: a series that has run its course. This was the clearest
      # place the predicates were not siblings — a finished weekly went on
      # accepting answers to a night that will never happen.
      Autogenesis.Occurrence.ended?(build, today) ->
        "ended"

      # ARCHIVE-PLAN §4.2: and neither does an event that has simply HAPPENED.
      # The same missing-sibling shape one more time: a party last Saturday
      # with no deadline set still took "I'm going". An RSVP is a promise
      # about the future, and offering one for a past event is offering to
      # promise something that already happened — the after page's own
      # participation (a photo, a sticker) is the honest version, and it is
      # something only somebody who was actually there can do.
      #
      # `PagePhase.past?/2` and not a date comparison, so a three-day trip
      # does not close on day one. The host is unaffected: `build_channel`
      # gates on `not by_host? and not open?`, so recording an answer they got
      # by text after the fact is still theirs to do.
      Autogenesis.PagePhase.past?(build, today) ->
        "over"

      deadline_passed?(build.rsvp_deadline, today) ->
        "deadline"

      build.rsvp_closed == true ->
        "host"

      true ->
        nil
    end
  end

  def deadline_passed?(nil, _today), do: false

  def deadline_passed?(deadline, today) when is_binary(deadline) do
    case Date.from_iso8601(String.slice(deadline, 0, 10)) do
      {:ok, d} -> Date.compare(today, d) == :gt
      _ -> false
    end
  end

  def deadline_passed?(_, _), do: false

  @doc """
  UX-AUDIT-5 H2 – must this Going go through the event's Going step?

  The home screen's menu and an invitation's one-tap Going carry a status
  and nothing else. That is right for somebody switching back from Maybe on
  an answer they already gave, and wrong for a FIRST yes on an event whose
  step asks something – the host's questions, dietary and access needs,
  how they're getting there, who they're bringing, which days – because
  every one of those would be skipped, and a required name list with them.

  True when the event's step asks anything AND this person has not already
  been through it: no going/maybe answer stored, or a question they have not
  answered yet (one the host added since). Maybe, Can't and Clear never need
  it. Pure over what the caller already holds – no query.
  """
  def going_step?(build, ast, current) do
    step_asks?(build, ast) and
      (not match?(%{status: s} when s in ["going", "maybe"], current) or
         step_unfinished?(current, ast))
  end

  # HAS THE STEP ITSELF STILL GOT SOMETHING TO SAY TO THEM? (audit review,
  # Sep 19 2026.)
  #
  # It used to be "is any visible question unanswered", which cannot tell a
  # guest who SKIPPED an optional question — a thing the step invites — from
  # one who never saw the step at all. So one skipped optional answer refused
  # every later one-tap Going from the home screen and from an invitation, for
  # good. Now:
  #
  #   * they never finished the step → yes, as before;
  #   * a REQUIRED question is unanswered → yes (the step is how it gets
  #     answered);
  #   * a question exists that the step never put in front of them — the host
  #     added it since → yes, which is what "a question the host added" always
  #     meant;
  #   * otherwise no. Optional means optional.
  defp step_unfinished?(current, ast) do
    questions = Autogenesis.Asks.questions(ast)
    seen = MapSet.new(Map.get(current, :step_keys) || [])

    cond do
      is_nil(Map.get(current, :step_done_at)) ->
        Autogenesis.Asks.missing(current.answers || %{}, questions, current.plus_ones || 0) != []

      Autogenesis.Asks.missing_required(current.answers || %{}, questions, current.plus_ones || 0) != [] ->
        true

      true ->
        Enum.any?(Autogenesis.Asks.missing(current.answers || %{}, questions), &(not MapSet.member?(seen, &1)))
    end
  end

  # Only a page that draws the Rsvp has a Going step to send anybody to –
  # `needs_mode/1` answers "both" for a page with none, which is a default
  # for readers, not a step.
  defp step_asks?(build, ast) when is_map(ast) do
    is_map(event_rsvp_node(ast)) and
      (Autogenesis.Asks.asked?(ast) or needs_mode(ast) != "none" or Autogenesis.Transport.asked?(ast) or
         Autogenesis.Guests.asked?(Autogenesis.Guests.mode(ast)) or Autogenesis.RsvpDays.asked?(build, ast))
  end

  defp step_asks?(_build, _ast), do: false

  @doc "Would this answer push the going headcount past capacity?"
  def full?(%Build{capacity: cap}, counts, wanted_seats, current_seats \\ 0)
      when is_integer(cap) and cap > 0 do
    counts.headcount - current_seats + wanted_seats > cap
  end

  def full?(_build, _counts, _wanted, _current), do: false

  @doc """
  HOW MANY ONE ANSWER BRINGS (WALKS-37-40-PLAN §2): 1 + the plus-ones on
  `member_key`'s going answer to the event itself, else 1. What
  `$context.caller_party` resolves to, so a seat taken at a seating plan
  holds a seat for everyone in the party – read here, never sent by the
  device.
  """
  def party_of(build_id, member_key) when is_integer(build_id) and (is_binary(member_key) or is_integer(member_key)) do
    case get(build_id, to_string(member_key)) do
      %Rsvp{status: "going", plus_ones: n} when is_integer(n) and n > 0 -> 1 + n
      _ -> 1
    end
  rescue
    _ -> 1
  end

  def party_of(_, _), do: 1

  @doc """
  WALK-LOG Journey 32: the seats other guests' chip-ins are holding – going
  answers waiting on their own chip-in (`Payment.waiting_on_it?/2`), this
  member's own row left out. A new hold counts these against the room, so
  two guests are never both asked to pay for the one spot left. Read inside
  `seat_locked/2`, like the counts beside it.
  """
  def held_seats(%Build{} = build, member_key) do
    if Autogenesis.Payment.required?(build) do
      from(r in Rsvp,
        where:
          r.build_id == ^build.id and r.status == "going" and r.approval == "pending" and
            is_nil(r.paid_at) and r.member_key != ^member_key and
            (is_nil(r.item_key) or r.item_key == ""),
        select: coalesce(sum(1 + coalesce(r.plus_ones, 0)), 0)
      )
      |> Repo.one()
      |> to_int()
    else
      0
    end
  end

  @doc """
  THE LAST SEAT (stress pass, Sep 30 2026). Runs `fun` – "is there room?"
  read fresh, then the write that takes the seat – as ONE step per event:
  inside a transaction that first locks the event's row (`FOR UPDATE`, the
  `PendingAdds` pattern; the event row always exists). Two answers for the
  same event queue here, so the second reads the first one's seat.

  Every door that gives somebody a seat checks the room with `full?/4`
  before writing, and each guest's socket is its own process: two guests
  answering Going for the last spot at the same moment both passed the check
  before either had saved – 3 going at a capacity of 2
  (`two_guests_test.exs`). The checks before this stay as the fast answer;
  this is the one that holds.

  `fun` returns `{:ok, value}` or `{:error, reason}` (`:full` by
  convention); so does this.
  """
  def seat_locked(build_id, fun) when is_integer(build_id) and is_function(fun, 0) do
    Repo.transaction(fn ->
      Repo.one!(from(b in Build, where: b.id == ^build_id, select: b.id, lock: "FOR UPDATE"))

      case fun.() do
        {:ok, value} -> value
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # ── writes ─────────────────────────────────────────────────────────────────

  @doc """
  Set (upsert) a member's answer. `attrs`: %{"status", "plus_ones", "note"}.
  `set_by` is the writer's member key (the member themselves, or a host).
  Returns {:ok, rsvp} | {:error, changeset}.

  EVERY FIELD IS WRITTEN ONLY WHEN THE CALLER SENT IT – status, party size
  and note included (UX-AUDIT-5 H1/H2). They used to be written always, so a
  write that carried only `answers` set the status to nil and was refused
  (answering a question after saying yes never saved), and a Going from the
  home screen or a host's "Going for them" reset a +2 to +0 and erased the
  note. A NEW row still needs a status; the changeset says so.
  """
  def set(build_id, member_key, attrs, set_by \\ nil)
      when is_integer(build_id) and is_binary(member_key) and is_map(attrs) do
    item_key = item_key_of(attrs)

    params = %{
      "build_id" => build_id,
      "member_key" => member_key,
      "item_key" => item_key,
      "set_by" => set_by || member_key
    }

    params = if Map.has_key?(attrs, "status"), do: Map.put(params, "status", attrs["status"]), else: params
    params = if Map.has_key?(attrs, "note"), do: Map.put(params, "note", attrs["note"]), else: params

    params =
      case attrs["plus_ones"] do
        n when is_integer(n) -> Map.put(params, "plus_ones", max(n, 0))
        s when is_binary(s) -> Map.put(params, "plus_ones", max(String.to_integer(String.trim(s)), 0))
        _ -> params
      end

    params = if Map.has_key?(attrs, "approval"), do: Map.put(params, "approval", attrs["approval"]), else: params
    # TEAMS: only when the writer sent it, like needs ("" clears it).
    params = if Map.has_key?(attrs, "team"), do: Map.put(params, "team", attrs["team"]), else: params
    # Needs ride only when the writer sent them (a host's "answer for them"
    # without needs must not wipe what the guest confirmed).
    params = if Map.has_key?(attrs, "needs"), do: Map.put(params, "needs", attrs["needs"] || %{}), else: params

    # PHASE-PLAN §2: same rule as needs — only when the writer sent it, so a
    # host answering FOR someone never wipes how that guest said they were
    # getting there. "" clears it back to unanswered.
    params =
      if Map.has_key?(attrs, "transport") do
        mode = to_string(attrs["transport"] || "")

        params
        |> Map.put("transport", if(Autogenesis.Transport.valid?(mode), do: mode, else: nil))
        |> Map.put(
          "spare_seats",
          if(mode == "driving", do: Autogenesis.Transport.clamp_seats(attrs["spare_seats"]), else: 0)
        )
      else
        params
      end

    # P2P-PLAN §2: the guest's consent to be named to the others sorting lifts.
    # Same rule as transport itself — only touched when the client sent it, so a
    # host answering FOR somebody can never turn it on for them, which is the
    # whole point of it being consent.
    params =
      if Map.has_key?(attrs, "share_transport") do
        Map.put(params, "share_transport", attrs["share_transport"] == true)
      else
        params
      end

    # VIRTUAL-PLAN §M4: same rule once more. A host answering FOR someone must
    # not wipe which way that guest said they were coming, and an older client
    # that sends no `mode` leaves the column alone. "" clears it to unsaid.
    #
    # NOT gated on the event being hybrid here: the gate belongs where the
    # question is ASKED (the client draws four buttons only when `channel` is
    # hybrid, and `Cohort.summary/1` only counts what it can read). A write
    # path that also re-derived the gate would be a second definition of when
    # this event asks, and the two would drift.
    params =
      if Map.has_key?(attrs, "mode") do
        mode = to_string(attrs["mode"] || "")
        Map.put(params, "mode", if(Autogenesis.Cohort.valid?(mode), do: mode, else: nil))
      else
        params
      end

    # ASKS-PLAN §1: same rule again — only when the writer sent them. The
    # values arrive already coerced against the page's declaration, so this
    # merge stays dumb on purpose.
    params = if Map.has_key?(attrs, "answers"), do: Map.put(params, "answers", attrs["answers"] || %{}), else: params

    # GUESTS §1: and once more for the named plus-ones. Same rule for the same
    # reason — a host answering FOR someone, or an older client, must never
    # wipe the names a guest already gave. They arrive already normalized
    # against the page's declaration, so this merge stays dumb on purpose.
    params = if Map.has_key?(attrs, "guests"), do: Map.put(params, "guests", attrs["guests"] || []), else: params

    # UX-AUDIT-5 L4: the bigger party an already-admitted guest asked for.
    # Server-built only (`write_rsvp/6`, the host's decision); nil clears it.
    params = if Map.has_key?(attrs, "plus_ones_asked"), do: Map.put(params, "plus_ones_asked", attrs["plus_ones_asked"]), else: params

    # THE GOING STEP WAS COMPLETED, and what it asked (audit review, Sep 19
    # 2026). Server-built only, in `write_rsvp/6`, from the step's own payload.
    params = if Map.has_key?(attrs, "step_done_at"), do: Map.put(params, "step_done_at", attrs["step_done_at"]), else: params
    params = if Map.has_key?(attrs, "step_keys"), do: Map.put(params, "step_keys", attrs["step_keys"]), else: params

    # MULTIDAY-PLAN §4: and the days of a several-day event, under the same
    # rule — only when the writer sent them, already normalized against the
    # span (RsvpDays.normalize/2), so a host answering for someone or an older
    # client never wipes a guest's "days 1 and 2".
    params = if Map.has_key?(attrs, "days"), do: Map.put(params, "days", attrs["days"] || []), else: params

    result =
      case get(build_id, member_key, item_key) do
        nil -> %Rsvp{} |> Rsvp.changeset(params) |> stamp_status_at(attrs) |> Repo.insert()
        %Rsvp{} = row -> row |> Rsvp.changeset(params) |> stamp_status_at(attrs) |> Repo.update()
      end

    # ASKING-PLAN §7: an answer the person gave themselves within two days of
    # one of Mimi's asks – the number the ask schedule is tuned from.
    if match?({:ok, _}, result) and Map.has_key?(attrs, "status") and (set_by || member_key) == member_key,
      do: answered_after_ask(build_id, member_key, attrs["status"])

    result
  rescue
    ArgumentError -> {:error, :invalid_plus_ones}
  end

  @ask_window_hours 48

  defp answered_after_ask(build_id, member_key, status) do
    with %DateTime{} = asked <- Autogenesis.AutoChase.last_asked(build_id, member_key),
         hours when hours >= 0 and hours <= @ask_window_hours <- div(DateTime.diff(DateTime.utc_now(), asked, :second), 3600) do
      Autogenesis.Funnel.track("ask_answered", %{build_id: build_id, props: %{"status" => to_string(status), "hours_after" => hours}})
    end

    :ok
  rescue
    _ -> :ok
  end

  # UX-AUDIT-5 M2: WHEN the status was last set, only when a status was SENT
  # – the guest answering again (any answer, any door) or a host answering
  # for them. That is what clears "said before the move" (`DayMove`); a write
  # carrying only answers, a note or the days leaves it where it was. Server
  # clock, never a client's (`status_at` is not in the cast).
  defp stamp_status_at(changeset, attrs) do
    if Map.has_key?(attrs, "status"),
      do: Ecto.Changeset.put_change(changeset, :status_at, DateTime.utc_now() |> DateTime.truncate(:second)),
      else: changeset
  end

  @doc """
  UX-AUDIT-3 M7 — a HOST ticks whether somebody has paid. The one writer of
  `paid_at` (a guest's own answer can never set it). The event answer only,
  never a session's. `{:ok, rsvp}` | `{:error, :not_found}`.
  """
  def set_paid(build_id, member_key, paid?) when is_integer(build_id) and is_binary(member_key) and is_boolean(paid?) do
    case get(build_id, member_key) do
      %Rsvp{} = row ->
        row
        |> Ecto.Changeset.change(paid_at: if(paid?, do: DateTime.utc_now() |> DateTime.truncate(:second)))
        |> Repo.update()

      nil ->
        {:error, :not_found}
    end
  end

  @doc """
  The going, admitted answers nobody has ticked paid – the `unpaid` audience,
  the desk's "haven't paid" count and the door's "not paid".
  """
  def unpaid_keys(build_id) when is_integer(build_id) do
    from(r in Rsvp,
      where:
        r.build_id == ^build_id and r.item_key == "" and r.status == "going" and is_nil(r.paid_at) and
          (is_nil(r.approval) or r.approval == "approved"),
      select: r.member_key
    )
    |> Repo.all()
  end

  def unpaid_keys(_), do: []

  @doc """
  Payment on this answer set, for the brief: `%{paid, unpaid}` over the going,
  admitted answers – nil when the event has no price, because nobody owes
  anything there and "0 paid" would be a question the host never asked.
  """
  def payments(build, rows) when is_list(rows) do
    if priced?(build) do
      going = Enum.filter(rows, &(&1.status == "going" and (&1.item_key || "") == "" and admitted?(&1)))
      paid = Enum.count(going, &(not is_nil(Map.get(&1, :paid_at))))
      %{paid: paid, unpaid: length(going) - paid}
    end
  end

  def payments(_, _), do: nil

  @doc """
  Does this event ask anybody for money – a price, or chip-in (SETTINGS-PLAN
  §4, which may leave the amount to each guest)? Where the host's Paid tick
  is offered and read.
  """
  def priced?(build) do
    Autogenesis.Payment.chip_in?(build) or
      case Map.get(build, :cost_per_person) do
        %Decimal{} = d -> Decimal.compare(d, 0) == :gt
        n when is_number(n) -> n > 0
        _ -> false
      end
  end

  @doc "The session key an attrs map names (\"item\"), \"\" for the event."
  def item_key_of(%{"item" => k}) when is_binary(k), do: k |> String.trim() |> String.slice(0, 80)
  def item_key_of(_), do: ""

  @doc """
  The host's decision on a pending answer: "approved" | "declined". Returns
  {:ok, rsvp} | {:error, :not_found | changeset}.
  """
  def set_approval(build_id, member_key, decision) when decision in ~w(approved declined pending) do
    case get(build_id, member_key) do
      nil -> {:error, :not_found}
      %Rsvp{} = row -> row |> Rsvp.changeset(%{"approval" => decision}) |> Repo.update()
    end
  end

  @doc "The host stopped gating: every pending answer is admitted."
  def approve_all_pending(build_id) when is_integer(build_id) do
    from(r in Rsvp, where: r.build_id == ^build_id and r.approval == "pending")
    |> Repo.update_all(set: [approval: "approved", updated_at: DateTime.utc_now() |> DateTime.truncate(:second)])

    :ok
  end

  @doc """
  SETTINGS-PLAN §5: the approval gate went and the chip-in gate stays – every
  pending answer is admitted EXCEPT a going one nobody has ticked as paid,
  which is exactly what chip-in still holds.
  """
  def approve_pending_but_unpaid(build_id) when is_integer(build_id) do
    from(r in Rsvp,
      where: r.build_id == ^build_id and r.approval == "pending" and (r.status != "going" or not is_nil(r.paid_at))
    )
    |> Repo.update_all(set: [approval: "approved", updated_at: DateTime.utc_now() |> DateTime.truncate(:second)])

    :ok
  end

  @doc "Remove a member's answer (they're back to not-responded) – for the event, or one session."
  def clear(build_id, member_key, item_key \\ "")

  def clear(build_id, member_key, item_key) when is_integer(build_id) and is_binary(member_key) do
    key = item_key || ""

    from(r in Rsvp, where: r.build_id == ^build_id and r.member_key == ^member_key and r.item_key == ^key)
    |> Repo.delete_all()

    :ok
  end

  @doc """
  A participant claimed their identity on a new device: carry the answer to
  the new token (mirrors build_channel's migrate_member_role).
  """
  def migrate_key(build_id, old_key, new_key)
      when is_integer(build_id) and is_binary(old_key) and is_binary(new_key) and old_key != new_key do
    # If the new device already answered, its answer wins (it's newer).
    if get(build_id, new_key) do
      clear(build_id, old_key)
    else
      from(r in Rsvp, where: r.build_id == ^build_id and r.member_key == ^old_key)
      |> Repo.update_all(set: [member_key: new_key])
    end

    # A standing "every week" is the same person's, so it moves with them.
    Autogenesis.StandingRsvps.migrate(build_id, old_key, new_key)

    # …and so does their arrival (F57, Journey 58): an answer that moves
    # without it leaves the person "here" under a key nobody holds.
    Autogenesis.CheckIns.migrate_key(build_id, old_key, new_key)

    :ok
  end

  def migrate_key(_, _, _), do: :ok

  @doc "Flip the host's close switch. Returns {:ok, build} | {:error, term}."
  def set_closed(build_id, closed?) when is_boolean(closed?) do
    build = Repo.get!(Build, build_id)

    build
    |> Build.details_changeset(%{rsvp_closed: closed?})
    |> Repo.update()
  end

  # ── the headcount mirror (HOST-PLAN §1c, the date_target pattern) ──────────

  @doc """
  Every seeded top-level state key an Rsvp node names in "headcount_target".
  Mirrors build_channel's date_poll_targets/1 and the validator's
  rsvp_targets/1 — the platform writes exactly these.
  """
  def headcount_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_targets()
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  def headcount_targets(_), do: []

  @doc "Every seeded top-level state key an Rsvp names in `needs_target` (the counts mirror)."
  def needs_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_need_targets()
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  def needs_targets(_), do: []

  @doc """
  Every seeded top-level state key an Rsvp names in `guests_target` — the
  attending roster mirror (GUESTS §1). Platform-written, like the four above.
  """
  def guests_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_guest_targets()
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  def guests_targets(_), do: []

  @doc """
  Every seeded top-level state key an Rsvp names in `transport_target`.

  The third counts mirror, and it exists for the same reason the first two do:
  the platform asks the transport question, so the platform owns the answer —
  and without a target the answers were collected and the PAGE could never read
  them back. "Who is driving" is the headline question of a trip, and until this
  it was answerable on the host's desk and nowhere else.

  COUNTS ONLY, never a name — `Transport.people/2` is the host's read and stays
  the host's. Same boundary as `needs_target`, for the same reason.
  """
  def transport_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_transport_targets()
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  def transport_targets(_), do: []

  @doc """
  Every seeded top-level state key an Rsvp names in `mode_target`.

  VIRTUAL-PLAN §M4, and the same bridge as the four above: the platform asks
  which way you are coming, so the platform owns the answer, and without a
  target the split would live on the host's desk and nowhere the PAGE could
  draw it. "18 in the room · 40 on the link" is a headline a hybrid event
  wants at the top, and it is a declarable pulse through this key.

  COUNTS ONLY, never a name — `Cohort.people/2` is the host's read and stays
  the host's. Same boundary as `needs_target` and `transport_target`, for the
  same reason.
  """
  def mode_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_mode_targets()
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  def mode_targets(_), do: []

  @doc """
  The counts an Rsvp mirrors into its `mode_target`. Seats, not answers — see
  `Autogenesis.Cohort`. Takes ALL rows: the population rule (admitted, going)
  lives in one place, in `Cohort.summary/1`.
  """
  def mode_counts(rows) when is_list(rows),
    do: Autogenesis.Cohort.target_value(Autogenesis.Cohort.summary(rows))

  def mode_counts(_), do: %{}

  @doc """
  The counts an Rsvp mirrors into its `transport_target`, from the rows that are
  actually COMING — a "no" is not a lift problem and a pending approval is not
  in yet, which is the filtering `Transport.summary/1` asks the caller to do.

  PUBLIC because these five key names are a contract with the page: the doctrine
  teaches them, a binding reads them, and a test holds this against both. Named
  for what a host would say out loud rather than for the fields underneath
  (`need_ride` and `spare_seats`, not `need` and `seats`).
  """
  def transport_counts(rows) when is_list(rows) do
    s =
      rows
      |> Enum.filter(&(admitted?(&1) and &1.status in ["going", "maybe"]))
      |> Autogenesis.Transport.summary()

    %{
      "driving" => s.driving,
      "need_ride" => s.need,
      "spare_seats" => s.seats,
      "short" => s.short,
      "answered" => s.answered
    }
  end

  def transport_counts(_), do: %{}

  @doc """
  Every seeded top-level state key an Rsvp names in `asks_target`.

  The fourth counts mirror. An ask's tally is the organizer's by default and
  stays that way — this only ever carries the questions THEY marked
  `show_tally`, which is the one case where the page may say what its own
  question found out ("31 walking · 12 just donating" on a fundraiser whose
  whole point is that number).
  """
  def asks_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_asks_targets()
    |> Enum.uniq()
    |> Enum.filter(&(&1 in seeded))
  end

  def asks_targets(_), do: []

  defp collect_asks_targets(%{"type" => "Rsvp"} = node) do
    own =
      case session_scoped?(node) && Map.get(node, "asks_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_asks_targets(v) end)
  end

  defp collect_asks_targets(%{} = m),
    do: Enum.flat_map(m, fn {_k, v} -> collect_asks_targets(v) end)

  defp collect_asks_targets(l) when is_list(l),
    do: Enum.flat_map(l, &collect_asks_targets/1)

  defp collect_asks_targets(_), do: []

  @doc """
  The published tallies an Rsvp mirrors into its `asks_target`: `%{key => tally}`
  for the questions the host chose to show, over the rows that are coming.

  Nothing here can carry a name — `Asks.page_tallies/2` builds from `tally/2`,
  and `people/3` (who said what) is not on this path at all.
  """
  def asks_counts(rows, ast) when is_list(rows) and is_map(ast) do
    rows
    |> Enum.filter(&(admitted?(&1) and &1.status in ["going", "maybe"]))
    |> Autogenesis.Asks.page_tallies(Autogenesis.Asks.questions(ast))
  end

  def asks_counts(_, _), do: %{}

  defp collect_transport_targets(%{"type" => "Rsvp"} = node) do
    own =
      case session_scoped?(node) && Map.get(node, "transport_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_transport_targets(v) end)
  end

  defp collect_transport_targets(%{} = m),
    do: Enum.flat_map(m, fn {_k, v} -> collect_transport_targets(v) end)

  defp collect_transport_targets(l) when is_list(l),
    do: Enum.flat_map(l, &collect_transport_targets/1)

  defp collect_transport_targets(_), do: []

  # Event-level only, exactly like the transport collector: which way you are
  # coming is a fact about getting to the EVENT, not about turning up to one
  # session of it.
  defp collect_mode_targets(%{"type" => "Rsvp"} = node) do
    own =
      case session_scoped?(node) && Map.get(node, "mode_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_mode_targets(v) end)
  end

  defp collect_mode_targets(%{} = m),
    do: Enum.flat_map(m, fn {_k, v} -> collect_mode_targets(v) end)

  defp collect_mode_targets(l) when is_list(l),
    do: Enum.flat_map(l, &collect_mode_targets/1)

  defp collect_mode_targets(_), do: []

  @doc """
  Every seeded top-level state key a PER-SESSION Rsvp names in `sessions_target`.

  The exact inverse of the four collectors above, and deliberately so. A
  `for`-scoped Rsvp is attendance at ONE occurrence, so it may not carry an
  event-level target — but the number it *does* own had no route at all: the
  per-session counts existed in the payload and the component drew them, and a
  page could not say "4 are in for the Nightcap" in its own words.

  WHY A TARGET KEY RATHER THAN A PUBLISHED `$rsvp` NAMESPACE, since that was
  the obvious answer: the house rule is that `$context.event` carries the
  host's DECLARATIONS and a target key carries MEASURED state. A count is a
  measurement. Publishing it as a read-only namespace would also have given
  the event's own headcount a second route beside `headcount_target`, and —
  the part that decides it — a value arriving through `$context`-style
  namespace cannot be aggregated by a derived key, whose `source` is a bare
  state key. A number you cannot chart, compare across rounds or join to a row
  is not much of an answer for a page whose whole shape is a list of sessions.
  """
  def sessions_targets(ast) when is_map(ast) do
    seeded =
      case Map.get(ast, "state") do
        %{} = st -> Map.keys(st)
        _ -> []
      end

    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_sessions_targets()
    |> Enum.uniq()
    # SEEDED ONLY, exactly like headcount_targets/1: the page declares the key
    # (an empty list is the right seed) and the platform fills it. A target
    # naming a key the page never declared is a typo, and writing it anyway
    # would put a key in state that nothing renders.
    |> Enum.filter(&(&1 in seeded))
  end

  def sessions_targets(_), do: []

  defp collect_sessions_targets(%{"type" => "Rsvp"} = node) do
    own =
      case not session_scoped?(node) && Map.get(node, "sessions_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_sessions_targets(v) end)
  end

  defp collect_sessions_targets(%{} = m),
    do: Enum.flat_map(m, fn {_k, v} -> collect_sessions_targets(v) end)

  defp collect_sessions_targets(l) when is_list(l),
    do: Enum.flat_map(l, &collect_sessions_targets/1)

  defp collect_sessions_targets(_), do: []

  @doc """
  The per-session counts an Rsvp mirrors into its `sessions_target`: one ROW
  per session that has any answer, `%{"key", "going", "maybe", "no",
  "headcount", "responded"}`, ordered by key.

  A LIST and not a map keyed by session, because a list is what the rest of the
  platform can work with: `array_lookup_field` joins it onto the page's own
  sessions array (the denormalization chain the doctrine already mandates), so
  each row can print its own number, and `array_sum`/`array_max` can read it.
  A map would have needed an index expression the binding grammar does not
  have. NAMES ARE NOT IN IT AND NEVER WILL BE — who is coming to a session is
  the Rsvp component's to draw, through the gate; this is the arithmetic.
  """
  def session_counts(build_id) when is_integer(build_id) do
    build_id
    |> list_items()
    |> Enum.group_by(& &1.item_key)
    |> Enum.reject(fn {key, _} -> key in [nil, ""] end)
    |> Enum.sort_by(fn {key, _} -> key end)
    |> Enum.map(fn {key, rows} ->
      c = counts(rows)

      %{
        "key" => key,
        "going" => c.going,
        "maybe" => c.maybe,
        "no" => c.no,
        "headcount" => c.headcount,
        "responded" => c.responded
      }
    end)
  rescue
    _ -> []
  end

  # A "for"-scoped Rsvp is attendance at ONE occurrence; every *_target mirrors
  # an EVENT-level number (mirror_headcount reads `list/1`, which filters
  # item_key == "" — the event's own rows). Collecting a target off a session
  # row therefore wrote the event's number into a key the page declared for a
  # session, silently and on every session at once. AsksValidator reports the
  # declaration so the builder is told rather than left watching a dead key.
  defp session_scoped?(%{"for" => f}) when is_binary(f) and f != "", do: false
  defp session_scoped?(_), do: true

  defp collect_need_targets(%{"type" => "Rsvp"} = node) do
    own =
      case session_scoped?(node) && Map.get(node, "needs_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_need_targets(v) end)
  end

  defp collect_need_targets(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> collect_need_targets(v) end)
  defp collect_need_targets(l) when is_list(l), do: Enum.flat_map(l, &collect_need_targets/1)
  defp collect_need_targets(_), do: []

  defp collect_guest_targets(%{"type" => "Rsvp"} = node) do
    own =
      case session_scoped?(node) && Map.get(node, "guests_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_guest_targets(v) end)
  end

  defp collect_guest_targets(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> collect_guest_targets(v) end)
  defp collect_guest_targets(l) when is_list(l), do: Enum.flat_map(l, &collect_guest_targets/1)
  defp collect_guest_targets(_), do: []

  defp collect_targets(%{"type" => "Rsvp"} = node) do
    own =
      case session_scoped?(node) && Map.get(node, "headcount_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_targets(v) end)
  end

  defp collect_targets(node) when is_map(node), do: Enum.flat_map(node, fn {_k, v} -> collect_targets(v) end)
  defp collect_targets(list) when is_list(list), do: Enum.flat_map(list, &collect_targets/1)
  defp collect_targets(_), do: []

  @doc """
  Write the going headcount into every declared headcount_target of a
  build's page state (owner-context executor, the same path the DatePoll
  lock-in mirror uses), on the given surface(s). Socket-free so the
  sweeper's deadline close and an epoch rollover can call it too.
  Best-effort: a mirror failure never fails the RSVP write.
  """
  def mirror_headcount(%Build{} = build, surfaces \\ ["internal"]) do
    ast = decode(build.raw_code)
    targets = headcount_targets(ast)
    need_targets = needs_targets(ast)
    ride_targets = transport_targets(ast)
    ask_targets = asks_targets(ast)
    session_targets = sessions_targets(ast)
    guest_targets = guests_targets(ast)
    cohort_targets = mode_targets(ast)

    case {targets, need_targets, ride_targets, ask_targets, session_targets, guest_targets,
          cohort_targets} do
      {[], [], [], [], [], [], []} ->
        :ok

      _ ->
        rows = list(build.id)
        headcount = counts(rows).headcount
        # CARE-PLAN §1: the needs COUNTS ride the same bridge into a seeded map
        # ("needs_target") — never a name, so the page can plan ("2 vegetarian ·
        # 0 veggie mains") without the privacy gate ever mattering here.
        needs =
          rows
          |> Enum.filter(&(admitted?(&1) and &1.status in ["going", "maybe"]))
          |> Enum.map(& &1.needs)
          |> Autogenesis.Needs.aggregate()

        rides = transport_counts(rows)
        # VIRTUAL-PLAN §M4: the hybrid split. Seats, not answers, so the three
        # numbers sum to the headcount the page already shows — which is what
        # lets a page put "18 in the room · 40 on the link" where a plain
        # headcount used to be. Counts only; the names are the host's.
        cohorts = mode_counts(rows)
        answers = asks_counts(rows, ast)
        # The session breakdown reads its OWN rows (item_key != ""), which is
        # exactly the split `list/1` makes for everything above it.
        sessions = if session_targets == [], do: [], else: session_counts(build.id)

        # GUESTS §1: the attending roster, members and the people they are
        # bringing, as ONE list a door list or a name badge can walk.
        #
        # GATED AT WRITE TIME, and this is the load-bearing line: a target key
        # lands in SHARED state, which has no viewer for GuestPrivacy to gate
        # against — so the names are mirrored only on an event whose guest
        # list is open to everyone, and an event that gates its list mirrors
        # an empty one. Fails closed, and it moves the moment the host moves
        # the gate, exactly like the who's-going list itself.
        guests =
          if guest_targets == [] or Autogenesis.GuestPrivacy.list_level(build) != "open" do
            []
          else
            going = Enum.filter(rows, &(admitted?(&1) and &1.status == "going"))
            Autogenesis.Guests.roster(going, member_names(build.id, Enum.map(going, & &1.member_key)))
          end

        action = %{
          "type" => "sequence",
          "steps" =>
            Enum.map(targets, &%{"type" => "update_state", "target" => &1, "value_source" => headcount}) ++
              Enum.map(need_targets, &%{"type" => "update_state", "target" => &1, "value_source" => needs}) ++
              Enum.map(ride_targets, &%{"type" => "update_state", "target" => &1, "value_source" => rides}) ++
              Enum.map(ask_targets, &%{"type" => "update_state", "target" => &1, "value_source" => answers}) ++
              Enum.map(session_targets, &%{"type" => "update_state", "target" => &1, "value_source" => sessions}) ++
              Enum.map(guest_targets, &%{"type" => "update_state", "target" => &1, "value_source" => guests}) ++
              Enum.map(cohort_targets, &%{"type" => "update_state", "target" => &1, "value_source" => cohorts})
        }

        context = %{
          "caller_id" => build.owner_id,
          "build_id" => build.id,
          "is_owner" => true,
          "automation" => true,
          "suppress_triggers" => true,
          "source" => "rsvp",
          "ast" => ast,
          "local_state" => %{},
          "surface" => "internal"
        }

        Enum.each(Enum.uniq(surfaces), fn surface ->
          result =
            Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
              current = if map_size(stored) > 0, do: stored, else: stringify(Map.get(ast, "state", %{}))
              {ns, _effects} = Autogenesis.ActionExecutor.execute(action, current, Map.put(context, "surface", surface))
              {ns, ns}
            end)

          case result do
            {:ok, new_state} ->
              Phoenix.PubSub.broadcast(
                Autogenesis.PubSub,
                "build_#{build.id}",
                {:app_state_changed, surface, new_state}
              )

            _ ->
              :ok
          end
        end)

        :ok
    end
  rescue
    _ -> :ok
  end

  @doc "Clear every answer on a build (an epoch rollover: a new round is a new headcount)."
  def clear_all(build_id) when is_integer(build_id) do
    # The EVENT's answers only: a session's attendance is history for that
    # session, not a round's state.
    from(r in Rsvp, where: r.build_id == ^build_id and r.item_key == "") |> Repo.delete_all()
    :ok
  end

  @doc "A member left (or was removed): every answer of theirs goes, sessions included."
  def clear_member(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    from(r in Rsvp, where: r.build_id == ^build_id and r.member_key == ^member_key) |> Repo.delete_all()
    :ok
  end

  defp decode(json) when is_binary(json) and json != "" do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp stringify(%{} = map), do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)
  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(other), do: other

  # ── projection ─────────────────────────────────────────────────────────────

  @doc """
  Member key → display name, for callers with no roster in hand (the mirror,
  the sweepers, an epoch rollover). `payload/5` takes `members` instead
  because the channel already holds them and a second lookup on every RSVP
  write would be waste — this is the same question asked without a socket.
  """
  def member_names(build_id, keys) when is_integer(build_id) and is_list(keys) do
    keys = keys |> Enum.map(&to_string/1) |> Enum.uniq()
    {ids, tokens} = Enum.split_with(keys, &match?({_, ""}, Integer.parse(&1)))

    accounts =
      case ids do
        [] ->
          %{}

        _ ->
          int_ids = Enum.map(ids, &String.to_integer/1)

          Repo.all(from(u in Autogenesis.Accounts.User, where: u.id in ^int_ids))
          |> Map.new(&{to_string(&1.id), Autogenesis.Accounts.User.signature_name(&1)})
      end

    participants =
      case tokens do
        [] ->
          %{}

        _ ->
          build_id
          |> Autogenesis.Participants.list_joined()
          |> Enum.filter(&(&1.token in tokens))
          # A participant has no `signature_name` field: `.signature_name` raised
          # into the rescue and every guest's name came back empty (UX-AUDIT-2).
          |> Map.new(&{&1.token, Map.get(&1, :signature_name) || &1.name || "Guest"})
      end

    Map.merge(accounts, participants)
  rescue
    _ -> %{}
  end

  def member_names(_, _), do: %{}

  @doc """
  The `rsvp` payload the channel ships at join and on every change — the
  ONLY thing the renderer's Rsvp component reads. `members` is the roster as
  list_members shapes it (user_id + signature_name), so names on the
  who's-going list resolve without another round-trip; `viewer_key` picks
  out `mine`.
  """
  def payload(%Build{} = build, members, viewer_key, today \\ nil, ast \\ nil) do
    today = today || Autogenesis.Occurrence.event_today(build)
    closed = close_reason(build, today)
    rows = list(build.id)
    counts = counts(rows)
    by_key = Map.new(rows, &{&1.member_key, &1})
    name_of = Map.new(members, fn m -> {to_string(m["user_id"]), m["signature_name"] || "Guest"} end)

    # Declined answers are the host's private fact: the guest sees a gentle
    # line (mine.approval), nobody else sees the row at all.
    pending = Enum.filter(rows, &(&1.approval == "pending"))

    # PAST-PLAN §3: on an event ADDED AFTER IT HAPPENED the guest list is the
    # record, so the page's own roster has to read it the way the memory view
    # does — through `Attendance`, which is the one reader. Without this the
    # album said "6 people" while the block under it drew an empty
    # "Who came", which is the two-surfaces-one-night disagreement this whole
    # reader exists to prevent.
    #
    # `members` IS that population already (roster_members/1 builds it from
    # the same audience_user_ids + list_joined), names resolved, so this costs
    # no extra query — and `Attendance.keys/1` subtracts anyone the host
    # recorded a "no" for, which is what keeps set_member_rsvp meaningful.
    retro? = Autogenesis.Attendance.retro?(build)

    # UX-AUDIT-7 H3: WHO IS A REGULAR, AND WHOSE GOING WE WROTE FOR THEM.
    # `set_by: "standing"` has been on the row since "every week" shipped – the
    # platform writing down that it answered on Priya's behalf – and it reached
    # no host surface, so a carried answer was indistinguishable from one
    # somebody gave. That is what made the host's own noticing impossible.
    #
    # Two flags, host-only (`GuestPrivacy.gate_rsvp` strips them for everybody
    # else): being a regular is between the guest and the host, and the fact
    # that the platform answered for somebody is nobody else's business at all.
    # One Store read, shared by every row.
    regulars =
      if Map.get(build, :lifecycle) == "recurring",
        do: Autogenesis.StandingRsvps.keys(build.id),
        else: MapSet.new()

    team_size = Autogenesis.Guests.team_size(ast)

    lists =
      if retro? do
        there = MapSet.new(Autogenesis.Attendance.keys(build), &to_string/1)

        %{
          "going" =>
            members
            |> Enum.filter(&MapSet.member?(there, to_string(&1["user_id"])))
            |> Enum.map(fn m ->
              %{
                "key" => to_string(m["user_id"]),
                "name" => m["signature_name"] || "Guest",
                # Nobody declared a plus-one or a note for last Saturday.
                "plus_ones" => 0,
                "guests" => [],
                "note" => nil
              }
            end)
        }
      else
        rows
        |> Enum.filter(&admitted?/1)
        |> Enum.group_by(& &1.status)
        |> Map.new(fn {status, list} ->
          {status,
           Enum.map(list, fn r ->
             %{
               "key" => r.member_key,
               "name" => Map.get(name_of, r.member_key, "Guest"),
               "plus_ones" => r.plus_ones || 0,
               "guests" => Autogenesis.Guests.names(r),
               "note" => r.note,
               "regular" => MapSet.member?(regulars, r.member_key),
               "carried" => r.set_by == "standing"
             }
             # TEAMS: how this answer reads as a team – its name, else its
             # people ("Mia & Kit"). Only where the RSVP plays in teams.
             |> then(fn row ->
               if team_size,
                 do: Map.put(row, "team", Autogenesis.Guests.team_label(r.team, row["name"], row["guests"])),
                 else: row
             end)
           end)}
        end)
      end

    responded = MapSet.new(Map.keys(by_key))

    # NOBODY IS OUTSTANDING ON A RECORD. Everyone on the guest list has already
    # answered by being there, so an empty list here is the truth rather than a
    # suppression — and it stops the chase reading the whole roster as people
    # who have not replied. (The chase watcher already stands down on a past
    # date; this is the fact underneath it, said once at the source.)
    # UX-AUDIT-8 M1: AND IT IS THE POPULATION THE NUDGE UNDER IT REACHES. This
    # was arithmetic over the roster – which counts the host and cannot see an
    # unopened invitation – while the Send button beside it reached
    # `chase_keys/1`. One reader now answers the count, the list and the send
    # (`outstanding_people/2`), which is the same repair the desk already had.
    not_responded =
      if retro? do
        []
      else
        build
        |> outstanding_people(responded, members)
        |> Enum.map(&%{"key" => &1.key, "name" => &1.name})
      end

    # AND THE NUMBERS FOLLOW THE LIST. Without this the block drew six names
    # under "0 going" — one payload contradicting itself, which is worse than
    # either half alone. Everyone on the record answered by being there, so
    # `responded` is the whole list; an explicit "no" the host recorded stays
    # visible as a "no", because that is a fact somebody entered on purpose.
    counts =
      if retro? do
        there = length(Map.get(lists, "going", []))

        %{
          going: there,
          maybe: 0,
          no: counts.no,
          headcount: there,
          responded: there + counts.no,
          pending: 0
        }
      else
        counts
      end

    # WALK-LOG journey 7: "As a guest – said Going" read "You: Going" over
    # "Nobody has answered yet – be the first." The stand-in's answer exists
    # nowhere (nothing a preview does is written), so it is counted HERE, in
    # the preview's own copy of the payload, the way a guest who said Going
    # sees themselves on the list. No other viewer ever has this key.
    {lists, counts} =
      if viewer_key == "preview:going" and not retro? do
        stand_in = %{"key" => "preview:going", "name" => "You (as a guest)", "plus_ones" => 0, "guests" => [], "note" => nil, "regular" => false, "carried" => false}

        {Map.update(lists, "going", [stand_in], &[stand_in | &1]),
         %{counts | going: counts.going + 1, headcount: counts.headcount + 1, responded: counts.responded + 1}}
      else
        {lists, counts}
      end

    # UX-AUDIT-5 M2: the day moved, and these yeses and maybes came before it
    # (pure over the rows above – no query). Never on a record of the past.
    moved = if retro?, do: nil, else: Autogenesis.DayMove.summary(build, rows, today)

    mine =
      case viewer_key && Map.get(by_key, to_string(viewer_key)) do
        # UX-AUDIT-6 M5: "As a guest – after they say Going" shows the card a
        # guest sees once they have answered, without any answer existing.
        _ when viewer_key == "preview:going" ->
          %{"status" => "going", "plus_ones" => 0, "guests" => [], "note" => nil, "approval" => nil, "paid" => false, "before_move" => false}

        %Rsvp{} = r ->
          %{
            "status" => r.status,
            "plus_ones" => r.plus_ones || 0,
            "guests" => Autogenesis.Guests.names(r),
            # TEAMS: the name their team gave, for the step's prefill.
            "team" => r.team,
            "note" => r.note,
            "approval" => r.approval,
            # UX-AUDIT-5 L4: the bigger party still waiting on a host.
            "plus_ones_asked" => r.plus_ones_asked,
            # UX-AUDIT-6 M3: their own Paid tick, so leaving can remind them
            # (never anybody else's – this is `mine`).
            "paid" => not is_nil(r.paid_at),
            # SETTINGS-PLAN §5: their spot is waiting on their own chip-in,
            # so the card asks for it rather than saying "waiting for the host".
            "chip_in_wait" => Autogenesis.Payment.waiting_on_it?(build, r) and not Autogenesis.GuestPrivacy.approval?(build),
            # UX-AUDIT-5 M2: their yes or maybe came before the day moved –
            # the card asks "Still coming on Saturday?" with one-tap answers.
            "before_move" => is_map(moved) and r.member_key in moved.keys
          }
        _ -> nil
      end

    %{
      "open" => is_nil(closed),
      # Who sees the address / the lists (open | rsvp | approval). The channel
      # strips the lists for a viewer the gate doesn't admit ("lists_locked").
      "privacy" => Map.get(build, :guest_privacy) || "open",
      # …and the LIST gate, which is a different column. The block tells a
      # guest WHY the names are hidden and what would unhide them, and it was
      # reading `privacy` to do it — so an event whose address is open and
      # whose guest list is hosts-only promised "who's going shows once you
      # RSVP", which was never going to happen. Resolved server-side because
      # NULL means "follows the address gate" and only GuestPrivacy knows that.
      "list_level" => Autogenesis.GuestPrivacy.list_level(build),
      # THE LIST'S OWN REVEAL (Sep 27 2026): while it is pending the level
      # above reads `hosts`, and this says WHEN that ends – so the block says
      # "Who's coming shows Fri at 6 PM" rather than "only the hosts", which
      # would read as for ever. nil once it has passed, or with none set.
      "list_reveal_at" =>
        if(Autogenesis.GuestPrivacy.list_revealed?(build), do: nil, else: Map.get(build, :list_reveal_at)),
      # Hosts only (the channel drops it for everyone else).
      # UX-AUDIT-5 L4: and somebody already let in who asked to bring more,
      # with `more` = how many more (nil on an ordinary request).
      # SETTINGS-PLAN §5: `chip_in` marks the ones only their chip-in is
      # holding, so the host's one button is "It arrived – let them in".
      "pending" =>
        Enum.map(pending, fn r ->
          %{
            "key" => r.member_key,
            "name" => Map.get(name_of, r.member_key, "Guest"),
            "status" => r.status,
            "plus_ones" => r.plus_ones || 0,
            "note" => r.note,
            "chip_in" => Autogenesis.Payment.waiting_on_it?(build, r) and not Autogenesis.GuestPrivacy.approval?(build),
            # F56 (Journey 58): their answer HOLDS a seat while it waits for
            # its chip-in – under approval too, where `chip_in` above is off
            # because Approve is the host's door. The sheet reads the room
            # for a holder off the seated heads (their own hold is already
            # inside `spots_left`), or two holders filling two spots both
            # read "Raise spots" and neither could be let in.
            "holds" => Autogenesis.Payment.waiting_on_it?(build, r),
            # WALK-LOG Journey 32: their chip-in arrived while they still wait
            # (the room was full) – the host's sheet says so, never a bare Approve.
            "paid" => not is_nil(r.paid_at)
          }
        end) ++
          (rows
           |> Enum.filter(&(&1.approval == "approved" and is_integer(&1.plus_ones_asked) and (&1.item_key || "") == ""))
           |> Enum.map(fn r ->
             %{
               "key" => r.member_key,
               "name" => Map.get(name_of, r.member_key, "Guest"),
               "status" => r.status,
               "plus_ones" => r.plus_ones || 0,
               "note" => r.note,
               "more" => max(r.plus_ones_asked - (r.plus_ones || 0), 0)
             }
           end)),
      # UX-AUDIT-5 M2: the day moved – the question (in the host's words, for
      # the card), and for HOSTS who said yes or maybe before it and not since
      # (`keys`, `unconfirmed`; `GuestPrivacy.gate_rsvp/3` strips both). nil
      # when it never moved or everybody has answered again.
      "moved" =>
        if(is_map(moved),
          do: %{
            "question" => Autogenesis.DayMove.question(build),
            "day" => moved.day,
            "unconfirmed" => moved.unconfirmed,
            "still" => moved.still,
            "keys" => moved.keys
          }
        ),
      # UX-AUDIT-3 M7: on an event with a price, the member keys a host has
      # ticked as paid. Hosts only (`GuestPrivacy.gate_rsvp/3` strips it);
      # nil on an event without a price, where the tick is not offered.
      "paid" =>
        if(priced?(build),
          do: rows |> Enum.filter(&(not is_nil(&1.paid_at) and (&1.item_key || "") == "")) |> Enum.map(& &1.member_key)
        ),
      "closed_by_host" => build.rsvp_closed == true,
      # …and WHY, so the page can say the true thing rather than naming a
      # deadline that may not exist. nil while it is open.
      "closed_reason" => closed,
      "deadline" => build.rsvp_deadline,
      "capacity" => build.capacity,
      "plus_ones_max" => build.plus_ones_max,
      "counts" => %{
        "going" => counts.going,
        "maybe" => counts.maybe,
        "no" => counts.no,
        "headcount" => counts.headcount,
        "responded" => counts.responded,
        "pending" => counts.pending,
        "not_responded" => length(not_responded),
        # UX-AUDIT-6 M7: the audiences a host writes to by where people stand
        # – how many are waiting for a spot, and (once it has happened) how
        # many came: the answers plus the door's arrivals (`Attendance`).
        "waiting" => if(ast, do: waiting_count(build.id, ast), else: 0),
        "came" => if(retro? or Autogenesis.PagePhase.past?(build), do: length(Autogenesis.Attendance.keys(build)), else: 0),
        # WALK-LOG journey 6: how many came, as HEADS – the memory's and the
        # desk wrap's own number (`Attendance.count/2`: the going headcount
        # plus whoever the door saw beyond it). The card read "6 going · 1
        # maybe" under "here's who came" while the memory said 9. `came`
        # above stays people, because it is who a send reaches.
        "came_total" => if(retro? or Autogenesis.PagePhase.past?(build), do: Autogenesis.Attendance.count(build, counts), else: 0),
        # MESSAGES-PLAN: how many haven't voted in a vote the platform is
        # running (the date, this round's day, the place) – nil while nothing
        # is being voted on, so the composer offers "Haven't voted" only then.
        # Read only on an event that can hold one: the rest pay nothing.
        "not_voted" => if(not retro? and vote_possible?(build), do: open_not_voted(build)),
        # WALK-LOG Journey 32: a seat a chip-in is waiting on is spoken for –
        # the next guest sees the room as full and is offered the waitlist,
        # rather than being asked to pay for a spot someone else is paying for.
        "spots_left" => spots_left(build.capacity, counts.headcount + held_in(build, rows))
      },
      # UX-AUDIT-9 L2 — THE NAMES ARE CAPPED, THE COUNTS ARE NOT.
      #
      # These four lists carry a row per person — name, plus-ones, guest
      # names, note, and for a host the regular/carried flags — and they were
      # built in full on EVERY join, including the host's own, every time they
      # came back to the app. Nothing in the path had a page or a cursor, so
      # the cost of opening an event grew with its size, and it grew fastest
      # for the events this platform is sold for: the restaurant's Friday, the
      # open house, the campus night. The moment it is felt worst is the day
      # of, at the door, on one bar of signal, which is the moment the product
      # can least afford to be slow.
      #
      # THE COUNTS ABOVE ARE AGGREGATES AND STAY EXACT — they are computed
      # over the whole row set, before this. So the page renders the same
      # thing it always did ("18 going"), and what is bounded is the roll of
      # names underneath it. A client comparing the length of one of these
      # against its count knows it is looking at part of a list, and the full
      # one lives where a host goes to read names anyway: the People sheet.
      #
      # `mine` is built separately and is never capped — a guest must always
      # be able to see their own answer, whatever number they joined at.
      "going" => cap_people(Map.get(lists, "going", [])),
      "maybe" => cap_people(Map.get(lists, "maybe", [])),
      "no" => cap_people(Map.get(lists, "no", [])),
      "not_responded" => cap_people(not_responded),
      # How many names each list above will carry at most, so a client can say
      # "showing 50 of 312" without guessing at the server's rule.
      "list_cap" => @list_cap,
      "mine" => mine,
      # NEEDS (CARE-PLAN §1): counts for the page, people for hosts
      # (GuestPrivacy strips them), the viewer's own for the step's prefill.
      "needs" => needs_payload(build, rows, viewer_key, name_of, needs_mode(ast, build)),
      # TRANSPORT (PHASE-PLAN §2): counts for the page, names for the host
      # (GuestPrivacy strips them), the viewer's own for the step's prefill,
      # and whether the page asks at all.
      "transport" => transport_payload(rows, viewer_key, name_of, Autogenesis.Transport.asked?(ast || %{})),
      # ROSTER (VIRTUAL-PLAN §4.2): "tally" or "named". Between roughly three
      # and eight people the DATA is identical and the presentation should not
      # be — "Sam's in, Jo hasn't said, Alex is out" is what a host of a poker
      # night wants, and "2 of 5 responded" is what they get. Derived from the
      # count, declared by nothing.
      #
      # NOT VIRTUAL WORK, and it leaves that document: it improves poker-night,
      # band-practice, book-club and group-vote today. It sits in the payload
      # rather than the renderer so the desk and the share card can read the
      # same call, which is how needs, transport and the cohort already work.
      "roster" => roster_mode(build, counts, not_responded),
      # COHORT (VIRTUAL-PLAN §M4): which way each guest is coming, on a HYBRID
      # event only. `asked` is read off the BUILD, not the AST — no page
      # declares this, the platform's own `channel` column does, which is why
      # the client can draw the fourth button without the page saying anything.
      "cohort" => cohort_payload(build, rows, viewer_key, name_of),
      # GUESTS §1: whether the page asks for the names of the people being
      # brought, the viewer's own, the counts (safe — arithmetic over a
      # headcount the page already shows), and the host's list of who is
      # bringing whom and who still owes a name. GuestPrivacy strips the two
      # host reads, exactly as it does for needs and transport people.
      "guests" => guests_payload(rows, viewer_key, name_of, Autogenesis.Guests.mode(ast || %{})),
      # ASKS (ASKS-PLAN §1): the questions this event asks, the viewer's own
      # answers and what they still owe. The tally and the names are HOSTS
      # ONLY — GuestPrivacy strips both, because an ask is whatever the host
      # typed and even its aggregate is not the page's business.
      "asks" => asks_payload(rows, viewer_key, name_of, Autogenesis.Asks.questions(ast || %{})),
      # DAYS (MULTIDAY-PLAN §4): "Which days?" on a several-day event whose
      # Rsvp declares `days`. The per-day counts are safe on the page (the
      # needs/transport precedent – arithmetic over the headcount above); who
      # picked which days is the host's, and GuestPrivacy strips it.
      "days" => Autogenesis.RsvpDays.payload(build, rows, viewer_key, name_of, ast),
      # ROUNDS-PLAN (sessions): per-session attendance, keyed by the
      # session key the page's Rsvp names in "for". Each: counts, the
      # going/maybe names, the viewer's own answer. Hosts see names for
      # every session; GuestPrivacy gates the rest like the event's lists.
      "items" => items_payload(build.id, viewer_key, name_of),
      # F77 (Journey 65): the sessions that are closed now, so a called-off
      # run's card says so instead of "You: Going" and an open form. Only on
      # a page with sessions (an Rsvp "for" a row).
      "items_closed" => if(sessions?(ast), do: session_closures(build, ast), else: %{}),
      # THE WAITLIST (platform-owned overflow; see waitlist_collection/1).
      # nil when the page has no Rsvp or no ast was handed in. "rows" are
      # for hosts — GuestPrivacy.gate_rsvp strips them for everyone else.
      "waitlist" => waitlist_payload(build, ast, viewer_key, name_of)
    }
  end

  defp cap_people(list) when is_list(list), do: Enum.take(list, @list_cap)
  defp cap_people(other), do: other

  # ── sessions and their days (F77, Journeys 63 and 65) ──────────────────────

  @doc """
  Why one session can't take a Going now – `"cancelled" | "off" | "past" |
  "gone"` – or nil. The session's day comes from the page's declared
  schedule (the `agenda` pointer the Rsvp's "for" is paired with): its row is
  found by id among the page's lists, its time read the schedule's way. A
  page with no schedule is judged on the event alone; a day the platform
  cannot read is let through, since there is nothing to judge it by. The
  write guard and the cards both ask here, so a card never offers what the
  write refuses.
  """
  def session_closed(build, ast, item) do
    cond do
      not is_nil(Map.get(build, :cancelled_at)) ->
        "cancelled"

      is_nil(Autogenesis.Agenda.spec(ast || %{})) ->
        nil

      true ->
        {state, spec} = session_state(build, ast)

        case find_session(state, spec.source, to_string(item)) do
          nil -> "gone"
          row -> day_closed(build, spec, row)
        end
    end
  rescue
    _ -> nil
  end

  @doc """
  Every scheduled session that is closed now, `%{id => "off" | "past" |
  "cancelled"}` – for the cards, which draw a called-off run as called off
  rather than offering it. `%{}` on a page with no schedule.
  """
  def session_closures(build, ast) do
    case Autogenesis.Agenda.spec(ast || %{}) do
      nil ->
        %{}

      _ ->
        {state, spec} = session_state(build, ast)

        state
        |> session_rows(spec.source, ast)
        |> Enum.reduce(%{}, fn row, acc ->
          why = if Map.get(build, :cancelled_at), do: "cancelled", else: day_closed(build, spec, row)
          if why, do: Map.put(acc, to_string(row["id"]), why), else: acc
        end)
    end
  rescue
    _ -> %{}
  end

  defp session_state(build, ast) do
    spec = Autogenesis.Agenda.spec(ast)
    state = Autogenesis.Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state") || %{}
    {Autogenesis.ActionExecutor.Values.recompute_derived_keys(state, ast), spec}
  end

  # The schedule's rows and the list behind it (a filtered view leaves out a
  # run that has passed), each once.
  defp session_rows(state, source, ast) do
    base = Autogenesis.Epochs.source_of(ast, source)

    (List.wrap(Map.get(state, source)) ++ List.wrap(Map.get(state, base)))
    |> Enum.filter(&(is_map(&1) and not is_nil(&1["id"])))
    |> Enum.uniq_by(&to_string(&1["id"]))
  end

  # The row with this id: the schedule's own list first, then any list the
  # page keeps (the schedule is often a filtered view of it).
  defp find_session(state, source, item) do
    by_id = fn rows -> if is_list(rows), do: Enum.find(rows, &(is_map(&1) and to_string(Map.get(&1, "id")) == item)) end
    by_id.(Map.get(state, source)) || Enum.find_value(state, fn {_k, v} -> by_id.(v) end)
  end

  defp day_closed(build, spec, row) do
    case Autogenesis.Agenda.parse_when(Map.get(row, spec.at), Autogenesis.Agenda.owner_offset(build.id)) do
      {at, _all_day?} ->
        day = if match?(%Date{}, at), do: at, else: NaiveDateTime.to_date(at)

        cond do
          Autogenesis.Occurrence.off?(build, day) -> "off"
          Date.compare(day, Autogenesis.Occurrence.event_today(build)) == :lt -> "past"
          true -> nil
        end

      _ ->
        nil
    end
  end

  @doc "Does the page take answers per session (an Rsvp \"for\" a row)?"
  def sessions?(%{} = ast) do
    Autogenesis.AstWalker.reduce_nodes(ast, false, fn
      %{"type" => "Rsvp", "for" => f}, _acc when is_binary(f) and f != "" -> true
      _node, acc -> acc
    end)
  rescue
    _ -> false
  end

  def sessions?(_), do: false

  defp items_payload(build_id, viewer_key, name_of) do
    build_id
    |> list_items()
    |> Enum.group_by(& &1.item_key)
    |> Map.new(fn {key, rows} ->
      c = counts(rows)

      people = fn status ->
        rows
        |> Enum.filter(&(&1.status == status))
        |> Enum.map(fn r ->
          %{"key" => r.member_key, "name" => Map.get(name_of, r.member_key, "Guest"), "plus_ones" => r.plus_ones || 0, "note" => r.note}
        end)
      end

      mine =
        case viewer_key && Enum.find(rows, &(&1.member_key == to_string(viewer_key))) do
          %Rsvp{} = r -> %{"status" => r.status, "plus_ones" => r.plus_ones || 0, "note" => r.note}
          _ -> nil
        end

      {key,
       %{
         "counts" => %{"going" => c.going, "maybe" => c.maybe, "no" => c.no, "headcount" => c.headcount, "responded" => c.responded},
         "going" => people.("going"),
         "maybe" => people.("maybe"),
         "no" => people.("no"),
         "mine" => mine
       }}
    end)
  rescue
    _ -> %{}
  end

  @doc """
  The seats chip-in holds are waiting on (`held_seats/2`, from rows in hand).
  A held seat is TAKEN everywhere the room is counted – the guest card, the
  desk's "spots open", the approvals sheet (walk, Journey 35: three surfaces,
  three counts).
  """
  def held_in(build, rows) do
    if Autogenesis.Payment.required?(build) do
      rows
      |> Enum.filter(&((Map.get(&1, :item_key) || "") == "" and Autogenesis.Payment.waiting_on_it?(build, &1)))
      |> Enum.reduce(0, &(&2 + 1 + (Map.get(&1, :plus_ones) || 0)))
    else
      0
    end
  end

  defp spots_left(cap, headcount) when is_integer(cap) and cap > 0, do: max(cap - headcount, 0)
  defp spots_left(_, _), do: nil

  # ── needs (CARE-PLAN §1) ───────────────────────────────────────────────────
  #
  # Only ADMITTED going/maybe answers count (a "no" isn't coming; a pending
  # approval isn't in yet). `mine` is what the step shows: the event copy
  # when they answered, else their remembered profile needs.
  defp needs_payload(build, rows, viewer_key, name_of, mode \\ "both")

  # ROUNDS-PLAN §3: the page asked for nothing — the step, the host list
  # and the manager all fall silent together (what a guest remembered on
  # their profile stays theirs; it is simply not this event's business).
  defp needs_payload(_build, _rows, _viewer_key, _name_of, "none") do
    %{"counts" => %{}, "summary" => nil, "people" => [], "mine" => nil, "vocabulary" => [], "mode" => "none"}
  end

  defp needs_payload(build, rows, viewer_key, name_of, mode) do
    groups = needs_groups(mode)

    relevant =
      rows
      |> Enum.filter(&(admitted?(&1) and &1.status in ["going", "maybe"] and Autogenesis.Needs.any?(&1.needs)))
      |> Enum.map(fn r -> %{r | needs: narrow_needs(r.needs, groups)} end)
      |> Enum.filter(&Autogenesis.Needs.any?(&1.needs))

    people =
      Enum.map(relevant, fn r ->
        n = Autogenesis.Needs.normalize(r.needs)

        %{
          "key" => r.member_key,
          "name" => Map.get(name_of, r.member_key, "Guest"),
          "status" => r.status,
          "dietary" => n["dietary"] || [],
          "access" => n["access"] || [],
          "note" => n["note"]
        }
      end)

    counts = Autogenesis.Needs.aggregate(Enum.map(relevant, & &1.needs))

    mine =
      case viewer_key && Enum.find(rows, &(&1.member_key == to_string(viewer_key))) do
        %Rsvp{needs: n} when is_map(n) and map_size(n) > 0 ->
          Map.put(narrow_needs(Autogenesis.Needs.normalize(n), groups), "source", "event")

        _ ->
          case viewer_key && Autogenesis.Needs.for_member(build.id, viewer_key) do
            %{} = n when map_size(n) > 0 -> Map.put(narrow_needs(n, groups), "source", "profile")
            _ -> nil
          end
      end

    %{
      "counts" => counts,
      "summary" => Autogenesis.Needs.summary(counts),
      "people" => people,
      "mine" => mine,
      "vocabulary" => Enum.filter(Autogenesis.Needs.vocabulary(), &(&1["group"] in groups)),
      "mode" => mode
    }
  end

  # ── transport (PHASE-PLAN §2) ──────────────────────────────────────────────
  #
  # Only ADMITTED going/maybe answers count, the same rule as needs: someone
  # who said no is not a transport problem, and a pending approval is not in
  # yet. `mine` is the viewer's own answer — there is no profile prefill,
  # deliberately: how you are getting THERE is a fact about this event.
  defp transport_payload(rows, viewer_key, name_of, asked?) do
    coming = Enum.filter(rows, &(admitted?(&1) and &1.status in ["going", "maybe"]))
    summary = Autogenesis.Transport.summary(coming)

    mine =
      case viewer_key && Enum.find(rows, &(&1.member_key == to_string(viewer_key) and &1.item_key == "")) do
        %Rsvp{transport: m} = r when is_binary(m) ->
          %{"mode" => m, "seats" => r.spare_seats || 0, "shared" => r.share_transport == true}

        _ ->
          nil
      end

    %{
      "asked" => asked?,
      "need" => summary.need,
      "driving" => summary.driving,
      "seats" => summary.seats,
      "short" => summary.short,
      "answered" => summary.answered,
      "line" => Autogenesis.Transport.line(summary),
      "mine" => mine,
      "people" => Autogenesis.Transport.people(coming, name_of),
      # P2P-PLAN §2. "people" is the HOST's list and GuestPrivacy empties it for
      # everyone else. "peers" is the guest's own, and it is safe beside it for
      # one reason: it is already filtered to what THIS viewer consented to see
      # and what the people in it consented to show. It is NOT stripped by the
      # gate, so this is the line that has to be right — and the payload is
      # rebuilt per socket (handle_info({:rsvp_changed, …}) says so in as many
      # words), so one viewer's peers can never ride another viewer's push.
      "peers" => Autogenesis.Transport.peers(coming, name_of, viewer_key),
      "vocabulary" => Autogenesis.Transport.vocabulary(),
      "seats_max" => Autogenesis.Transport.seats_max()
    }
  end

  # ── roster (VIRTUAL-PLAN §4.2) ─────────────────────────────────────────────
  #
  # THE POPULATION IS EVERYONE WHO COULD ANSWER, not everyone who has: a group
  # of five where two have replied is still a group of five, and a mode that
  # flipped from named to tally as answers arrived would rearrange the page
  # under the people reading it.
  #
  # The band is 2..8. Two, not three, because a pair is the clearest case of
  # all — a tally of two is a sentence with the names removed. Above eight the
  # named list stops being readable and the tally is the better summary, which
  # is the same judgement `Rsvps` already makes when it truncates a list.
  #
  # A page that gates its guest list gets "tally" regardless. Named states are
  # names, and the gate is the gate.
  @roster_named_max 8

  defp roster_mode(build, counts, not_responded) do
    known = Map.get(counts, :responded, 0) + length(not_responded)

    cond do
      Autogenesis.GuestPrivacy.list_level(build) != "open" -> "tally"
      known >= 2 and known <= @roster_named_max -> "named"
      true -> "tally"
    end
  rescue
    _ -> "tally"
  end

  # ── cohort (VIRTUAL-PLAN §M4) ──────────────────────────────────────────────
  #
  # Narrower population than transport, and deliberately: a cohort count is a
  # SEAT in a room or on a link, so only admitted GOING rows hold one. A maybe
  # has not committed to either. `Cohort.summary/1` owns that rule; this
  # passes it every row and lets it filter, so there is one definition.
  #
  # `mine` is the viewer's own answer, for the button's selected state. No
  # profile prefill, for transport's reason: which way you are coming is a
  # fact about THIS event.
  defp cohort_payload(build, rows, viewer_key, name_of) do
    asked? = Autogenesis.Cohort.asked?(build)
    summary = Autogenesis.Cohort.summary(rows)

    mine =
      case viewer_key && Enum.find(rows, &(&1.member_key == to_string(viewer_key) and &1.item_key == "")) do
        %Rsvp{mode: m} when is_binary(m) -> m
        _ -> nil
      end

    %{
      "asked" => asked?,
      "in_person" => summary.in_person,
      "online" => summary.online,
      "unsaid" => summary.unsaid,
      "headcount" => summary.headcount,
      "answered" => summary.answered,
      "split" => summary.split?,
      "line" => Autogenesis.Cohort.line(summary),
      "mine" => mine,
      # HOSTS ONLY — GuestPrivacy strips it, exactly as for needs and
      # transport people.
      "people" => Autogenesis.Cohort.people(rows, name_of),
      "vocabulary" => Autogenesis.Cohort.vocabulary()
    }
  end

  # ── asks (ASKS-PLAN §1) ────────────────────────────────────────────────────
  #
  # Same population rule as needs and transport: admitted going/maybe answers
  # on the EVENT row (item_key ""), never a session's. `mine` is the viewer's
  # own answers and `missing` what they still owe — the pair the card needs to
  # show "2 questions to answer" to somebody who said yes before the host
  # added them.
  # ── guests (GUESTS §1) ─────────────────────────────────────────────────────
  #
  # Same population rule as needs, transport and asks: admitted going/maybe
  # answers on the EVENT row. A maybe's plus-ones are counted as owed a name
  # because the host wants the door list to be right if they turn up — the
  # headcount, which only counts a going, is a different question.
  defp guests_payload(rows, viewer_key, name_of, mode) do
    coming =
      Enum.filter(rows, &(admitted?(&1) and &1.status in ["going", "maybe"] and &1.item_key == ""))

    mine_row =
      viewer_key && Enum.find(rows, &(&1.member_key == to_string(viewer_key) and &1.item_key == ""))

    summary = Autogenesis.Guests.summary(coming, mode)

    %{
      "mode" => mode,
      "asked" => Autogenesis.Guests.asked?(mode),
      "required" => Autogenesis.Guests.required?(mode),
      "name_max" => Autogenesis.Guests.name_max(),
      "mine" => (mine_row && Autogenesis.Guests.names(mine_row)) || [],
      "counts" => %{
        "named" => summary.named,
        "expected" => summary.expected,
        "owing" => summary.owing,
        "parties" => summary.parties
      },
      "line" => Autogenesis.Guests.line(summary),
      "people" => Autogenesis.Guests.people(coming, name_of),
      "owing" => Autogenesis.Guests.owing(coming, name_of)
    }
  end

  defp asks_payload(rows, viewer_key, name_of, questions) do
    visible = Autogenesis.Asks.visible(questions)

    coming =
      Enum.filter(rows, &(admitted?(&1) and &1.status in ["going", "maybe"] and &1.item_key == ""))

    mine_row =
      viewer_key && Enum.find(rows, &(&1.member_key == to_string(viewer_key) and &1.item_key == ""))

    mine = (mine_row && mine_row.answers) || %{}

    %{
      # The Going step asks only what the GUEST answers; `questions` still
      # carries every live one (with "answered_by"), because the host's list
      # under the block fills in the host-set ones.
      "asked" => Autogenesis.Asks.for_guest(questions) != [],
      "questions" => visible,
      # Their own answers as THEY may see them – a private host note about
      # them never reaches their device.
      "mine" => Autogenesis.Asks.guest_view(mine, questions),
      # What a host set for them that they see: "Race number · 142".
      "yours" => Autogenesis.Asks.yours(mine, questions),
      # WALKS-37-40-PLAN §2: an "each" question is missing until everyone
      # they bring has answered it too.
      "missing" => if(mine_row, do: Autogenesis.Asks.missing(mine, questions, mine_row.plus_ones || 0), else: []),
      "counts" => %{
        "answered" => Enum.count(coming, &(Autogenesis.Asks.missing(&1.answers, questions, &1.plus_ones || 0) == [])),
        "of" => length(coming)
      },
      "tally" => Map.new(visible, &{&1["key"], Autogenesis.Asks.tally(coming, &1)}),
      "lines" =>
        visible
        |> Enum.map(&{&1["key"], Autogenesis.Asks.line(coming, &1)})
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new(),
      "people" => Autogenesis.Asks.people(coming, questions, name_of)
    }
  end

  @doc """
  What the page's Rsvp asks for (ROUNDS-PLAN §3): "both" (the default),
  "dietary", "access" or "none" — from the first Rsvp node's "needs" prop
  (true | false | "dietary" | "access"). "both" when no ast is at hand.
  """
  def needs_mode(ast) when is_map(ast) do
    case ast |> Autogenesis.AstRoots.roots() |> collect_rsvp_nodes() do
      [node | _] -> needs_mode_of(node["needs"])
      [] -> "both"
    end
  end

  def needs_mode(_), do: "both"

  @doc """
  The page's needs mode for THIS event. An event held entirely on a link
  asks nothing about food or access unless its page says so (sixteenth
  walk, Journey 73: a writing call's RSVP offered dietary chips from the
  guest's profile). A page that declares `needs` is the host's word and
  wins either way.
  """
  def needs_mode(ast, build) do
    declared? =
      case ast |> Autogenesis.AstRoots.roots() |> collect_rsvp_nodes() do
        [node | _] -> Map.has_key?(node, "needs")
        [] -> false
      end

    if not declared? and Autogenesis.Channel.virtual?(build), do: "none", else: needs_mode(ast)
  rescue
    _ -> needs_mode(ast)
  end

  defp needs_mode_of(false), do: "none"
  defp needs_mode_of("none"), do: "none"
  defp needs_mode_of("false"), do: "none"
  defp needs_mode_of("dietary"), do: "dietary"
  defp needs_mode_of("access"), do: "access"
  defp needs_mode_of(_), do: "both"

  defp needs_groups("dietary"), do: ["dietary"]
  defp needs_groups("access"), do: ["access"]
  defp needs_groups(_), do: ["dietary", "access"]

  # Keep only the groups the page asks for (the note rides with either).
  defp narrow_needs(needs, groups) when is_map(needs) do
    needs
    |> Autogenesis.Needs.normalize()
    |> Map.take(groups ++ ["note"])
    |> Map.reject(fn {k, v} -> k != "note" and v == [] end)
  end

  defp narrow_needs(_, _), do: %{}

  # ── the waitlist ───────────────────────────────────────────────────────────
  #
  # CAPACITY is the organizer's declaration (create sheet / Event details),
  # so the OVERFLOW it creates must be the platform's too: a page built
  # before the cap existed, or whose builder never added a Waitlist, would
  # otherwise be "full" with nowhere to go, and nothing but an evolve could
  # fix it. When the page names no waitlist on its Rsvp, the platform keeps
  # one in a reserved collection nobody authored; a page that DOES name one
  # keeps it (it can read it — a Waitlist block, a count).

  @platform_waitlist "__rsvp_waitlist__"

  @doc "The reserved collection the platform keeps a page's waitlist in."
  def platform_waitlist, do: @platform_waitlist

  @doc """
  The collection this page's RSVP overflow lives in: the first Rsvp node's
  `waitlist` when it names one, else the reserved platform collection when
  the page has an Rsvp at all, else nil (no RSVP on this page).
  """
  def waitlist_collection(ast) when is_map(ast) do
    nodes = ast |> Autogenesis.AstRoots.roots() |> collect_rsvp_nodes()

    case nodes do
      [] ->
        nil

      list ->
        Enum.find_value(list, @platform_waitlist, fn n ->
          case n["waitlist"] do
            w when is_binary(w) and w != "" -> String.trim(w)
            _ -> nil
          end
        end)
    end
  end

  def waitlist_collection(_), do: nil

  @doc """
  The EVENT's own Rsvp node — the first one that does not name a session
  (`for`). Nil when the page has none. Shared by every reader that asks
  "what does this page's RSVP ask for?".
  """
  def event_rsvp_node(ast) when is_map(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_rsvp_nodes()
    |> Enum.find(&is_nil(Map.get(&1, "for")))
  end

  def event_rsvp_node(_), do: nil

  defp collect_rsvp_nodes(%{"type" => "Rsvp"} = node),
    do: [node | Enum.flat_map(node, fn {_k, v} -> collect_rsvp_nodes(v) end)]

  defp collect_rsvp_nodes(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> collect_rsvp_nodes(v) end)
  defp collect_rsvp_nodes(l) when is_list(l), do: Enum.flat_map(l, &collect_rsvp_nodes/1)
  defp collect_rsvp_nodes(_), do: []

  @doc "The waiting rows, in order, as the Waitlist component stores them."
  def waitlist_rows(build_id, collection) when is_integer(build_id) and is_binary(collection) do
    Autogenesis.Collections.list(build_id, collection)
  rescue
    _ -> []
  end

  def waitlist_rows(_, _), do: []

  @doc "How many are waiting (0 when the page has no waitlist)."
  def waiting_count(build_id, ast) when is_integer(build_id) do
    case waitlist_collection(ast) do
      nil -> 0
      coll -> length(waitlist_rows(build_id, coll))
    end
  end

  def waiting_count(_, _), do: 0

  # %{collection, platform, count, mine: %{id, position} | nil, rows: [...]}
  defp waitlist_payload(_build, nil, _viewer_key, _name_of), do: nil

  defp party_label(%{} = p) do
    team = to_string(p["team"] || "")
    n = if is_integer(p["plus_ones"]), do: p["plus_ones"], else: 0

    [if(team != "", do: team), if(n > 0, do: "+#{n}")]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, ", ")
    end
  end

  defp party_label(_), do: nil

  defp waitlist_payload(build, ast, viewer_key, name_of) do
    case waitlist_collection(ast) do
      nil ->
        nil

      coll ->
        rows =
          build.id
          |> waitlist_rows(coll)
          |> Enum.with_index(1)
          |> Enum.map(fn {r, i} ->
            key = to_string(r["customer_token"] || r["created_by"] || "")

            %{
              "id" => r["id"],
              "key" => key,
              "position" => i,
              "name" => Map.get(name_of, key) || r["name"] || "Guest",
              "note" => r["note"],
              # F95: who comes with them, as the host reads it ("Night Owls,
              # +1"); nil for somebody alone.
              "party_label" => party_label(r["party"]),
              # DAYS-AND-SLOTS-PLAN §A2: the days they wait for ([] = the
              # whole event), and those days as the host reads them.
              "days" => Autogenesis.DayCapacity.waited_days(r),
              "days_label" =>
                case Autogenesis.DayCapacity.waited_days(r) do
                  [] -> nil
                  ds -> Enum.map_join(ds, ", ", &Autogenesis.PerDay.label(build, &1))
                end
            }
          end)

        mine =
          viewer_key &&
            Enum.find_value(rows, fn r ->
              if r["key"] == to_string(viewer_key), do: %{"id" => r["id"], "position" => r["position"], "days" => r["days"]}
            end)

        %{
          "collection" => coll,
          "platform" => coll == @platform_waitlist,
          "count" => length(rows),
          "mine" => mine,
          "rows" => rows
        }
    end
  end

  @doc """
  Drop `member_key`'s waiting row, if any (they answered, or a host let them
  in). Returns true when a row was removed.
  """
  def leave_waitlist(build_id, ast, member_key) when is_integer(build_id) do
    case waitlist_collection(ast) do
      nil ->
        false

      coll ->
        key = to_string(member_key)

        ids =
          build_id
          |> waitlist_rows(coll)
          |> Enum.filter(&(to_string(&1["customer_token"] || &1["created_by"] || "") == key))
          |> Enum.map(& &1["id"])
          |> Enum.reject(&is_nil/1)

        case ids do
          [] -> false
          _ -> delete_waiting(build_id, ast, coll, ids); true
        end
    end
  rescue
    _ -> false
  end

  # WALK 2026-10-09 F03: a page's OWN waitlist is mirrored into page state –
  # the Waitlist block reads `$state.<name>` – so a row the platform drops (a
  # host let them in, they answered) goes through the executor like any other
  # delete: the mirror and its remembered query refresh, and every open page
  # hears it. Dropped with Collections alone, the line went on showing the
  # promoted guest, at their old place, until a reload. The platform's
  # reserved list is never page state (the RSVP payload carries it), so it
  # stays a plain delete.
  defp delete_waiting(build_id, _ast, @platform_waitlist, ids),
    do: Autogenesis.Collections.delete_by_ids(build_id, @platform_waitlist, ids)

  defp delete_waiting(build_id, ast, coll, ids) do
    owner_id = Repo.one(from b in Build, where: b.id == ^build_id, select: b.owner_id)

    action = %{
      "type" => "sequence",
      "steps" => Enum.map(ids, &%{"type" => "collection_delete", "collection" => coll, "match_value" => &1})
    }

    context = %{
      "caller_id" => owner_id,
      "build_id" => build_id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "rsvp",
      "ast" => ast,
      "local_state" => %{},
      "surface" => "internal"
    }

    result =
      Autogenesis.Builds.StateServer.update_on(build_id, "internal", fn stored ->
        current = if map_size(stored) > 0, do: stored, else: stringify(Map.get(ast, "state", %{}))
        {ns, _effects} = Autogenesis.ActionExecutor.execute(action, current, context)
        {ns, ns}
      end)

    case result do
      {:ok, new_state} ->
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:app_state_changed, "internal", new_state})

      _ ->
        # The rows still go: a line that cannot refresh its mirror must not
        # keep somebody waiting who is already in.
        Autogenesis.Collections.delete_by_ids(build_id, coll, ids)
    end
  end

  @doc """
  DAYS-AND-SLOTS-PLAN §A2: `member_key`'s waiting row, or nil.
  """
  def waiting_row(build_id, ast, member_key) when is_integer(build_id) do
    case waitlist_collection(ast) do
      nil ->
        nil

      coll ->
        key = to_string(member_key)
        build_id |> waitlist_rows(coll) |> Enum.find(&(to_string(&1["customer_token"] || &1["created_by"] || "") == key))
    end
  rescue
    _ -> nil
  end

  @doc """
  DAYS-AND-SLOTS-PLAN §A2: keep `member_key` in line for exactly these days
  (their row's `"days"`). Their place in line is kept – it is the same row.
  """
  def wait_for_days(build_id, ast, member_key, days) when is_integer(build_id) and is_list(days) do
    with coll when is_binary(coll) <- waitlist_collection(ast),
         %{} = row <- waiting_row(build_id, ast, member_key) do
      Autogenesis.Collections.update_records(build_id, coll, [Map.put(row, "days", days |> Enum.uniq() |> Enum.sort())])
      true
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  @doc """
  An answer settles their place in line. A "no" always leaves it. A "going"
  leaves a whole-event place, and a place waiting for DAYS (§A2) only once it
  holds every day it waited for – somebody going Friday and Sunday and
  waiting for Saturday keeps waiting when they edit their note. Returns true
  when the row went.
  """
  def settle_waitlist(build_id, ast, member_key, status, picked, len) when is_integer(build_id) do
    case status do
      "no" ->
        leave_waitlist(build_id, ast, member_key)

      "going" ->
        case waiting_row(build_id, ast, member_key) do
          nil ->
            false

          row ->
            waited = Autogenesis.DayCapacity.waited_days(row)
            holds = if picked in [nil, []] and is_integer(len), do: Enum.to_list(1..len), else: picked || []

            case waited -- holds do
              _ when waited == [] -> leave_waitlist(build_id, ast, member_key)
              [] -> leave_waitlist(build_id, ast, member_key)
              still -> if still != waited, do: wait_for_days(build_id, ast, member_key, still); false
            end
        end

      _ ->
        false
    end
  end
end
