defmodule Autogenesis.Repo.Migrations.CreateNotificationRequests do
  use Ecto.Migration

  # One row per attempt to CREATE a notification/automation from natural language
  # (the `add_custom_notification` and `add_automation` channel events) — the
  # notification-side analogue of generation_costs + build_failures. Lets you ask
  # "what did the user ask for, what did we make of it, did it fail and why, and
  # what did the translation cost." Written best-effort, so a logging failure
  # never breaks the request.
  #
  #   surface       — "custom" (buildless global) | "build" (per-app)
  #   kind          — resolved type: monitor | scheduled | reminder | condition | once (nil if it errored before classification)
  #   outcome       — created | existing | error
  #   error_reason  — the human reason when outcome = error
  #   *_tokens      — Gemini usage for the translation/classification calls
  #   cost_micro_usd — derived dollar cost (millionths of a USD)
  def change do
    create table(:notification_requests) do
      add :user_id, :integer
      add :build_id, :integer
      add :surface, :string
      add :prompt, :text
      add :kind, :string
      add :outcome, :string
      add :error_reason, :text
      add :input_tokens, :integer, null: false, default: 0
      add :output_tokens, :integer, null: false, default: 0
      add :cost_micro_usd, :integer, null: false, default: 0
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:notification_requests, [:user_id])
    create index(:notification_requests, [:outcome])
    create index(:notification_requests, [:build_id])
    create index(:notification_requests, [:inserted_at])
  end
end
