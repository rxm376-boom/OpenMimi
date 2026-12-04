defmodule Autogenesis.Social.Friend do
  @moduledoc """
  Asymmetric friendship edge between two users.

  Row semantics:
    - `from_user_id`: initiator (sender of friend request, OR blocker if blocked)
    - `to_user_id`:   receiver (recipient of request, OR blocked user)
    - `status`: "pending" | "accepted" | "blocked"

  States:
    - pending: A sent a request to B, B hasn't responded.
    - accepted: A and B are friends. Direction is preserved (we remember
      who initiated) but the relationship is bidirectional for queries.
    - blocked: from_user_id has blocked to_user_id. One-directional. The
      blocked user is unaware and can't re-request.

  Uniqueness is enforced via a canonical-pair index on
  (LEAST(from, to), GREATEST(from, to)) so the (A,B) and (B,A) pairs can't
  both exist. Friend invariants are managed by the Social context, not by
  this schema in isolation.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @valid_statuses ~w(pending accepted blocked)

  schema "friends" do
    field :from_user_id, :integer
    field :to_user_id, :integer
    field :status, :string
    field :accepted_at, :utc_datetime

    timestamps()
  end

  def changeset(friend, attrs) do
    friend
    |> cast(attrs, [:from_user_id, :to_user_id, :status, :accepted_at])
    |> validate_required([:from_user_id, :to_user_id, :status])
    |> validate_inclusion(:status, @valid_statuses,
      message: "must be one of: #{Enum.join(@valid_statuses, ", ")}"
    )
    |> validate_different_users()
    |> unique_constraint(
      [:from_user_id, :to_user_id],
      name: :friends_canonical_pair_unique_idx,
      message: "relationship already exists"
    )
  end

  defp validate_different_users(changeset) do
    from_id = get_field(changeset, :from_user_id)
    to_id = get_field(changeset, :to_user_id)

    if from_id && to_id && from_id == to_id do
      add_error(changeset, :to_user_id, "cannot befriend yourself")
    else
      changeset
    end
  end

  def valid_statuses, do: @valid_statuses
end