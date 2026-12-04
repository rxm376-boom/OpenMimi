defmodule Autogenesis.Repo.Migrations.AddMotifDisplayStyleToBuilds do
  use Ecto.Migration

  # The host's size, place and tilt for their words on the artwork
  # (`Autogenesis.Motif.Display`, Journey 19). nil = nothing chosen.
  def change do
    alter table(:builds) do
      add_if_not_exists :motif_display_style, :map
    end
  end
end
