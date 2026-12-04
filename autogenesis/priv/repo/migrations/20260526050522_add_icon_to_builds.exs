defmodule Autogenesis.Repo.Migrations.AddIconToBuilds do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # Default to a generic cube icon if the AI fails to pick one
      add :icon, :string, default: "hero-cube" 
    end
  end
end