defmodule Autogenesis.Repo.Migrations.AddSocialsToUsers do
  use Ecto.Migration

  # PROFILE PRIMITIVES (SPEC_audience_tiers.md Phase 3): the platform-level
  # socials/handles registry. One map column — the field list is enforced in
  # Accounts.User (@social_fields), so growing the registry is a code change,
  # not a migration.
  def change do
    alter table(:users) do
      add :socials, :map, default: %{}, null: false
    end
  end
end
