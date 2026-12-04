defmodule Autogenesis.Repo.Migrations.AddHostDefaultsToUsers do
  @moduledoc """
  WHAT THIS HOST ALWAYS DOES (SEND-PLAN §1, UX-AUDIT-7 M3).

  A host configures their first event carefully – hands jobs to Mimi, rewrites
  the words guests get, sets the guest-list rule – and their next event starts
  every one of those decisions at the default again. Everything is stored per
  BUILD, and nothing on the account carried any of it: `users` had
  `notification_prefs`, `needs`, `payments` and `socials`, all about the person
  as a GUEST, and nothing about how they host.

  One map, so this does not become a column per preference. It starts with the
  one SEND-PLAN needs – `{"invite": ["email","phone"]}`, how their invitations
  go out – and is the place the rest of "My usual setup" lands.

  THE PRECEDENT is a Saved Look marked "use on new events", which is the only
  host-level default the platform had. Same rule follows it: a default may be
  more private than the last event, never more public.

  NOT the guest's `notification_prefs`, which is the same person's other half:
  that is what they will accept, this is what they offer. Keeping them apart is
  what stops a host's own preference ever being read as a guest's consent.
  """
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :host_defaults, :map, default: %{}, null: false
    end
  end
end
