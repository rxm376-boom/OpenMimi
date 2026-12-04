defmodule Autogenesis.Accounts.UserIdentity do
  @moduledoc """
  A federated sign-in identity: the link between one provider account
  (`provider` + `provider_uid`) and one local user.

  `provider_uid` is the provider's `sub` claim, which is stable for the life of
  the account and unique within that provider. The `email` column is a debugging
  convenience and is deliberately NOT authoritative — see
  `Autogenesis.Accounts.OAuth` for why identity resolution never keys on it.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @providers ~w(google apple)

  schema "user_identities" do
    field :provider, :string
    field :provider_uid, :string
    field :email, :string
    field :last_used_at, :utc_datetime

    belongs_to :user, Autogenesis.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def providers, do: @providers

  def changeset(identity, attrs) do
    identity
    |> cast(attrs, [:user_id, :provider, :provider_uid, :email, :last_used_at])
    |> validate_required([:user_id, :provider, :provider_uid])
    |> validate_inclusion(:provider, @providers)
    |> unique_constraint([:provider, :provider_uid],
      name: :user_identities_provider_provider_uid_index
    )
    |> unique_constraint([:user_id, :provider],
      name: :user_identities_user_id_provider_index
    )
  end
end
