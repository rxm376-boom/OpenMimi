# One person's latest open of one event. See Autogenesis.LastSeen for why it
# holds only the newest timestamp, and the migration for why it is keyed on
# `member_key` rather than on a user id.
defmodule Autogenesis.LastSeen.Seen do
  use Ecto.Schema

  schema "build_last_seen" do
    field :build_id, :integer

    # The roster's unified member id: an account id as a string, or a
    # participant token. Same key `Autogenesis.EventMutes.Mute` and
    # `Rsvps.member_keys/2` speak.
    field :member_key, :string

    field :seen_at, :utc_datetime
  end
end
