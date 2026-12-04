defmodule Autogenesis.Repo.Migrations.CreateBuilds do
  use Ecto.Migration

  def change do
    create table(:builds) do
      add :prompt, :text
      add :raw_code, :text

      timestamps(type: :utc_datetime)
    end
  end
end
