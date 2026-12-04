defmodule Autogenesis.Repo.Migrations.AddCoverFocusToBuilds do
  @moduledoc """
  THE PHOTO'S FOCUS (owner, Sep 27 2026): the point in the host's cover photo
  every crop keeps in view – `%{"x", "y"}` (0–1 of the picture), `"by"`
  (auto | host) and `"for"` (the cover it was set on, so a new picture never
  wears the old one's point). Found automatically (`Autogenesis.CoverFocus`)
  and moved by the host in the Look sheet.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :cover_focus, :map
    end
  end
end
