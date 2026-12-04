defmodule Autogenesis.Repo.Migrations.AddEmailByToParticipants do
  use Ecto.Migration

  # WHO GAVE MIMI THIS ADDRESS (owner, Sep 29 2026): "self" when the guest
  # typed it themselves (at RSVP, on the link, through a domain code), "host"
  # when a host or a guest bringing them did. Mimi emails a "self" address,
  # and a "host" one only at the host's own school or workplace
  # (`Autogenesis.EmailConsent`). Null reads as not given by them.
  def change do
    alter table(:participants) do
      add :email_by, :string
    end
  end
end
