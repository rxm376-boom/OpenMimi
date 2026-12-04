defmodule Autogenesis.Repo.Migrations.CreateMCPGrants do
  use Ecto.Migration

  def change do
    create table(:mcp_grants) do
      add :user_id, references(:users, on_delete: :delete_all)
      add :participant_id, references(:participants, on_delete: :delete_all)
      add :event_id, references(:builds, on_delete: :delete_all)
      add :device_hash, :binary
      add :door_hash, :binary
      add :client_id, :text, null: false
      add :resource, :text, null: false
      add :redirect_uri, :text, null: false
      add :scopes, {:array, :string}, null: false
      add :challenge, :text, null: false
      add :code_hash, :binary
      add :code_expires_at, :utc_datetime, null: false
      add :access_hash, :binary
      add :access_expires_at, :utc_datetime
      add :expires_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:mcp_grants, [:code_hash])
    create unique_index(:mcp_grants, [:access_hash])
    create index(:mcp_grants, [:user_id, :client_id])
    create index(:mcp_grants, [:participant_id, :client_id])

    create constraint(:mcp_grants, :mcp_grants_one_actor,
             check:
               "(user_id IS NOT NULL AND participant_id IS NULL AND event_id IS NULL AND device_hash IS NULL) OR (user_id IS NULL AND participant_id IS NOT NULL AND event_id IS NOT NULL AND device_hash IS NOT NULL)"
           )

    create table(:mcp_refresh_tokens, primary_key: false) do
      add :token_hash, :binary, primary_key: true
      add :grant_id, references(:mcp_grants, on_delete: :delete_all), null: false
      add :spent, :boolean, null: false, default: false
    end

    create index(:mcp_refresh_tokens, [:grant_id])

    create table(:mcp_guest_pairings, primary_key: false) do
      add :code_hash, :binary, primary_key: true
      add :participant_id, references(:participants, on_delete: :delete_all), null: false
      add :event_id, references(:builds, on_delete: :delete_all), null: false
      add :device_hash, :binary, null: false
      add :door_hash, :binary
      add :expires_at, :utc_datetime, null: false
    end

    create index(:mcp_guest_pairings, [:expires_at])
  end
end
