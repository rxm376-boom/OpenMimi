defmodule Autogenesis.ScheduleNotice do
  @moduledoc """
  UX-AUDIT-6 M6 — THE SCHEDULE CHANGED, SO OFFER TO TELL EVERYONE.

  The change notice (`Announce`) only ever treated the platform's own facts as
  news: the day, the time, the place, the link. A host who moved dinner from 7
  to 8 in the page's schedule – the list the morning-of message reads – was
  offered nothing, and guests who didn't reopen the page found out on the
  night. Plain wording edits are NOT news (owner, Sep 19 2026: "copy edits
  don't need a suggestion to tell everyone"), so the one thing added is the
  declared SCHEDULE (the `agenda` pointer): its times and its items.

  THE SAME WATERMARK SHAPE as `Announce`: what the audience was last told is
  kept (`"agenda_told"`, per event), and the notice is the gap between that and
  what is true. It is taken the first time the platform sees a schedule on an
  event with somebody on it (`observe/2`, from the desk's read and the daily
  sweep), and moves to the truth whenever anything tells the audience
  (`mark_told/1`, called from `Announce.mark_told/1`). Moving dinner to 8 and
  back to 7 leaves nothing to say.

  The row is the change notice's own (family `announce`, the `announce_send`
  verb), so a host who handed "Telling people about changes" to Mimi has this
  handed over too, on the same ten-minute settle.
  """

  alias Autogenesis.{Agenda, Sandbox}

  @key "agenda_told"
  @max_lines 3

  @doc "A schedule as the watermark keeps it: `[%{\"title\", \"day\", \"at\"}]`."
  def normalize(items) when is_list(items) do
    items
    |> Enum.map(fn i ->
      %{
        "title" => i |> Map.get(:title) |> to_string() |> String.trim(),
        "day" => i |> Map.get(:day) |> iso(),
        "at" => if(Map.get(i, :all_day) == true, do: nil, else: clock(Map.get(i, :at)))
      }
    end)
    |> Enum.reject(&(&1["title"] == ""))
  end

  def normalize(_), do: []

  defp iso(%Date{} = d), do: Date.to_iso8601(d)
  defp iso(_), do: nil

  defp clock(%NaiveDateTime{} = t), do: t |> NaiveDateTime.to_time() |> Time.to_iso8601() |> String.slice(0, 5)
  defp clock(_), do: nil

  @doc "What the audience was last told, or nil before anything was taken."
  def told(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @key, nil) do
      %{"items" => items} when is_list(items) -> items
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def told(_), do: nil

  @doc """
  Take the first watermark, if there is none yet and somebody is on the event
  to have been told. Returns what the watermark is now (or nil).
  """
  def observe(%{id: id} = build, items) when is_integer(id) do
    case told(id) do
      nil ->
        now = normalize(items)

        if now != [] and Autogenesis.Announce.audience_size(build) > 0 do
          Sandbox.Store.put_quiet(id, @key, %{"items" => now})
          now
        end

      t ->
        t
    end
  rescue
    _ -> nil
  end

  def observe(_, _), do: nil

  @doc "Everything that tells the audience also tells them the schedule as it stands."
  def mark_told(%{id: id} = build) when is_integer(id) do
    case told(id) do
      nil -> :ok
      _ -> Sandbox.Store.put_quiet(id, @key, %{"items" => normalize(Agenda.items(build))})
    end

    :ok
  rescue
    _ -> :ok
  end

  def mark_told(_), do: :ok

  @doc """
  The pending notice, PURE over the two lists: nil when nothing a guest acts
  on changed, else `%{id, lines, draft}` – the id a fingerprint of the change,
  so a new change is a new desk row and putting one down never silences the
  next.
  """
  def diff(build, told, items) when is_list(told) do
    now = normalize(items)
    lines = changes(told, now)

    if lines == [] do
      nil
    else
      shown = Enum.take(lines, @max_lines)
      more = length(lines) - length(shown)
      changes = Enum.join(shown, "; ") <> if(more > 0, do: " and #{more} more", else: "")

      %{
        id: "announce:schedule:" <> fingerprint(told, now),
        lines: lines,
        draft:
          Autogenesis.Words.text(build, "announce.schedule", %{
            "title" => Map.get(build, :title) || "the event",
            "changes" => changes
          })
      }
    end
  end

  def diff(_, _, _), do: nil

  @doc false
  # Public so a test can pin the wording without a build. Items match by their
  # title: the same title at a new time MOVED, a new title was ADDED, a title
  # that is gone was DROPPED. A reworded title reads as one dropped and one
  # added, which is what a guest needs to hear anyway.
  def changes(told, now) do
    was = Map.new(told, &{&1["title"], &1})
    is = Map.new(now, &{&1["title"], &1})

    moved =
      for {title, n} <- is, Map.has_key?(was, title), was[title]["at"] != n["at"] or was[title]["day"] != n["day"] do
        w = was[title]
        same_day? = w["day"] == n["day"]

        case {w["at"], n["at"]} do
          {a, b} when is_binary(a) and is_binary(b) and same_day? -> "#{title} moved from #{pretty(a)} to #{pretty(b)}"
          {_, b} when is_binary(b) -> "#{title} is now at #{pretty(b)}#{day_bit(w, n)}"
          _ -> "#{title} moved#{day_bit(w, n)}"
        end
      end

    added = for {title, n} <- is, not Map.has_key?(was, title), do: "added #{title}#{if n["at"], do: " at #{pretty(n["at"])}", else: ""}"
    dropped = for {title, _} <- was, not Map.has_key?(is, title), do: "#{title} is off the schedule"

    Enum.sort(moved) ++ Enum.sort(added) ++ Enum.sort(dropped)
  end

  defp day_bit(%{"day" => d}, %{"day" => d}), do: ""
  defp day_bit(_, %{"day" => d}) when is_binary(d), do: " on #{Autogenesis.Announce.long_date(d)}"
  defp day_bit(_, _), do: ""

  # "19:00" -> "7 PM", "19:30" -> "7:30 PM".
  defp pretty(hhmm) do
    case String.split(hhmm, ":") do
      [h, m] ->
        {h, _} = Integer.parse(h)
        suffix = if h >= 12, do: "PM", else: "AM"
        h12 = if rem(h, 12) == 0, do: 12, else: rem(h, 12)
        if m == "00", do: "#{h12} #{suffix}", else: "#{h12}:#{m} #{suffix}"

      _ ->
        hhmm
    end
  rescue
    _ -> hhmm
  end

  defp fingerprint(was, now) do
    :crypto.hash(:sha256, inspect(was) <> "|" <> inspect(now))
    |> Base.encode16(case: :lower)
    |> String.slice(0, 12)
  end
end
