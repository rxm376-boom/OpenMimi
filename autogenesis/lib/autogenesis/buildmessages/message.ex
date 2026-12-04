# ============================================================================
# SCHEMA
# ============================================================================
 
defmodule Autogenesis.BuildMessages.Message do
  use Ecto.Schema
  import Ecto.Changeset
 
  schema "build_messages" do
    field :build_id, :integer
    field :body, :string
 
    # belongs_to gives us Repo.preload(:user) for sender identity. Adjust the
    # module if your user schema lives elsewhere.
    belongs_to :user, Autogenesis.Accounts.User

    # EVENTS PIVOT (guests have a voice): a message is sent by EITHER an
    # account (`user_id`) or a named participant (`actor_token` + the name
    # they gave at onboarding, frozen at send time so a later rename does
    # not rewrite history). Exactly one of the two is set.
    field :actor_token, :string
    field :actor_name, :string

    # ALERTS-PLAN §2 — WHOSE SENTENCE IS THIS. nil for every message a person
    # sends. "mimi" for words a host approved and asked Mimi to post.
    # "room:<kind>" for a platform fact that posted itself, with `meta`
    # carrying the `marker` naming exactly what it announced, so the room can
    # be asked what it has already said.
    field :kind, :string
    field :meta, :map, default: %{}

    # SOFT DELETE (the chat's delete + report). A removed message keeps its
    # row so a report about it keeps its evidence; every reader of the room
    # filters on `deleted_at`. `deleted_by` is the remover's roster member key.
    # Never cast by `changeset/2` — only `BuildMessages.delete/3` writes them.
    field :deleted_at, :naive_datetime
    field :deleted_by, :string

    # EDIT: when the sender last corrected it (BuildMessages.edit/4). The chat
    # shows "edited" off it. Never cast by `changeset/2`.
    field :edited_at, :naive_datetime

    # SCREENING (Sep 18 2026): taken out of the chat — by Mimi (`held_by`
    # "mimi") or a host — until someone puts it back. Nobody sees it in the
    # chat, its sender included (they are told). Never cast; only
    # `BuildMessages.hold/3` and `release/2` write these.
    field :held_at, :naive_datetime
    field :held_by, :string

    timestamps(updated_at: false)
  end
 
  def changeset(message, attrs) do
    message
    |> cast(attrs, [:build_id, :user_id, :actor_token, :actor_name, :body, :kind, :meta])
    |> validate_required([:build_id, :body])
    |> validate_length(:body, min: 1, max: 2_000)
    |> validate_length(:actor_name, max: 80)
    |> validate_sender()
  end

  defp validate_sender(changeset) do
    user_id = get_field(changeset, :user_id)
    token = get_field(changeset, :actor_token)

    cond do
      is_integer(user_id) and is_nil(token) -> changeset
      is_nil(user_id) and is_binary(token) and token != "" -> validate_required(changeset, [:actor_name])
      true -> add_error(changeset, :user_id, "a sender (user_id or actor_token) is required")
    end
  end

  @doc "The roster's unified member id for the sender: account id string or participant token."
  def sender_key(%__MODULE__{user_id: id}) when is_integer(id), do: Integer.to_string(id)
  def sender_key(%__MODULE__{actor_token: t}) when is_binary(t), do: t
  def sender_key(_), do: nil
end