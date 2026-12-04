defmodule Autogenesis.Repo.Migrations.AddShareTransportToRsvps do
  use Ecto.Migration

  # P2P-PLAN §2. `transport` already asks how everyone is getting there, and
  # `Transport.people/2` is HOSTS ONLY on purpose — who needs a ride is filed
  # with dietary and access needs, because it can proxy for not having a car.
  #
  # That ruling is kept. What changes is that it becomes a CHOICE rather than a
  # wall: this flag is the guest's own "let the others sorting lifts see my
  # name", off by default, and names cross only between people who have BOTH
  # turned it on. Nothing here assigns anyone to anyone — the boundary the
  # Transport moduledoc draws ("do not let this grow a map, a route, or a
  # driver assignment") is untouched.
  def change do
    alter table(:rsvps) do
      add :share_transport, :boolean, default: false, null: false
    end
  end
end
