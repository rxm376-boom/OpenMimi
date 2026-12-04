defmodule Autogenesis.Repo.Migrations.CreateDirectMessages do
  use Ecto.Migration

  # 1:1 private messages between connected (community) users. A conversation is
  # derived from the (sender, recipient) pair — no separate thread row needed.
  def change do
    create_if_not_exists table(:direct_messages) do
      add(:sender_id, :integer, null: false)
      add(:recipient_id, :integer, null: false)
      add(:body, :text, null: false)
      add(:read_at, :utc_datetime)

      timestamps(type: :utc_datetime)
    end

    # Thread lookups read both directions of a pair, ordered by time.
    create_if_not_exists(index(:direct_messages, [:sender_id, :recipient_id]))
    create_if_not_exists(index(:direct_messages, [:recipient_id, :sender_id]))
    # Unread badges: recipient's still-unread messages.
    create_if_not_exists(index(:direct_messages, [:recipient_id, :read_at]))
  end
end
