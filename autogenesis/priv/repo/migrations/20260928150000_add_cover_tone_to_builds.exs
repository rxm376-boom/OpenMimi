defmodule Autogenesis.Repo.Migrations.AddCoverToneToBuilds do
  use Ecto.Migration

  # COVER-PLAN §3 (owner, Sep 28 2026). Whether the cover is a light or a dark
  # picture, so an event whose host never chose Light or Dark takes its
  # picture's: %{"url" => the picture it was read from, "tone" => "light" |
  # "dark"}. Keyed by the picture rather than cleared when it changes – a
  # tone read from any other picture simply does not apply
  # (`Autogenesis.CoverTone`).
  def change do
    alter table(:builds) do
      add :cover_tone, :map
    end
  end
end
