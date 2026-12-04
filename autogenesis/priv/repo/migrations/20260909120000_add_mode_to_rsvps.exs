defmodule Autogenesis.Repo.Migrations.AddModeToRsvps do
  @moduledoc """
  VIRTUAL-PLAN §M4 — the two cohorts of a hybrid event.

  `channel: "hybrid"` says an event has a room and a link. Without this column
  that is a label: the host is told "mark it hybrid" and never told how many
  are coming to the house, which is the catering count, the chairs and the
  room booking — the planning question itself.

  NULL means unsaid, and it is the only value every existing row can have. An
  event that is not hybrid never asks, so NULL is also the permanent value on
  every in-person and every virtual event.

  It is NOT a fourth status. `going | maybe | no` is load-bearing (the blast,
  the rail subtitle, the share card all read `Rsvps.counts/1`), and `options`
  on the `Rsvp` component only ever NARROWS that set. So the client draws four
  buttons over the existing three facts and `mode` rides along as `plus_ones`
  and `transport` already do. See `Autogenesis.Cohort`.
  """
  use Ecto.Migration

  def change do
    alter table(:rsvps) do
      # in_person | online. NULL = unsaid, or the event has one way in.
      add :mode, :string
    end
  end
end
