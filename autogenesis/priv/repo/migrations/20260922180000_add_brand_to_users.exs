defmodule Autogenesis.Repo.Migrations.AddBrandToUsers do
  use Ecto.Migration

  # BRAND (owner, Sep 22 2026) – a host's logo and colours, kept on the
  # account so every event they run can use them. One map rather than columns:
  # `Autogenesis.Brand.normalize/1` is the only thing that decides its keys.
  #
  # `cover_height` – how tall the event's own PHOTO is drawn at the top of the
  # page (short | medium | tall). NULL reads as medium, which is the height
  # every event with a photo has today.
  def change do
    alter table(:users) do
      add :brand, :map, default: %{}, null: false
    end

    alter table(:builds) do
      add :cover_height, :string
    end
  end
end
