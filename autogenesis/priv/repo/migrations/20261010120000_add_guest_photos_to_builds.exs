defmodule Autogenesis.Repo.Migrations.AddGuestPhotosToBuilds do
  use Ecto.Migration

  # THE HOST GETS THE OPTION (owner, Oct 10 2026): guests with no account may
  # add photos to the event's drop when the host switches it on. Off by
  # default, as photos have always been account-only.
  def change do
    alter table(:builds) do
      add :guest_photos, :boolean, default: false, null: false
    end
  end
end
