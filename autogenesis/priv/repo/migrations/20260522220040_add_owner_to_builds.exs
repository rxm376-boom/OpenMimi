defmodule Autogenesis.Repo.Migrations.AddOwnerToBuilds do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # If a user is deleted, delete their apps too
      add :owner_id, references(:users, on_delete: :delete_all), null: false
    end
    
    create index(:builds, [:owner_id])
  end
end