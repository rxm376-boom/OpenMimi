defmodule Autogenesis.Repo.Migrations.CreateVideoUploads do
  use Ecto.Migration

  def change do
    # Registry of every Cloudflare Stream video we mint an upload for — the
    # ground truth the VideoReclaimer sweeps against, so an abandoned upload
    # (user never saved the binding, or deleted the build) stops billing.
    # Rows persist while the video is referenced; both row and video are
    # deleted together once nothing references the uid.
    create table(:video_uploads) do
      add :uid, :string, null: false
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:video_uploads, [:uid])
    create index(:video_uploads, [:inserted_at])
  end
end
