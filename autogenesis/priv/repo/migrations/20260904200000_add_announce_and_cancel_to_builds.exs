defmodule Autogenesis.Repo.Migrations.AddAnnounceAndCancelToBuilds do
  @moduledoc """
  ANNOUNCE-PLAN §1/§3 — the two facts the platform was missing about a change.

  `announced` is the WATERMARK: the date, time and place as the audience was
  last told them. Deliberately not a change log — the question a notice has to
  answer is "does what they know still match what is true", and a log makes
  that a fold over history while a watermark makes it one comparison. It also
  gets the awkward cases right for free: three edits in an afternoon are one
  notice, and a host who moves an event and moves it straight back has nothing
  to tell anyone.

  `revision` is the same fact in calendar language: RFC 5545 SEQUENCE. It
  counts MATERIAL changes (not announcements), because a guest's calendar entry
  is wrong the moment the event moves, whether or not the host has said so yet.
  Without it every .ics Mimi has ever handed out was frozen at the moment it
  was downloaded.

  `cancelled_at` / `cancelled_reason` are called-off, which the platform simply
  had no word for: the only way to stop an event was `delete_build`, which
  turns fourteen people's link into a 404 rather than telling them.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :announced, :map
      add :revision, :integer, null: false, default: 0
      add :cancelled_at, :utc_datetime
      add :cancelled_reason, :string
    end

    # The sweeper's three passes and the rail all ask "is this event still on".
    create index(:builds, [:cancelled_at])
  end
end
