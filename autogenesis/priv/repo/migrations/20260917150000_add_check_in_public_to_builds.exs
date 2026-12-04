defmodule Autogenesis.Repo.Migrations.AddCheckInPublicToBuilds do
  @moduledoc """
  CHECK-IN, SHOWN TO GUESTS (Sep 17 2026) – the host's choice whether guests
  see who has arrived, as a mark beside each name in the RSVP list. Off by
  default; it only ever reaches a guest the guest-list gate already admits.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :check_in_public, :boolean, default: false, null: false
    end
  end
end
