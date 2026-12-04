defmodule Autogenesis.Workers.UploadReclaimer do
  @moduledoc """
  Deletes the files of photos that were taken down, and of deleted events,
  once their grace has passed (Oban cron, every ten minutes). The lifecycle
  is in `Autogenesis.Uploads` under REMOVAL; this is its last step, modelled
  on `Workers.VideoReclaimer` and with the same safety-first rules, because
  deleting a picture somebody can still see is far worse than storing one
  nobody can:

    * Only rows `mark_removed/2` wrote are candidates. There is NO global
      sweep of the bucket: an upload URL can be stored in a dozen places (a
      prompt's attachments, a generation's floor capture, a DM, a report), and
      a sweep that missed one would delete a file that is still in use. The
      rows here are keys the product itself decided to let go of.
    * `Uploads.reference/1` is asked at DELETE time, not at removal time — an
      undo, a fork or a cover set in between is seen.
    * A key still in use has its mark LIFTED (it is served again) and is kept.
      A key a moderation report points at is kept unserved and asked about
      again in a week.
    * Storage must confirm the delete before the row is stamped; a failure
      just retries next run. The stamped row stays as the tombstone.
    * Batch-capped per run, and each place read once per batch.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query
  require Logger

  alias Autogenesis.{Repo, Uploads}
  alias Autogenesis.Uploads.Removal

  @batch 100
  @evidence_recheck_seconds 7 * 86_400

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    due =
      Repo.all(
        from r in Removal,
          where: is_nil(r.deleted_at) and r.delete_after <= ^now,
          order_by: [asc: r.delete_after],
          limit: @batch
      )

    # One read of each place for the whole batch (`Uploads.references/1`),
    # not nine per key.
    refs = Uploads.references(Enum.map(due, & &1.key))

    counts =
      Enum.reduce(due, %{deleted: 0, kept: 0, evidence: 0, failed: 0}, fn r, acc ->
        case reclaim(r, now, Map.get(refs, r.key, :live)) do
          :deleted -> Map.update!(acc, :deleted, &(&1 + 1))
          :kept -> Map.update!(acc, :kept, &(&1 + 1))
          :evidence -> Map.update!(acc, :evidence, &(&1 + 1))
          :failed -> Map.update!(acc, :failed, &(&1 + 1))
        end
      end)

    if due != [] do
      Logger.info("UploadReclaimer: #{inspect(counts)} of #{length(due)} due")
    end

    :ok
  end

  @doc false
  # One due row: `:deleted | :kept | :evidence | :failed`.
  def reclaim(%Removal{} = r, now), do: reclaim(r, now, Uploads.reference(r.key))

  @doc false
  # …with what still uses the key already known (the batch's answer).
  def reclaim(%Removal{} = r, now, reference) do
    case reference do
      :live ->
        # In use somewhere — a 404 would break that, and the file is not ours
        # to delete. The mark goes.
        Repo.delete(r)
        :kept

      :evidence ->
        r
        |> Removal.changeset(%{blocks_serving: true, delete_after: DateTime.add(now, @evidence_recheck_seconds, :second)})
        |> Repo.update()

        :evidence

      :none ->
        case Uploads.delete_object_and_thumb(r.key) do
          :ok ->
            r |> Removal.changeset(%{deleted_at: now, blocks_serving: true}) |> Repo.update()

            Autogenesis.Funnel.track("upload_file_deleted", %{
              build_id: r.build_id,
              props: %{"reason" => r.reason}
            })

            :deleted

          {:error, reason} ->
            Logger.warning("UploadReclaimer: delete failed for #{r.key}: #{inspect(reason)}")
            :failed
        end
    end
  end
end
