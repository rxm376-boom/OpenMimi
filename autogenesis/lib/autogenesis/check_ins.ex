defmodule Autogenesis.CheckIns do
  @moduledoc """
  CHECK-IN — a host's own record of who actually arrived (Sep 17 2026).

  ## What it is, and what it is not

  An OPTIONAL HOST TOOL, off by default (`builds.check_in`), turned on in
  Settings or by asking Mimi. Most events never use it. It is NOT TICKETING:
  there is no price, no inventory and no gate. A guest nobody scans is never
  kept out of anything — the platform records arrivals, it does not admit.
  Cost and capacity stay what they already are (an informal pay link, an RSVP
  cap); the host's check-in screen shows arrivals beside them.

  ## The code

  Every person on the event has ONE code for it, shown only to them next to
  their RSVP: a QR for the door and the same thing as eight characters for when
  a screen is cracked or too dim to scan. It is DERIVED, not stored — an HMAC of
  (event, member) under the app's secret — so there is nothing to mint, nothing
  to leak in a table, and a code for one event is meaningless on another. A
  leaked screenshot lets somebody check a friend in; with no gate behind it,
  that is a wrong tick on the host's list and nothing more.

  ## Who came, once it is used

  Arrivals only ever ADD to "who came" (owner, UX-AUDIT-6, Sep 19 2026,
  reversing the Sep 17 rule that an event which used check-in answered from
  here alone). Most hosts never scan, and one who starts often gives up after
  the first few, so a half-used door must not shrink the memory, the round
  history or "Run it again". `Autogenesis.Attendance` is the one reader: the
  answers, plus anybody checked in who did not say going, plus walk-ins.

  ## Days (DAYS-AND-SLOTS-PLAN §A1, Sep 29 2026)

  On an event that runs several days the host may count a day's door on its
  own (`PerDay.door_days/1`) – "maybe day 3 has a count but day 2 doesn't".
  Each arrival carries the DAY it was recorded for: 0 for the whole event
  (every one-day event, and every day not counted on its own), N for day N.
  One check-in per person per day. `door_day/2` is the day the door is on.

  WHO CAME STAYS ONE ANSWER. `list/1` is the merged view – one row per person
  (their earliest arrival, their biggest party) and one per walk-in name – so
  every reader of attendance counts somebody once however many days they
  came. `list_day/2` is one day's door, `rows/1` everything as stored.

  ## Rounds

  Per round, like the RSVP: `Epochs.rollover` snapshots the rows beside the
  round's answers and clears them (`snapshot_and_clear/2`).
  """

  import Ecto.Query

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.CheckIn

  @qr_prefix "mimi-checkin"
  @alphabet ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  @code_len 8

  # ══ the switch ═══════════════════════════════════════════════════════════

  @doc "Is check-in on for this event?"
  def enabled?(build) when is_map(build), do: Map.get(build, :check_in) == true
  def enabled?(_), do: false

  # ══ the code ═════════════════════════════════════════════════════════════

  @doc "The eight-character code for one person on one event."
  def code_for(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    <<n::unsigned-40, _::binary>> = :crypto.mac(:hmac, :sha256, secret(), "checkin:v1:#{build_id}:#{member_key}")

    for i <- (@code_len - 1)..0//-1, into: "" do
      <<Enum.at(@alphabet, Bitwise.band(Bitwise.bsr(n, i * 5), 31))>>
    end
  end

  @doc "What the QR holds: the event, so a wrong-event scan can say so, and the code."
  def qr_payload(build_id, member_key), do: "#{@qr_prefix}:#{build_id}:#{code_for(build_id, member_key)}"

  @doc "The code as a person reads it aloud: `ABCD-EFGH`."
  def display(code) when is_binary(code) and byte_size(code) == 8,
    do: binary_part(code, 0, 4) <> "-" <> binary_part(code, 4, 4)

  def display(code), do: code

  @doc """
  Read what the scanner or the keyboard gave: `{:ok, code}`, or
  `{:error, :other_event}` for a QR from a different event, or
  `{:error, :unreadable}`. Typing is forgiving the way Crockford base32 is
  meant to be: case, spaces and dashes do not matter, O reads as 0, I and L as 1.
  """
  def parse(raw, build_id) when is_binary(raw) do
    raw = String.trim(raw)

    case String.split(raw, ":") do
      [@qr_prefix, id, code] ->
        if id == to_string(build_id), do: normalize(code), else: {:error, :other_event}

      [_single] ->
        normalize(raw)

      _ ->
        {:error, :unreadable}
    end
  end

  def parse(_, _), do: {:error, :unreadable}

  defp normalize(code) do
    cleaned =
      code
      |> String.upcase()
      |> String.replace(~r/[\s\-_]/u, "")
      |> String.replace("O", "0")
      |> String.replace(["I", "L"], "1")

    if byte_size(cleaned) == @code_len and cleaned |> String.to_charlist() |> Enum.all?(&(&1 in @alphabet)),
      do: {:ok, cleaned},
      else: {:error, :unreadable}
  end

  defp secret do
    base =
      Application.get_env(:autogenesis, AutogenesisWeb.Endpoint, [])
      |> Keyword.get(:secret_key_base, "")

    :crypto.hash(:sha256, "autogenesis.check_in.v1" <> (base || ""))
  end

  # ══ who can be checked in ════════════════════════════════════════════════

  @doc """
  Everybody on the event, as the door sees them: the guest list plus anyone who
  answered, each with their answer and party size. `%{key => person}`.
  """
  def candidates(build) do
    id = build.id
    rsvps = Autogenesis.Rsvps.list(id) |> Map.new(&{to_string(&1.member_key), &1})

    keys =
      (Autogenesis.Rsvps.roster_keys(id) ++ Map.keys(rsvps))
      |> Enum.map(&to_string/1)
      |> Enum.uniq()

    names = Autogenesis.Rsvps.member_names(id, keys)

    Map.new(keys, fn key ->
      row = Map.get(rsvps, key)

      admitted? = row != nil and (is_nil(row.approval) or row.approval == "approved")

      # WHO THE DOOR IS LOOKING AT (walk, Journey 35): a runner going and
      # waiting on their chip-in read "No answer" at the door. "held" – their
      # spot waits for the money; "pending" – for the host's yes.
      status =
        cond do
          admitted? -> row.status
          row != nil and Autogenesis.Payment.waiting_on_it?(build, row) -> "held"
          row != nil and row.approval == "pending" -> "pending"
          true -> nil
        end

      {key,
       %{
         "key" => key,
         "name" => Map.get(names, key) || "Guest",
         "status" => status,
         "plus_ones" => if(admitted? and row.status in ["going", "maybe"], do: row.plus_ones || 0, else: 0)
       }}
    end)
  rescue
    _ -> %{}
  end

  @doc "The person a code belongs to on this event, or nil."
  def resolve(build, code) when is_binary(code) do
    build
    |> candidates()
    |> Map.values()
    |> Enum.find(&(code_for(build.id, &1["key"]) == code))
  end

  # ══ the record ═══════════════════════════════════════════════════════════

  @doc "Every arrival as stored, every day's, oldest first."
  def rows(build_id) when is_integer(build_id) do
    from(c in CheckIn, where: c.build_id == ^build_id, order_by: [asc: c.inserted_at, asc: c.id])
    |> Repo.all()
  end

  def rows(_), do: []

  @doc """
  WHO CAME, once each: one row per person – their earliest arrival, with the
  biggest party they came with – and one per walk-in name (a walk-in has no
  key, so the name the host typed is all there is to tell two days' walk-ins
  apart). On an event whose door never ran per day this is every row, as it
  always was.
  """
  def list(build_id) when is_integer(build_id), do: build_id |> rows() |> merged()

  def list(_), do: []

  @doc "The merged view over rows already in hand (see `list/1`)."
  def merged(rows) when is_list(rows) do
    if Enum.all?(rows, &(&1.day in [0, nil])) do
      rows
    else
      rows
      |> Enum.group_by(fn r -> if r.member_key, do: {:key, r.member_key}, else: {:name, walk_in_name(r.name)} end)
      |> Enum.map(fn {_who, [first | _] = mine} -> %{first | party: mine |> Enum.map(& &1.party) |> Enum.max()} end)
      |> Enum.sort_by(&{DateTime.to_unix(&1.inserted_at), &1.id})
    end
  end

  defp walk_in_name(name), do: name |> to_string() |> String.trim() |> String.downcase()

  @doc "One day's door, oldest first (0 = the whole event's)."
  def list_day(build_id, day) when is_integer(build_id) and is_integer(day) do
    from(c in CheckIn, where: c.build_id == ^build_id and c.day == ^day, order_by: [asc: c.inserted_at, asc: c.id])
    |> Repo.all()
  end

  def list_day(_, _), do: []

  @doc "Has anybody been checked in?"
  def used?(build_id) when is_integer(build_id),
    do: Repo.exists?(from(c in CheckIn, where: c.build_id == ^build_id))

  def used?(_), do: false

  @doc "This person's check-in at one day's door (0 = the whole event's), or nil."
  def get(build_id, member_key, day \\ 0)

  def get(build_id, member_key, day) when is_integer(build_id) and is_binary(member_key) and is_integer(day),
    do: Repo.get_by(CheckIn, build_id: build_id, member_key: member_key, day: day)

  def get(_, _, _), do: nil

  # ══ which day's door ═════════════════════════════════════════════════════

  @doc """
  The day the door is on: today when the host counts today on its own; else
  the next counted day ahead; else the last counted day (the door afterwards
  shows the last one that ran). 0 – the whole event's one door – on a one-day
  event and whenever no day is counted on its own.
  """
  def door_day(build, today \\ nil) do
    case Autogenesis.PerDay.door_days(build) do
      [] ->
        0

      days ->
        today = today || Autogenesis.OwnerClock.today(build)
        n = Autogenesis.PerDay.number_on(build, today)

        cond do
          is_integer(n) and n in days -> n
          is_integer(n) -> Enum.find(days, List.last(days), &(&1 > n))
          started?(build, today) -> List.last(days)
          true -> hd(days)
        end
    end
  rescue
    _ -> 0
  end

  # Outside the span: has it already happened (the door afterwards shows the
  # last day that ran) or not yet (the first).
  defp started?(build, today) do
    case Autogenesis.Occurrence.span(build) do
      {first, _last} -> Date.compare(today, first) == :gt
      _ -> false
    end
  end

  @doc """
  Is the door counting TODAY on its own? The guest's own code panel and the
  "who's here" marks read today's door then, and the merged view otherwise.
  """
  def counting_today?(build, today \\ nil) do
    days = Autogenesis.PerDay.door_days(build)
    days != [] and Autogenesis.PerDay.number_on(build, today || Autogenesis.OwnerClock.today(build)) in days
  rescue
    _ -> false
  end

  @doc """
  A day a host asked for, when it is one this door can record: a counted day,
  or 0 when no day is counted on its own. nil (refused) for anything else.
  """
  def valid_day(build, day) do
    days = Autogenesis.PerDay.door_days(build)

    day =
      case day do
        n when is_integer(n) ->
          n

        s when is_binary(s) ->
          case Integer.parse(s) do
            {n, ""} -> n
            _ -> nil
          end

        _ ->
          nil
      end

    cond do
      days == [] and day in [0, nil] -> 0
      is_integer(day) and day in days -> day
      true -> nil
    end
  end

  @doc """
  Check one person in. IDEMPOTENT: a second scan of the same code answers
  `{:ok, row, :already}` with the first arrival's time, never a second row —
  a queue at the door re-presents screens all the time.

  `party` defaults to the guest plus the plus-ones they answered with.
  """
  def check_in(build, person, method, by, party \\ nil, day \\ nil) do
    key = person["key"]
    # A host at the door names the day; a call's join and a Zoom report record
    # at the door that is on now.
    day = if is_integer(day), do: day, else: door_day(build)

    case get(build.id, key, day) do
      %CheckIn{} = row ->
        {:ok, row, :already}

      nil ->
        attrs = %{
          build_id: build.id,
          member_key: key,
          party: clamp_party(party || 1 + (person["plus_ones"] || 0)),
          method: method,
          checked_in_by: by,
          day: day
        }

        %CheckIn{}
        |> CheckIn.changeset(attrs)
        |> Repo.insert()
        |> case do
          {:ok, row} ->
            # UX-AUDIT-7 H3: TURNING UP COUNTS AS BEING SEEN. A regular who
            # arrives every week without ever opening the event on their device
            # must never read as somebody who drifted away, and the door is the
            # strongest evidence the platform ever gets that they did not.
            Autogenesis.LastSeen.touch(build.id, key)

            {:ok, row, :new}

          # Two hosts scanning the same person at the same moment: the unique
          # index decided, so read back the one that won.
          {:error, %Ecto.Changeset{errors: errors}} = err ->
            if Keyword.has_key?(errors, :build_id) or Keyword.has_key?(errors, :member_key),
              do: {:ok, get(build.id, key, day), :already},
              else: err
        end
    end
  end

  @doc """
  Somebody at the door who was never on the list. UX-AUDIT-6 M1: with an
  `email` they become a guest record of their own and are checked in under
  its key (`Companions.walk_in/3`) – so the photos news, the memory and the
  next invitation reach them. Without one, a name on the door list as before.
  """
  def walk_in(build, name, party, by, email \\ nil, day \\ nil)

  def walk_in(build, name, party, by, email, day) when is_binary(email) and email != "" do
    case Autogenesis.Companions.walk_in(build, to_string(name), email) do
      {:ok, token} ->
        case check_in(build, %{"key" => token, "plus_ones" => 0}, "walk_in", by, clamp_party(party || 1), day) do
          {:ok, row, _} -> {:ok, row}
          other -> other
        end

      _ ->
        walk_in(build, name, party, by, nil, day)
    end
  end

  def walk_in(build, name, party, by, _email, day) do
    %CheckIn{}
    |> CheckIn.changeset(%{
      build_id: build.id,
      name: name |> to_string() |> String.trim() |> String.slice(0, 80),
      party: clamp_party(party || 1),
      method: "walk_in",
      checked_in_by: by,
      day: if(is_integer(day), do: day, else: door_day(build))
    })
    |> Repo.insert()
  end

  @doc "Change how many arrived on one check-in."
  def set_party(build_id, id, party) do
    case Repo.get_by(CheckIn, build_id: build_id, id: id) do
      nil -> {:error, :not_found}
      row -> row |> CheckIn.changeset(%{party: clamp_party(party)}) |> Repo.update()
    end
  end

  @doc "Take one check-in back (a wrong tap at the door)."
  def undo(build_id, id) do
    case Repo.get_by(CheckIn, build_id: build_id, id: id) do
      nil -> {:error, :not_found}
      row -> Repo.delete(row)
    end
  end

  defp clamp_party(n) when is_integer(n), do: n |> max(1) |> min(CheckIn.party_max())

  defp clamp_party(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, _} -> clamp_party(i)
      _ -> 1
    end
  end

  defp clamp_party(_), do: 1

  # ══ what people see ══════════════════════════════════════════════════════

  @doc """
  The door's numbers: `here` (people, with the ones they brought), `checked_in`
  (check-ins), `going` (the RSVP headcount), `to_come` (the going heads not
  here yet), `walk_ins` (heads nobody was expecting) and `capacity`. Shown
  side by side; nothing is gated on any of them.

  WALK (Sep 23 2026): "5 here · 6 going" set heads that include walk-ins
  against answers that never can, and said nothing of who was still out.
  """
  def summary(build, rows \\ nil, people \\ nil, day \\ 0) do
    rows = rows || if(day > 0, do: list_day(build.id, day), else: list(build.id))
    counts = Autogenesis.Rsvps.counts(build.id)
    people = people || (build |> candidates() |> Map.values())
    arrived = rows |> Enum.map(& &1.member_key) |> Enum.reject(&is_nil/1) |> MapSet.new()

    # DAYS-AND-SLOTS-PLAN §A1: a day's own door sets its arrivals against the
    # people coming THAT day ("Which days?"), and against that day's own limit
    # when it has one.
    {going, away, capacity} =
      case day > 0 && Autogenesis.PerDay.date_of(build, day) do
        %Date{} = date ->
          {Autogenesis.RsvpDays.headcount_on(build, date) || Map.get(counts, :headcount, 0),
           build |> Autogenesis.RsvpDays.absent_keys(date) |> MapSet.new(&to_string/1),
           Autogenesis.PerDay.capacity(build, day) || Map.get(build, :capacity)}

        _ ->
          {Map.get(counts, :headcount, 0), MapSet.new(), Map.get(build, :capacity)}
      end

    %{
      "here" => rows |> Enum.map(& &1.party) |> Enum.sum(),
      "checked_in" => length(rows),
      "going" => going,
      "to_come" =>
        people
        |> Enum.filter(
          &(&1["status"] == "going" and not MapSet.member?(arrived, &1["key"]) and not MapSet.member?(away, &1["key"]))
        )
        |> Enum.map(&(1 + (&1["plus_ones"] || 0)))
        |> Enum.sum(),
      "walk_ins" => rows |> Enum.filter(&is_nil(&1.member_key)) |> Enum.map(& &1.party) |> Enum.sum(),
      "capacity" => capacity
    }
  end

  @doc """
  Everything the hosts' check-in screen draws: the numbers, everyone on the
  list with whether they are here, and the walk-ins. Hosts only — the caller
  gates.
  """
  def host_payload(build, day \\ nil) do
    # DAYS-AND-SLOTS-PLAN §A1: the door the host is looking at – the one they
    # picked, else the one that is on now. 0 is the whole event's.
    day = (day && valid_day(build, day)) || door_day(build)
    rows = if day > 0, do: list_day(build.id, day), else: list(build.id)
    by_key = rows |> Enum.filter(& &1.member_key) |> Map.new(&{&1.member_key, &1})

    # THE HOSTS ARE NOT AT THE DOOR (owner, Oct 2 2026; walk Journey 15): the
    # restaurant's owner sat in her own door list as "No answer · Check in". A
    # host who answered (to count themselves in) stays; one who did not is a
    # host, not a guest still to come.
    hosts = Autogenesis.Rsvps.host_keys(build)
    people = build |> candidates() |> Map.values() |> Enum.reject(&(&1["key"] in hosts and is_nil(&1["status"])))

    # WHAT THE DOOR SORTS BY (walk, Journey 35): a runner's wave, a bib, a
    # shirt – their short answers – and what they took on. Hosts only, like
    # the rest of this payload.
    answers = Autogenesis.Asks.short_lines(Autogenesis.Rsvps.list(build.id), Autogenesis.Asks.questions(decode(build.raw_code)))
    took = Autogenesis.Commitments.taken_by_key(build)

    guests =
      people
      |> Enum.map(fn p ->
        row = Map.get(by_key, p["key"])

        p
        |> Map.merge(row_fields(row))
        |> Map.put("answers_line", answers[p["key"]])
        |> Map.put("took", took[p["key"]])
        # UX-AUDIT-7 H1: EACH PERSON'S CODE, so the door works with no signal.
        # The code is an HMAC the client cannot derive, so without it here a
        # host with no connection cannot tell a real code from a made-up one
        # and the door does not degrade, it stops – at a basement bar, a barn,
        # a field, which is disproportionately where doors are.
        #
        # No new privilege: this payload is hosts-only, and a host can already
        # check any of these people in from the list beside it. It is the same
        # authority, in a form that survives losing the connection.
        |> Map.put("code", p["key"] && display(code_for(build.id, p["key"])))
      end)
      |> Enum.sort_by(fn p -> {status_rank(p["status"]), String.downcase(p["name"] || "")} end)

    %{
      "on" => enabled?(build),
      "summary" => summary(build, rows, people, day),
      # The door's day and every day the host counts on its own, each with how
      # many are here – [] while the event has one door.
      "day" => day,
      "days" => door_days_payload(build),
      "guests" => guests,
      "walk_ins" => walk_in_rows(build.id, rows, people)
    }
  end

  # Everybody the door let in who is not on the list above: the nameless
  # walk-ins, and – the one the door lost (walk, Journey 15) – a walk-in who
  # left an email, who becomes a guest of their own (`Companions`) under a key
  # the list was never built from, so they vanished from both halves.
  defp walk_in_rows(build_id, rows, people) do
    listed = MapSet.new(people, &to_string(&1["key"]))
    extra = rows |> Enum.reject(&(&1.member_key && MapSet.member?(listed, to_string(&1.member_key))))
    keyed = extra |> Enum.map(& &1.member_key) |> Enum.reject(&is_nil/1) |> Enum.map(&to_string/1)
    names = if keyed == [], do: %{}, else: Autogenesis.Rsvps.member_names(build_id, keyed)

    Enum.map(extra, fn row ->
      key = row.member_key && to_string(row.member_key)
      Map.merge(%{"name" => row.name || Map.get(names, key) || "Guest", "key" => nil}, row_fields(row))
    end)
  end

  defp door_days_payload(build) do
    case Autogenesis.PerDay.door_days(build) do
      [] ->
        []

      days ->
        here =
          build.id
          |> rows()
          |> Enum.group_by(& &1.day)
          |> Map.new(fn {d, rs} -> {d, rs |> Enum.map(& &1.party) |> Enum.sum()} end)

        Enum.map(days, &%{"n" => &1, "label" => Autogenesis.PerDay.label(build, &1), "here" => Map.get(here, &1, 0)})
    end
  end

  defp row_fields(nil), do: %{"check_in_id" => nil, "checked_in_at" => nil, "party" => nil}

  defp row_fields(%CheckIn{} = row),
    do: %{
      "check_in_id" => row.id,
      "checked_in_at" => DateTime.to_iso8601(row.inserted_at),
      "party" => row.party,
      "method" => row.method
    }

  defp decode(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp status_rank("going"), do: 0
  # Going, their spot held for the chip-in: coming, so with the goings.
  defp status_rank("held"), do: 1
  defp status_rank("maybe"), do: 2
  defp status_rank("pending"), do: 3
  defp status_rank(nil), do: 4
  defp status_rank(_), do: 5

  @doc """
  What ONE viewer sees next to their RSVP: their own code and whether they are
  in. Nil when check-in is off or the viewer is nobody the door could know.
  """
  def guest_payload(build, identity) do
    key = identity && to_string(identity)

    if enabled?(build) and is_binary(key) and key != "" do
      # DAYS-AND-SLOTS-PLAN §A1: while today's door counts on its own, "you're
      # in" means today; otherwise any arrival at all.
      row =
        if counting_today?(build),
          do: get(build.id, key, door_day(build)),
          else: build.id |> list() |> Enum.find(&(&1.member_key == key))

      code = code_for(build.id, key)

      %{
        "on" => true,
        "qr" => qr_payload(build.id, key),
        "code" => display(code),
        "checked_in_at" => row && DateTime.to_iso8601(row.inserted_at)
      }
    end
  rescue
    _ -> nil
  end

  @doc """
  WHO IS HERE, marked in the RSVP lists this viewer already receives: `here:
  true` on each arrived person, and `here_count`. Hosts always; guests only
  when the host chose to show it (`check_in_public`). It adds to rows the
  guest-list gate has ALREADY let through – a viewer the gate keeps out has
  empty lists, so there is nothing here to mark.
  """
  def mark_here(%{} = payload, build, identity) do
    host? = Autogenesis.GuestPrivacy.host?(build, identity)

    # CALLS-PLAN §2: an event with a call records joins as arrivals without
    # the door being switched on – the tap IS the door – so its list shows
    # them under the same rule: hosts always, guests when the host chose it.
    shown? =
      (enabled?(build) or Autogenesis.Channel.online?(build)) and
        (Map.get(build, :check_in_public) == true or host?)

    # DAYS-AND-SLOTS-PLAN §A1: "here" is today's door while it counts on its
    # own, and anybody who came otherwise.
    rows =
      cond do
        not shown? -> []
        counting_today?(build) -> list_day(build.id, door_day(build))
        true -> list(build.id)
      end

    if rows == [] do
      payload
    else
      by_key = rows |> Enum.filter(& &1.member_key) |> Map.new(&{to_string(&1.member_key), &1})

      mark = fn
        list when is_list(list) ->
          Enum.map(list, fn
            %{} = p ->
              case Map.get(by_key, to_string(p["key"])) do
                nil ->
                  Map.put(p, "here", false)

                # Joined the call rather than walked in: said so, and to a host
                # with the time ("joined 7:02 PM").
                %CheckIn{method: m} = row when m in ["join", "zoom"] ->
                  p
                  |> Map.put("here", true)
                  |> Map.put("here_how", "joined")
                  |> then(&if(host?, do: Map.put(&1, "here_at", DateTime.to_iso8601(row.inserted_at)), else: &1))

                _ ->
                  Map.put(p, "here", true)
              end

            other ->
              other
          end)

        other ->
          other
      end

      ~w(going maybe no not_responded)
      |> Enum.reduce(payload, fn k, acc -> if Map.has_key?(acc, k), do: Map.update!(acc, k, mark), else: acc end)
      |> Map.put("here_count", rows |> Enum.map(& &1.party) |> Enum.sum())
    end
  rescue
    _ -> payload
  end

  def mark_here(other, _build, _identity), do: other

  # ══ who came ═════════════════════════════════════════════════════════════

  @doc """
  The member keys of everyone checked in (walk-ins have none). Names and the
  count of who came are `Autogenesis.Attendance`'s, which adds these to the
  answers rather than reading them alone.
  """
  def keys(build_id), do: build_id |> list() |> Enum.map(& &1.member_key) |> Enum.reject(&is_nil/1)

  # ══ the same person under a new key ══════════════════════════════════════

  @doc """
  F57 (Journey 58): a guest who arrived and then made an account – or moved
  device, or was absorbed into an account they already had – is still the
  person who arrived. Their RSVP moved to the new key and their arrival
  stayed on the old one, so the account's card offered a door code instead
  of "You're here", the host's list read the old row as a walk-in, and
  checking the account in counted one person twice.

  Each of `old_key`'s arrivals moves to `new_key`, day by day. Where the new
  key already arrived that day, the two become one: the earlier arrival, the
  bigger party (the merged view's own rule). Who checked them in, and how,
  stay as recorded; a self check-in (a call's join) follows the person.
  Returns how many arrivals moved or merged.
  """
  def migrate_key(build_id, old_key, new_key)
      when is_integer(build_id) and is_binary(old_key) and is_binary(new_key) and old_key != new_key do
    from(c in CheckIn, where: c.build_id == ^build_id and c.member_key == ^old_key)
    |> Repo.all()
    |> Enum.reduce(0, fn row, n ->
      by = if row.checked_in_by == old_key, do: new_key, else: row.checked_in_by

      case get(build_id, new_key, row.day) do
        nil ->
          row |> Ecto.Changeset.change(%{member_key: new_key, checked_in_by: by}) |> Repo.update!()

        %CheckIn{} = kept ->
          earlier = if DateTime.compare(row.inserted_at, kept.inserted_at) == :lt, do: row, else: kept
          Repo.delete!(row)

          kept
          |> Ecto.Changeset.change(%{
            party: max(kept.party || 1, row.party || 1),
            inserted_at: earlier.inserted_at,
            method: earlier.method,
            checked_in_by: if(earlier == row, do: by, else: kept.checked_in_by)
          })
          |> Repo.update!()
      end

      n + 1
    end)
    |> tap(fn
      0 -> :ok
      n -> Autogenesis.Funnel.track("check_in_carried", %{build_id: build_id, props: %{"rows" => n}})
    end)
  rescue
    e ->
      require Logger
      Logger.warning("check-ins migrate_key failed on build #{build_id}: #{Exception.message(e)}")
      0
  end

  def migrate_key(_build_id, _old_key, _new_key), do: 0

  # ══ rounds ═══════════════════════════════════════════════════════════════

  @doc """
  At rollover: keep the round's arrivals beside its answers, then clear them so
  the next round starts with nobody here.
  """
  def snapshot_and_clear(build_id, date) do
    # The merged view: a round's record is who came, once each.
    rows = list(build_id)

    if rows != [] do
      Autogenesis.Sandbox.Store.put_quiet(build_id, "epoch:check_ins:#{date}", %{
        "rows" =>
          Enum.map(rows, &%{"member_key" => &1.member_key, "name" => &1.name, "party" => &1.party})
      })

      from(c in CheckIn, where: c.build_id == ^build_id) |> Repo.delete_all()
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "A past round's arrivals, or nil when that round never used check-in."
  def round_snapshot(build_id, date) do
    case Autogenesis.Sandbox.Store.get_raw(build_id, "epoch:check_ins:#{date}", nil) do
      %{"rows" => [_ | _] = rows} -> rows
      _ -> nil
    end
  rescue
    _ -> nil
  end
end
