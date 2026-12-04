defmodule Autogenesis.Repo.Migrations.CreateInvites do
  use Ecto.Migration

  def change do
    create table(:invites) do
      add :status, :string, default: "pending" # "pending", "accepted", "declined"
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :sender_id, references(:users, on_delete: :delete_all), null: false
      add :receiver_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create index(:invites, [:receiver_id])
    create index(:invites, [:sender_id])
    create unique_index(:invites, [:build_id, :receiver_id], name: :unique_invite_per_build)
  end
end