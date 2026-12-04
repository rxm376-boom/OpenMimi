defmodule Autogenesis.PerDay do
  @moduledoc """
  DAYS-AND-SLOTS-PLAN §A — EACH DAY, WHERE THE HOST WANTS IT (Sep 29 2026).

  Owner: "it should be optional to even count for each day (maybe day 3 has a
  count but day 2 doesn't)". So nothing here is on by default, and every
  choice is per DAY: a day may have its own door (`"door" => true`) and its
  own limit (`"capacity" => 40`). A day with neither is simply part of the
  event, exactly as every day was before.

  ## Stored

  `builds.per_day`, one map, keyed by DAY NUMBER as a string (1-based) —
  never a date. The `rsvps.days` precedent: moving a Fri–Sun weekend a week
  keeps "day 2 has its own door". Written ONLY through `details_changeset`
  (so Settings, Ask Mimi's card, the desk and staging all carry it), which
  runs `normalize/1`: junk is dropped, a day number outside
  `1..Build.max_span_days/0` or a limit that is not a positive whole number
  is refused with a sentence.

  ## Read

  Every reader goes through `get/1`, which answers `%{}` on a one-day event
  and leaves out days past the current span. They are IGNORED rather than
  deleted, for the reason `RsvpDays` gives: a span shortened by mistake and
  put back must not have eaten the host's choices.
  """

  alias Autogenesis.{Occurrence, RsvpDays}

  @max_capacity 99_999

  # ══ the write ════════════════════════════════════════════════════════════

  @doc """
  The one shape every writer's value is turned into: `{:ok, map}` with string
  day keys and only what is set (`"door" => true`, `"capacity" => n`), or
  `{:error, sentence}`. nil and "" are the empty map.
  """
  def normalize(nil), do: {:ok, %{}}
  def normalize(""), do: {:ok, %{}}

  def normalize(%{} = raw) do
    max = Autogenesis.Sandbox.Build.max_span_days()

    Enum.reduce_while(raw, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
      with {:ok, n} <- day_number(k, max),
           {:ok, entry} <- entry(v) do
        {:cont, {:ok, if(entry == %{}, do: acc, else: Map.put(acc, Integer.to_string(n), entry))}}
      else
        {:error, msg} -> {:halt, {:error, msg}}
      end
    end)
  end

  def normalize(_), do: {:error, "must be a map of days"}

  defp day_number(k, max) do
    n =
      case k do
        i when is_integer(i) -> i
        a when is_atom(a) -> parse_int(Atom.to_string(a))
        s when is_binary(s) -> parse_int(s)
        _ -> nil
      end

    if is_integer(n) and n >= 1 and n <= max, do: {:ok, n}, else: {:error, "has a day that is not one of the event's days"}
  end

  defp entry(%{} = v) do
    v = Map.new(v, fn {k, x} -> {to_string(k), x} end)

    with {:ok, cap} <- capacity(Map.get(v, "capacity")) do
      entry =
        %{}
        |> then(&if(Map.get(v, "door") in [true, "true"], do: Map.put(&1, "door", true), else: &1))
        |> then(&if(is_integer(cap), do: Map.put(&1, "capacity", cap), else: &1))

      {:ok, entry}
    end
  end

  defp entry(nil), do: {:ok, %{}}
  defp entry(_), do: {:error, "has a day that is not a set of choices"}

  defp capacity(nil), do: {:ok, nil}
  defp capacity(""), do: {:ok, nil}
  defp capacity(n) when is_integer(n) and n > 0 and n <= @max_capacity, do: {:ok, n}
  defp capacity(f) when is_float(f), do: capacity(trunc(f))

  defp capacity(s) when is_binary(s) do
    case parse_int(s) do
      nil -> {:error, "has a day limit that is not a number"}
      n -> capacity(n)
    end
  end

  defp capacity(_), do: {:error, "has a day limit that is not a positive number"}

  defp parse_int(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  @doc "The stored choices for days PAST the current span, kept through a write."
  def beyond_span(build) when is_map(build) do
    len = Occurrence.span_length(build) || 1

    (Map.get(build, :per_day) || %{})
    |> Enum.filter(fn {k, _} ->
      case parse_int(to_string(k)) do
        n when is_integer(n) -> n > len
        _ -> false
      end
    end)
    |> Map.new()
  rescue
    _ -> %{}
  end

  def beyond_span(_), do: %{}

  # ══ the read ═════════════════════════════════════════════════════════════

  @doc """
  The event's per-day choices as `%{n => %{door: bool, capacity: int | nil}}`,
  only for days inside the current span. `%{}` on a one-day event.
  """
  def get(build) when is_map(build) do
    case Occurrence.span_length(build) do
      len when is_integer(len) and len > 1 ->
        (Map.get(build, :per_day) || %{})
        |> Enum.flat_map(fn {k, v} ->
          n = if is_integer(k), do: k, else: parse_int(to_string(k))

          if is_integer(n) and n >= 1 and n <= len and is_map(v) do
            [{n, %{door: Map.get(v, "door") == true, capacity: positive(Map.get(v, "capacity"))}}]
          else
            []
          end
        end)
        |> Map.new()

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  def get(_), do: %{}

  defp positive(n) when is_integer(n) and n > 0, do: n
  defp positive(_), do: nil

  @doc "The day numbers whose door the host counts on its own, in order."
  def door_days(build) do
    build |> get() |> Enum.filter(fn {_n, e} -> e.door end) |> Enum.map(&elem(&1, 0)) |> Enum.sort()
  end

  @doc "Does the host count ANY day's door on its own?"
  def door_by_day?(build), do: door_days(build) != []

  @doc "`%{n => limit}` for the days with their own limit."
  def capacities(build) do
    build |> get() |> Enum.flat_map(fn {n, e} -> if e.capacity, do: [{n, e.capacity}], else: [] end) |> Map.new()
  end

  @doc "Day n's own limit, or nil."
  def capacity(build, n) when is_integer(n), do: Map.get(capacities(build), n)
  def capacity(_, _), do: nil

  @doc "Which day of the span `day` is (1-based), or nil outside it / on a one-day event."
  def number_on(build, %Date{} = day) do
    case Occurrence.day_of_span(build, day) do
      {n, _of} -> n
      _ -> nil
    end
  end

  def number_on(_, _), do: nil

  @doc "The date of day n, or nil."
  def date_of(build, n) when is_integer(n) and n >= 1 do
    case Occurrence.span(build) do
      {first, last} ->
        d = Date.add(first, n - 1)
        if Date.compare(d, last) != :gt, do: d

      _ ->
        nil
    end
  end

  def date_of(_, _), do: nil

  @doc "\"Sat 4\" – the chip label for day n, or \"Day n\" when it has no date."
  def label(build, n) do
    case date_of(build, n) do
      %Date{} = d -> RsvpDays.day_label(d)
      _ -> "Day #{n}"
    end
  end

  @doc """
  Every day of the span with what the host chose for it – what Settings and the
  guest's chips draw: `[%{"n", "date", "label", "door", "capacity"}]`. [] on a
  one-day event.
  """
  def payload(build) do
    chosen = get(build)

    build
    |> RsvpDays.days()
    |> Enum.map(fn d ->
      e = Map.get(chosen, d["n"], %{door: false, capacity: nil})
      Map.merge(d, %{"door" => e.door, "capacity" => e.capacity})
    end)
  end
end
