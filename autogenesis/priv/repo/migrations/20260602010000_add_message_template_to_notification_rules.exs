defmodule Autogenesis.Repo.Migrations.AddMessageTemplateToNotificationRules do
  use Ecto.Migration

  def change do
    # Add message_template — the LLM-emitted alert text with ${field}
    # placeholders. The RuleEvaluator renders this with the event data
    # when the rule fires.
    alter table(:notification_rules) do
      add :message_template, :text
    end
  end
end
