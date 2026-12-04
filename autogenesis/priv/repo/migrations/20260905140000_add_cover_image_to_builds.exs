defmodule Autogenesis.Repo.Migrations.AddCoverImageToBuilds do
  use Ecto.Migration

  # EVENT-IMAGE-PLAN §4 — the event's own picture.
  #
  # Distinct from everything that already exists: `background_image` in the
  # theme block is a photo washed behind the whole page, and the AST `Image`
  # component is a block the generator may or may not place. Neither is "this
  # event's picture" — a thing the platform draws in the hero slot and on the
  # share card, the way it draws the motif.
  #
  # Nullable, and the artwork variant only resolves to "photo" when it is set,
  # so this changes nothing about any event that already exists.
  def change do
    alter table(:builds) do
      add :cover_image, :string
    end
  end
end
