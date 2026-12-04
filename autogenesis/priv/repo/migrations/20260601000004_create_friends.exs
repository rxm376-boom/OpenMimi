defmodule Autogenesis.Repo.Migrations.CreateFriends do
  use Ecto.Migration

  def change do
    # Asymmetric edges table: one row per relationship.
    #   - `from_user_id` is who initiated the connection.
    #   - `to_user_id`   is who received the request.
    #   - status: "pending" | "accepted" | "blocked"
    #
    # A relationship between users A and B is represented by exactly ONE row
    # regardless of state. On accept, the row's status flips to "accepted"
    # but from/to are preserved so we always remember who initiated.
    #
    # For "blocked":
    #   - from_user_id is the BLOCKER, to_user_id is the BLOCKED.
    #   - A unidirectional block deletes any previous pending/accepted row
    #     and replaces it with a blocked row (handled at the app layer).
    #   - The "is user X blocked by user Y" query is from_user_id=Y AND
    #     to_user_id=X AND status=blocked.
    create table(:friends) do
      add :from_user_id, :integer, null: false
      add :to_user_id, :integer, null: false
      add :status, :string, null: false

      # Set when status changes to accepted. Useful for "added on" UI.
      add :accepted_at, :utc_datetime

      timestamps()
    end

    # A pair of users can only have one row. We enforce this with a
    # canonical-pair unique index using LEAST/GREATEST so that no matter
    # who initiated, the pair (min_id, max_id) is unique.
    #
    # This is critical: without it, A could send a friend request to B
    # AND B could simultaneously send to A and we'd get two rows that
    # both turn accepted, creating a duplicated relationship.
    create unique_index(
             :friends,
             ["LEAST(from_user_id, to_user_id)", "GREATEST(from_user_id, to_user_id)"],
             name: :friends_canonical_pair_unique_idx
           )

    # Lookups for "list all my friends" — by either side.
    create index(:friends, [:from_user_id, :status])
    create index(:friends, [:to_user_id, :status])
  end
end
