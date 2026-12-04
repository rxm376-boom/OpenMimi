defmodule Autogenesis.Repo.Migrations.AddPhotoDropToBuilds do
  use Ecto.Migration

  # FACTS-HANDOFF §1. The platform ASKS for the photos — `msg_wrap` on the day
  # after and the archive nudge a week later, both keyed on
  # `Archetype.afterwards/1` — and until now it asked 48 of the 52
  # gathering/trip/day_of/series exemplars for something their page had nowhere
  # to put. The home is the platform's now, for the same reason the RSVP
  # overflow is: what the platform asks for, the platform has to be able to
  # receive.
  #
  # DEFAULT TRUE, and the column means "the host turned it off". Every event
  # that exists starts exactly where it was — the archetype table still decides
  # whether a drop is offered at all, and this is the one-tap way out for the
  # host of the occasion where it is wrong (a memorial, an offsite). A page
  # that declares its own `memories` pointer is not affected either way: the
  # platform stands down in front of a gallery somebody built.
  def change do
    alter table(:builds) do
      add :photo_drop, :boolean, default: true, null: false
    end
  end
end
