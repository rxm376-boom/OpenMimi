defmodule Autogenesis.Uploads.VideoUpload do
  @moduledoc """
  Registry row for every Cloudflare Stream video we mint an upload for
  (one-shot or tus). The VideoReclaimer sweeps this table: a video that no
  build references anymore (abandoned upload, deleted build, replaced clip)
  is deleted from Cloudflare — Stream bills per stored minute forever
  otherwise. Rows persist while referenced, so the registry doubles as a
  storage-billing inventory.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "video_uploads" do
    field :uid, :string
    # When the reclaimer last found it still in use (MEDIA-AUDIT D1): each run
    # takes the rows checked longest ago, so kept videos cannot pile up at the
    # front of the queue and hide the abandoned ones behind them.
    field :checked_at, :utc_datetime
    belongs_to :user, Autogenesis.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(video_upload, attrs) do
    video_upload
    |> cast(attrs, [:uid, :user_id, :checked_at])
    |> validate_required([:uid])
    |> unique_constraint(:uid)
  end
end
