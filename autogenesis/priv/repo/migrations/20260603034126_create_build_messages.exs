defmodule Autogenesis.Repo.Migrations.CreateBuildMessages do
  use Ecto.Migration
 
  def change do
    create table(:build_messages) do
      add :build_id, :integer, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :body, :text, null: false
 
      timestamps(updated_at: false)
    end
 
    # History reads filter by build_id and page by id (desc). One index covers
    # both the filter and the order.
    create index(:build_messages, [:build_id, :id])
  end
end