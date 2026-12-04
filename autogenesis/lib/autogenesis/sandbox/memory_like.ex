defmodule Autogenesis.Sandbox.MemoryLike do
  @moduledoc """
  One person's like on one photograph from one event (MEMORIES-PLAN §2).

  Keyed by WHO rather than counted on the row, which is the whole difference
  between this and the `array_increment_field` mistake DOCTRINE-AUDIT §9c
  records: a second tap from the same person withdraws the first instead of
  stacking on it, and nobody can make a picture look loved by tapping fast.

  `media_ref` is the page's own row id for the picture, read through the
  `memories` pointer. `member_key` is the unified member id (an account id as
  a string, or a participant token) — the same column the RSVP uses.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "memory_likes" do
    belongs_to :build, Autogenesis.Sandbox.Build

    field :media_ref, :string
    field :member_key, :string

    timestamps(type: :utc_datetime)
  end

  def changeset(like, attrs) do
    like
    |> cast(attrs, [:build_id, :media_ref, :member_key])
    |> validate_required([:build_id, :media_ref, :member_key])
    |> validate_length(:media_ref, max: 200)
    |> validate_length(:member_key, max: 200)
    |> unique_constraint([:build_id, :media_ref, :member_key])
  end
end
