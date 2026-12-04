defmodule Autogenesis.Accounts.UserEmail do
  @moduledoc """
  One address a user has PROVEN CONTROL OF, beside `users.email`.

  Not `UserIdentity`, which is a federated sign-in credential keyed on the
  provider's `sub` and whose own moduledoc says its email column is
  deliberately not authoritative. Not `LinkedAccount`, which is a service
  connection carrying tokens. This is a third thing: the set invite resolution
  reads, so that an invite to any address you own finds the account you already
  have (IDENTITY-PLAN §1).

  `source` records HOW control was proven, and there are only two ways
  (IDENTITY-PLAN §5):

    * `"registration"` — the account's own confirmed address.
    * `"invite_claim"` — a claim code the platform mailed to this address,
      redeemed by a signed-in user. The code arrived in that inbox, so
      redeeming it proves control of it.

  A self-typed participant email is NEVER a source. It is unverified by design
  (participant.ex: "format only — never verified"), and trusting it would let
  somebody type a stranger's address into an RSVP and be handed that stranger's
  invitations.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @sources ~w(registration invite_claim)

  schema "user_emails" do
    belongs_to :user, Autogenesis.Accounts.User
    field :email, :string
    field :source, :string, default: "invite_claim"
    field :verified_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(user_email, attrs) do
    user_email
    |> cast(attrs, [:user_id, :email, :source, :verified_at])
    |> update_change(:email, &normalize/1)
    |> validate_required([:user_id, :email, :source, :verified_at])
    |> validate_inclusion(:source, @sources)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, message: "doesn't look like an email")
    |> validate_length(:email, max: 254)
    |> unique_constraint(:email)
  end

  @doc "The one spelling an address is stored and looked up under."
  def normalize(nil), do: nil
  def normalize(s) when is_binary(s), do: s |> String.trim() |> String.downcase()
  def normalize(other), do: other

  def sources, do: @sources
end
