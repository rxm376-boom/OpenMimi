defmodule Autogenesis.Repo.Migrations.CreateFunnelEvents do
  use Ecto.Migration

  def change do
    create table(:funnel_events) do
      add :event, :string, null: false
      add :at, :utc_datetime, null: false
      add :user_id, :integer
      add :build_id, :integer
      add :install_id, :string
      add :client_session_id, :string
      add :attempt_id, :string
      add :conn_id, :string
      add :platform, :string
      add :app_version, :string
      add :dist_channel, :string
      add :reason, :string
      add :props, :map, default: %{}
    end

    create index(:funnel_events, [:event, :at])
    create index(:funnel_events, [:user_id, :at])
    create index(:funnel_events, [:install_id])
  end
end
