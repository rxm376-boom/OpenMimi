defmodule Autogenesis.Repo.Migrations.AddAnswersToRsvps do
  @moduledoc """
  ASKS-PLAN §1: one guest's answers to the event's declared questions.

  A map, not a column per question — the questions are the host's, declared on
  the page's Rsvp, and a schema change per event is not a product. Keys are the
  declared question keys and values are already coerced to their kind by
  `Autogenesis.Asks.normalize_answers/2`, so nothing unreadable is ever stored.

  Per EVENT, never the profile — the same rule transport states: what someone
  answered for this event is not a slow-changing fact about them.
  """
  use Ecto.Migration

  def change do
    alter table(:rsvps) do
      add :answers, :map, null: false, default: %{}
    end
  end
end
