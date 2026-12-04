defmodule Autogenesis.Providers.Tv do
  @moduledoc """
  TV & streaming schedules via TVMaze — keyless, free (rate limit ~20 req/10s,
  enforced through Topics.RateLimiter as :tvmaze).

  Two modes, selected by params (normalized by DataResolver.topic_key_params):

      %{"country" => "US"}   → broadcast schedule for today
                               GET /schedule?country=US&date=<today>
      %{"mode" => "web"}     → streaming/web premieres for today
                               GET /schedule/web?date=<today>

  The DATE is deliberately NOT part of the params/topic key: it's computed at
  fetch time, so one TopicServer per country/mode stays warm across days and
  the value naturally rolls over at midnight (change-detection broadcasts the
  new slate to open apps).

  Returns {:ok, episodes} — a LIST of:

      %{
        "show" => "7 Days",
        "episode" => "Thursday June 12",     # episode title
        "code" => "S17E11",
        "season" => 17, "number" => 11,
        "airtime" => "7:30 PM",              # display, station-local
        "airstamp" => "2026-06-12T07:30:00+00:00",  # ISO, for sorting/relative_time
        "runtime" => 60,
        "network" => "Three",                # network or webChannel name
        "genres" => "Comedy, Game Show",     # joined for `contains` filters
        "show_type" => "Game Show",
        "language" => "English",
        "rating" => "8.2" | "",
        "rating_raw" => 8.2 | 0,
        "image" => "https://...jpg",         # episode image, falls back to show art
        "summary" => "…plain text, truncated…",
        "url" => "https://www.tvmaze.com/episodes/…"
      }

  Shape verified against the live API (broadcast items embed `show`;
  /schedule/web items nest it under `_embedded.show` — both handled).
  """

  require Logger

  @base "https://api.tvmaze.com"
  @max_items 100
  @summary_len 220

  def fetch(%{"mode" => "web"}) do
    get_and_normalize("#{@base}/schedule/web", [date: today()], :all_day)
  end

  def fetch(%{"country" => country}) when is_binary(country) and byte_size(country) == 2 do
    # Broadcast mode keeps only episodes still to air (90-minute grace for
    # in-progress shows). Two reasons: a "tonight" slate shouldn't lead with
    # this morning's reruns, and the full day routinely exceeds the item cap —
    # chronological truncation from midnight was cutting PRIMETIME out while
    # keeping 3 AM infomercials. This also makes counts honest: "37 still to
    # air" instead of a suspicious flat 100.
    get_and_normalize(
      "#{@base}/schedule",
      [country: String.upcase(country), date: today()],
      :upcoming
    )
  end

  def fetch(_),
    do: {:error, "INVALID_PARAMETERS: tv requires {\"country\":\"US\"} or {\"mode\":\"web\"}"}

  def classify(_params), do: {:tvmaze, :tv}

  @doc "Schedules barely change intraday; hourly polling keeps the slate fresh."
  def next_poll_ms(_value), do: 60 * 60_000

  # ====================================================================
  # INTERNALS
  # ====================================================================

  defp today, do: Date.utc_today() |> Date.to_iso8601()

  # :upcoming → drop episodes that finished airing more than ~90 minutes ago
  # (airstamp is absolute UTC, so this works regardless of station timezone).
  # Episodes with unparseable airstamps are kept — better shown than dropped.
  defp apply_window(episodes, :all_day), do: episodes

  defp apply_window(episodes, :upcoming) do
    cutoff = DateTime.add(DateTime.utc_now(), -90 * 60, :second)

    Enum.filter(episodes, fn ep ->
      case DateTime.from_iso8601(ep["airstamp"] || "") do
        {:ok, dt, _} -> DateTime.compare(dt, cutoff) != :lt
        _ -> true
      end
    end)
  end

  defp get_and_normalize(url, params, window) do
    case Autogenesis.ProviderHTTP.get(
           :tvmaze,
           url,
           [params: params, receive_timeout: 10_000, retry: :transient, max_retries: 1],
           rate_limit?: false
         ) do
      {:error, :circuit_open} ->
        {:error, "TVMaze temporarily unavailable"}

      {:ok, %{status: 200, body: episodes}} when is_list(episodes) ->
        normalized =
          episodes
          |> Enum.map(&normalize_episode/1)
          |> Enum.reject(&is_nil/1)
          |> apply_window(window)
          |> Enum.sort_by(& &1["airstamp"])
          |> Enum.take(@max_items)

        {:ok, normalized}

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status}} ->
        {:error, "TVMaze returned status #{status}"}

      {:error, exception} ->
        Logger.warning("TVMaze fetch failed: #{inspect(exception)}")
        {:error, "Could not reach TVMaze"}
    end
  end

  defp normalize_episode(ep) when is_map(ep) do
    # Broadcast schedule embeds the show directly; the web schedule nests it
    # under _embedded. Tolerate both (and skip junk rows with neither).
    show = ep["show"] || get_in(ep, ["_embedded", "show"])

    if is_map(show) do
      rating_raw = get_in(ep, ["rating", "average"]) || get_in(show, ["rating", "average"])

      %{
        "show" => show["name"] || "Unknown",
        "episode" => ep["name"] || "",
        "code" => episode_code(ep["season"], ep["number"]),
        "season" => ep["season"],
        "number" => ep["number"],
        "airtime" => format_airtime(ep["airtime"], ep["airstamp"]),
        "airstamp" => ep["airstamp"] || "",
        "runtime" => ep["runtime"] || show["averageRuntime"] || 0,
        "network" =>
          get_in(show, ["network", "name"]) || get_in(show, ["webChannel", "name"]) || "—",
        "genres" => (show["genres"] || []) |> Enum.join(", "),
        "show_type" => show["type"] || "",
        "language" => show["language"] || "",
        "rating" => if(is_number(rating_raw), do: format_rating(rating_raw), else: ""),
        "rating_raw" => if(is_number(rating_raw), do: rating_raw * 1.0, else: 0),
        "image" =>
          get_in(ep, ["image", "medium"]) || get_in(show, ["image", "medium"]) || "",
        "summary" => clean_summary(ep["summary"] || show["summary"]),
        "url" => ep["url"] || show["url"] || ""
      }
    else
      nil
    end
  end

  defp normalize_episode(_), do: nil

  defp episode_code(season, number) when is_integer(season) and is_integer(number) do
    "S#{pad(season)}E#{pad(number)}"
  end

  defp episode_code(_, _), do: ""

  defp pad(n) when n < 10, do: "0#{n}"
  defp pad(n), do: "#{n}"

  # "20:30" → "8:30 PM". Streaming/web drops carry NO real airtime (the field
  # is null) — converting the midnight airstamp would invent a fake "12:00 AM",
  # so those read "Streaming" instead. Only a genuine "HH:MM" airtime is shown
  # as a clock time. The second arg is kept for signature stability.
  defp format_airtime(airtime, _airstamp) do
    with s when is_binary(s) <- airtime,
         true <- s =~ ~r/^\d{2}:\d{2}$/,
         [h, m] <- String.split(s, ":"),
         {hour, ""} <- Integer.parse(h) do
      suffix = if hour >= 12, do: "PM", else: "AM"
      display_h = rem(hour + 11, 12) + 1
      "#{display_h}:#{m} #{suffix}"
    else
      _ -> "Streaming"
    end
  end

  defp format_rating(r) do
    :erlang.float_to_binary(r * 1.0, decimals: 1)
  end

  defp clean_summary(nil), do: ""

  defp clean_summary(html) when is_binary(html) do
    html
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> String.slice(0, @summary_len)
  end

  defp clean_summary(_), do: ""
end
