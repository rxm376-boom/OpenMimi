defmodule Autogenesis.Repo.Migrations.AddSubjectModelTelemetry do
  use Ecto.Migration

  # SUBJECT-MODEL decision telemetry on the cost row — the numbers that tune
  # the clarification flow (see Autogenesis.GenerationCost for field docs):
  #
  #   ask rate        SELECT count(*) FILTER (WHERE clarify_asked) ...
  #   guess agreement how often "answer" != the model the build ran under
  #   source mix      declared answer vs timeout vs stored vs intake vs none
  #
  # If users nearly always land on intake's guess, raise the confidence bar
  # until the question mostly disappears; if "timeout" dominates "answer",
  # the 20s window is friction, not a question.
  def change do
    alter table(:generation_costs) do
      add :subject_model, :string
      add :subject_model_source, :string
      add :subject_model_confident, :boolean
      add :clarify_asked, :boolean, default: false
    end
  end
end
