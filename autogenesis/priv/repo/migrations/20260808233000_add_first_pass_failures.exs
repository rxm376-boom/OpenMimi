defmodule Autogenesis.Repo.Migrations.AddFirstPassFailures do
  @moduledoc """
  Which validator categories fail on the FIRST pass — i.e. what actually invokes
  fix_code. Already computed and logged as a [build_metrics] notice; never
  persisted, so it could not be counted, ranked, or joined to cost.

  fix_code is the most expensive lane in the system (it roughly doubles a
  generation's cost) and the most destructive one observed. Deciding what to do
  about it needs to start from which categories drive it, not from intuition:
  every category that lands here already survived ~70 AstRepair steps, so each
  is either a genuine judgment call the model must make, or a gap where a
  repair step could have owned it — in which case the fix_code call disappears
  entirely rather than merely getting cheaper.

  [] = clean first pass.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :first_pass_failures, {:array, :string}, default: []
    end
  end
end
