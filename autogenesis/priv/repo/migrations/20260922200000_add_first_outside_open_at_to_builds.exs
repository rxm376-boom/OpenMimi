defmodule Autogenesis.Repo.Migrations.AddFirstOutsideOpenAtToBuilds do
  use Ecto.Migration

  # AI-DOOR-PLAN (owner, Sep 22 2026) – "guests have the event".
  #
  # The first time somebody OUTSIDE THE HOSTING TEAM opened the event. Written
  # once, never cleared (`Autogenesis.GuestsHaveIt`). Before it, what Mimi
  # writes onto the page lands live – nobody can see it yet; after it, it
  # waits in the host's draft. A screenshot of the link makes "shared"
  # unknowable, so the moment is the first real open, not the first share.
  def change do
    alter table(:builds) do
      add :first_outside_open_at, :utc_datetime
    end
  end
end
