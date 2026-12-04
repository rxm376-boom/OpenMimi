defmodule Autogenesis.Repo.Migrations.CreatePublicPages do
  @moduledoc """
  A HOST'S PUBLIC PAGE, CUSTOMISED (PUBLIC-PAGE-PLAN part 2, Sep 18 2026).

  One row per host who changed anything about mimi.example/<handle> and the
  all-events website embed. No row means every default: Mimi's look, the
  platform's words, cards with pictures, soonest first.

    * `theme` – a complete look (the same tokens an event wears)
    * `words` – the host's own words for the page's labels
    * `layout` – how the page and the embed are laid out
    * `pins` – build ids shown first, in this order

  See `Autogenesis.PublicPages`.
  """
  use Ecto.Migration

  def change do
    create table(:public_pages, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :theme, :map, null: false, default: %{}
      add :words, :map, null: false, default: %{}
      add :layout, :map, null: false, default: %{}
      add :pins, {:array, :integer}, null: false, default: []

      timestamps(type: :utc_datetime)
    end
  end
end
