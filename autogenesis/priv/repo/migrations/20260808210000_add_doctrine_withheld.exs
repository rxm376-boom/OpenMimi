defmodule Autogenesis.Repo.Migrations.AddDoctrineWithheld do
  @moduledoc """
  Splits out of 20260808200000_add_edit_ladder_telemetry, which had already been
  applied when this column was added to it. Ecto never re-runs an applied
  version, so the edit was invisible: schema_migrations said "up", the other ten
  columns existed, and every generation_costs insert failed on this one alone —
  silently, because AI.safe_insert/2 swallows telemetry errors so a bad cost row
  can never fail a user's build. The result was a working app with no cost row.

  WHAT THIS COLUMN IS FOR. The doctrine relevance filter narrows the catalog per
  request, withholding capability areas the app doesn't use and the edit didn't
  ask for. Its only failure mode is silent: a withheld area means the builder
  never learns the feature exists, quietly ships a worse version, and every
  validator passes. Recording WHICH areas were withheld is what makes that
  auditable against what the request actually produced — a log line can be
  tailed but not joined to an outcome.

  [] = the filter ran and kept everything.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :doctrine_withheld, {:array, :string}, default: []
    end
  end
end
