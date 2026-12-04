defmodule Autogenesis.Repo.Migrations.CreateEventMutes do
  @moduledoc """
  TURN THIS ONE EVENT DOWN (ALERTS-PLAN §3.1).

  Muting was per-CATEGORY and global: mute "From Mimi" and you muted it for
  every event you are on. So the only control a guest had over one noisy event
  was to lose the manager everywhere, which is why nobody used it.

  A row here is one person saying "stop telling me about THIS". `member_key` is
  the roster's unified id — an account id as a string, or a participant token —
  because the audience of an event is both, and a control only account holders
  can reach is not a control for the majority of the people on the page.

  WHAT IT MUST NEVER SILENCE is a change of plan or a cancellation. The
  `critical` flag `Announce` sets is the exemption, and it is checked where
  this set is applied rather than here: an unsubscribe was never consent to be
  left standing outside a cancelled event, and this is the same fact wearing a
  different name.
  """
  use Ecto.Migration

  def change do
    create table(:event_mutes) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :member_key, :string, null: false

      timestamps(updated_at: false)
    end

    # The read is always "everyone who has muted this build", once per fan-out.
    create unique_index(:event_mutes, [:build_id, :member_key])
  end
end
