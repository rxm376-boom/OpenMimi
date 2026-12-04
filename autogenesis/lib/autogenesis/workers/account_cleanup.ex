defmodule Autogenesis.Workers.AccountCleanup do
  @moduledoc """
  THE FILES OF A DELETED ACCOUNT, deleted until they are actually gone.

  The rows go in `Accounts.delete_user_account/1`'s transaction; files cannot.
  This used to be one inline call after the commit whose failure was a log
  line, so a slow S3 or an unreachable Cloudflare left somebody's photographs
  on the internet with nothing that would ever try again. Now it is a job with
  retries (Oban's backoff), carrying:

    * `user_id`    — the S3 prefix `prompt-uploads/<id>/`, removed by key
                     through `Uploads.delete_user_uploads/2`, minus what
                     the pages in `page_build_ids` still use (never the
                     `media_keys` — their drop photos go);
    * `video_uids` — their Cloudflare Stream clips, captured BEFORE the user
                     row went (the foreign key nilifies `video_uploads.user_id`,
                     after which nothing says whose a clip was).

  Idempotent: an S3 prefix already empty and a Stream id already gone (404)
  both count as done, so a retry repeats the whole list safely.

  Telemetry: `account_cleanup_finished` on every attempt, with `result`
  ok | retry | gave_up, so a cleanup that never succeeds is a query, not a log,
  and `kept_for_events` / `kept_keys` for what the handed-on pages kept.
  """

  use Oban.Worker, queue: :default, max_attempts: 8

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.Repo

  @doc """
  Queue the cleanup. Returns Oban's insert result. opts:

    * `:page_build_ids` — surviving events whose pages may use this person's
      uploads (`Removal.page_build_ids/2`);
    * `:media_keys` — their drop/memory photos, which go regardless.
  """
  def enqueue(user_id, video_uids, opts \\ []) when is_integer(user_id) and is_list(video_uids) do
    %{
      "user_id" => user_id,
      "video_uids" => Enum.filter(video_uids, &is_binary/1),
      "page_build_ids" => opts |> Keyword.get(:page_build_ids, []) |> Enum.filter(&is_integer/1),
      "media_keys" => opts |> Keyword.get(:media_keys, []) |> Enum.filter(&is_binary/1)
    }
    |> new()
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id} = args} = job) when is_integer(user_id) do
    uids = Map.get(args, "video_uids") || []

    # THE PAGE'S PICTURES ARE THE EVENT'S (Sep 2026). This used to delete the
    # whole `prompt-uploads/<id>/` prefix, which broke every image a departed
    # host had placed in the page of an event they handed on — the page, its
    # versions, its cover, its state — while the event itself carried on. The
    # keep set is what those pages use, asked of the database on EVERY attempt
    # (a retry sees the pages as they are now), minus their drop photos, which
    # leave with them whatever else shows them.
    {keep, kept_for_events} = keep_set(user_id, args)
    uploads = Autogenesis.Uploads.delete_user_uploads(user_id, keep)

    {gone, left} = Enum.split_with(uids, &(Autogenesis.Uploads.Stream.delete_video(&1) == :ok))

    if gone != [] do
      from(v in "video_uploads", where: v.uid in ^gone) |> Repo.delete_all()
    end

    done? = uploads == :ok and left == []
    last? = job.attempt >= job.max_attempts

    Autogenesis.Funnel.track("account_cleanup_finished", %{
      props: %{
        "result" => cond do
          done? -> "ok"
          last? -> "gave_up"
          true -> "retry"
        end,
        "attempt" => job.attempt,
        "uploads_ok" => uploads == :ok,
        "videos_deleted" => length(gone),
        "videos_left" => length(left),
        "kept_for_events" => kept_for_events,
        "kept_keys" => MapSet.size(keep)
      }
    })

    if done? do
      :ok
    else
      Logger.warning(
        "AccountCleanup for #{user_id}: uploads=#{inspect(uploads)}, #{length(left)} video(s) left (attempt #{job.attempt})"
      )

      {:error, :cleanup_incomplete}
    end
  end

  def perform(_job), do: :ok

  # `{MapSet of keys to keep, how many events kept at least one}`.
  defp keep_set(user_id, args) do
    media = MapSet.new(Map.get(args, "media_keys") || [])

    by_key =
      (Map.get(args, "page_build_ids") || [])
      |> Autogenesis.Uploads.page_keys("prompt-uploads/#{user_id}/")
      |> Map.reject(fn {key, _} -> MapSet.member?(media, key) end)

    events = by_key |> Map.values() |> List.flatten() |> Enum.uniq() |> length()
    {MapSet.new(Map.keys(by_key)), events}
  end
end
