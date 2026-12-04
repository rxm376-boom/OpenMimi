defmodule Autogenesis.Repo.Migrations.AddRetroToBuilds do
  use Ecto.Migration

  # PAST-PLAN §4. "Add past event" — the host is recording something that
  # already happened, so the platform has to know the difference between an
  # event whose date has passed and an event that was ADDED after its date.
  #
  # NOT DERIVED from `lifecycle_param < inserted_at`, and the reason is one
  # direction: a host who creates an event for next Saturday and then moves it
  # to last Saturday would read as retro, and their page was built as an
  # invite. This column is a record of INTENT, and intent is what the roster
  # reading (PAST-PLAN §3 — on a retro event the guest list IS the attendance
  # record, because nobody RSVPs to last Saturday) and the photo asks
  # (PAST-PLAN §5 — both are keyed to the event's own day, so an event added
  # ten days late gets neither) have to key on. The sweeper cannot ask the
  # create sheet anything, so it has to be on the row.
  #
  # DEFAULT FALSE: every event that exists is exactly where it was.
  def change do
    alter table(:builds) do
      add :retro, :boolean, default: false, null: false
    end
  end
end
