defmodule Autogenesis.Repo.Migrations.CreateAuthAttempts do
  use Ecto.Migration

  def change do
    create table(:auth_attempts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, :integer
      add :email, :string, null: false
      add :code_hash, :binary
      add :code_attempts_left, :integer, default: 5, null: false
      add :email_status, :string, default: "queued", null: false
      add :link_outcome, :string, default: "pending", null: false
      add :fail_reason, :string
      add :provider_message_id, :string
      add :platform, :string
      add :app_version, :string
      add :os_version, :string
      add :dist_channel, :string
      add :install_id, :string
      add :completed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:auth_attempts, [:user_id])
    create index(:auth_attempts, [:provider_message_id])
    create index(:auth_attempts, [:link_outcome, :inserted_at])
  end
end
