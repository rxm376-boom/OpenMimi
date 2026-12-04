defmodule Autogenesis.Repo.Migrations.CreateAgentEventReceipts do
  use Ecto.Migration

  def change do
    create table(:agent_event_receipts) do
      add :user_id, references(:users, on_delete: :delete_all)
      add :grant_id, :string, null: false
      add :key, :string, null: false
      add :request_hash, :string, null: false
      add :result, :map
      timestamps(type: :utc_datetime)
    end

    create unique_index(:agent_event_receipts, [:grant_id, :key])
  end
end
