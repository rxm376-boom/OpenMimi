defmodule Autogenesis.Repo.Migrations.AddIntakeDecisionTelemetry do
  @moduledoc """
  Intake's COST was already measurable (intake_* token/cost/call columns); its
  DECISIONS were not. That is backwards — the pass costs fractions of a cent and
  decides which live-data topics the build model is even allowed to wire.

  `intake_topics` is the load-bearing one. topics_block/1 emits only the
  selected schemas and closes with "ONLY the topics listed above are available
  to THIS build", so a topic intake forgets is a capability the build silently
  cannot use. Nothing errors, no validator fires (an app that doesn't fetch
  weather is a perfectly valid app), and the row looked identical to a correct
  build. Same reasoning that produced exemplar_source.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      # routed | failed_open | disabled | declined
      add :intake_status, :string
      # ["*"] = the full catalog (failed open / intake off)
      add :intake_topics, {:array, :string}, default: []
      add :intake_research, {:array, :string}, default: []
      add :intake_ms, :integer
    end

    # The two queries this exists to answer: "how often does intake fail open?"
    # and "what is it picking?" — both scan by status first.
    create index(:generation_costs, [:intake_status])
  end
end
