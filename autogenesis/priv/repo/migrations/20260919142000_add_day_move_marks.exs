defmodule Autogenesis.Repo.Migrations.AddDayMoveMarks do
  use Ecto.Migration

  # UX-AUDIT-5 M2 – A MOVED DATE KEPT EVERYONE'S YES.
  #
  # A yes to Friday is not a yes to Saturday, and the platform could not tell
  # the two apart: nothing on an answer said WHEN it was given. Two columns, no
  # bulk rewrite of anybody's answer:
  #
  #   builds.day_moved_at – when the DAY last moved (not a time tweak on the
  #     same day), written by `Announce.record_change/2`, the one place every
  #     date write already passes through. nil on every event that never moved.
  #   rsvps.status_at – when this person last set their status, written by
  #     `Rsvps.set/4` whenever a status is sent (the guest re-answering, or a
  #     host answering for them).
  #
  # "Said before the move" is then one comparison – a going or maybe whose
  # status_at is before the build's day_moved_at – and it clears itself the
  # moment the person answers again.
  #
  # BACKFILL: every existing answer gets its row's last write as its status
  # time. That is at or after the real moment the status was set, and before
  # any move this column can record (all of which are in the future), so no
  # existing answer can read as "before the move" on a move that never
  # happened.
  def change do
    alter table(:builds) do
      add :day_moved_at, :utc_datetime
    end

    alter table(:rsvps) do
      add :status_at, :utc_datetime
    end

    execute "UPDATE rsvps SET status_at = updated_at WHERE status_at IS NULL", ""
  end
end
