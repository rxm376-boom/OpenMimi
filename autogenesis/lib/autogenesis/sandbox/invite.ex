defmodule Autogenesis.Sandbox.Invite do
  use Ecto.Schema
  import Ecto.Changeset

  schema "invites" do
    field :status, :string, default: "pending"
    # HOST-PLAN §2: an invite sent by the owner "as co-host" elevates the
    # receiver's collaborator row when they accept.
    field :as_cohost, :boolean, default: false
    
    belongs_to :build, Autogenesis.Sandbox.Build
    belongs_to :sender, Autogenesis.Accounts.User
    belongs_to :receiver, Autogenesis.Accounts.User

    timestamps()
  end

  def changeset(invite, attrs) do
    invite
    |> cast(attrs, [:status, :build_id, :sender_id, :receiver_id, :as_cohost])
    |> validate_required([:status, :build_id, :sender_id, :receiver_id])
    |> validate_inclusion(:status, ["pending", "accepted", "declined"])
    |> unique_constraint([:build_id, :receiver_id], name: :unique_invite_per_build)
  end
end