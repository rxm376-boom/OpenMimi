defmodule Autogenesis.Sandbox.EventBan do
  @moduledoc """
  Somebody a host took off ONE event and did not let back in.

  See `Autogenesis.EventBans` for what the row means and the migration for why
  a guest row carries both a token and an email.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "event_bans" do
    belongs_to :build, Autogenesis.Sandbox.Build
    belongs_to :user, Autogenesis.Accounts.User

    field :guest_token, :string
    field :email, :string
    field :name, :string
    field :banned_by, :integer

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(ban, attrs) do
    ban
    |> cast(attrs, [:build_id, :user_id, :guest_token, :email, :name, :banned_by])
    |> validate_required([:build_id])
    |> validate_subject()
    |> update_change(:email, &normalize_email/1)
    |> update_change(:name, &String.slice(&1, 0, 120))
    |> unique_constraint([:build_id, :user_id], name: :event_bans_build_user_index)
    |> unique_constraint([:build_id, :guest_token], name: :event_bans_build_token_index)
  end

  # A row that names nobody would ban nobody and list as a blank line.
  defp validate_subject(cs) do
    if is_nil(get_field(cs, :user_id)) and is_nil(get_field(cs, :guest_token)) and
         is_nil(get_field(cs, :email)) do
      add_error(cs, :user_id, "a ban names an account, a guest token or an email")
    else
      cs
    end
  end

  def normalize_email(e) when is_binary(e) do
    case e |> String.trim() |> String.downcase() do
      "" -> nil
      v -> v
    end
  end

  def normalize_email(_), do: nil
end
