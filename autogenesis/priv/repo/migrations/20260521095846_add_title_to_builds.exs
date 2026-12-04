defmodule Autogenesis.Repo.Migrations.AddTitleToBuilds do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :title, :string, default: "Untitled App"
    end
  end
end