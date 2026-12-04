defmodule Autogenesis.Repo.Migrations.AgentMessageDeliveryStates do
  use Ecto.Migration

  def up do
    drop constraint(:mimi_intents, :mimi_intent_state_known)

    create constraint(:mimi_intents, :mimi_intent_state_known,
             check:
               "state IN ('held','stopped','queued','delivering','sent','delivery_unknown','skipped','failed')"
           )

    create unique_index(:mimi_intents, [:broadcast_id],
             where: "verb = 'agent_message' AND broadcast_id IS NOT NULL",
             name: :agent_message_delivery_id
           )
  end

  def down do
    drop index(:mimi_intents, [:broadcast_id], name: :agent_message_delivery_id)
    drop constraint(:mimi_intents, :mimi_intent_state_known)

    create constraint(:mimi_intents, :mimi_intent_state_known,
             check: "state IN ('held','stopped','sent','skipped','failed')"
           )
  end
end
