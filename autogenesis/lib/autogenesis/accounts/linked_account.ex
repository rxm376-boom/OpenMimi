defmodule Autogenesis.Accounts.LinkedAccount do
  @moduledoc """
  A third-party SERVICE connection — not a login.

  Deliberately separate from `Accounts.UserIdentity`. An identity answers "who
  is this person" and is a credential: it carries a global unique index on
  `{provider, provider_uid}` because one Google account is one human. A linked
  account answers "what else may we read on your behalf" and carries tokens.
  Collapsing them would either let a service connection become a sign-in path,
  or force service connections to inherit login's uniqueness rules (two
  housemates on one Spotify Family plan could not both connect).

  Tokens are stored SEALED (AES-256-GCM) by the owning integration module —
  this schema treats `access_token` / `refresh_token` as opaque strings and
  never unseals them. They are `redact: true` so a struct inspect in a log or
  an exception report can't leak them.
  """

  use Ecto.Schema

  import Ecto.Changeset

  # `zoom` – CALLS-PLAN §3: the host's Zoom account, for the event's meeting.
  @providers ~w(spotify zoom)

  schema "linked_accounts" do
    field :provider, :string
    field :provider_uid, :string
    field :display_name, :string
    field :access_token, :string, redact: true
    field :refresh_token, :string, redact: true
    field :expires_at, :utc_datetime
    field :scopes, {:array, :string}, default: []

    belongs_to :user, Autogenesis.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(linked_account, attrs) do
    linked_account
    |> cast(attrs, [
      :user_id,
      :provider,
      :provider_uid,
      :display_name,
      :access_token,
      :refresh_token,
      :expires_at,
      :scopes
    ])
    |> validate_required([:user_id, :provider])
    |> validate_inclusion(:provider, @providers)
    |> unique_constraint([:user_id, :provider])
    |> foreign_key_constraint(:user_id)
  end

  @doc "Providers this table accepts."
  def providers, do: @providers
end
