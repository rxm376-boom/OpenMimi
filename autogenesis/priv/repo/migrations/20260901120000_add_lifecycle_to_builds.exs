defmodule Autogenesis.Repo.Migrations.AddLifecycleToBuilds do
  use Ecto.Migration

  @moduledoc """
  EVENTS PIVOT (Phase 2): one platform object with a lifecycle type.

  `lifecycle` — what kind of arc this page lives on:
    * "dated"   — orbits a date (party, trip): countdown, day-of, recap.
    * "goal"    — orbits a target (fundraiser, challenge): progress, wraps
                  at threshold.
    * "ongoing" — a standing space (group tracker): no terminus.
  NULL = unclassified (pre-pivot builds, and anything intake can't place).

  `lifecycle_param` — the type's single parameter, as a string:
  an ISO-8601 date/datetime for "dated", a numeric target for "goal",
  empty for "ongoing". Named for the GENERAL object on purpose (never
  `event_date`): the schema must not embed "event" and fight the fundraiser
  or the ongoing tracker later (PIVOT-PLAN, decisions locked).
  """

  def change do
    alter table(:builds) do
      add :lifecycle, :string
      add :lifecycle_param, :string
    end

    create index(:builds, [:lifecycle])
  end
end
