defmodule Autogenesis.ExampleCrowd do
  @moduledoc """
  PLAY-IT-THROUGH-PLAN §3.4 — THE MADE-UP GUESTS THE REPLAY NEEDS.

  Some of what Mimi sends exists only because of what people do: the chase
  goes to whoever hasn't answered, "You hit the number" fires at a count, the
  maybes are asked to decide only if there are maybes. A replay of an event
  that has not happened yet cannot show those without people, so it borrows
  these – and says so, on screen, every time ("Example guests").

  What this is allowed to decide: WHEN an only-if send would plausibly happen,
  and HOW MANY it would reach. Nothing else. It never supplies a name, it is
  never drawn on the pages (the pages show the event's real data), and it
  saves nothing. It describes no real guest – we are not a CRM, and a replay
  must never read as a record of what somebody did.

  Deterministic from the build id, so the same event replays the same way
  every time it is opened and a "changed since you last played" diff is about
  the host's changes, not a reshuffled crowd.
  """

  @doc """
  `%{size:, answered_by: [{day_offset, share}], maybes:, nos:, silent:}` for a
  build. `size` is the invited count when there is one, else the capacity,
  else 12. Offsets are days after the event was made.
  """
  def for(build, facts \\ %{}) do
    known =
      Enum.find(
        [get_in(facts, [:counts, :invited]), Map.get(facts, :invited_count), Map.get(build, :capacity)],
        &(is_integer(&1) and &1 > 0)
      )

    size = min(known || 12, 200)

    seed = :erlang.phash2({:example_crowd, Map.get(build, :id)}, 1000)
    silent = max(1, round(size * (0.12 + rem(seed, 5) / 100)))
    nos = max(1, round(size * 0.08))
    maybes = max(1, round(size * (0.10 + rem(div(seed, 5), 4) / 100)))

    %{
      size: size,
      maybes: maybes,
      nos: nos,
      silent: silent,
      yes: max(size - maybes - nos - silent, 0),
      # Most answer in the first week, the tail trickles in.
      answered_by: [{1, 0.35}, {3, 0.55}, {7, 0.75}, {14, 0.85}]
    }
  end

  @doc """
  The day (offset from the day the event was made) the example crowd reaches
  `n` yeses, or nil when it never does.
  """
  def day_reaching(crowd, n) when is_integer(n) and n > 0 do
    if n > crowd.yes do
      nil
    else
      share = n / max(crowd.yes, 1)

      Enum.find_value(crowd.answered_by, fn {day, s} -> if s >= share, do: day end) || 21
    end
  end

  def day_reaching(_, _), do: nil
end
