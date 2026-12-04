defmodule Autogenesis.Checkback do
  @moduledoc """
  CHECKBACK-PLAN §1 — did the number Mimi was trying to move actually move?

  Every stamp in the manager half records THAT WE ALREADY DID THIS —
  `watch_fired`, `care_swept`, `shape_day`, `lifecycle_fired`, the room's
  marker, a rule's `last_known_value`. Not one of them records whether it
  worked. That is why the desk can list what Mimi did and say nothing about
  what came of it, and why a host has no evidence on which to hand her
  anything.

  The mechanism, deliberately small:

    * AT ACT TIME the act records WHICH platform fact it was for and what that
      fact read then, inside the `detail` map of the automation_events row it
      already writes. No new table, no migration, and nothing is written back
      afterwards — an append-only log stays append-only.
    * AT READ TIME the current value is a fact `EventBrief` already computed
      for the desk being rendered, so a result line costs no extra query.

  WHAT IT DOES NOT CLAIM. "3 answered since" is a fact about the EVENT, not
  about Mimi. The platform cannot know her reminder is why they answered, and
  every line here is written so that it never says so. Anything that reads as
  credit ("that worked") is out of scope on purpose, and the same limit
  applies to anything that ever charts this.

  A MEASURE EXISTS ONLY WHERE THE PLATFORM CAN COUNT AN ANSWER. Telling people
  it is going to rain has no countable answer, so the weather has no measure
  and its row says nothing afterwards. That is the honest outcome, not a gap.

  Like `Autogenesis.Outcome`, this reads ONLY platform-owned facts, and that
  constraint is what keeps it from drifting into a second pulse.
  """

  # THE TABLE, read by the writer AND the reader. Keys are a concern's FAMILY
  # or a manager VERB — the two names an act can arrive under — and both sit
  # here so the two doors cannot come to measure the same act differently.
  #
  # Every key is a family Watchers actually emits or a verb in Manager's
  # table; there is no "quiet_since" here because no watcher emits that as a
  # family, and a key that matches nothing would be a measure that never fires
  # and never fails.
  @measure_for %{
    # families
    "chase" => "responded",
    "nudge" => "responded",
    "coverage" => "unclaimed",
    "asks" => "asks_owing",
    "guests" => "guests_owing",
    "waitlist" => "pending",
    # verbs, for the doors that arrive without a concern
    "send_blast" => "responded",
    "nudge_send" => "responded",
    "admit_next" => "pending"
  }

  @doc "The measure table, so a test reads the same thing the code does."
  def measure_for, do: @measure_for

  @doc """
  What to merge into an act's log `detail`: the fact it is for and what that
  fact reads right now. `%{}` when this kind of act has no countable answer —
  and an empty map is the whole of "make no claim", since the reader keys off
  the presence of "measure".

  Given a LIST, takes the first name that has a measure. An act arrives under
  a family AND a verb, and that precedence lives here so no caller decides it.
  """
  def stamp(kind, facts) when is_binary(kind) and is_map(facts) do
    with name when is_binary(name) <- Map.get(@measure_for, kind),
         n when is_integer(n) <- read(name, facts) do
      %{"measure" => name, "was" => n}
    else
      _ -> %{}
    end
  end

  def stamp(kinds, facts) when is_list(kinds) do
    Enum.find_value(kinds, %{}, fn k ->
      case stamp(k, facts) do
        %{"measure" => _} = m -> m
        _ -> nil
      end
    end)
  end

  def stamp(_kind, _facts), do: %{}

  @doc """
  READ ONE MEASURE off a brief's facts. Always the OUTSTANDING count — the
  number an act is trying to bring DOWN — so every measure moves the same way
  and one comparison serves all of them.
  """
  def read("responded", %{not_responded: n}) when is_integer(n), do: n

  def read("unclaimed", %{unclaimed: lists}) when is_list(lists) do
    Enum.reduce(lists, 0, fn
      {_list, items}, acc when is_list(items) -> acc + length(items)
      _, acc -> acc
    end)
  end

  def read("asks_owing", %{asks_owing: rows}) when is_list(rows) do
    Enum.reduce(rows, 0, fn
      %{count: c}, acc when is_integer(c) -> acc + c
      _, acc -> acc
    end)
  end

  def read("guests_owing", %{guests_owing: rows}) when is_list(rows) do
    Enum.reduce(rows, 0, fn
      %{missing: m}, acc when is_integer(m) -> acc + m
      _, acc -> acc
    end)
  end

  def read("pending", %{pending: n}) when is_integer(n), do: n

  def read(_name, _facts), do: nil

  @doc """
  What happened since the act, as data: `{:moved, n}` when the outstanding
  count fell, `{:flat, now}` when it did not, `{:rose, now}` when there is
  MORE outstanding than there was, and `:unknown` when this act made no claim
  or the fact can no longer be read.
  """
  def since(detail, facts) when is_map(detail) and is_map(facts) do
    with name when is_binary(name) <- Map.get(detail, "measure"),
         was when is_integer(was) <- Map.get(detail, "was"),
         now when is_integer(now) <- read(name, facts) do
      cond do
        now < was -> {:moved, was - now}
        now > was -> {:rose, now}
        true -> {:flat, now}
      end
    else
      _ -> :unknown
    end
  end

  def since(_detail, _facts), do: :unknown

  @doc """
  The desk's result line for one log row, or nil when there is nothing honest
  to say. Nil is the common case and it is not a failure — most of what Mimi
  does has no countable answer.
  """
  def line(detail, facts) when is_map(detail) and is_map(facts) do
    case since(detail, facts) do
      {:moved, n} -> moved_line(Map.get(detail, "measure"), n)
      {:flat, 0} -> nil
      {:flat, n} -> flat_line(Map.get(detail, "measure"), n)
      {:rose, n} -> flat_line(Map.get(detail, "measure"), n)
      :unknown -> nil
    end
  end

  def line(_detail, _facts), do: nil

  @doc """
  Add a `"result"` to every row of a settings map's log. ONE writer for both
  logs the desk shows (Care's and the Manager's), so the two cannot come to
  word the same fact differently.
  """
  def annotate(%{"log" => rows} = settings, facts) when is_list(rows) and is_map(facts) do
    Map.put(settings, "log", Enum.map(rows, &annotate_row(&1, facts)))
  end

  def annotate(settings, _facts), do: settings

  defp annotate_row(%{} = row, facts) do
    case line(row, facts) do
      nil ->
        row

      text ->
        # `result_moved` is a FACT (the outstanding count fell), not a verdict,
        # and the client only uses it to decide how quietly to say the line.
        row
        |> Map.put("result", text)
        |> Map.put("result_moved", match?({:moved, _}, since(row, facts)))
    end
  end

  defp annotate_row(row, _facts), do: row

  # ── the words ──────────────────────────────────────────────────────────────
  #
  # Each says what the platform counted and stops there. "3 answered since" is
  # a fact; "that worked" would be a claim about cause that nothing here can
  # support.

  defp moved_line("responded", n), do: "#{n} answered since"
  defp moved_line("asks_owing", n), do: "#{n} answered since"
  defp moved_line("unclaimed", n), do: "#{n} claimed since"
  defp moved_line("guests_owing", n), do: "#{n} named since"
  defp moved_line("pending", n), do: "#{n} let in since"
  defp moved_line(_, _), do: nil

  defp flat_line("responded", n), do: "still #{n} to answer"
  defp flat_line("asks_owing", n), do: "still #{n} to answer"
  defp flat_line("unclaimed", n), do: "still #{n} unclaimed"
  defp flat_line("guests_owing", n), do: "still #{n} without a name"
  defp flat_line("pending", n), do: "still #{n} waiting"
  defp flat_line(_, _), do: nil
end
