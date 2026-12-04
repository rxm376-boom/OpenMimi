defmodule Autogenesis.Repo.Migrations.AddHiddenToProfileMemories do
  @moduledoc """
  HIDE FROM MY MEMORIES (owner, Sep 25 2026): one person takes one past event
  out of their OWN memories gallery (and their photo album). Nobody else's
  gallery changes, and it comes back from the gallery's "Hidden" list.

  On `profile_memories` because that row is already one person's own answer
  about one past event (whether it is on their public profile); hiding it
  from themselves also takes it off their profile.
  """
  use Ecto.Migration

  def change do
    alter table(:profile_memories) do
      add :hidden, :boolean, default: false, null: false
    end
  end
end
