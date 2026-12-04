defmodule Autogenesis.Accounts.AuthAttempt do
  @moduledoc """
  One row per magic-link request — simultaneously the RESILIENCE model (explicit
  outcome semantics: nothing about a reused/expired/scanned link is ever a
  crash, it's a state) and the front-of-funnel INSTRUMENTATION (every attempt
  has an observable final state, correlated by attempt_id).

  The 6-digit sign-in code lives here (hashed), NOT in users_tokens: the code is
  scoped to one attempt with its own retry budget, while the link token keeps
  the existing users_tokens machinery. Either credential completes the attempt.

  Client descriptor columns are the VALIDATED attribution the User-Agent can't
  provide ("Dart/3.12 (dart:io)" is every native platform at once); junk input
  is normalized to "unknown", never trusted, never rejected-on.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  @platforms ~w(ios android web windows macos linux unknown)
  @channels ~w(appstore testflight play sideload web dev unknown)

  # email_status: queued | sent | delivered | deferred | bounced | complained
  # link_outcome: pending | verified_native | verified_web | code_verified |
  #               expired | superseded | rate_limited | failed
  schema "auth_attempts" do
    field :user_id, :integer
    field :email, :string
    field :code_hash, :binary
    field :code_used_at, :utc_datetime
    field :link_token_hash, :binary
    field :code_attempts_left, :integer, default: 5
    field :email_status, :string, default: "queued"
    field :link_outcome, :string, default: "pending"
    field :fail_reason, :string
    field :provider_message_id, :string
    field :platform, :string
    field :app_version, :string
    field :os_version, :string
    field :device_model, :string
    field :dist_channel, :string
    field :install_id, :string
    field :completed_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(attempt, attrs) do
    attempt
    |> cast(attrs, [
      :user_id, :email, :code_hash, :code_used_at, :link_token_hash,
      :code_attempts_left, :email_status,
      :link_outcome, :fail_reason, :provider_message_id, :platform,
      :app_version, :os_version, :device_model, :dist_channel, :install_id,
      :completed_at
    ])
    |> validate_required([:email])
    |> normalize_enum(:platform, @platforms)
    |> normalize_enum(:dist_channel, @channels)
    |> truncate_field(:app_version, 32)
    |> truncate_field(:os_version, 64)
    |> truncate_field(:device_model, 64)
    |> truncate_field(:install_id, 64)
  end

  # Closed-vocabulary normalization: anything off-list becomes "unknown".
  # Attribution must never be able to break auth.
  defp normalize_enum(changeset, field, allowed) do
    case get_change(changeset, field) do
      nil -> changeset
      v when is_binary(v) ->
        v = v |> String.downcase() |> String.trim()
        put_change(changeset, field, if(v in allowed, do: v, else: "unknown"))
      _ -> put_change(changeset, field, "unknown")
    end
  end

  defp truncate_field(changeset, field, max) do
    case get_change(changeset, field) do
      v when is_binary(v) -> put_change(changeset, field, String.slice(v, 0, max))
      _ -> changeset
    end
  end
end
