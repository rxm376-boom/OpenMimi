defmodule Autogenesis.Repo.Migrations.AddCoverRatioToBuilds do
  use Ecto.Migration

  # THE PHOTO'S OWN SHAPE (owner, Sep 28 2026). The cover's width over its
  # height, read from the picture's header when it is set, so an event whose
  # host never chose a shape draws the photo at the step nearest its own
  # proportions – a portrait phone photo square, a stock photo 3:2, a video
  # frame 2:1 – instead of every photo at 2:1. `Motif.cover_aspect/1`.
  def change do
    alter table(:builds) do
      add :cover_ratio, :float
    end
  end
end
