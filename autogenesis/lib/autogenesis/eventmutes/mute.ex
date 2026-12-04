# ============================================================================
# SCHEMA
# ============================================================================

defmodule Autogenesis.EventMutes.Mute do
  use Ecto.Schema
  import Ecto.Changeset

  schema "event_mutes" do
    field :build_id, :integer

    # The roster's unified member id: an account id as a string, or a
    # participant token. The same key `BuildMessages.Message.sender_key/1` and
    # `Rsvps.member_keys/2` speak, because the audience of an event is both
    # kinds of person and a control only half of them can reach is not one.
    field :member_key, :string

    timestamps(updated_at: false)
  end

  def changeset(mute, attrs) do
    mute
    |> cast(attrs, [:build_id, :member_key])
    |> validate_required([:build_id, :member_key])
    |> validate_length(:member_key, max: 200)
    |> unique_constraint([:build_id, :member_key])
  end
end
