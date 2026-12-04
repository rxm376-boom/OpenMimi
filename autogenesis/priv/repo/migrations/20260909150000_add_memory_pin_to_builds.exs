defmodule Autogenesis.Repo.Migrations.AddMemoryPinToBuilds do
  @moduledoc """
  THE ONE LINK IN THE COVER PRECEDENCE THAT IS A CHOICE (MEMORIES-PLAN §4).

  The memories cover runs host pin -> top-liked -> first photo -> cover_image
  -> motif -> emoji. Five of those are automatic, so a host who never opens it
  still gets a good face; this column is the sixth, and the only one anybody
  decides.

  It holds a `media_ref` — the page's own row id for a photograph, the same key
  `memory_likes` uses — and NOT a URL. A URL would go on pointing at a picture
  after the row behind it was edited or removed; a ref that no longer resolves
  simply falls through to the next link, which is the behaviour a stale pin
  should have.

  Owner-only, and per EVENT rather than per viewer: MEMORIES-PLAN §4 is
  explicit that the cover is SHARED. A wall where everybody sees a different
  face for the same night is not a wall of that night.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :memory_pin, :string
    end
  end
end
