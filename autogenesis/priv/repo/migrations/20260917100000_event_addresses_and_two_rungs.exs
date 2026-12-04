defmodule Autogenesis.Repo.Migrations.EventAddressesAndTwoRungs do
  @moduledoc """
  ADDRESS-PLAN (Sep 17 2026) — an event's address is `mimi.example/<handle>/<event>`,
  and who can get in has two answers, not three.

  1. `user_handles` — EVERY handle a person has held, lowercased. A username
     change adds a row and removes none, so a link sent under the old handle
     keeps opening, and nobody else can take a name that is still out there in
     somebody's group chat. Backfilled from today's usernames.

  2. `event_addresses` — EVERY path an event has had under its host, and
     `builds.address`, the current one. The path follows the title; a rename
     adds a row, so the old link still resolves to the same event.

  3. The PUBLIC rung folds into LINK. Public did four jobs: open without the
     share token, shown on friends' homes, listed on the host's other events,
     and reopenable by past guests. The link is no longer a secret, so the
     first and last are what "anyone with the link" now means. Showing is
     `share_with`'s job, so a public event that showed nobody is set to show
     friends — what it was already doing.
  """
  use Ecto.Migration

  def up do
    create table(:user_handles) do
      add :handle, :string, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:user_handles, [:handle])
    create index(:user_handles, [:user_id])

    create table(:event_addresses) do
      add :owner_id, references(:users, on_delete: :delete_all), null: false
      add :path, :string, null: false
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:event_addresses, [:owner_id, :path])
    create index(:event_addresses, [:build_id])

    alter table(:builds) do
      add :address, :string
    end

    execute("""
    INSERT INTO user_handles (handle, user_id, inserted_at)
    SELECT lower(username), id, now() FROM users
    WHERE username IS NOT NULL AND username <> ''
    ON CONFLICT DO NOTHING
    """)

    execute("UPDATE builds SET share_with = 'friends' WHERE visibility = 'public' AND share_with = 'none'")
    execute("UPDATE builds SET visibility = 'link' WHERE visibility = 'public'")
  end

  def down do
    alter table(:builds) do
      remove :address
    end

    drop table(:event_addresses)
    drop table(:user_handles)
    # The rung fold is not reversed: which link events were public is gone.
  end
end
