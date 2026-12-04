defmodule Autogenesis.Workers.VideoReclaimer do
  @moduledoc """
  Daily sweep (Oban cron, 04:30) that deletes Cloudflare Stream videos no
  build references anymore — Stream bills per stored minute FOREVER, so an
  abandoned upload (user never saved the binding), a deleted build, or a
  replaced clip that slipped past reclaim_replaced_video would otherwise
  cost money indefinitely.

  Safety-first semantics, because deleting a video a user can still see is
  far worse than paying for an orphan:

    * 48-hour grace after minting — an upload being bound "right now" is
      never touched, even across a long editing session.
    * A uid counts as REFERENCED if it appears in any build's raw_code, ANY
      saved version's raw_code (undo history must keep playing), any
      build_store value (app_state), or any collection record.
    * Delete-at-Cloudflare must succeed before the registry row is removed;
      an API failure just retries at the next sweep.
    * Batch-capped per run so a backlog can't turn the sweep into a stampede.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.Uploads.VideoUpload

  @grace_hours 48
  @batch 200

  @impl Oban.Worker
  def perform(_job), do: sweep(DateTime.utc_now() |> DateTime.truncate(:second))

  @doc false
  # One run at a fixed `now` and batch size (tests pass their own).
  #
  # THE QUEUE ROTATES (MEDIA-AUDIT D1, Sep 28 2026). It used to take the 200
  # OLDEST rows, and a video still in use keeps its row, so once 200 kept videos
  # were the oldest every run checked the same 200 and never reached an
  # abandoned upload behind them – billed per stored minute, for ever. Each run
  # now takes the rows checked longest ago (never-checked first) and stamps the
  # ones it keeps, so every row comes round.
  def sweep(now, batch \\ @batch) do
    cutoff = DateTime.add(now, -@grace_hours * 3600, :second)

    candidates =
      Repo.all(
        from v in VideoUpload,
          where: v.inserted_at < ^cutoff,
          order_by: [asc_nulls_first: v.checked_at, asc: v.inserted_at],
          limit: ^batch
      )

    in_use = referenced(Enum.map(candidates, & &1.uid))

    {reclaimed, kept} =
      Enum.reduce(candidates, {0, 0}, fn v, {reclaimed, kept} ->
        cond do
          MapSet.member?(in_use, v.uid) ->
            v |> VideoUpload.changeset(%{checked_at: now}) |> Repo.update()
            {reclaimed, kept + 1}

          Autogenesis.Uploads.Stream.delete_video(v.uid) == :ok ->
            Repo.delete(v)
            {reclaimed + 1, kept}

          true ->
            # Cloudflare unreachable / API error – keep the row, retry at the
            # next sweep. Never drop the row before the video is gone. Stamped
            # too, so one stubborn video cannot hold the front of the queue.
            v |> VideoUpload.changeset(%{checked_at: now}) |> Repo.update()
            {reclaimed, kept}
        end
      end)

    if candidates != [] do
      Logger.info(
        "VideoReclaimer: #{reclaimed} video(s) reclaimed, #{kept} still referenced (of #{length(candidates)} checked)"
      )

      Autogenesis.Funnel.track("video_reclaim_run", %{
        props: %{"checked" => length(candidates), "reclaimed" => reclaimed, "kept" => kept}
      })
    end

    :ok
  end

  # uid is a Cloudflare hex id, matched as a substring of the playback and
  # thumbnail urls stored wherever pages keep data.
  #
  # ONE SCAN PER TABLE FOR THE WHOLE BATCH (MEDIA-AUDIT D1). It used to be four
  # LIKE scans per video – 800 whole-table scans a night at a full batch. Now
  # each table is read once with one pattern naming every uid, and Postgres
  # hands back only the uids it found. A uid that is not plain letters and
  # digits is never put in a pattern: it counts as in use, because a video is
  # only ever deleted when it is PROVEN unreferenced.
  @doc false
  def referenced([]), do: MapSet.new()

  def referenced(uids) when is_list(uids) do
    {plain, odd} = Enum.split_with(uids, &Regex.match?(~r/^[0-9A-Za-z]+$/, &1))

    found =
      case plain do
        [] ->
          []

        _ ->
          pattern = "(" <> Enum.join(plain, "|") <> ")"

          [
            "SELECT DISTINCT (regexp_matches(raw_code, $1, 'g'))[1] FROM builds WHERE raw_code ~ $1",
            "SELECT DISTINCT (regexp_matches(raw_code, $1, 'g'))[1] FROM app_versions WHERE raw_code ~ $1",
            "SELECT DISTINCT (regexp_matches(value::text, $1, 'g'))[1] FROM build_stores WHERE value::text ~ $1",
            "SELECT DISTINCT (regexp_matches(data::text, $1, 'g'))[1] FROM collection_records WHERE data::text ~ $1"
          ]
          |> Enum.flat_map(fn sql -> Repo.query!(sql, [pattern]).rows |> Enum.map(&hd/1) end)
      end

    MapSet.new(found ++ odd)
  rescue
    e ->
      # If we can't PROVE a video is unreferenced, treat it as referenced.
      Logger.warning("VideoReclaimer.referenced crashed: #{inspect(e)}")
      MapSet.new(uids)
  end
end
