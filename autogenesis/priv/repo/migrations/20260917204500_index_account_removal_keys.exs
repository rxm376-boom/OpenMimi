defmodule Autogenesis.Repo.Migrations.IndexAccountRemovalKeys do
  @moduledoc """
  LEAVING TAKES YOUR OWN THINGS WITH YOU (Sep 2026, `Accounts.Removal`).

  Deleting an account now removes what the person added everywhere — their
  rows in other people's events, their answers, likes, mutes and check-ins —
  and every one of those reads is keyed by WHO, across all events. Each table
  only had indexes that LEAD with `build_id`, so each of those deletes was a
  sequential scan of the whole table, run inside the deletion's transaction.
  One index per key, built concurrently so no event write waits on it.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create_if_not_exists index(:collection_records, [:created_by], concurrently: true)
    create_if_not_exists index(:rsvps, [:member_key], concurrently: true)
    create_if_not_exists index(:memory_likes, [:member_key], concurrently: true)
    create_if_not_exists index(:event_mutes, [:member_key], concurrently: true)
    create_if_not_exists index(:check_ins, [:member_key], concurrently: true)
  end
end
