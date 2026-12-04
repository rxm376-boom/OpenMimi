defmodule Autogenesis.Repo.Migrations.AddTransportToRsvps do
  @moduledoc """
  PHASE-PLAN §2: how each guest is getting there.

  On the RSVP row and never on the account. A profile primitive is a
  SLOW-CHANGING fact — diet, access needs, pronouns; how someone is getting
  to a given event is a per-event fact, and the person who drove to the last
  three dinners may need a lift to this one.

  Nullable: a page that does not ask leaves both alone, and an event that
  turns the question on later reads the old rows as unanswered rather than
  as "making their own way".
  """
  use Ecto.Migration

  def change do
    alter table(:rsvps) do
      add :transport, :string
      add :spare_seats, :integer, default: 0
    end
  end
end
