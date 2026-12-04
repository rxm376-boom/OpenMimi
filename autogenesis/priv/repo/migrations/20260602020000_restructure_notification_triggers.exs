defmodule Autogenesis.Repo.Migrations.RestructureNotificationTriggers do
  use Ecto.Migration

  def change do
    # Notification rules now use a structured clause model instead of a
    # single Abacus expression string. Each rule has:
    #
    #   - trigger_clauses: a JSONB array of clauses. Each clause is a
    #     map with op (string), left (string path), right (any).
    #   - trigger_combinator: how clauses combine — "and" or "or".
    #
    # Clean break: drop the old trigger_expression column entirely.
    alter table(:notification_rules) do
      add :trigger_clauses, :jsonb, default: fragment("'[]'::jsonb")
      add :trigger_combinator, :string, default: "and"
      remove :trigger_expression
    end
  end
end
