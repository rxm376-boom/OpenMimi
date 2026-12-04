defmodule Autogenesis.Repo.Migrations.CreateAttendances do
  @moduledoc """
  A MEMORY IS NOT THE HOST'S TO DELETE (MEMORIES-PLAN §5).

  Membership is a STATE — you are on this event, you can open it, you are in
  its roster. Attendance is a FACT — you were on it when it happened. The two
  were the same row, so a host's "Remove" on an event that already happened,
  and a person's own "Leave", deleted the collaborator row and with it every
  trace that they had ever been there: the event left their rail, their archive
  wall and their memories, and nothing said so.

  This table holds the fact. A row is written ONLY at the moment membership is
  about to be lost on an event that has already happened, so it stays small and
  needs no backfill: for everybody who is still a member, the collaborator row
  is already the record, and the grid reads the union of the two.

  DELIBERATELY NOT MEMBERSHIP. Nothing here grants access to a page. Every
  existing collaborator query is untouched by design — a nullable column on
  `collaborators` would have silently widened ~20 of them, and a miss there is
  a hole rather than a bug.

  Accounts only. A token guest has no rail and no grid, so there is no memory
  for the platform to protect; removing one is a roster edit, which is the
  host's.
  """
  use Ecto.Migration

  def change do
    create table(:attendances) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false

      # When membership ended. Always set on insert — a row exists BECAUSE
      # somebody stopped being a member — but kept as a timestamp rather than a
      # flag so "left in March" can be told apart from "left last night".
      add :released_at, :utc_datetime, null: false

      # WHY it ended, in the two words the product has for it: "removed" (the
      # host took them off) or "left" (they took themselves off). The grid does
      # not care; a person asking why an event is read-only does.
      add :reason, :string, null: false, default: "removed"

      timestamps(type: :utc_datetime)
    end

    # You were either at it or you weren't. A second release re-stamps rather
    # than stacking rows.
    create unique_index(:attendances, [:build_id, :user_id])
    # The grid's own read: every event this person was at and is no longer on.
    create index(:attendances, [:user_id])
  end
end
