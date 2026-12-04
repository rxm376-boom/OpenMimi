defmodule Autogenesis.RsvpDays do
  @moduledoc """
  MULTIDAY-PLAN §4 — "Which days?": per-day RSVP on an event that runs
  several days.

  WHY A PROP, the `Transport` argument once more: the RSVP is where the
  platform asks people things, so the page declares `"days": true` on its own
  Rsvp and the question is asked in the Going step. A prop is edited through
  the one `set_style` writer the human, the builder and Mimi share. On a
  one-day event the prop is IGNORED — not an error, because a trip that was
  three days and is now one should not break its page, it should stop asking.

  THE DEFAULT IS ONE ANSWER FOR THE WHOLE EVENT (owner ruling, Sep 19). A
  going guest with the question on picks one or more days, all of them
  preselected; a maybe or a no never picks.

  WHAT IS STORED, and why numbers: `rsvps.days` is a list of 1-based DAY
  NUMBERS, never dates, so moving a Fri–Sun trip a week keeps "I'm coming
  days 1 and 2". `[]` is the whole event — which is also what every answer
  written before the column existed means, and what a guest who ticked every
  day is stored as, so a span that later grows keeps them on the new day too.
  Numbers past the current span are ignored AT READ TIME rather than deleted:
  a span shortened by mistake and put back must not have eaten anybody's
  answer. A stored pick that is ALL past the span reads as the whole event,
  because the one fact still standing is that they said they are going.

  PLUS-ONES COUNT ON EVERY PICKED DAY — the party travels together; a guest
  bringing somebody for one night only is a thing to say in the note.

  PRIVACY — the needs/transport precedent, not the asks one. The per-day
  COUNTS are arithmetic over the going headcount the page already shows
  ("12 on Sat 4 · 9 on Sun 5"), so they ride to every viewer. WHO is coming which day
  is the host's list: `people` is emptied by `GuestPrivacy.gate_rsvp` for
  everyone else, exactly like transport people.

  THE WORDS. "Which days?" is the default heading; the page's Rsvp may carry
  `days_label` to say it differently (like `note_label`), so the host can
  change every word a guest reads. The day chips ("Fri 3") are dates, not
  copy.

  Pure where it can be: everything that reads rows takes them, so the rules
  are pinned without a database. `absent_keys/2` is the one socket-free,
  DB-reading entry — the countdown's morning line calls it to skip the people
  who are not there that day.
  """

  alias Autogenesis.Occurrence

  @default_label "Which days?"
  @label_max 60

  @weekdays ~w(Mon Tue Wed Thu Fri Sat Sun)

  @doc "The heading a guest reads when the page declares no `days_label`."
  def default_label, do: @default_label

  # ==================================================================
  # THE DECLARATION
  # ==================================================================

  @doc """
  Does the page's own Rsvp declare `"days": true`? Reads the same node
  `Transport.asked?/1` does — never a per-session Rsvp, whose answer is about
  one session and has no days to pick.
  """
  def declared?(ast) when is_map(ast) do
    case Autogenesis.Rsvps.event_rsvp_node(ast) do
      %{"days" => true} -> true
      %{"days" => "true"} -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  def declared?(_), do: false

  @doc "True when the question is actually ASKED: declared, and the event runs several days."
  def asked?(build, ast), do: declared?(ast) and Occurrence.multi_day?(build)

  @doc "The heading over the day chips – the page's `days_label`, else \"Which days?\"."
  def label(ast) when is_map(ast) do
    case Autogenesis.Rsvps.event_rsvp_node(ast) do
      %{"days_label" => l} when is_binary(l) ->
        case String.trim(l) do
          "" -> @default_label
          s -> String.slice(s, 0, @label_max)
        end

      _ ->
        @default_label
    end
  rescue
    _ -> @default_label
  end

  def label(_), do: @default_label

  # ==================================================================
  # THE SPAN
  # ==================================================================

  @doc "How many days the event runs, when it runs several; nil for a one-day event."
  def span_length(build) do
    if Occurrence.multi_day?(build), do: Occurrence.span_length(build)
  end

  @doc """
  The event's days as the chips draw them: `[%{"n" => 1, "date" => "2026-10-02",
  "label" => "Fri 2"}]`. [] on a one-day event.
  """
  def days(build) do
    if Occurrence.multi_day?(build) do
      build
      |> Occurrence.span_days()
      |> Enum.with_index(1)
      |> Enum.map(fn {d, n} -> %{"n" => n, "date" => Date.to_iso8601(d), "label" => day_label(d)} end)
    else
      []
    end
  end

  @doc "\"Fri 3\" – the short chip label for a day."
  def day_label(%Date{} = d), do: "#{Enum.at(@weekdays, Date.day_of_week(d) - 1)} #{d.day}"

  # ==================================================================
  # THE ANSWER
  # ==================================================================

  @doc """
  Canonicalize a guest's pick against the span: integers (or numeric strings)
  in 1..len, deduplicated and sorted. Every day picked – or nothing usable
  sent – is `[]`, the whole event.
  """
  def normalize(list, len) when is_list(list) and is_integer(len) and len > 0 do
    picked =
      list
      |> Enum.map(&to_int/1)
      |> Enum.filter(&(is_integer(&1) and &1 >= 1 and &1 <= len))
      |> Enum.uniq()
      |> Enum.sort()

    if picked == Enum.to_list(1..len), do: [], else: picked
  end

  def normalize(_, _), do: []

  @doc """
  The days this row is coming, as numbers, against a span of `len` days.
  Stored numbers past the span are ignored; nothing left (or `[]`) is every
  day.
  """
  def picked(row, len) when is_integer(len) and len > 0 do
    stored =
      row
      |> stored_days()
      |> Enum.filter(&(is_integer(&1) and &1 >= 1 and &1 <= len))
      |> Enum.uniq()
      |> Enum.sort()

    if stored == [], do: Enum.to_list(1..len), else: stored
  end

  def picked(_row, _len), do: []

  @doc "Did this row pick a subset (rather than the whole event)?"
  def partial?(row, len) when is_integer(len) and len > 0, do: length(picked(row, len)) < len
  def partial?(_, _), do: false

  defp stored_days(%{days: l}) when is_list(l), do: l
  defp stored_days(%{"days" => l}) when is_list(l), do: l
  defp stored_days(_), do: []

  # ==================================================================
  # READING BACK
  # ==================================================================

  # The rows that hold a seat: admitted GOING answers on the event itself.
  # A maybe has not picked; a pending approval is not in yet.
  defp going(rows) do
    Enum.filter(rows, fn r ->
      Map.get(r, :status) == "going" and Map.get(r, :approval) in [nil, "approved"] and
        (Map.get(r, :item_key) || "") == ""
    end)
  end

  @doc """
  Per-day headcount over the rows handed in: one entry per day of the span,
  `%{"n", "date", "label", "going", "headcount"}` – `going` answers and the
  seats they hold (plus-ones counted on every day picked). [] on a one-day
  event. COUNTS ONLY; safe for every viewer.
  """
  def headcount(build, rows) when is_list(rows) do
    case days(build) do
      [] ->
        []

      days ->
        len = length(days)
        coming = going(rows)

        Enum.map(days, fn d ->
          here = Enum.filter(coming, &(d["n"] in picked(&1, len)))

          Map.merge(d, %{
            "going" => length(here),
            "headcount" => Enum.reduce(here, 0, fn r, acc -> acc + 1 + (Map.get(r, :plus_ones) || 0) end)
          })
        end)
    end
  rescue
    _ -> []
  end

  def headcount(_, _), do: []

  @doc """
  The per-day line: "12 on Fri 3 · 15 on Sat 4 · 9 on Sun 5". nil when every
  day holds the same number — then the event's own headcount already says it.
  Counts only, so it is safe on the page.
  """
  def line(per_day) when is_list(per_day) and per_day != [] do
    counts = Enum.map(per_day, & &1["headcount"])

    if Enum.uniq(counts) == [hd(counts)] do
      nil
    else
      Enum.map_join(per_day, " · ", &"#{&1["headcount"]} on #{&1["label"]}")
    end
  end

  def line(_), do: nil

  @doc """
  WHO is coming which day, for the host: only the going guests who picked a
  subset (everyone else is every day, which the headcount already says).
  `[%{"key", "name", "days" => [n], "labels" => "Fri 3, Sat 4"}]`. HOSTS ONLY
  — `GuestPrivacy.gate_rsvp` empties it for everyone else.
  """
  def people(build, rows, name_of) when is_list(rows) do
    case days(build) do
      [] ->
        []

      days ->
        len = length(days)
        label_of = Map.new(days, &{&1["n"], &1["label"]})

        rows
        |> going()
        |> Enum.filter(&partial?(&1, len))
        |> Enum.map(fn r ->
          picks = picked(r, len)

          %{
            "key" => r.member_key,
            "name" => Map.get(name_of || %{}, r.member_key, "Guest"),
            "days" => picks,
            "labels" => Enum.map_join(picks, ", ", &Map.get(label_of, &1))
          }
        end)
    end
  rescue
    _ -> []
  end

  def people(_, _, _), do: []

  @doc """
  The host-facing cell for one row (the guest list download): "Fri 3, Sat 4",
  "All days", or "" for anybody who is not going.
  """
  def cell(build, row) do
    case days(build) do
      [] ->
        ""

      days ->
        len = length(days)

        cond do
          Map.get(row, :status) != "going" -> ""
          not partial?(row, len) -> "All days"
          true ->
            label_of = Map.new(days, &{&1["n"], &1["label"]})
            row |> picked(len) |> Enum.map_join(", ", &Map.get(label_of, &1))
        end
    end
  end

  @doc """
  The `days` block of the rsvp payload. `mine` is the viewer's own pick as day
  numbers (every day when they took the default) — nil unless they are going.
  """
  def payload(build, rows, viewer_key, name_of, ast) do
    asked? = asked?(build, ast || %{})
    per_day = if asked?, do: headcount(build, rows), else: []
    len = length(per_day)

    # DAYS-AND-SLOTS-PLAN §A2: a day with its own limit says so on its chip –
    # the limit, what is left, and "full". Counts only, like the rest.
    limits = if asked?, do: Autogenesis.PerDay.capacities(build), else: %{}

    per_day =
      Enum.map(per_day, fn d ->
        case Map.get(limits, d["n"]) do
          nil -> d
          cap -> Map.merge(d, %{"capacity" => cap, "left" => max(cap - d["headcount"], 0), "full" => d["headcount"] >= cap})
        end
      end)

    mine =
      with true <- asked?,
           key when not is_nil(key) <- viewer_key,
           %{} = r <- Enum.find(rows, &(to_string(Map.get(&1, :member_key)) == to_string(key) and (Map.get(&1, :item_key) || "") == "")),
           "going" <- Map.get(r, :status) do
        picked(r, len)
      else
        _ -> nil
      end

    %{
      "asked" => asked?,
      "label" => label(ast || %{}),
      "days" => per_day,
      "line" => line(per_day),
      "mine" => mine,
      "people" => if(asked?, do: people(build, rows, name_of), else: [])
    }
  end

  @doc """
  THE COUNTDOWN'S READ: the member keys of going guests who did NOT pick this
  day, so the morning line for day N goes only to the people who are there.

  [] whenever the question is not asked (the prop off, a one-day event) or the
  day is not one of the event's days — nobody is absent from a day that has
  no split. Reads the build's own page and rows; best-effort, never raises.
  """
  def absent_keys(%{id: id} = build, %Date{} = day) when is_integer(id) do
    ast = decode(Map.get(build, :raw_code))

    with true <- asked?(build, ast),
         {first, last} <- Occurrence.span(build, day),
         true <- Date.compare(day, first) != :lt and Date.compare(day, last) != :gt do
      n = Date.diff(day, first) + 1
      len = Date.diff(last, first) + 1

      id
      |> Autogenesis.Rsvps.list()
      |> going()
      |> Enum.reject(&(n in picked(&1, len)))
      |> Enum.map(& &1.member_key)
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  def absent_keys(_, _), do: []

  @doc """
  The seats coming on one day (going answers plus their plus-ones), or nil
  when the day is not one of the event's. On an event that does not ask, that
  is the whole headcount – everyone going is there every day.
  """
  def headcount_on(%{id: id} = build, %Date{} = day) when is_integer(id) do
    rows = Autogenesis.Rsvps.list(id)

    case Occurrence.span(build, day) do
      {first, last} ->
        if Date.compare(day, first) != :lt and Date.compare(day, last) != :gt do
          absent = MapSet.new(absent_keys(build, day))

          rows
          |> going()
          |> Enum.reject(&MapSet.member?(absent, &1.member_key))
          |> Enum.reduce(0, fn r, acc -> acc + 1 + (r.plus_ones || 0) end)
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  def headcount_on(_, _), do: nil

  defp decode(json) when is_binary(json) and json != "" do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp to_int(n) when is_integer(n), do: n

  defp to_int(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_), do: nil
end
