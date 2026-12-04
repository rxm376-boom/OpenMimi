defmodule Autogenesis.Workers.DataPruner do
  @moduledoc """
  Periodically deletes old rows from tables that grow unbounded.

  Current targets:
    - dispatch_events (user activity log) — keep 3 days
    - warehouse_cache (data warehouse) — keep latest per (topic, lookup_keys),
      prune everything older than the most recent successful fetch.

  Runs in chunked DELETEs to avoid locking the table for long periods.
  At 100k users this matters — naive `DELETE WHERE inserted_at < N` against
  millions of rows holds a write lock for seconds or minutes.

  ## Scheduling

  Hooked into Oban's cron plugin. Runs every 6 hours. Configure in
  config/config.exs:

      config :autogenesis, Oban,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             {"* * * * *", Autogenesis.Workers.NotificationSweeper},
             {"0 */6 * * *", Autogenesis.Workers.DataPruner}
           ]}
        ]
  """

  use Oban.Worker, queue: :default

  require Logger

  alias Autogenesis.Repo

  # Batch size for chunked deletes. Each DELETE acquires a row lock for the
  # batch's duration. 10k rows is small enough to not block concurrent
  # writes meaningfully (Postgres' MVCC handles concurrent reads fine).
  @batch_size 10_000

  # Cap on total batches per run, to bound runtime. If you have a backlog
  # bigger than @max_batches * @batch_size, the next run picks it up.
  @max_batches_per_run 100

  @impl Oban.Worker
  def perform(_job) do
    Logger.info("DataPruner: starting prune cycle")
  
    deleted_events = prune_dispatch_events()
    deleted_cache = prune_warehouse_cache()
    # Warehouse v2: also drop rows whose expires_at has passed (the TTL that
    # replaced four hand-rolled per-caller freshness checks).
    {expired_cache, _} = Autogenesis.Warehouse.sweep_expired()
    Logger.info("DataPruner: swept #{expired_cache} expired warehouse rows")
    deleted_notifs = prune_notification_deliveries()  # NEW
    deleted_auto = Autogenesis.AutomationLog.prune(30)

    # Funnel events: raw rows retained 180 days (explicit retention policy;
    # roll up first if history beyond that is ever needed). Best-effort — the
    # module swallows its own failures.
    Autogenesis.Funnel.prune(180)

    # users_tokens hygiene: aged login/handoff/api_session/change rows linger
    # briefly by design (honest "expired" status pages) but not forever.
    Autogenesis.Accounts.prune_stale_tokens()

    # auth_attempts hygiene, two layers:
    #   1. Abandoned attempts get a TERMINAL outcome (pending -> expired) and
    #      shed their code hashes the moment they stop being honorable —
    #      "every attempt ends in a terminal state" is enforced here.
    #   2. Rows past funnel retention (180d, matching funnel_events) are
    #      deleted outright — emails and client descriptors don't live forever.
    Autogenesis.Accounts.expire_stale_auth_attempts()

    attempts_cutoff = DateTime.utc_now() |> DateTime.add(-180 * 86_400, :second)
    deleted_attempts = chunked_delete("auth_attempts", "inserted_at", attempts_cutoff)

    Logger.info(
      "DataPruner: done. dispatch_events=#{deleted_events} warehouse_cache=#{deleted_cache} notifications=#{deleted_notifs} automation_events=#{deleted_auto} auth_attempts=#{deleted_attempts}"
    )
  
    :ok
  end

  defp prune_notification_deliveries do
    # Two cutoffs:
    #   - read notifications older than 30 days
    #   - ALL notifications older than 90 days (read or unread)
    read_cutoff = DateTime.utc_now() |> DateTime.add(-30 * 86_400, :second)
    hard_cutoff = DateTime.utc_now() |> DateTime.add(-90 * 86_400, :second)
  
    # First pass: read+old
    read_deleted = chunked_delete_with_read_filter(read_cutoff)
  
    # Second pass: anything older than 90 days
    hard_deleted =
      chunked_delete("notification_deliveries", "inserted_at", hard_cutoff)
  
    read_deleted + hard_deleted
  end
  
  defp chunked_delete_with_read_filter(cutoff) do
    do_chunked_delete_read(cutoff, 0, 0)
  end
  
  defp do_chunked_delete_read(_cutoff, total, batches)
      when batches >= @max_batches_per_run do
    Logger.warning("DataPruner: hit max batches on notification_deliveries (read pass)")
    total
  end
  
  defp do_chunked_delete_read(cutoff, total, batches) do
    sql = """
    DELETE FROM notification_deliveries
    WHERE id IN (
      SELECT id FROM notification_deliveries
      WHERE inserted_at < $1 AND read_at IS NOT NULL
      LIMIT #{@batch_size}
    )
    """
  
    case Repo.query!(sql, [cutoff]) do
      %{num_rows: 0} -> total
      %{num_rows: n} -> do_chunked_delete_read(cutoff, total + n, batches + 1)
    end
  end

  # ====================================================================
  # DISPATCH EVENTS
  # ====================================================================
  # Delete rows older than 3 days. Chunked to avoid long write locks.

  defp prune_dispatch_events do
    cutoff = DateTime.utc_now() |> DateTime.add(-3 * 86_400, :second)
    chunked_delete("dispatch_events", "inserted_at", cutoff)
  end

  # ====================================================================
  # WAREHOUSE CACHE
  # ====================================================================
  # Warehouse is append-only — every fetch creates a new row. We keep
  # only the most-recent row per (topic, lookup_keys) plus anything
  # written in the last 24 hours (in case there are concurrent reads
  # against a recent value).

  defp prune_warehouse_cache do
    # Delete all but the most recent row per (topic, lookup_keys).
    # Postgres-idiomatic: DELETE USING a subquery that identifies the keepers.
    sql = """
    DELETE FROM warehouse_cache w
    WHERE w.id IN (
      SELECT id FROM (
        SELECT id,
               ROW_NUMBER() OVER (
                 PARTITION BY topic, lookup_keys
                 ORDER BY inserted_at DESC
               ) AS rn,
               inserted_at
        FROM warehouse_cache
      ) ranked
      WHERE rn > 1
        AND inserted_at < NOW() - INTERVAL '1 day'
      LIMIT $1
    )
    """

    chunked_raw_delete(sql, [@batch_size])
  end

  # ====================================================================
  # CHUNKED DELETE HELPERS
  # ====================================================================

  defp chunked_delete(table, time_column, cutoff) do
    do_chunked_delete(table, time_column, cutoff, 0, 0)
  end

  defp do_chunked_delete(_table, _col, _cutoff, total, batches)
       when batches >= @max_batches_per_run do
    Logger.warning("DataPruner: hit max batches; #{total} deleted, more remain for next run")
    total
  end

  defp do_chunked_delete(table, time_column, cutoff, total, batches) do
    sql = """
    DELETE FROM #{table}
    WHERE id IN (
      SELECT id FROM #{table}
      WHERE #{time_column} < $1
      LIMIT #{@batch_size}
    )
    """

    case Repo.query!(sql, [cutoff]) do
      %{num_rows: 0} ->
        total

      %{num_rows: n} ->
        do_chunked_delete(table, time_column, cutoff, total + n, batches + 1)
    end
  end

  defp chunked_raw_delete(sql, params) do
    do_chunked_raw_delete(sql, params, 0, 0)
  end

  defp do_chunked_raw_delete(_sql, _params, total, batches) when batches >= @max_batches_per_run do
    Logger.warning("DataPruner: hit max batches on warehouse_cache; #{total} deleted")
    total
  end

  defp do_chunked_raw_delete(sql, params, total, batches) do
    case Repo.query!(sql, params) do
      %{num_rows: 0} -> total
      %{num_rows: n} -> do_chunked_raw_delete(sql, params, total + n, batches + 1)
    end
  end
end
