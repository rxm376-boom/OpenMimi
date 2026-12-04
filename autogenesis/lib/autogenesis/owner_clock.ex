defmodule Autogenesis.OwnerClock do
  @moduledoc """
  The event's clock as a wall clock, and back again.

  `LifecycleSweeper.owner_clock/3` already answers "what time is it where
  this event happens" (the event's zone, else the host's captured offset,
  else UTC). The send queue needs the other direction too — "5 PM there, as
  a moment" — so both live here over that one reading, and neither half can
  come to disagree with the countdown about what 5 PM means.
  """

  alias Autogenesis.Sandbox
  alias Autogenesis.Workers.LifecycleSweeper

  @doc "Now, on the event's wall clock (a NaiveDateTime)."
  def now_local(build, now \\ DateTime.utc_now()) do
    LifecycleSweeper.owner_clock(build, tz_row(build), now)
  end

  @doc "The event's day, now."
  def today(build, now \\ DateTime.utc_now()), do: build |> now_local(now) |> NaiveDateTime.to_date()

  @doc """
  A wall-clock moment on the event's clock, as UTC. Uses the offset in force
  NOW, which is exact for everything the queue plans (hours to a few days
  ahead) except across a clock change, where it is an hour out – the same
  tolerance the countdown's slots already live with.
  """
  def to_utc(build, %NaiveDateTime{} = local, now \\ DateTime.utc_now()) do
    offset = NaiveDateTime.diff(now_local(build, now), DateTime.to_naive(now), :second)

    local
    |> NaiveDateTime.add(-offset, :second)
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  @doc "A UTC moment on the event's wall clock (the inverse of `to_utc/3`)."
  def to_local(build, %DateTime{} = utc, now \\ DateTime.utc_now()) do
    offset = NaiveDateTime.diff(now_local(build, now), DateTime.to_naive(now), :second)
    utc |> DateTime.to_naive() |> NaiveDateTime.add(offset, :second)
  end

  @doc "`minute` (of the day) on `date`, on the event's clock, as UTC."
  def at(build, %Date{} = date, minute, now \\ DateTime.utc_now()) when is_integer(minute) do
    time = Time.new!(div(minute, 60) |> min(23), rem(minute, 60), 0)
    to_utc(build, NaiveDateTime.new!(date, time), now)
  end

  defp tz_row(%{id: id}) when is_integer(id), do: Sandbox.Store.get_raw(id, "owner_tz", nil)
  defp tz_row(_), do: nil
end
