defmodule Autogenesis.Repo.Migrations.CreateUploadRemovals do
  @moduledoc """
  REMOVING A PHOTO REMOVES THE FILE (Sep 17 2026).

  Taking a photograph down used to delete its row and nothing else: the
  object stayed in the bucket and `/files/<key>` kept serving it, with a
  public one-year cache header, to anybody who had the link. One row here per
  uploaded object the platform has been asked to let go of.

    * `blocks_serving` — the proxy answers 404 for this key from the moment
      the row exists. A photo taken down is gone at once, not after a sweep.
      Event deletion does NOT set it: the rows it writes only schedule the
      delete, because a forked event may still be showing the same file and
      the reference check is the reclaimer's job, not the delete request's.
    * `delete_after` — the grace before the reclaimer may delete the object
      (and its thumbnail). Undo lifts the row inside it.
    * `deleted_at` — the object is gone. The row is kept as the tombstone:
      a stale link keeps answering 404 without a round trip to storage.

  `build_id` is NOT a foreign key: the event-deletion rows are written for an
  event that is about to stop existing, and a cascade would take the schedule
  down with it.
  """
  use Ecto.Migration

  def change do
    create table(:upload_removals) do
      add :key, :string, size: 512, null: false
      add :build_id, :bigint
      add :reason, :string, null: false
      add :blocks_serving, :boolean, null: false, default: true
      add :delete_after, :utc_datetime, null: false
      add :deleted_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:upload_removals, [:key])
    # The reclaimer's read: what is due and not done yet.
    create index(:upload_removals, [:delete_after], where: "deleted_at IS NULL")
  end
end
