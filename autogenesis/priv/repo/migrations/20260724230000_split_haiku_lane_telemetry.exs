defmodule Autogenesis.Repo.Migrations.SplitHaikuLaneTelemetry do
  @moduledoc """
  The intake pass and the targeted prop-splice editor both wrote into the
  intake_* columns, so neither could be costed on its own. Give the targeted
  lane its own counters and add a call count to each.

  Existing rows keep whatever is already in intake_* — historically a mix of
  both lanes. Treat pre-migration intake_* as "Haiku helper lane, combined".
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :intake_calls, :integer, default: 0
      add :targeted_input_tokens, :integer, default: 0
      add :targeted_output_tokens, :integer, default: 0
      add :targeted_cost_micro_usd, :integer, default: 0
      add :targeted_calls, :integer, default: 0
    end
  end
end
