defmodule Autogenesis.Repo.Migrations.AddCoverCreditToBuilds do
  use Ecto.Migration

  # MEDIA-AUDIT U6 – who took the stock photo on an event's cover:
  # %{"name", "provider"}. Pexels asks for the photographer's credit where
  # possible; the picker showed it, the event did not. nil for an upload, a
  # GIF (GIPHY's own mark covers it) or a named thing.
  def change do
    alter table(:builds) do
      add :cover_credit, :map
    end
  end
end
