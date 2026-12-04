defmodule Autogenesis.Repo.Migrations.AddAudioCountToBuilds do
  use Ecto.Migration

  # Per-app counter of in-app voice clips uploaded, used to enforce the audio
  # quota in BuildChannel.request_audio_upload_url. add_if_not_exists keeps the
  # migration idempotent against schema drift.
  def change do
    alter table(:builds) do
      add_if_not_exists(:audio_count, :integer, default: 0, null: false)
    end
  end
end
