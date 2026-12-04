defmodule Autogenesis.Repo.Migrations.AddSignaturesAndTitleFonts do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :signature_name, :string
      add :signature_font, :string
    end

    alter table(:builds) do
      add :title_font, :string
    end
  end
end
