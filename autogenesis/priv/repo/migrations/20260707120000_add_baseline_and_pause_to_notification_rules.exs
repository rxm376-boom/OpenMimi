defmodule Autogenesis.Repo.Migrations.AddBaselineAndPauseToNotificationRules do
  use Ecto.Migration

  def change do
    alter table(:notification_rules) do
      # Baseline-relative rules ("drops 10% from now"): the creation-time
      # snapshot {value, pct, direction, field, at}. The trigger clause is
      # compiled to an absolute threshold; this map lets us re-baseline
      # after each fire and show the grounding.
      add :baseline, :map

      # The user's original sentence — lets "Fix" re-translate the same
      # intent against a page/app that has since evolved.
      add :source_prompt, :text

      # Set when the system pauses a rule because its build evolved away
      # the thing it targets. nil = healthy. Distinct from user-paused
      # (enabled=false with no reason), which we never auto-revive.
      add :paused_reason, :string, size: 500
    end
  end
end
