defmodule Autogenesis.Uploads.Removal do
  @moduledoc """
  One uploaded object the platform has been asked to let go of — see the
  migration `20260917180000` for the lifecycle, and `Autogenesis.Uploads` for
  the reads (`removed?/1`) and writes (`mark_removed/3`, `unmark_removed/1`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  # cover_replaced (MEDIA-AUDIT S5): a host's uploaded cover they have since
  # replaced or cleared. Never blocks serving – it may still be on a saved look,
  # a page or an email – and the reclaimer only deletes it once nothing uses it.
  @reasons ~w(memory_removed event_deleted cover_replaced)

  schema "upload_removals" do
    field :key, :string
    field :build_id, :integer
    field :reason, :string
    field :blocks_serving, :boolean, default: true
    field :delete_after, :utc_datetime
    field :deleted_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def reasons, do: @reasons

  def changeset(removal, attrs) do
    removal
    |> cast(attrs, [:key, :build_id, :reason, :blocks_serving, :delete_after, :deleted_at])
    |> validate_required([:key, :reason, :delete_after])
    |> validate_inclusion(:reason, @reasons)
    |> validate_length(:key, max: 512)
    |> unique_constraint(:key)
  end
end
