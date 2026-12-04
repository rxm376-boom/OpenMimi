defmodule Autogenesis.Teams.Member do
  @moduledoc """
  One person's place on a team (TEAMS-PLAN §2): the OWNER or an ORGANIZER,
  "active" or still "invited". An invitation to an address with no account
  yet carries the address (`email`) and no `user_id`; it becomes that
  account's the first time the account – holding that address, proven – looks
  at its teams (`Autogenesis.Teams.for_user/1`).

  Every field is platform-written; nothing here is cast from a client.
  """
  use Ecto.Schema

  @roles ~w(owner organizer)
  @states ~w(invited active)

  schema "team_members" do
    field :team_id, :integer
    field :user_id, :integer
    field :email, :string
    field :role, :string, default: "organizer"
    field :state, :string, default: "invited"
    field :invited_by_id, :integer

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles
  def states, do: @states
end
