defmodule Autogenesis.Repo.Migrations.AddGuestActorToDispatchEvents do
  use Ecto.Migration

  @moduledoc """
  EVENTS PIVOT (activity alerts on every rung): guests are actors too.

  Activity alerts ("tell me when Sam RSVPs") used to be refused on the
  link/public rungs because the audience there was anonymous. Post-pivot
  `link` is the DEFAULT rung and a guest who acts becomes a named
  participant (participants.ex), so their actions are worth recording and
  alerting on. dispatch_events gains a guest identity — the participant
  token and the name they gave — and `user_id` becomes nullable: a row is
  attributed to EITHER an account (`user_id`) or a participant
  (`actor_token`/`actor_name`). Every account-keyed consumer (friend feed,
  reactions, activity broadcast) already guards on an integer user_id, so
  guest rows are invisible to them by construction.
  """

  def change do
    alter table(:dispatch_events) do
      modify :user_id, :integer, null: true
      add :actor_token, :string
      add :actor_name, :string
    end
  end
end
