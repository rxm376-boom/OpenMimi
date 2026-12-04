defmodule Autogenesis.Repo.Migrations.AddGuestSenderToBuildMessages do
  use Ecto.Migration

  @moduledoc """
  EVENTS PIVOT (guests have a voice): the event chat opens to link guests.

  Post-pivot the audience of an event is mostly account-less guests who
  arrived by link, and a named participant is a first-class member
  everywhere EXCEPT the chat — `build_messages.user_id` was NOT NULL, so a
  guest could read nothing and post nothing. Same shape as the guest actor
  on dispatch_events: a message is attributed to EITHER an account
  (`user_id`) or a participant (`actor_token` + the name they gave), and
  `user_id` becomes nullable. Account-keyed readers (unread counts) are
  updated to treat a NULL sender as "someone else".
  """

  def change do
    alter table(:build_messages) do
      modify :user_id, references(:users, on_delete: :delete_all), null: true, from: references(:users, on_delete: :delete_all)
      add :actor_token, :string
      add :actor_name, :string
    end

    create index(:build_messages, [:build_id, :actor_token])
  end
end
