defmodule Autogenesis.Repo.Migrations.AddSlugToBuilds do
  use Ecto.Migration

  # Memorable subdomain per build: <slug>.mimi.example. Nullable (most builds
  # never claim one) and globally unique.
  def change do
    alter table(:builds) do
      add :slug, :string
    end

    create unique_index(:builds, [:slug])
  end
end
