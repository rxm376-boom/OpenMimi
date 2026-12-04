defmodule Autogenesis.AgentDrafts.Record do
  use Ecto.Schema

  schema "agent_drafts" do
    field :owner_id, :integer
    field :build_id, :integer
    field :revision, :integer, default: 1
    field :published, :boolean, default: false
    field :title, :string
    field :document, :map
    field :facts, :map, default: %{}
    field :base_fingerprint, :string
    field :delivery_baseline, :string
    timestamps()
  end
end

defmodule Autogenesis.AgentDrafts.Receipt do
  use Ecto.Schema

  schema "agent_draft_receipts" do
    field :actor_id, :integer
    field :client_id, :string
    field :key, :string
    field :request_hash, :string
    field :draft_id, :integer
    field :result, :map
  end
end
