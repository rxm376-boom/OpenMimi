defmodule Autogenesis.Repo.Migrations.AddRsvpsAndEventDetails do
  use Ecto.Migration

  @moduledoc """
  HOST-PLAN (Sep 2026) — the facts the platform owns so an event can RUN
  ITSELF.

  §1 THE RSVP IS AN AUDIENCE FACT. It lives on the platform side of the
  line, never in generated `$state`: one `rsvps` row per (build, member).
  `member_key` is the unified member id every other roster surface already
  uses — an account id as a string, or a participant token — so accounts
  and account-less guests answer through the same row, and a participant
  claiming their identity on a new device carries their answer along
  (Participants.claim migrates the key, exactly like member_roles).

  §2 EVENT DETAILS on the build row. Each column earns its place by having
  a platform consumer (.ics, share card, the Rsvp primitive, the sweeper):
    start_time / end_time  "HH:MM" in the organizer's local day (the day
                           itself is `lifecycle_param`, untouched — the
                           rail/sweeper/cadence code never parses times)
    location               %{"name", "address", "lat", "lon"} (PlaceInput's
                           resolved shape; only "name" is required)
    cost_per_person +      the "$15 a head" fact for the card + settle-up
    cost_currency
    capacity               the Rsvp primitive closes at the cap
    plus_ones_max          nil = unlimited, 0 = no plus-ones
    rsvp_deadline          ISO date; the sweeper closes RSVPs after it
    rsvp_closed            the owner's/sweeper's close switch

  §2 CO-HOSTS are a PLATFORM elevation on the collaborator row (server-owned
  identity — never an AST role): can Blast, close RSVPs, lock a date, start
  the next round; can never delete, change visibility, or edit the page.
  `invites.as_cohost` carries the elevation through an accepted invite.
  """

  def change do
    create table(:rsvps) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :member_key, :string, null: false
      add :status, :string, null: false
      add :plus_ones, :integer, null: false, default: 0
      add :note, :string
      # Who wrote it: the member themselves, or a host on their behalf
      # ("set_for"). Audit only.
      add :set_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:rsvps, [:build_id, :member_key])
    create index(:rsvps, [:build_id, :status])

    alter table(:builds) do
      add :start_time, :string
      add :end_time, :string
      add :location, :map
      add :cost_per_person, :decimal
      add :cost_currency, :string
      add :capacity, :integer
      add :plus_ones_max, :integer
      add :rsvp_deadline, :string
      add :rsvp_closed, :boolean, null: false, default: false
    end

    alter table(:collaborators) do
      add :cohost, :boolean, null: false, default: false
    end

    alter table(:invites) do
      add :as_cohost, :boolean, null: false, default: false
    end
  end
end
