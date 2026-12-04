defmodule Autogenesis.Repo.Migrations.AddDisplayTextToRules do
  use Ecto.Migration

  def change do
    # Note: Double-check that your table name is actually :rules. 
    # If it is prefixed (e.g., :notification_rules), update it here!
    alter table(:notification_rules) do
      add :display_text, :string
    end
  end
end