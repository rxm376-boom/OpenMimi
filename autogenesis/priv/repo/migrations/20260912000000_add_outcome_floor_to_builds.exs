defmodule Autogenesis.Repo.Migrations.AddOutcomeFloorToBuilds do
  @moduledoc """
  THE FLOOR — the number below which the event does not happen.

  `outcome_target` is what the host WANTS ("twelve of us", "raise £2,000").
  This is the line under which it is off ("we need six", "the house is £800").
  They are genuinely two numbers: cancelling a dinner because eleven of a
  hoped-for twelve said yes would be a catastrophe, and a charity drive that
  raises £1,900 of £2,000 has not failed.

  Nullable ON PURPOSE, and the null is the switch: no floor means the event
  happens regardless, which is nearly every event. Setting one is how a host
  says THIS ONE IS CONDITIONAL, and it is the only thing that lets the
  platform act at the deadline. That is why there is no separate "is this
  conditional?" flag to keep in sync with it.

  A string like `outcome_target`, read through the same parser, because the
  two are always read together and one shape for a pair beats two.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :outcome_floor, :string
    end
  end
end
