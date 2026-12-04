defmodule Autogenesis.Messaging.DirectMessage do
  @moduledoc """
  A single 1:1 private message from `sender_id` to `recipient_id`.

  A conversation between two users is the set of messages where the pair
  (sender, recipient) matches in either direction. `read_at` is stamped when the
  recipient opens the thread; nil means unread.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @max_len 4000

  schema "direct_messages" do
    field :sender_id, :integer
    field :recipient_id, :integer
    field :body, :string
    field :read_at, :utc_datetime
    # The sender took it back (Messaging.delete_own/2). Soft, so a report
    # about it keeps its evidence; every reader filters on it. Not cast.
    field :deleted_at, :utc_datetime
    # The sender corrected it (Messaging.edit_own/3); the thread says "edited".
    # Not cast.
    field :edited_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(message, attrs) do
    message
    |> cast(attrs, [:sender_id, :recipient_id, :body, :read_at])
    |> validate_required([:sender_id, :recipient_id, :body])
    |> update_change(:body, &String.trim/1)
    |> validate_length(:body, min: 1, max: @max_len)
    |> validate_different_users()
  end

  defp validate_different_users(changeset) do
    from_id = get_field(changeset, :sender_id)
    to_id = get_field(changeset, :recipient_id)

    if from_id && to_id && from_id == to_id do
      add_error(changeset, :recipient_id, "cannot message yourself")
    else
      changeset
    end
  end
end
