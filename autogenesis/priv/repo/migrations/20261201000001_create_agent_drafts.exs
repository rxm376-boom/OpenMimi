defmodule Autogenesis.Repo.Migrations.CreateAgentDrafts do
  use Ecto.Migration

  def change do
    create table(:agent_drafts) do
      add :owner_id, references(:users, on_delete: :delete_all), null: false
      add :build_id, references(:builds, on_delete: :delete_all)
      add :revision, :integer, null: false, default: 1
      add :published, :boolean, null: false, default: false
      add :title, :string, null: false
      add :document, :map, null: false
      add :facts, :map, null: false, default: %{}
      add :base_fingerprint, :string
      add :delivery_baseline, :string, null: false
      timestamps()
    end

    create index(:agent_drafts, [:owner_id])

    create table(:agent_draft_receipts) do
      add :actor_id, references(:users, on_delete: :delete_all), null: false
      add :client_id, :string, null: false
      add :key, :string, null: false
      add :request_hash, :string, null: false
      add :draft_id, references(:agent_drafts, on_delete: :delete_all), null: false
      add :result, :map, null: false
    end

    create unique_index(:agent_draft_receipts, [:actor_id, :client_id, :key])
  end
end
