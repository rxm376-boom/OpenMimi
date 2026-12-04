defmodule Autogenesis.AutomationLog.Event do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  schema "automation_events" do
    field :kind, :string
    field :ok, :boolean, default: true
    field :detail, :map, default: %{}

    belongs_to :rule, Autogenesis.Notifications.Rule
    belongs_to :build, Autogenesis.Sandbox.Build
    belongs_to :user, Autogenesis.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(event, attrs) do
    event
    |> cast(attrs, [:kind, :rule_id, :build_id, :user_id, :ok, :detail])
    |> validate_required([:kind])
  end
end
