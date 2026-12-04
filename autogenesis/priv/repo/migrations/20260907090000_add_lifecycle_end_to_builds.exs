defmodule Autogenesis.Repo.Migrations.AddLifecycleEndToBuilds do
  @moduledoc """
  SERIES-END §1: the last day of a recurring event. "This weekly watch party
  runs until October 19."

  WHY A COLUMN AND NOT A CADENCE TOKEN. The cadence grammar is a closed
  whole-string vocabulary parsed by prefix in eight places on both sides of
  the wire, and its own moduledoc says it exists so the platform needs exactly
  ONE question answered: when is the next occurrence? An end is a second
  question. A trailing token would break `valid?/1`, the .ics RRULE builder,
  the sweeper's milestone table, the round label and the client's picker.

  This is the twin of `next_date`, one migration removed: a nullable ISO date,
  meaningful only for `recurring`, written ONLY through lifecycle_changeset,
  and auto-nulled off recurring. `next_date` says "the next one moved"; this
  says "there are none after this".

  Nullable is the default and means what it has always meant — a series with
  no declared end runs until somebody calls it off, exactly as every recurring
  event does today.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :lifecycle_end, :string
    end
  end
end
