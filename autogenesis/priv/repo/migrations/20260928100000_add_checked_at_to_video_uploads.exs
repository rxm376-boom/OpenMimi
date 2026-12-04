defmodule Autogenesis.Repo.Migrations.AddCheckedAtToVideoUploads do
  use Ecto.Migration

  # MEDIA-AUDIT D1. The reclaimer took the 200 OLDEST rows every night, and a
  # video still in use keeps its row – so once 200 kept videos were the oldest,
  # every run checked the same 200 and never reached an abandoned upload behind
  # them. `checked_at` lets each run take the rows checked longest ago instead.
  def change do
    alter table(:video_uploads) do
      add :checked_at, :utc_datetime
    end

    create index(:video_uploads, [:checked_at])
  end
end
