defmodule Autogenesis.CallAttendance do
  @moduledoc """
  CALLS-PLAN §3.4 — WHO WAS ON THE CALL, from Zoom.

  Two sources, merged into the same arrival record the personal join link
  writes (`CheckIns`, method `"zoom"` when Zoom saw somebody who never tapped):

    * the webhooks `meeting.participant_joined` / `meeting.participant_left`,
      for join and leave times as they happen;
    * the past-meeting participant report after `meeting.ended`
      (`Workers.ZoomMeetingEnded`), as the record of truth for anything a
      webhook missed.

  MATCHING, best first: the Zoom `registrant_id` (the meeting took
  registration and Mimi registered this guest, `Calls.target_for/2`), then the
  participant's email (Zoom only sends it for somebody signed in to Zoom).
  NEVER a display name – a wrong "came" is worse than a missing one, and the
  tap on the personal link is already recorded.

  Only on the event's day (`JoinLinks.counts_now?/2`'s window, widened to the
  whole of the event's day for a report that arrives after it): the host
  opening their standing club room on a Tuesday to test the camera is not a
  round of the club.

  Times are kept per round in the `"call_attendance"` Store row:
  `%{"2026-10-02" => %{member_key => %{"joined_at", "left_at", "seconds"}}}`,
  and read back by the host's list as "joined 7:02 PM · 48 min".
  """

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Calls, CheckIns, Occurrence, Repo}
  alias Autogenesis.Sandbox.Store

  @store "call_attendance"

  @doc "A webhook's participant joined or left. `kind` is :joined | :left."
  def participant(kind, %{} = object) do
    with %{} = build <- Calls.build_for_meeting(object["id"]),
         true <- Calls.managed?(build),
         true <- on_day?(build),
         %{} = p <- object["participant"],
         key when is_binary(key) <- match(build, p["registrant_id"], p["email"]) do
      at = parse_time(if(kind == :left, do: p["leave_time"], else: p["join_time"]))

      if kind == :joined do
        arrive(build, key)
        stamp(build, key, fn row -> Map.put_new(row, "joined_at", iso(at)) |> Map.put("in_since", iso(at)) end)
      else
        stamp(build, key, fn row ->
          seconds =
            case parse_time(row["in_since"]) do
              %DateTime{} = since -> max(DateTime.diff(at, since), 0)
              _ -> 0
            end

          row
          |> Map.put("left_at", iso(at))
          |> Map.put("seconds", (row["seconds"] || 0) + seconds)
          |> Map.delete("in_since")
        end)
      end

      {:ok, key}
    else
      _ -> :ignored
    end
  rescue
    _ -> :ignored
  end

  @doc """
  The report for one finished instance: every participant matched and recorded,
  with their total time. Returns the match counts, which the telemetry keeps.
  """
  def report(build, rows) when is_list(rows) do
    counts =
      Enum.reduce(rows, %{"registrant" => 0, "email" => 0, "none" => 0}, fn r, acc ->
        {how, key} =
          case {member_by_registrant(build, r["registrant_id"]), member_by_email(build, r["user_email"] || r["email"])} do
            {k, _} when is_binary(k) -> {"registrant", k}
            {_, k} when is_binary(k) -> {"email", k}
            _ -> {"none", nil}
          end

        if key do
          arrive(build, key)

          stamp(build, key, fn row ->
            row
            |> Map.put_new("joined_at", iso(parse_time(r["join_time"])))
            |> Map.put("left_at", iso(parse_time(r["leave_time"])))
            # The report's own total wins over what the webhooks added up: it
            # is Zoom's count of the whole meeting, across every rejoin.
            |> Map.put("seconds", max(total_seconds(rows, r), row["seconds"] || 0))
            |> Map.delete("in_since")
          end)
        end

        Map.update!(acc, how, &(&1 + 1))
      end)

    Autogenesis.Funnel.track("zoom_participants_matched", %{build_id: build.id, props: counts})
    counts
  end

  # The report lists a person once per join; their time is the sum.
  defp total_seconds(rows, r) do
    same = fn x ->
      (is_binary(r["registrant_id"]) and r["registrant_id"] != "" and x["registrant_id"] == r["registrant_id"]) or
        (is_binary(r["user_email"]) and r["user_email"] != "" and x["user_email"] == r["user_email"])
    end

    rows |> Enum.filter(same) |> Enum.map(&(&1["duration"] || 0)) |> Enum.sum()
  end

  @doc "`%{member_key => minutes}` on the call this round, for the host's list."
  def minutes(build) do
    case Store.get_raw(build.id, @store, nil) do
      %{} = by_day ->
        by_day
        |> Map.get(Date.to_iso8601(Occurrence.event_today(build)), %{})
        |> Map.new(fn {k, v} -> {k, div(v["seconds"] || 0, 60)} end)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  # ══ matching ═════════════════════════════════════════════════════════════

  @doc false
  def match(build, registrant_id, email),
    do: member_by_registrant(build, registrant_id) || member_by_email(build, email)

  defp member_by_registrant(build, id) when is_binary(id) and id != "", do: Calls.member_for_registrant(build.id, id)
  defp member_by_registrant(_, _), do: nil

  # Somebody on THIS event with that address: an account on it, or a guest
  # record of it. Never an account that is not on the event.
  defp member_by_email(build, email) when is_binary(email) and email != "" do
    e = String.downcase(String.trim(email))
    candidates = CheckIns.candidates(build)

    account =
      from(u in Autogenesis.Accounts.User, where: fragment("lower(?)", u.email) == ^e, select: u.id, limit: 1)
      |> Repo.one()

    guest =
      from(p in Autogenesis.Sandbox.Participant,
        where: p.build_id == ^build.id and fragment("lower(?)", p.email) == ^e,
        select: p.token,
        limit: 1
      )
      |> Repo.one()

    [account && to_string(account), guest]
    |> Enum.find(&(is_binary(&1) and Map.has_key?(candidates, &1)))
  rescue
    _ -> nil
  end

  defp member_by_email(_, _), do: nil

  # ══ writing ══════════════════════════════════════════════════════════════

  defp arrive(build, key) do
    case Map.get(CheckIns.candidates(build), key) do
      %{} = person -> CheckIns.check_in(build, person, "zoom", "zoom")
      _ -> :ok
    end
  end

  defp stamp(build, key, fun) do
    day = Date.to_iso8601(Occurrence.event_today(build))
    all = Store.get_raw(build.id, @store, nil) || %{}
    today = Map.get(all, day, %{})
    Store.put_quiet(build.id, @store, Map.put(all, day, Map.put(today, key, fun.(Map.get(today, key, %{})))))
  end

  # One of the event's days, or an event with no day to be on at all (no date
  # yet, always-on) – where every call is the call.
  defp on_day?(build) do
    today = Occurrence.event_today(build)

    case Occurrence.next(build, today) do
      nil -> true
      ^today -> true
      _ -> Occurrence.in_span?(build, today)
    end
  end

  defp parse_time(%DateTime{} = t), do: t

  defp parse_time(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, t, _} -> t
      _ -> DateTime.utc_now()
    end
  end

  defp parse_time(_), do: DateTime.utc_now()

  defp iso(%DateTime{} = t), do: t |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
