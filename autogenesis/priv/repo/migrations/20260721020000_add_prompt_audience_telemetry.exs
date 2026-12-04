defmodule Autogenesis.Repo.Migrations.AddPromptAudienceTelemetry do
  use Ecto.Migration

  # HOME-TAB TELEMETRY PARITY: every LLM lane becomes queryable from SQL.
  #   app_versions.audience    — which profile surface a version's prompt
  #                              targeted (internal | private | external;
  #                              nil for ordinary apps / unknown lanes)
  #   generation_costs.prompt  — the user's actual words for the generation
  #                              (truncated; was previously recorded nowhere
  #                              for draft-session edits)
  #   generation_costs.audience — same surface tag on the cost row
  def change do
    alter table(:app_versions) do
      add :audience, :string
    end

    alter table(:generation_costs) do
      add :prompt, :text
      add :audience, :string
    end
  end
end
