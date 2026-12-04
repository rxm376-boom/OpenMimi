defmodule Autogenesis.Repo.Migrations.PublicMemories do
  @moduledoc """
  PUBLIC MEMORIES (PUBLIC-MEMORIES-PLAN, Sep 18 2026).

  Two switches decide whether a past event is on somebody's profile, and
  they belong to two different people:

    * `builds.memory_public` — the HOST's. NULL means "follow what the event
      already was" (anyone with the link AND shown to friends or friends of
      friends); true/false is the host's explicit call, either way.
    * `profile_memories` — each PERSON's own row for one event: `shown` on
      their profile or not (NULL = the default for who they are), and
      `photos_public` — whether their own photos join the public memory.

  What a profile shows is worked out on every read from both, never copied,
  so a host turning a memory private takes it off every guest's profile at
  once.

  `friend_memory_notices` is "already told": one row per person per event,
  so the friend alert can never arrive twice for one memory however many
  friends add it. The database enforces it, not the sweeper's timing.

  `released_addresses` holds a custom address after the event it pointed at
  became a memory. Old links keep reaching that event while the row is
  young, and nobody else may claim the name until the hold ends.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :memory_public, :boolean, null: true
    end

    create table(:profile_memories) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :shown, :boolean, null: true
      add :photos_public, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:profile_memories, [:user_id, :build_id])
    create index(:profile_memories, [:build_id])

    create table(:friend_memory_notices) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :build_id, references(:builds, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:friend_memory_notices, [:user_id, :build_id])

    create table(:released_addresses) do
      add :slug, :string, null: false
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :released_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:released_addresses, [:slug])
    create index(:released_addresses, [:build_id])
  end
end
