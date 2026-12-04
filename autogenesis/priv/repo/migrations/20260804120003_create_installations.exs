defmodule Autogenesis.Repo.Migrations.CreateInstallations do
  use Ecto.Migration

  def change do
    # One row per app installation (client-minted install_id, persisted in the
    # device's secure storage). Answers what App Store Connect download counts
    # cannot: first launches, reinstalls, TestFlight vs App Store, and which
    # installations ever authenticated.
    create table(:installations, primary_key: false) do
      add :install_id, :string, primary_key: true
      add :user_id, :integer
      add :platform, :string, default: "unknown", null: false
      add :app_version, :string
      add :os_version, :string
      add :dist_channel, :string, default: "unknown", null: false
      add :first_seen_at, :utc_datetime, null: false
      add :last_seen_at, :utc_datetime, null: false
    end

    create index(:installations, [:user_id])
    create index(:installations, [:dist_channel])
  end
end
