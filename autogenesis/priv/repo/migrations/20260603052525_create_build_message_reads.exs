defmodule Autogenesis.Repo.Migrations.CreateBuildMessageReads do
  use Ecto.Migration
 
  def change do
    create table(:build_message_reads) do
      add :user_id, :integer, null: false
      add :build_id, :integer, null: false
      add :last_read_message_id, :integer, null: false, default: 0
 
      timestamps()
    end
 
    # One row per (user, build); also the lookup key.
    create unique_index(:build_message_reads, [:user_id, :build_id])
  end
end