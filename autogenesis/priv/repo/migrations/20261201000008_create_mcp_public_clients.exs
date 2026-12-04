defmodule Autogenesis.Repo.Migrations.CreateMCPPublicClients do
  use Ecto.Migration

  def change do
    create table(:mcp_public_clients, primary_key: false) do
      add :client_id, :string, primary_key: true
      add :name, :string, null: false
      add :redirect_uris, {:array, :text}, null: false
      add :scopes, {:array, :string}, null: false
      add :expires_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:mcp_public_clients, [:expires_at])
  end
end
