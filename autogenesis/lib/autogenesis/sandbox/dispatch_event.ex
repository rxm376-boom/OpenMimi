defmodule Autogenesis.Sandbox.DispatchEvent do
  @moduledoc """
  One row per dispatched action on a SHARABLE build. Source of truth for
  the `user_activity` notification topic.

  Inserted by BuildChannel's `dispatch_action` handler (via
  Sandbox.log_dispatch_event/4) AFTER the action successfully executes.
  Private and public builds skip the insert — private has no other users
  to track, and public would generate too much firehose.

  Read by DataResolver's `user_activity` handler: returns recent events
  for a build, optionally filtered to exclude the requesting user's own
  events.
  """

  use Ecto.Schema
  import Ecto.Changeset

  # We manage inserted_at ourselves rather than using timestamps() because
  # we don't need updated_at — events are immutable once written.
  @primary_key {:id, :id, autogenerate: true}

  schema "dispatch_events" do
    field :build_id, :integer
    field :user_id, :integer
    # EVENTS PIVOT: a guest actor (named participant) instead of an account.
    # Exactly one of user_id / actor_token is set.
    field :actor_token, :string
    field :actor_name, :string
    field :action_id, :string
    field :payload, :map, default: %{}
    field :inserted_at, :utc_datetime_usec
  end

  def changeset(event, attrs) do
    event
    |> cast(attrs, [:build_id, :user_id, :actor_token, :actor_name, :action_id, :payload, :inserted_at])
    |> validate_required([:build_id, :action_id, :inserted_at])
    |> validate_actor()
  end

  # An event is attributed to an account OR a named guest — never neither.
  defp validate_actor(changeset) do
    user_id = get_field(changeset, :user_id)
    token = get_field(changeset, :actor_token)

    if is_integer(user_id) or (is_binary(token) and token != ""),
      do: changeset,
      else: add_error(changeset, :user_id, "an actor (user_id or actor_token) is required")
  end
end