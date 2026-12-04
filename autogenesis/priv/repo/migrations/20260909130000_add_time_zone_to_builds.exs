defmodule Autogenesis.Repo.Migrations.AddTimeZoneToBuilds do
  @moduledoc """
  VIRTUAL-PLAN §M2 — THE FLOOR ONLY, and the split is deliberate.

  `Cadence`'s own rule is "the platform schedules days, the page describes
  hours", and `EventIcs` has always emitted a FLOATING `DTSTART` — no TZID. For
  an in-person event that is correct and should stay: 6pm is 6pm where you are
  standing, and a calendar that helpfully shifted it would be wrong.

  Across three timezones it is meaningless, and it fails in the worst possible
  way — not by refusing, but by producing a confidently-wrong calendar entry
  for a viewer who has no reason to doubt it. That is the damaging half of M2
  and this is it: a column, and a real `DTSTART;TZID=` with a VTIMEZONE.

  The EXPENSIVE half — projecting every time into the viewer's own zone
  throughout the UI — is deliberately not built. It can wait for a complaint;
  a wrong calendar entry cannot.

  NULL means FLOATING, exactly as today. Nothing is backfilled, nothing is
  inferred, and every event that exists keeps the behaviour it has.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # An IANA zone name ("America/Chicago"). NULL = floating local time.
      add :time_zone, :string
    end
  end
end
