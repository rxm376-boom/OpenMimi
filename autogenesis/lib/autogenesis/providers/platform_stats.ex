defmodule Autogenesis.Providers.PlatformStats do
  @moduledoc """
  First-party metrics provider — the platform reporting on ITSELF.

  Same shape as the other topic providers (`fetch/1` -> `{:ok, map}`), but the
  data source is our own database (`builds`, `users`, `generation_costs`) rather
  than a third-party API. It powers the public "Autogenesis Live" showcase build.

  SAFETY: this is bound by a WORLD-VISIBLE public build, so:
    * `params` is ignored entirely — every query is a static literal, so there
      is no AST-supplied input and therefore no injection or data-probing
      surface.
    * Only curated, AGGREGATE numbers are returned — never per-user or per-build
      rows. Headline numbers are pre-formatted strings; `daily` is a bare list of
      counts for the Sparkline.

  CACHING: the topic is `:poll` server_kind, so a SINGLE shared TopicServer polls
  this on an interval and fans the result out to every viewer over PubSub — one
  query batch per interval regardless of how many people are watching. If it ever
  gets hot enough to matter, swap `daily/0` + the counts for a precomputed
  `platform_stats_daily` rollup table; nothing else changes.
  """

  alias Autogenesis.Repo
  require Logger

  # The ONLY accepted param: a time-range for the trend charts, ALLOWLISTED to a
  # fixed set of day-windows. The value is looked up in this map (never trusted as
  # free-form input), so even on a world-visible build there's no injection or
  # data-probing surface — the interpolated number is always one of these ints.
  @allowed_ranges %{"7" => 7, "21" => 21, "90" => 90}
  @default_days 21

  @doc "Returns {:ok, stats_map}. Never raises out — a DB hiccup yields {:error, _}."
  def fetch(params) do
    {:ok, compute(range_days(is_map(params) && params["range"]))}
  rescue
    e ->
      Logger.warning("platform_stats fetch failed: #{inspect(e)}")
      {:error, :platform_stats_unavailable}
  end

  defp range_days(r) when is_binary(r), do: Map.get(@allowed_ranges, r, @default_days)

  defp range_days(r) when is_integer(r),
    do: Map.get(@allowed_ranges, Integer.to_string(r), @default_days)

  defp range_days(_), do: @default_days

  defp compute(days) do
    %{
      "total_apps" => fmt_int(scalar("SELECT count(*) FROM builds")),
      "apps_today" =>
        fmt_int(scalar("SELECT count(*) FROM builds WHERE inserted_at >= date_trunc('day', now())")),
      "apps_week" =>
        fmt_int(scalar("SELECT count(*) FROM builds WHERE inserted_at >= now() - interval '7 days'")),
      # Week-over-week deltas (this 7 days vs the prior 7) — signed ints for the
      # Stat "delta" chip (▲ green / ▼ red). Only "more is better" metrics get a
      # delta so the chip's coloring reads correctly.
      "apps_week_delta" =>
        delta_int(
          scalar("SELECT count(*) FROM builds WHERE inserted_at >= now() - interval '7 days'"),
          scalar(
            "SELECT count(*) FROM builds WHERE inserted_at >= now() - interval '14 days' AND inserted_at < now() - interval '7 days'"
          )
        ),
      "users" => fmt_int(scalar("SELECT count(*) FROM users")),
      "users_delta" =>
        delta_int(
          scalar("SELECT count(*) FROM users WHERE inserted_at >= now() - interval '7 days'"),
          scalar(
            "SELECT count(*) FROM users WHERE inserted_at >= now() - interval '14 days' AND inserted_at < now() - interval '7 days'"
          )
        ),
      "shared_pct" =>
        pct(
          scalar(
            "SELECT coalesce(round(100.0 * count(*) FILTER (WHERE visibility IN ('link','public') OR id IN (SELECT DISTINCT build_id FROM collaborators) OR id IN (SELECT DISTINCT build_id FROM participants)) / nullif(count(*),0)), 0)::int FROM builds"
          )
        ),
      # generation_costs metrics — show "—" until that table has data (or exists).
      "tokens" =>
        fmt_compact(
          scalar(
            "SELECT coalesce(sum(input_tokens + output_tokens + cache_read_tokens + cache_write_tokens), 0)::bigint FROM generation_costs"
          )
        ),
      "success_rate" =>
        pct(
          scalar(
            "SELECT round(100.0 * avg(CASE WHEN success THEN 1 ELSE 0 END))::int FROM generation_costs WHERE kind = 'build'"
          )
        ),
      # build_validation_failures has one row per build that needed >=1 fix_code
      # retry; clean_rate is the share that passed on the first post-repair pass.
      "clean_rate" => clean_rate(),
      "avg_build_secs" => avg_build_secs(),
      "avg_cost" => avg_cost(),
      "daily" => daily(days),
      # OVER-TIME series — each is [{label,value}] (oldest→newest), ready for a
      # line Chart. Per-app AI cost (cents), build volume, daily success rate, and
      # new signups.
      "cost_series" => cost_series(days),
      "builds_series" =>
        labeled_series("""
          SELECT to_char(date_trunc('day', inserted_at), 'Mon DD') AS label, count(*) AS n
          FROM builds WHERE inserted_at >= now() - interval '#{days} days'
          GROUP BY date_trunc('day', inserted_at) ORDER BY date_trunc('day', inserted_at)
        """),
      "success_daily" =>
        labeled_series("""
          SELECT to_char(date_trunc('day', inserted_at), 'Mon DD') AS label,
                 round(100.0 * avg(CASE WHEN success THEN 1 ELSE 0 END))::int AS rate
          FROM generation_costs
          WHERE kind = 'build' AND inserted_at >= now() - interval '#{days} days'
          GROUP BY date_trunc('day', inserted_at) ORDER BY date_trunc('day', inserted_at)
        """),
      "signups_daily" =>
        labeled_series("""
          SELECT to_char(date_trunc('day', inserted_at), 'Mon DD') AS label, count(*) AS n
          FROM users WHERE inserted_at >= now() - interval '#{days} days'
          GROUP BY date_trunc('day', inserted_at) ORDER BY date_trunc('day', inserted_at)
        """),
      # Why builds fail — counts by stage from build_failures (a bar Chart). Empty
      # until/unless builds fail, which is the happy state.
      "failure_stages" => failure_stages(),
      "updated_at" => DateTime.to_iso8601(DateTime.utc_now())
    }
  end

  # Generic [{label, value}] series for a labeled line Chart. Defensive: any
  # query/table error yields [] so one bad series never blanks the dashboard.
  defp labeled_series(sql) do
    case Repo.query(sql) do
      {:ok, %{rows: rows}} ->
        Enum.map(rows, fn [label, v] -> %{"label" => to_string(label), "value" => num(v)} end)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp failure_stages do
    rows =
      case Repo.query("SELECT stage, count(*) FROM build_failures GROUP BY stage ORDER BY count(*) DESC") do
        {:ok, %{rows: r}} -> r
        _ -> []
      end

    Enum.map(rows, fn [stage, n] -> %{"label" => humanize_stage(stage), "value" => num(n)} end)
  rescue
    _ -> []
  end

  defp humanize_stage("crash"), do: "Crash"
  defp humanize_stage("validation_exhausted"), do: "Validation"
  defp humanize_stage("json_exhausted"), do: "Bad JSON"
  defp humanize_stage("llm_error"), do: "Model error"
  defp humanize_stage(s), do: to_string(s)

  # ---- queries ----

  # Single scalar; returns the value or nil (on NULL or any error, e.g. a table
  # that doesn't exist yet). Robust by design so one missing metric never blanks
  # the whole dashboard.
  defp scalar(sql) do
    case Repo.query(sql) do
      {:ok, %{rows: [[v]]}} -> v
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp avg_cost do
    case scalar(
           "SELECT round(avg(cost_micro_usd))::bigint FROM generation_costs WHERE kind = 'build' AND success"
         ) do
      nil -> "—"
      micro -> "$" <> :erlang.float_to_binary(micro / 1_000_000, decimals: 3)
    end
  end

  # Share of build generations that passed validation on the FIRST post-repair
  # pass (no fix_code round-trip). Engine self-correction is the difference
  # between this and success_rate.
  defp clean_rate do
    total = scalar("SELECT count(DISTINCT build_id) FROM generation_costs WHERE kind = 'build'")
    fixed = scalar("SELECT count(*) FROM build_validation_failures WHERE kind = 'build'")

    cond do
      is_nil(total) or total == 0 -> "—"
      true -> pct(max(trunc(100 * (1 - num(fixed) / total)), 0))
    end
  end

  # Average wall-clock build time, in seconds (duration_ms is per-generation).
  defp avg_build_secs do
    case scalar(
           "SELECT round(avg(duration_ms) / 1000.0, 1) FROM generation_costs WHERE kind = 'build' AND success AND duration_ms IS NOT NULL"
         ) do
      nil -> "—"
      v -> "#{num(v)}s"
    end
  end

  # Per-app cost in CENTS by day (active days only — skip days with no builds so
  # the trend isn't dragged to zero), oldest -> newest, as {label,value} records.
  defp cost_series(days) do
    rows =
      case Repo.query("""
           SELECT to_char(date_trunc('day', inserted_at), 'Mon DD') AS label,
                  round(avg(cost_micro_usd) / 10000.0, 1) AS cents
           FROM generation_costs
           WHERE kind = 'build' AND success AND inserted_at >= now() - interval '#{days} days'
           GROUP BY date_trunc('day', inserted_at)
           ORDER BY date_trunc('day', inserted_at)
           """) do
        {:ok, %{rows: r}} -> r
        _ -> []
      end

    Enum.map(rows, fn [label, cents] -> %{"label" => label, "value" => num(cents)} end)
  rescue
    _ -> []
  end

  # Daily build counts for the last 21 days (oldest -> newest), gaps filled with
  # 0 so the Sparkline always has a continuous series. Sourced from `builds`, so
  # it reflects the full history immediately (not just post-cost-tracking).
  defp daily(days) do
    rows =
      case Repo.query("""
           SELECT to_char(date_trunc('day', inserted_at), 'YYYY-MM-DD') AS d, count(*)
           FROM builds
           WHERE inserted_at >= now() - interval '#{days} days'
           GROUP BY 1
           """) do
        {:ok, %{rows: r}} -> r
        _ -> []
      end

    by_day = Map.new(rows, fn [d, c] -> {d, c} end)
    today = Date.utc_today()

    for offset <- (days - 1)..0//-1 do
      day = today |> Date.add(-offset) |> Date.to_iso8601()
      Map.get(by_day, day, 0)
    end
  rescue
    _ -> []
  end

  # ---- formatting ----

  defp fmt_int(nil), do: "0"

  defp fmt_int(n) do
    int = trunc(n)
    sign = if int < 0, do: "-", else: ""

    grouped =
      int
      |> abs()
      |> Integer.to_string()
      |> String.graphemes()
      |> Enum.reverse()
      |> Enum.chunk_every(3)
      |> Enum.map_join(",", &Enum.join/1)
      |> String.reverse()

    sign <> grouped
  end

  defp fmt_compact(nil), do: "0"

  defp fmt_compact(n) do
    int = trunc(n)

    cond do
      int >= 1_000_000 -> "#{Float.round(int / 1_000_000, 1)}M"
      int >= 1_000 -> "#{Float.round(int / 1_000, 1)}K"
      true -> Integer.to_string(int)
    end
  end

  defp pct(nil), do: "—"
  defp pct(n), do: "#{trunc(n)}%"

  # Postgres numeric (round/avg) comes back as Decimal — coerce to a plain number
  # so it both does arithmetic and JSON-encodes cleanly. nil -> 0.
  defp num(%Decimal{} = d), do: Decimal.to_float(d)
  defp num(n) when is_number(n), do: n
  defp num(_), do: 0

  # Signed integer change (current − previous) for a Stat "delta" chip. nil when
  # there's no current value, so the chip stays hidden rather than showing "0".
  defp delta_int(nil, _prev), do: nil
  defp delta_int(cur, prev), do: trunc(num(cur) - num(prev))
end
