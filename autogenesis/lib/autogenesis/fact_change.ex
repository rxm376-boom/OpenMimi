defmodule Autogenesis.FactChange do
  @moduledoc """
  TIME-SHAPE-PLAN §1 — ONE CHANGE TO AN EVENT'S PLATFORM FACTS, WHICHEVER DOOR
  IT CAME THROUGH.

  A host changes when, where, what it costs, how many can come, who can get
  in, or what shape the event is. They can ask for that in words (the
  event's edit box, Ask Mimi) or do it by hand (Settings). The owner's rule is
  that both doors exist and each answers in its own way:

    * Settings — a plain save;
    * Ask Mimi — a card in the reply, one tap;
    * the edit box in edit mode — staged in the draft, confirmed by Publish;
    * the edit box outside a draft — the same card Ask Mimi shows.

  What must NOT differ is what the change means and how it is written. This
  module is that one meaning: `normalize/2` turns a proposed change (from a
  model or a form) into checked values or a product-copy refusal,
  `describe/2` and `confirm/2` give every door the same words, and `apply/4`
  writes through the platform's own guarded writers (`Sandbox.set_when`,
  `set_event_details`, `set_visibility`, `ShapeChange`) so the watermark, the
  calendar SEQUENCE, the reminders and the group-picks page block follow.

  THE CHANGE MAP (string keys, only the ones that change):

      date         ISO day — a dated event's day; a series' next meeting;
                   a goal's deadline; locks a "the group picks" day in
      start_time   "HH:MM" ("" clears)       end_time   "HH:MM" ("" clears)
      cadence      a Cadence grammar string (a series)
      next_date    ISO day (a series)        ends_on    ISO day or "" – a series'
                                             last day; a DATED event's last
                                             day (MULTIDAY-PLAN: "" = one day)
      deadline     ISO day or "" (a goal)
      place        the venue's name          address    its street address
      cost         per person, a number ("" clears)
      capacity     a whole number ("" clears)
      visibility   private | link            (owner only)
      shape        %{"to" => shape, ...}     (owner only; see ShapeChange)
      day_by       guests | host             who picks a day that is not fixed
                                             (ROUND-DAY-PLAN)

  Authorization is the CALLER's (host for everything, owner for the two keys
  `owner_only?/1` names) — the same split every existing writer has.
  """

  alias Autogenesis.{Cadence, Occurrence, Sandbox, ShapeChange, ShareCopy}

  @keys ~w(date start_time end_time cadence next_date ends_on deadline place address cost capacity visibility shape day_by)
  # Who can get in is any host's since Sep 16 2026; what kind of event it is
  # stays the owner's.
  @owner_keys ~w(shape)
  @time_keys ~w(date cadence next_date ends_on deadline)
  @detail_keys ~w(start_time end_time place address cost capacity)

  @doc "The keys a change may carry."
  def keys, do: @keys

  @doc "Does this change need the OWNER rather than any host?"
  def owner_only?(change) when is_map(change), do: Enum.any?(@owner_keys, &Map.has_key?(change, &1))
  def owner_only?(_), do: false

  @doc "Nothing to change."
  def empty?(change), do: not is_map(change) or map_size(change) == 0

  # ── normalize ────────────────────────────────────────────────────────────

  @doc """
  Check a proposed change against the event as it is now. Returns
  `{:ok, change}` holding only the keys that actually change (possibly
  empty), `{:clone, to}` when the shape asked for is a different occasion and
  the honest answer is "Run it again", or `{:error, message}` in product copy.
  """
  def normalize(build, raw, today \\ nil)

  def normalize(%{} = build, raw, today) when is_map(raw) do
    today = today || owner_today(build)

    change =
      raw
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.take(@keys)
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()
      |> reroute(build)

    change
    |> Enum.reduce_while({:ok, %{}}, fn {k, v}, {:ok, acc} ->
      case check_in(build, k, v, today, change) do
        :same -> {:cont, {:ok, acc}}
        {:ok, value} -> {:cont, {:ok, Map.put(acc, k, value)}}
        {:clone, to} -> {:halt, {:clone, to}}
        {:error, msg} -> {:halt, {:error, msg}}
      end
    end)
  end

  def normalize(_build, _raw, _today), do: {:ok, %{}}

  # A DAY MEANS WHAT THE EVENT'S SHAPE SAYS IT MEANS. "Change it to the 12th"
  # on a series moves the next meeting. A shape change carries its own time
  # values, so loose ones beside it are folded in rather than applied to the
  # shape being left. So the series reading of a loose day stands down when a
  # shape rides beside it: "make it a one-off on the 12th" arrives from Ask
  # Mimi's flat card as `shape=dated; date=…`, and renaming that date to
  # `next_date` first left the shape with no day ("Pick the day.").
  defp reroute(change, build) do
    change =
      case {Map.get(build, :lifecycle), change} do
        {"recurring", %{"date" => d} = c} when not is_map_key(c, "next_date") and not is_map_key(c, "shape") ->
          c |> Map.delete("date") |> Map.put("next_date", d)

        {_, c} ->
          c
      end

    case change do
      %{"shape" => %{} = shape} ->
        folded = Map.merge(Map.take(change, ["date", "cadence", "ends_on", "deadline"]), shape)
        change |> Map.drop(@time_keys) |> Map.put("shape", folded)

      %{"shape" => to} when is_binary(to) ->
        folded = Map.put(Map.take(change, ["date", "cadence", "ends_on", "deadline"]), "to", to)
        change |> Map.drop(@time_keys) |> Map.put("shape", folded)

      _ ->
        change
    end
  end

  # MULTIDAY-PLAN §1 — THE LAST DAY OF A DATED EVENT. `ends_on` means the
  # series' last day on a series (check/4 below, unchanged) and the event's
  # last day on a dated one – or on a "the group picks" one whose day this
  # same change locks in. The first day it is judged against is the one the
  # change moves TO when it moves it, else the stored one.
  defp check_in(build, "ends_on", v, today, change) do
    if Map.get(build, :lifecycle) == "dated" or
         (Map.get(build, :lifecycle) == "tbd" and is_binary(change["date"])),
       do: check_last_day(build, v, today, change),
       else: check(build, "ends_on", v, today)
  end

  defp check_in(build, k, v, today, _change), do: check(build, k, v, today)

  defp check_last_day(build, v, today, change) do
    current = Occurrence.last_day_iso(build)
    attrs = %{"ends_on" => v} |> maybe_put("date", change["date"])

    cond do
      v == "" ->
        if current == nil, do: :same, else: {:ok, ""}

      not is_binary(v) ->
        {:error, "That isn't a date."}

      msg = last_day_refusal(build, attrs, today) ->
        {:error, msg}

      true ->
        {:ok, d} = iso_day(v)
        first = first_day(build, attrs)

        cond do
          # The first day itself is "one day" (the changeset stores it as nil).
          first && Date.compare(Date.from_iso8601!(d), first) != :gt ->
            if current == nil, do: :same, else: {:ok, ""}

          d == current and not Map.has_key?(change, "date") ->
            :same

          true ->
            {:ok, d}
        end
    end
  end

  @doc """
  MULTIDAY-PLAN §1 — why a dated event's new LAST DAY is refused, in product
  copy, or nil when it is fine (or `attrs` carries none). The ONE rule both
  doors ask: `normalize/3` (Ask Mimi, the edit box, Settings through
  `apply_fact_change`), the Settings sheet's `set_when` and the desk's.

  `attrs` is the `set_when` shape: `"ends_on"` (ISO, or "" to make it one
  day again) and, when the same edit moves the first day, `"date"`. Refused:
  not a date; before the first day; a day that has passed; a span longer
  than `Build.max_span_days/0`.
  """
  def last_day_refusal(build, attrs, today \\ nil)

  def last_day_refusal(build, %{"ends_on" => v} = attrs, today) when is_binary(v) and v != "" do
    today = today || owner_today(build)

    with {:ok, d} <- iso_day(v),
         last = Date.from_iso8601!(d),
         first when not is_nil(first) <- first_day(build, attrs) do
      max = Autogenesis.Sandbox.Build.max_span_days()

      cond do
        Date.compare(last, first) == :lt -> "The last day can't be before the first day."
        Date.compare(last, first) == :eq -> nil
        Date.compare(last, today) == :lt -> "Pick a last day that hasn't passed."
        Date.diff(last, first) + 1 > max -> "An event can run at most #{max} days."
        true -> nil
      end
    else
      {:error, msg} -> msg
      nil -> "Pick the first day before the last one."
    end
  end

  def last_day_refusal(_build, _attrs, _today), do: nil

  # The first day a last day is judged against: the one this edit moves to,
  # else the stored one.
  defp first_day(build, attrs) do
    case attrs do
      %{"date" => d} when is_binary(d) and d != "" -> Occurrence.date_of(d)
      _ -> Occurrence.date_of(Map.get(build, :lifecycle_param))
    end
  end

  @doc """
  MULTIDAY-PLAN §8 — the telemetry a change to a dated event's last day
  adds to its `fact_change_applied` row: `"last_day"` (set | changed |
  cleared) and `"days"` (the span length after it, 1 when cleared). %{}
  when the change did not name the last day or nothing moved. Never the date
  itself – a day is the host's event, not analytics.
  """
  def last_day_props(before, updated, change) do
    named? =
      is_map(change) and
        (Map.has_key?(change, "ends_on") or match?(%{"shape" => %{"ends_on" => _}}, change))

    was = Occurrence.last_day_iso(before)
    now = Occurrence.last_day_iso(updated)

    action =
      cond do
        not named? or was == now -> nil
        was == nil -> "set"
        now == nil -> "cleared"
        true -> "changed"
      end

    if action,
      do: %{"last_day" => action, "days" => Occurrence.span_length(updated) || 1},
      else: %{}
  rescue
    _ -> %{}
  end

  defp check(build, "date", v, today) do
    with {:ok, d} <- iso_day(v) do
      case Map.get(build, :lifecycle) do
        "dated" ->
          cond do
            Occurrence.date_of(build.lifecycle_param) == Date.from_iso8601!(d) ->
              :same

            happened?(build, today) and Map.get(build, :retro) != true ->
              {:error, "That day already happened – run it again for a new date, or make it repeat."}

            true ->
              {:ok, d}
          end

        "tbd" ->
          {:ok, d}

        _ ->
          {:error, "This event doesn't have a date to move."}
      end
    end
  end

  # ROUND-DAY-PLAN: who picks a day that is still open. Only an event with an
  # open day has anybody picking it – a fixed date or a fixed weekday is the
  # host's already.
  defp check(build, "day_by", v, _today) do
    cond do
      v not in Sandbox.Build.day_by_values() ->
        {:error, "That isn't who picks the day – guests vote, or you announce it."}

      is_nil(Sandbox.Build.day_by(build)) ->
        {:error, "Its day is already set – make it undecided, or make the day change each time, first."}

      Sandbox.Build.day_by(build) == v ->
        :same

      true ->
        {:ok, v}
    end
  end

  defp check(build, key, v, _today) when key in ["start_time", "end_time"] do
    cond do
      v == "" -> if Map.get(build, String.to_existing_atom(key)) in [nil, ""], do: :same, else: {:ok, ""}
      is_binary(v) and Regex.match?(~r/^([01]\d|2[0-3]):[0-5]\d$/, v) -> if Map.get(build, String.to_existing_atom(key)) == v, do: :same, else: {:ok, v}
      true -> {:error, "That isn't a time."}
    end
  end

  defp check(build, "cadence", v, _today) do
    cond do
      Map.get(build, :lifecycle) != "recurring" -> {:error, "Only a repeating event has a schedule – make it repeat first."}
      not (is_binary(v) and Cadence.valid?(v)) -> {:error, "That isn't a schedule Mimi knows."}
      v == build.lifecycle_param -> :same
      true -> {:ok, v}
    end
  end

  defp check(build, "next_date", v, today) do
    with {:ok, d} <- iso_day(v) do
      cond do
        Map.get(build, :lifecycle) != "recurring" -> {:error, "Only a repeating event has a next meeting."}
        Date.compare(Date.from_iso8601!(d), today) == :lt -> {:error, "Pick a date that hasn't passed."}
        d == Occurrence.next_iso(build) -> :same
        true -> {:ok, d}
      end
    end
  end

  # EXTENDING AN ENDED SERIES IS ALLOWED. A last day that has passed is only
  # refused as the NEW value; a series that already ended taking a later end
  # (or none) is the group deciding to keep going.
  defp check(build, "ends_on", v, today) do
    cond do
      Map.get(build, :lifecycle) != "recurring" ->
        {:error, "Only a repeating event has a last day."}

      v == "" ->
        if Map.get(build, :lifecycle_end) in [nil, ""], do: :same, else: {:ok, ""}

      true ->
        with {:ok, d} <- iso_day(v) do
          cond do
            Date.compare(Date.from_iso8601!(d), today) == :lt -> {:error, "Pick a last day that hasn't passed."}
            d == Map.get(build, :lifecycle_end) -> :same
            true -> {:ok, d}
          end
        end
    end
  end

  # "deadline" IS NO LONGER A FACT ANY EVENT HAS (UX-AUDIT-9, Sep 20 2026):
  # it belonged to the `goal` shape, and a fundraiser's day is now an ordinary
  # dated event's `date`. The key keeps a clause rather than falling through
  # to whatever the catch-all does, because an edit staged before the removal
  # can still be sitting in a draft, and a host who says "move the deadline"
  # is owed the sentence that tells them what to say instead.
  defp check(_build, "deadline", _v, _today),
    do: {:error, "Events have a day rather than a deadline – change the date."}

  defp check(build, "place", v, _today) do
    case trim(v, 120) do
      "" -> {:error, "Say where it is."}
      name -> if place_name(build) == name, do: :same, else: {:ok, name}
    end
  end

  defp check(build, "address", v, _today) do
    case trim(v, 300) do
      "" -> {:error, "Say the address."}
      addr -> if get_in(Map.get(build, :location) || %{}, ["address"]) == addr, do: :same, else: {:ok, addr}
    end
  end

  defp check(build, "cost", v, _today) do
    case number(v) do
      :clear -> if Map.get(build, :cost_per_person) == nil, do: :same, else: {:ok, ""}
      {:ok, n} when n >= 0 -> if same_decimal?(Map.get(build, :cost_per_person), n), do: :same, else: {:ok, n}
      _ -> {:error, "That isn't a price."}
    end
  end

  defp check(build, "capacity", v, _today) do
    case number(v) do
      :clear -> if Map.get(build, :capacity) == nil, do: :same, else: {:ok, ""}
      {:ok, n} when n >= 1 and n <= 99_999 and trunc(n) == n -> if Map.get(build, :capacity) == trunc(n), do: :same, else: {:ok, trunc(n)}
      _ -> {:error, "That isn't a number of people."}
    end
  end

  defp check(build, "visibility", v, _today) do
    v = Autogenesis.Visibility.migrate_value(to_string(v))

    cond do
      v not in ~w(private link domain) -> {:error, "That isn't who can get in."}
      v == Map.get(build, :visibility) -> :same
      true -> {:ok, v}
    end
  end

  defp check(build, "shape", %{} = shape, today) do
    case ShapeChange.check(build, shape, today) do
      {:error, "It's already " <> _} -> :same
      other -> other
    end
  end

  defp check(_build, _key, _v, _today), do: :same

  # ── describe ─────────────────────────────────────────────────────────────

  @doc """
  One line per changed fact, before and after, in product copy:
  `[%{"key", "label", "from", "to"}]`. Every door shows these, so a host sees
  the same words in the Publish summary, on an Ask Mimi card and in Settings.
  """
  def describe(build, change) when is_map(change) do
    change
    |> Enum.sort_by(fn {k, _} -> Enum.find_index(@keys, &(&1 == k)) end)
    |> Enum.map(fn {k, v} -> line(build, k, v) end)
    |> Kernel.++([carried_line(build, change)])
    |> Enum.reject(&is_nil/1)
  end

  def describe(_build, _), do: []

  defp line(build, "date", v) do
    label =
      cond do
        Map.get(build, :lifecycle) == "tbd" -> "Day"
        Occurrence.multi_day?(build) -> "First day"
        true -> "Date"
      end
    row("date", label, day_word(Map.get(build, :lifecycle) == "dated" && build.lifecycle_param), day_word(v))
  end

  defp line(build, "next_date", v), do: row("next_date", "Next one", day_word(Occurrence.next_iso(build)), day_word(v))

  defp line(build, "day_by", v),
    do: row("day_by", "Who picks the day", day_by_word(Sandbox.Build.day_by(build)), day_by_word(v))
  defp line(build, "cadence", v), do: row("cadence", "Repeats", Cadence.describe(build.lifecycle_param), Cadence.describe(v))
  # MULTIDAY-PLAN §1: on a dated event (or a day being locked in) it is the
  # event's own last day, and "" makes it one day again.
  defp line(%{lifecycle: l} = build, "ends_on", v) when l in ["dated", "tbd"],
    do: row("ends_on", "Last day", day_word(Occurrence.last_day_iso(build)) || "One day", day_word(v) || "One day")

  defp line(build, "ends_on", v), do: row("ends_on", "Last one", day_word(build.lifecycle_end) || "No end", day_word(v) || "No end")
  defp line(build, "deadline", v), do: row("deadline", "Deadline", day_word(build.lifecycle_param) || "None", day_word(v) || "None")
  # As every other door says a time – "6:30 PM", never "18:30" (WALK-LOG
  # Journey 39, Found broken 6).
  defp line(build, "start_time", v), do: row("start_time", "Starts", time_word(build.start_time), time_word(v))
  defp line(build, "end_time", v), do: row("end_time", "Ends", time_word(build.end_time), time_word(v))
  defp line(build, "place", v), do: row("place", "Place", place_name(build) || "Not set", v)
  defp line(build, "address", v), do: row("address", "Address", get_in(build.location || %{}, ["address"]) || "Not set", v)
  defp line(build, "cost", v), do: row("cost", "Cost", money(build, build.cost_per_person), money(build, v))
  defp line(build, "capacity", v), do: row("capacity", "Spots", count(build.capacity), count(v))
  defp line(build, "visibility", v),
    do: row("visibility", "Who can get in", audience_word(build.visibility, build.door_domain), audience_word(v, build.door_domain))

  defp line(build, "shape", %{"to" => to} = shape) do
    to_words =
      case shape do
        %{"cadence" => c} -> ShareCopy.cadence_phrase(c) |> then(&if(&1, do: "Repeats " <> &1, else: "A regular thing"))
        %{"to" => "dated", "ends_on" => e} when is_binary(e) and e != "" -> "Several days"
        _ -> String.capitalize(ShapeChange.shape_word(to))
      end

    # SETTINGS-PLAN §3: "How often", as the When page calls it – "kind" is
    # What it is (the occasion's shape) now.
    row("shape", "How often", String.capitalize(ShapeChange.shape_word(build.lifecycle)), to_words)
  end

  defp line(_build, _k, _v), do: nil

  # A moved first day CARRIES the last one (`Occurrence.carried_end/2`), so
  # the host sees where Sunday went before tapping, not after.
  defp carried_line(%{lifecycle: "dated"} = build, %{"date" => d} = change) when is_binary(d) do
    with false <- Map.has_key?(change, "ends_on"),
         old when is_binary(old) <- Occurrence.last_day_iso(build),
         new when is_binary(new) <- Occurrence.carried_end(build, d) do
      row("ends_on", "Last day", day_word(old), day_word(new))
    else
      _ -> nil
    end
  end

  defp carried_line(_build, _change), do: nil

  defp day_by_word("guests"), do: "Everyone votes"
  defp day_by_word("host"), do: "You announce it"
  defp day_by_word(_), do: nil

  defp row(key, label, from, to), do: %{"key" => key, "label" => label, "from" => from || "Not set", "to" => to || "Not set"}

  @doc """
  The confirm a door shows before a change it did not see typed into a form:
  `%{"title", "body", "ok", "lines"}`. A shape change leads, because it is the
  one with consequences a line cannot carry (round 1, the rebuild).
  """
  def confirm(build, change, today \\ nil) do
    today = today || owner_today(build)
    lines = describe(build, change)
    lc = Map.get(build, :lifecycle)

    base =
      case change do
        %{"shape" => shape} ->
          ShapeChange.confirm(build, shape, today)

        %{"date" => d} when map_size(change) == 1 ->
          %{"title" => "Move it to #{ShareCopy.day_phrase(d)}?", "body" => nil, "ok" => "Move it"}

        # ROUND-DAY-PLAN: on a series whose day changes, a round with no day
        # yet is being GIVEN one, not moved.
        %{"next_date" => d} when map_size(change) == 1 ->
          if Occurrence.floating?(build) and Occurrence.tba_window(build, today) != nil,
            do: %{"title" => "Make it #{ShareCopy.day_phrase(d)}?", "body" => nil, "ok" => "Set the day"},
            else: %{"title" => "Move the next one to #{ShareCopy.day_phrase(d)}?", "body" => nil, "ok" => "Move it"}

        %{"day_by" => "guests"} when map_size(change) == 1 ->
          %{"title" => "Let everyone vote on the day?", "body" => "Mimi puts a vote on the event with the days that are left, and you lock the winner in.", "ok" => "Let them vote"}

        %{"day_by" => "host"} when map_size(change) == 1 ->
          %{"title" => "Announce the day yourself?", "body" => "The vote comes off the event, and you set the day when you know it.", "ok" => "I'll announce it"}

        # MULTIDAY-PLAN §1: the last day of a dated event, on its own.
        %{"ends_on" => ""} when map_size(change) == 1 and lc == "dated" ->
          %{"title" => "Make it one day?", "body" => nil, "ok" => "Change it"}

        %{"ends_on" => d} when map_size(change) == 1 and lc == "dated" ->
          %{"title" => "Make it run till #{ShareCopy.day_phrase(d)}?", "body" => nil, "ok" => "Change it"}

        _ ->
          %{"title" => "Change the event?", "body" => nil, "ok" => "Change it"}
      end

    Map.put(base, "lines", lines)
  end

  # ── apply ────────────────────────────────────────────────────────────────

  @doc """
  Write a NORMALIZED change. Returns `{:ok, updated_build, info}` or
  `{:error, code, message}` where code is "votes_cast" (with the count in
  `info`-shaped map as the third element's sibling — see below), "needs_username",
  "invalid" or "failed".

  `info`:
    * `"page"` — the page rebuild instruction a shape change needs, or nil;
      the CALLER runs it (live or into the draft, by door);
    * `"round_closed"` — the day that became round 1, or nil;
    * `"announce"` — true when the change is one guests may need telling;
    * `"link_participants"` — how many came by the link, when this change
      made the event invite-only (`link_review_count/3`), else 0.

  Opts: `confirm_retract: true` (a day locked in over answered votes),
  `owner_locale:` (the currency signal, as `set_event_details` takes it).
  """
  def apply(build, change, user_id, opts \\ [])

  def apply(%{id: id} = build, change, user_id, opts) when is_map(change) do
    today = Keyword.get(opts, :today) || owner_today(build)

    with {:ok, info} <- apply_shape(build, change, today, user_id, opts),
         :ok <- apply_day_by(Sandbox.get_build!(id), change, opts),
         :ok <- apply_time(Sandbox.get_build!(id), change, user_id, opts),
         :ok <- apply_details(Sandbox.get_build!(id), change, opts),
         :ok <- apply_visibility(Sandbox.get_build!(id), change, user_id) do
      if Enum.any?(["date", "place", "address", "shape", "cadence"], &Map.has_key?(change, &1)),
        do: Autogenesis.GroupPicks.sync(id, user_id)

      # A switch of who picks the day has had its answers asked about already.
      if Map.has_key?(change, "day_by"), do: Autogenesis.GroupPicks.sync(id, user_id, confirm_retract: true)

      updated = Sandbox.get_build!(id)
      broadcast(id, change, updated)
      track_day_arrived(build, updated, change, user_id, Keyword.get(opts, :door, "unknown"))

      info =
        Map.merge(%{"page" => nil, "round_closed" => nil}, info)
        |> Map.put("announce", Autogenesis.Announce.pending(updated) != nil)
        |> Map.put("link_participants", link_review_count(build, change, updated))

      door = Keyword.get(opts, :door, "unknown")

      track(
        "fact_change_applied",
        build,
        user_id,
        change,
        Map.merge(
          %{
            "door" => door,
            "round_closed" => info["round_closed"] != nil,
            "rebuild" => info["page"] != nil,
            "announce" => info["announce"]
          },
          # MULTIDAY-PLAN §8: a dated event's last day set, moved or cleared,
          # with the span it now has.
          last_day_props(build, updated, change)
        )
      )

      if Map.has_key?(change, "shape") do
        track("shape_changed", build, user_id, nil, %{
          "door" => door,
          "from" => Map.get(build, :lifecycle) || "none",
          "to" => change["shape"]["to"],
          "kind" => build |> ShapeChange.classify(change["shape"]["to"], today) |> to_string(),
          "cadence" => change["shape"]["cadence"],
          "round_closed" => info["round_closed"] != nil
        })
      end

      {:ok, updated, info}
    end
  rescue
    e ->
      require Logger
      Logger.warning("FactChange.apply failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "failed", "Couldn't save that – try again."}
  end

  def apply(_build, _change, _user_id, _opts), do: {:error, "invalid", "Nothing to change."}

  # ROUND-DAY-PLAN §5: the day arrived through this door – a floating round's
  # day, or the date a host had said they would announce.
  defp track_day_arrived(before, updated, change, user_id, door) do
    cond do
      is_binary(change["next_date"]) and Occurrence.floating?(updated) ->
        with %Date{} = d <- Occurrence.date_of(change["next_date"]),
             do: Autogenesis.RoundOff.track_day_set(updated, d, "host", user_id)

      is_binary(change["date"]) and Map.get(before, :lifecycle) == "tbd" and
          Sandbox.Build.host_announces?(before) ->
        track("date_announced", before, user_id, nil, %{
          "door" => door,
          "waited" =>
            case Map.get(before, :inserted_at) do
              %DateTime{} = at -> Date.diff(Date.utc_today(), DateTime.to_date(at))
              %NaiveDateTime{} = at -> Date.diff(Date.utc_today(), NaiveDateTime.to_date(at))
              _ -> nil
            end
        })

      true ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp apply_shape(build, %{"shape" => shape}, today, user_id, opts) do
    at_stake =
      if Map.get(build, :lifecycle) == "tbd" and Keyword.get(opts, :confirm_retract) != true do
        param = shape["date"] || shape["cadence"]
        Autogenesis.GroupPicks.votes_at_stake(build, %{lifecycle: shape["to"], lifecycle_param: param})
      end

    case at_stake do
      {kind, n} when is_integer(n) ->
        {:error, "votes_cast", %{"kind" => kind, "votes" => n}}

      _ ->
        case ShapeChange.apply(build, shape, today) do
          {:ok, _updated, info} ->
            # Taking a vote away is only ever confirmed above, so the page
            # follows the new shape with the host's say-so.
            if "tbd" in [Map.get(build, :lifecycle), shape["to"]],
              do: Autogenesis.GroupPicks.sync(build.id, user_id, confirm_retract: true)

            {:ok, info}

          {:error, msg} ->
            {:error, "failed", msg}
        end
    end
  end

  defp apply_shape(_build, _change, _today, _user_id, _opts), do: {:ok, %{}}

  # ROUND-DAY-PLAN: guests voting → the host announcing takes the vote off the
  # page, so answered votes are asked about first, like any retraction.
  defp apply_day_by(build, %{"day_by" => v}, opts) do
    at_stake =
      if Keyword.get(opts, :confirm_retract) != true,
        do: Autogenesis.GroupPicks.votes_at_stake(build, %{day_by: v})

    case at_stake do
      {kind, n} when is_integer(n) ->
        {:error, "votes_cast", %{"kind" => kind, "votes" => n}}

      _ ->
        case Sandbox.set_day_by(build.id, v) do
          {:ok, _} -> :ok
          _ -> {:error, "failed", "Couldn't save that – try again."}
        end
    end
  end

  defp apply_day_by(_build, _change, _opts), do: :ok

  defp apply_time(%{lifecycle: "tbd"} = build, %{"date" => d} = change, user_id, opts) do
    next = %{lifecycle: "dated", lifecycle_param: d}

    case Keyword.get(opts, :confirm_retract) == true || Autogenesis.GroupPicks.votes_at_stake(build, next) do
      {kind, n} when is_integer(n) ->
        {:error, "votes_cast", %{"kind" => kind, "votes" => n}}

      _ ->
        # MULTIDAY-PLAN §1: locking a day in may declare the last one too, in
        # the same write.
        span =
          case change["ends_on"] do
            e when is_binary(e) and e != "" -> [last_day: e]
            _ -> []
          end

        with {:ok, _} <- Sandbox.set_lifecycle(build.id, "dated", d, span) do
          Autogenesis.GroupPicks.sync(build.id, user_id, confirm_retract: true)
          :ok
        else
          _ -> {:error, "failed", "Couldn't lock the day in – try again."}
        end
    end
  end

  defp apply_time(build, change, _user_id, _opts) do
    attrs = time_attrs(change)

    cond do
      attrs == %{} ->
        :ok

      true ->
        case Sandbox.set_when(build.id, attrs) do
          {:ok, _} -> :ok
          {:error, :nothing_to_change} -> {:error, "invalid", "Nothing to change for this kind of event."}
          _ -> {:error, "failed", "Couldn't save when it happens – try again."}
        end
    end
  end

  @doc """
  The `Sandbox.set_when/2` attrs a change carries (`%{}` for none) – what
  `apply/4` writes on an event whose day is set. Public for
  ONE-PANEL-PLAN §4: the host's own screen draws a staged change from the
  same mapping Save writes it through.
  """
  def time_attrs(change) when is_map(change) do
    change
    |> Map.take(@time_keys)
    |> Enum.map(fn
      {"ends_on", ""} -> {"ends_on", nil}
      {k, v} -> {k, v}
    end)
    |> Map.new()
  end

  @doc """
  The `details_changeset` attrs a change carries (`%{}` for none) – the
  start and end time, the cost, the spots and the place. Public for the same
  reason as `time_attrs/1`.
  """
  def detail_attrs(build, change) when is_map(change) do
    change
    |> Map.take(@detail_keys)
    |> Enum.reduce(%{}, fn
      {"start_time", v}, acc -> Map.put(acc, "start_time", nilify(v))
      {"end_time", v}, acc -> Map.put(acc, "end_time", nilify(v))
      {"cost", v}, acc -> Map.put(acc, "cost_per_person", nilify(v))
      {"capacity", v}, acc -> Map.put(acc, "capacity", nilify(v))
      _, acc -> acc
    end)
    |> put_location(build, change)
  end

  defp apply_details(build, change, opts) do
    attrs = detail_attrs(build, change)

    if attrs == %{} do
      :ok
    else
      case Sandbox.set_event_details(build.id, attrs, Keyword.take(opts, [:owner_locale])) do
        {:ok, _} -> :ok
        {:error, %Ecto.Changeset{}} -> {:error, "invalid", "Check the details and try again."}
        _ -> {:error, "failed", "Couldn't save the details – try again."}
      end
    end
  end

  # A NEW PLACE IS A NEW ADDRESS. Renaming the venue without saying where it
  # is must not leave the old street (and its pin) under the new name; an
  # address on its own fills in the place the event already has.
  defp put_location(attrs, build, change) do
    current = Map.get(build, :location) || %{}

    case change do
      %{"place" => name} -> Map.put(attrs, "location", %{"name" => name} |> maybe_put("address", change["address"]))
      %{"address" => addr} -> Map.put(attrs, "location", current |> Map.take(["name"]) |> Map.put("address", addr))
      _ -> attrs
    end
  end

  defp apply_visibility(build, %{"visibility" => v}, user_id) do
    # TEAMS-PLAN §1: the domain door opens to the event's own domain, else the
    # first one this host may offer.
    domain = if v == "domain", do: build.door_domain || List.first(Autogenesis.DomainDoor.domains_for(user_id))

    case Sandbox.set_visibility(build.id, v, user_id, domain: domain) do
      {:ok, _} -> :ok
      {:error, "only the owner can change visibility"} -> {:error, "forbidden", "Only the owner can change who can get in."}
      {:error, "Pick which" <> _} -> {:error, "no_domain", "Opening it to your school or work needs a confirmed address there – add it in Profile settings."}
      {:error, "You can only" <> _ = words} -> {:error, "forbidden", words}
      _ -> {:error, "failed", "Couldn't change who can get in – try again."}
    end
  end

  defp apply_visibility(_build, _change, _user_id), do: :ok

  @doc """
  THE SWITCH IS A DECISION, WHICHEVER DOOR THREW IT (Sep 17 2026). How many
  people only came by the link, when this change is the one that made the
  event invite-only — 0 otherwise. The People sheet's `set_visibility` reply
  has carried this since the keep-them question landed; Settings, Ask Mimi's
  card and the edit box write visibility through here, so their replies carry
  it too and the app asks the same "N people came by the link – keep them?".
  Anybody the host never answered for stays on the desk as a row.
  """
  def link_review_count(before, change, updated) do
    if is_map(change) and Map.has_key?(change, "visibility") and
         Map.get(before, :visibility) != Map.get(updated, :visibility) and
         Map.get(updated, :visibility) in ["private", "domain"] do
      length(Sandbox.link_participants(updated.id))
    else
      0
    end
  end

  defp broadcast(id, change, updated) do
    b = &AutogenesisWeb.BuildChannel.Components.broadcast_build(id, &1)

    if Enum.any?(["shape", "day_by" | @time_keys], &Map.has_key?(change, &1)), do: b.({:lifecycle_changed, updated})
    if Enum.any?(@detail_keys, &Map.has_key?(change, &1)), do: b.({:details_changed, updated})
    if Map.has_key?(change, "visibility"), do: b.({:visibility_changed, updated})
    :ok
  end

  # ── telemetry ────────────────────────────────────────────────────────────

  @doc """
  One funnel row about a fact change. `change` (may be nil) becomes `keys`, a
  sorted comma list of what changed, plus `shape_to` for a shape; `props` adds
  the door and outcome. Never a value – a date, a place or a price is the
  host's event, not analytics.
  """
  def track(event, build, user_id, change, props \\ %{}) do
    keys =
      case change do
        %{} = c when map_size(c) > 0 -> c |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort() |> Enum.join(",")
        _ -> nil
      end

    shape_to =
      case change do
        %{"shape" => %{"to" => to}} -> to
        _ -> nil
      end

    Autogenesis.Funnel.track(event, %{
      user_id: if(is_integer(user_id), do: user_id),
      build_id: Map.get(build || %{}, :id),
      props:
        props
        |> Map.merge(%{"keys" => keys, "shape_to" => shape_to, "lifecycle" => Map.get(build || %{}, :lifecycle)})
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()
    })
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  @doc """
  Today as the EVENT reckons it – its own zone, else the organizer's captured
  offset, else UTC (`Occurrence.event_today/1`, the one rule every surface
  reads since the audit review of Sep 19 2026).
  """
  def owner_today(build), do: Occurrence.event_today(build)

  defp happened?(build, today) do
    case Occurrence.date_of(Map.get(build, :lifecycle_param)) do
      %Date{} = d -> Date.compare(d, today) == :lt
      _ -> false
    end
  end

  defp iso_day(v) when is_binary(v) do
    case Date.from_iso8601(String.slice(v, 0, 10)) do
      {:ok, d} -> {:ok, Date.to_iso8601(d)}
      _ -> {:error, "That isn't a date."}
    end
  end

  defp iso_day(_), do: {:error, "That isn't a date."}

  defp trim(v, max) when is_binary(v), do: v |> String.trim() |> String.slice(0, max)
  defp trim(_, _), do: ""

  defp number(""), do: :clear
  defp number(n) when is_integer(n), do: {:ok, n}
  defp number(n) when is_float(n), do: {:ok, n}

  defp number(v) when is_binary(v) do
    case Float.parse(v |> String.trim() |> String.replace(~r/[^\d.]/, "")) do
      {n, ""} -> {:ok, if(trunc(n) == n, do: trunc(n), else: n)}
      _ -> :error
    end
  end

  defp number(_), do: :error

  defp same_decimal?(nil, _), do: false
  defp same_decimal?(%Decimal{} = d, n), do: Decimal.equal?(d, Decimal.from_float(n * 1.0))
  defp same_decimal?(_, _), do: false

  defp nilify(""), do: nil
  defp nilify(v), do: v

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)

  defp place_name(build) do
    case Map.get(build, :location) do
      %{"name" => n} when is_binary(n) and n != "" -> n
      _ -> nil
    end
  end

  defp day_word(v) when is_binary(v) and v != "", do: ShareCopy.day_phrase(v)
  defp day_word(_), do: nil

  defp blank(v) when is_binary(v) and v != "", do: v
  defp blank(_), do: "Not set"

  defp time_word(<<h::binary-size(2), ":", m::binary-size(2), _::binary>> = v) do
    case {Integer.parse(h), Integer.parse(m)} do
      {{hh, ""}, {mm, ""}} -> Autogenesis.MessageTimes.clock(hh * 60 + mm)
      _ -> v
    end
  end

  defp time_word(v), do: blank(v)

  defp money(_build, nil), do: "Free"
  defp money(_build, ""), do: "Free"

  # WALK-LOG Journey 32: "Cost: Free → 65" – the bare number. Formatted as the
  # share card does it (ShareCopy's rule: no declared currency reads as
  # dollars), so the summary says "$65".
  defp money(build, v) do
    n =
      cond do
        is_struct(v, Decimal) -> Decimal.to_float(v)
        is_number(v) -> v
        true -> v |> to_string() |> Float.parse() |> then(&if(match?({_, _}, &1), do: elem(&1, 0)))
      end

    currency = Map.get(build, :cost_currency)
    code = if is_binary(currency) and String.trim(currency) != "", do: currency, else: "USD"

    case n do
      n when is_number(n) and n == 0 -> "Free"
      n when is_float(n) and n == trunc(n) -> Autogenesis.Money.format(trunc(n), code)
      n when is_number(n) -> Autogenesis.Money.format(n, code)
      _ -> to_string(v)
    end
  end

  defp count(nil), do: "No limit"
  defp count(""), do: "No limit"
  defp count(n), do: "#{n}"

  defp audience_word("private", _domain), do: "Invite only"
  defp audience_word("link", _domain), do: "Anyone with the link"
  defp audience_word("domain", domain), do: Autogenesis.DomainDoor.label(domain)
  defp audience_word(_, _domain), do: "Not set"
end
