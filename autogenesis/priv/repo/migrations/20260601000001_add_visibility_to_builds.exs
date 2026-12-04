defmodule Autogenesis.Repo.Migrations.AddVisibilityToBuilds do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # Visibility is enforced at the application layer with a string-enum.
      # We don't use a Postgres enum type because it's painful to extend later
      # (would need a separate migration to ALTER TYPE). String + app-level
      # validation in the changeset gives us the same safety with more
      # flexibility.
      #
      # "private"  — only the owner. No collaborators allowed; downgrading to
      #              private deletes any existing collaborator rows.
      # "sharable" — owner + invited collaborators. Any collaborator can
      #              invite others, but only the owner can evolve.
      # "public"   — sharable + discoverable on the public feed. Any user
      #              can self-add (creates a Collaborator row). Only owner
      #              can evolve.
      add :visibility, :string, null: false, default: "private"
    end

    # Indexed because list_public_builds_for_discover/1 filters on it.
    # Updated_at is included for the secondary sort on the Discover feed
    # (we order primarily by collaborator count, but tie-break by recency).
    create index(:builds, [:visibility, :updated_at])
  end
end
