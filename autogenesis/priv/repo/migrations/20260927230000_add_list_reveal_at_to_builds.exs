defmodule Autogenesis.Repo.Migrations.AddListRevealAtToBuilds do
  use Ecto.Migration

  # THE GUEST LIST'S OWN REVEAL (owner, Sep 27 2026: "that should be there,
  # interesting that it wasn't"). `reveal_at` holds the ADDRESS back until a
  # moment; this holds back WHO'S COMING the same way. Until it passes the
  # list gate is `hosts` for everyone else – counts stay, names go – resolved
  # on read by `Autogenesis.GuestPrivacy.list_level/1`, so nothing is
  # backfilled and NULL means no reveal, which is every event that exists.
  #
  # An ISO8601 UTC instant stored as a string, exactly like `reveal_at`.
  def change do
    alter table(:builds) do
      add :list_reveal_at, :string
    end
  end
end
