defmodule Autogenesis.Repo.Migrations.SlugHoldsAndTombstone do
  use Ecto.Migration

  # Phase 4 (SPEC_audience_tiers.md): username subdomains.
  #
  # slug_holds — when a published Mylinks page's slug moves (username change),
  # the OLD slug is held for 3 days so the owner can revert. A hold is a claim
  # blocker for everyone except the holding build; expired holds are lazily
  # deleted at the next claim attempt.
  #
  # builds.slug_changed_hands_at — stamped when a build claims a slug whose
  # (expired) hold belonged to a DIFFERENT build: recycled traffic gets a
  # first-visit "this page changed hands" tombstone instead of silently
  # inheriting the audience.
  def change do
    create table(:slug_holds) do
      add :slug, :string, null: false
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :expires_at, :utc_datetime, null: false

      timestamps()
    end

    create unique_index(:slug_holds, [:slug])
    create index(:slug_holds, [:build_id])

    alter table(:builds) do
      add :slug_changed_hands_at, :utc_datetime
    end
  end
end
