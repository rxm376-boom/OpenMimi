defmodule Autogenesis.Repo.Migrations.CreateAgentBrowserSessions do
  use Ecto.Migration

  def change do
    create table(:agent_browser_sessions) do
      add(:grant_id, references(:mcp_grants, on_delete: :delete_all), null: false)
      add(:event_id, :bigint)
      add(:launch_hash, :binary)
      add(:launch_expires_at, :utc_datetime, null: false)
      add(:session_hash, :binary)
      add(:expires_at, :utc_datetime, null: false)
    end

    create(unique_index(:agent_browser_sessions, [:launch_hash]))
    create(unique_index(:agent_browser_sessions, [:session_hash]))
    create(index(:agent_browser_sessions, [:grant_id]))
    create(index(:agent_browser_sessions, [:expires_at]))
  end
end
