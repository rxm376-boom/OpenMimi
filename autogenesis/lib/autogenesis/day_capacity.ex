defmodule Autogenesis.DayCapacity do
  @moduledoc """
  DAYS-AND-SLOTS-PLAN §A2 — A DAY'S OWN LIMIT (Sep 29 2026).

  The event's capacity stays and means what it always meant: going seats,
  whatever days they picked. A host may ALSO give any day of a several-day
  event its own limit (`PerDay`), and only some days: "maybe day 3 has a
  count but day 2 doesn't".

  ONLY WHILE THE RSVP ASKS "WHICH DAYS?" (`RsvpDays.asked?/2`). Without the
  question everyone going is there every day, so a day's own limit is just a
  second, stricter event cap – the event's own number is the one that means
  anything, and a host who wants that sets it. The limits are kept (never
  deleted) and come back into force when the question does.

  ## What it refuses, and what it never does

  A going answer that would put a day past its limit is refused, for the days
  the answer ADDS – somebody already holding Saturday keeps it when the limit
  is lowered under them, the rule the event cap has always had. Seats count
  plus-ones on every day picked (`RsvpDays`: "the party travels together").

  WAITING FOR A DAY rides the event's own waitlist (the page's collection or
  the platform's): the row carries `"days"`, the days they are waiting for.
  `admissible/3` is who can be let in now – the first row whose days have
  room – and `admit/3` lets them in: going on those days, added to whatever
  days they already hold. Mimi's `admit_next` and the host's "Let them in"
  both go through it.

  Counts only in `status/3` – safe for every viewer, like the per-day
  headcount beside it.
  """

  alias Autogenesis.{PerDay, Rsvps, RsvpDays}

  @doc "`%{n => limit}` in force: the day limits, while the RSVP asks which days."
  def limits(build, ast) do
    if RsvpDays.asked?(build, ast || %{}), do: PerDay.capacities(build), else: %{}
  rescue
    _ -> %{}
  end

  @doc "Any day limit in force?"
  def any?(build, ast), do: limits(build, ast) != %{}

  @doc """
  Every day that has its own limit, with where it stands:
  `[%{"n", "label", "capacity", "headcount", "left", "full"}]`. [] when no day
  limit is in force.
  """
  def status(build, ast, rows \\ nil) do
    case limits(build, ast) do
      l when map_size(l) == 0 ->
        []

      l ->
        per_day = RsvpDays.headcount(build, rows || Rsvps.list(build.id))

        per_day
        |> Enum.filter(&Map.has_key?(l, &1["n"]))
        |> Enum.map(fn d ->
          cap = Map.fetch!(l, d["n"])
          left = max(cap - d["headcount"], 0)
          %{"n" => d["n"], "label" => d["label"], "capacity" => cap, "headcount" => d["headcount"], "left" => left, "full" => left == 0}
        end)
    end
  rescue
    _ -> []
  end

  @doc """
  The days an answer would put past their own limit: `picked` is the day
  numbers it will hold (`[]` = every day), `seats` its seats, `member_key`
  whose answer it is – their CURRENT seats on a day are theirs already and
  never count against them, and a day they already hold is never refused.
  """
  def full_days(build, ast, member_key, picked, seats, rows \\ nil) do
    limits = limits(build, ast)

    if limits == %{} or not is_integer(seats) or seats <= 0 do
      []
    else
      rows = rows || Rsvps.list(build.id)
      len = RsvpDays.span_length(build) || 0
      want = if picked in [nil, []], do: Enum.to_list(1..max(len, 1)), else: picked
      per_day = build |> RsvpDays.headcount(rows) |> Map.new(&{&1["n"], &1["headcount"]})
      mine = held(rows, member_key, len)

      want
      |> Enum.filter(&Map.has_key?(limits, &1))
      |> Enum.reject(&Map.has_key?(mine, &1))
      |> Enum.filter(fn n -> Map.get(per_day, n, 0) + seats > Map.fetch!(limits, n) end)
      |> Enum.sort()
    end
  rescue
    _ -> []
  end

  # `%{n => seats}` this member holds now (going, their picked days).
  defp held(rows, member_key, len) when is_integer(len) and len > 0 do
    key = to_string(member_key)

    case Enum.find(rows, &(to_string(Map.get(&1, :member_key)) == key and (Map.get(&1, :item_key) || "") == "")) do
      %{status: "going"} = r ->
        seats = 1 + (Map.get(r, :plus_ones) || 0)
        r |> RsvpDays.picked(len) |> Map.new(&{&1, seats})

      _ ->
        %{}
    end
  end

  defp held(_, _, _), do: %{}

  @doc "The refusal a guest reads: \"Sat 4 is full\" / \"Sat 4 and Sun 5 are full\"."
  def full_message(build, days) do
    labels = Enum.map(days, &PerDay.label(build, &1))

    names =
      case labels do
        [one] -> one <> " is full"
        many -> Enum.join(Enum.drop(many, -1), ", ") <> " and " <> List.last(many) <> " are full"
      end

    names <> " – pick other days, or wait for a spot."
  end

  # ══ waiting for a day ════════════════════════════════════════════════════

  @doc """
  The days with their own limit that have room again while somebody waits
  for them: `[%{"n", "label", "left", "waiting"}]`. [] otherwise. Counts
  only – what the desk's "spot open" row says.
  """
  def openings(build, ast) do
    with [_ | _] = limits <- status(build, ast),
         coll when is_binary(coll) <- Rsvps.waitlist_collection(ast || %{}),
         [_ | _] = rows <- Rsvps.waitlist_rows(build.id, coll) do
      limits
      |> Enum.filter(&(&1["left"] > 0))
      |> Enum.map(fn d -> Map.put(d, "waiting", Enum.count(rows, &(d["n"] in waited_days(&1)))) end)
      |> Enum.filter(&(&1["waiting"] > 0))
      |> Enum.map(&Map.take(&1, ["n", "label", "left", "waiting"]))
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  @doc "The days a waitlist row waits for ([] = the whole event)."
  def waited_days(row) when is_map(row) do
    case row["days"] do
      l when is_list(l) -> l |> Enum.filter(&is_integer/1) |> Enum.uniq() |> Enum.sort()
      _ -> []
    end
  end

  def waited_days(_), do: []

  @doc """
  The first waiting row that can be let in NOW, with the days it gets:
  `{row, days}` (`[]` = the whole event, the event cap's row), or nil.
  A day row gets the days it waits for that have room for its party; an
  event row gets in while the event has room.
  """
  def admissible(build, ast, rows) when is_list(rows) do
    rsvps = Rsvps.list(build.id)
    # A seat a chip-in is holding is taken (`Rsvps.held_in/2`) – the next in
    # line is never let into a seat somebody is paying for.
    counts = Rsvps.counts(rsvps)
    counts = %{counts | headcount: counts.headcount + Rsvps.held_in(build, rsvps)}

    Enum.find_value(rows, fn row ->
      key = to_string(row["customer_token"] || row["created_by"] || "")
      days = waited_days(row)

      cond do
        key == "" ->
          nil

        days == [] ->
          if not Rsvps.full?(build, counts, party_seats(row), 0), do: {row, []}

        true ->
          current = Enum.find(rsvps, &(to_string(&1.member_key) == key and (&1.item_key || "") == ""))
          seats = if current && current.status == "going", do: 1 + (current.plus_ones || 0), else: 1
          going? = current != nil and current.status == "going"
          room = Enum.reject(days, &(&1 in full_days(build, ast, key, [&1], seats, rsvps)))

          # Somebody not yet going takes an event seat too.
          cond do
            room == [] -> nil
            not going? and Rsvps.full?(build, counts, party_seats(row), 0) -> nil
            true -> {row, room}
          end
      end
    end)
  rescue
    _ -> nil
  end

  @doc """
  THE PARTY THAT WAITS (MANUAL-LIFECYCLE-AUDIT F95, Journey 70). A pair
  refused the last two places joined the line, and the host's Let them in
  seated one person with no team and no partner. What the guest was
  bringing rides with their place in line – `{plus_ones, team, guests}`,
  cleaned here (a count, a short name, at most that many names) – and
  admission checks room for, and seats, all of them. Nil for somebody alone.

  The refused answer's own words wait too (F14, Journey 72): a pair turned
  away at the last places had chosen a main each, and were let in with
  none. `answers` (cleaned against the questions this event asks, a
  question per person included) and `needs` ride the party, and admission
  writes them as the guest's own.
  """
  def waiting_party(p, ast \\ nil)

  def waiting_party(%{} = p, ast) do
    heads =
      case p["plus_ones"] do
        n when is_integer(n) -> n
        s when is_binary(s) -> (match?({_, ""}, Integer.parse(s)) && elem(Integer.parse(s), 0)) || 0
        _ -> 0
      end
      |> max(0)
      |> min(20)

    team = p["team"] |> to_string() |> String.trim() |> String.slice(0, 60)

    guests =
      p["guests"]
      |> List.wrap()
      |> Enum.map(&(&1 |> to_string() |> String.trim() |> String.slice(0, 60)))
      |> Enum.reject(&(&1 == ""))
      |> Enum.take(heads)

    answers =
      case p["answers"] do
        %{} = a when is_map(ast) -> Autogenesis.Asks.guest_write(%{}, a, Autogenesis.Asks.questions(ast))
        _ -> %{}
      end

    needs = Autogenesis.Needs.normalize(p["needs"])

    if heads == 0 and team == "" and answers == %{} and needs == %{} do
      nil
    else
      %{"plus_ones" => heads}
      |> then(&if(team != "", do: Map.put(&1, "team", team), else: &1))
      |> then(&if(guests != [], do: Map.put(&1, "guests", guests), else: &1))
      |> then(&if(answers != %{}, do: Map.put(&1, "answers", answers), else: &1))
      |> then(&if(needs != %{}, do: Map.put(&1, "needs", needs), else: &1))
    end
  end

  def waiting_party(_, _), do: nil

  defp party_seats(%{"party" => %{"plus_ones" => n}}) when is_integer(n) and n > 0, do: 1 + n
  defp party_seats(_), do: 1

  defp party_attrs(%{"party" => %{} = p}, ast) do
    needs = Autogenesis.Needs.normalize(p["needs"])

    %{"plus_ones" => p["plus_ones"] || 0}
    |> then(&if(is_binary(p["team"]), do: Map.put(&1, "team", p["team"]), else: &1))
    |> then(&if(is_list(p["guests"]), do: Map.put(&1, "guests", Autogenesis.Guests.normalize(p["guests"], p["plus_ones"] || 0)), else: &1))
    # Cleaned again against the questions asked at admission: a question the
    # host removed while they waited is not written.
    |> then(&if(is_map(p["answers"]), do: Map.put(&1, "answers", Autogenesis.Asks.guest_write(%{}, p["answers"], Autogenesis.Asks.questions(ast))), else: &1))
    |> then(&if(needs != %{}, do: Map.put(&1, "needs", needs), else: &1))
    |> then(&if(is_binary(needs["note"]), do: Map.put(&1, "note", needs["note"]), else: &1))
  end

  defp party_attrs(_, _), do: %{"plus_ones" => 0}

  @doc """
  Let one waiting person in on `days` ([] = the whole event): going, their
  new days added to any they already hold. What's left of a day row stays in
  line for the days that are still full. Returns `{:ok, key}` or an error.
  """
  def admit(build, ast, {row, days}) do
    key = to_string(row["customer_token"] || row["created_by"] || "")
    len = RsvpDays.span_length(build)
    current = Rsvps.get(build.id, key)
    going? = current != nil and current.status == "going"

    # THE CHIP-IN GATE HOLDS HERE TOO (walk, Journey 35): on an event whose
    # spots wait for the chip-in, the first in line is offered the open spot –
    # held for them, like any Going, until their money arrives. Letting them
    # straight in seated someone for free while the guests ahead of them were
    # still asked to pay. Somebody already SEATED (going and let in – waiting
    # only for one more day, or seated before the gate went on) keeps their
    # seat: the hold is for a new seat, never a step back from one.
    seated? = going? and current.approval not in ["pending", "declined"]
    held? = Autogenesis.Payment.required?(build) and not seated? and not (current != nil and current.paid_at != nil)
    attrs = %{"status" => "going", "approval" => if(held?, do: "pending", else: "approved")}

    # The party that waited comes in whole (F95): its heads, the team's name
    # and the names given. Somebody already going keeps their own answer.
    attrs =
      if going?,
        do: attrs,
        else: Map.merge(attrs, party_attrs(row, ast))

    attrs =
      cond do
        days == [] or not is_integer(len) ->
          attrs

        going? ->
          Map.put(attrs, "days", RsvpDays.normalize(RsvpDays.picked(current, len) ++ days, len))

        true ->
          Map.put(attrs, "days", RsvpDays.normalize(days, len))
      end

    with {:ok, _} <- Rsvps.set(build.id, key, attrs, "manager") do
      still = waited_days(row) -- days

      if days == [] or still == [],
        do: Rsvps.leave_waitlist(build.id, ast, key),
        else: Rsvps.wait_for_days(build.id, ast, key, still)

      {:ok, key}
    end
  end
end
