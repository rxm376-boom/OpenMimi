defmodule Autogenesis.Repo.Migrations.RemoveHashedPasswordFromUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      remove :hashed_password, :string
    end
  end
end