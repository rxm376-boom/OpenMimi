defmodule Autogenesis.Repo.Migrations.AddOutcomeToBuilds do
  @moduledoc """
  SKELETON §6: what DONE looks like for this event.

  The pitch says the assistant works "toward the outcome" and until now no
  field named one — so "on track" could only ever mean "no watcher is
  complaining", which is a very different sentence. `outcome_kind` is a
  closed vocabulary the platform can measure from facts it already owns;
  `outcome_target` is its one parameter where the kind takes one (a number,
  or an ISO date for a decision). Both nullable: an event with no declared
  outcome falls back to the one its archetype implies.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :outcome_kind, :string
      add :outcome_target, :string
    end
  end
end
