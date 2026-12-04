defmodule Autogenesis.Repo.Migrations.CreateCheckIns do
  @moduledoc """
  CHECK-IN (Sep 17 2026) — a host's own record of who actually arrived.

  OPTIONAL AND OFF BY DEFAULT (`builds.check_in`): most events never use it,
  and nothing about an event that does not changes. It is not ticketing — no
  price, no inventory, no gate; a guest nobody scans is never kept out of
  anything. It records arrivals.

  A SIDE TABLE, keyed by who, like the RSVP it sits beside: identity and
  one-per-person are the server's, never the page's. `member_key` is the
  unified member id (account id as a string, or a link guest's token); a
  WALK-IN — somebody at the door who was never on the list — has no key and
  carries the name the host typed.

  `party` is how many people arrived on this check-in (the guest and whoever
  they brought), so the event's real headcount is a sum, not a row count.

  PER ROUND on a recurring event, exactly as the RSVP is: rollover snapshots
  the rows beside the RSVP snapshot and clears them.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :check_in, :boolean, default: false, null: false
    end

    create table(:check_ins) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :member_key, :string
      add :name, :string
      add :party, :integer, default: 1, null: false
      # scan | code | list | walk_in — which door the host used at the door.
      add :method, :string, null: false
      add :checked_in_by, :string

      timestamps(type: :utc_datetime)
    end

    # One check-in per person per event. Walk-ins have no key and are exempt.
    create unique_index(:check_ins, [:build_id, :member_key], where: "member_key IS NOT NULL")
    create index(:check_ins, [:build_id])
  end
end
