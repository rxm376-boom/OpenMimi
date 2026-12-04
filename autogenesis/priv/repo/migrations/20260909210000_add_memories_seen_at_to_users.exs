defmodule Autogenesis.Repo.Migrations.AddMemoriesSeenAtToUsers do
  use Ecto.Migration

  # SHELL-PLAN §4 — WHEN THIS PERSON LAST OPENED THE MEMORIES GRID.
  #
  # The door in the home chrome badges on what has arrived since. The other
  # half of that comparison is per EVENT (Autogenesis.ArchiveActivity's
  # `archive_media_seen` stamp, which already tracks when an album last
  # changed), and this is the per PERSON half.
  #
  # It is deliberately NOT `archive_media_seen` reused: that stamp is the
  # NOTIFICATION's watermark, shared by everybody on the event, so advancing
  # it because one guest glanced at their grid would silence the push for
  # everyone else on the morning the host approved the photographs.
  #
  # Nullable with no default, and nil is meaningful: somebody who has never
  # opened the grid has nothing to catch up on, so a fresh account gets no
  # badge rather than a badge counting everything they already lived through.
  def change do
    alter table(:users) do
      add :memories_seen_at, :utc_datetime
    end
  end
end
