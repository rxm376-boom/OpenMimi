defmodule Autogenesis.Repo.Migrations.ProfileMemoriesRemovedDropPhotosPublic do
  @moduledoc """
  Two owner calls on one person's answer about one past event (Sep 27 2026):

    * `removed` – "Remove for good", on the Hidden memories page. A hidden
      memory that never comes back: it leaves the Hidden list too, and that
      event stops reaching the person. `hidden` stays true beside it.
    * `photos_public` is dropped – a guest's own switch for their photos in
      the public memory. The owner: a guest who did not want their photos
      seen would not have added them. The public memory now carries every
      photo the album shows.
  """
  use Ecto.Migration

  def change do
    alter table(:profile_memories) do
      add :removed, :boolean, default: false, null: false
      remove :photos_public, :boolean, default: false
    end
  end
end
