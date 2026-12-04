defmodule Autogenesis.Repo.Migrations.AddArchetypeToBuilds do
  @moduledoc """
  SKELETON §2: the occasion's SHAPE — gathering | series | trip | drive |
  day_of | decision. The lifecycle says when an event happens; the archetype
  says what kind of thing it is, which is what decides which blocks a page of
  that shape should have and what "on track" means for it.

  Nullable, like `lifecycle`: NULL means unclassified, every consumer falls
  back, and pre-pivot builds are left alone rather than backfilled by guess.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :archetype, :string
    end

    create index(:builds, [:archetype])
  end
end
