defmodule Autogenesis.Repo.Migrations.RestoreLanguageOnBuilds do
  use Ecto.Migration

  # `builds.language` is the event's own language (a Details field,
  # `Sandbox.Build`), not Discover's old feed filter. The July migration added
  # it, `20260917160000_drop_discover_storage` removed it with the feed, and a
  # Sep 20 migration put it back – until the Oct 2 review deleted that file as
  # a duplicate of July's. Production had already run it; a database migrated
  # from scratch (a cloud walk, a new laptop, CI) then had no column and every
  # query on builds failed (Journeys 17–22, the set-up).
  #
  # Adds it only where it is missing, so production is untouched.
  def change do
    alter table(:builds) do
      add_if_not_exists :language, :string
    end
  end
end
