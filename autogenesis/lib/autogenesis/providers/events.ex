defmodule Autogenesis.Providers.Events do
  @moduledoc """
  EVENTS — the dated-upcoming-list topic. One normalized contract for
  "things that will happen at a time":

      [%{"id", "title", "starts_at", "ends_at", "location", "status",
         "url", "image_url", "detail", "tags"}, ...]

  sorted soonest-first, `starts_at`/`ends_at` ISO-8601 UTC.

  Why this exists: "tracker" asks for scheduled happenings (rocket
  launches, race calendars, releases) used to fall through to web_extract —
  brittle single-page extraction at 30-minute granularity from whichever
  URL happened to be scrapeable, with no date semantics, so Countdown /
  Calendar / Agenda bindings and lead-time alerts ("notify me 1h before")
  had nothing to stand on. A first-class dated shape fixes the whole class:
  the renderer's date-aware components bind it directly, and the
  RuleEvaluator's lead-time clause (`starts_at within N minutes`) works for
  every kind ever added here.

  Kinds are curated, each backed by a purpose-built upstream:

    * "rocket_launches" — Launch Library 2 (The Space Devs), keyless, free
      tier ~15 req/hr. The Warehouse read-through + hourly poll keeps real
      usage around 1/hr platform-wide per filter.

  Adding a kind = one `fetch_kind/2` clause + a `@kinds` entry; the topic
  plumbing (validator schema, prompt brief, TopicServer config) reads the
  shared contract and needs no per-kind changes.
  """

  alias Autogenesis.ProviderHTTP

  require Logger

  @ll2_base "https://ll.thespacedevs.com/2.2.0"
  @max_items 30
  # LL2's free tier is tight (15/hr); cache fetches so N servers with the
  # same filter (or a restart) don't each pay an upstream call.
  @cache_ttl_seconds 15 * 60

  @kinds ~w(rocket_launches)

  @doc "Supported kinds."
  def kinds, do: @kinds

  @doc "Canonical kind or nil. Tolerates common phrasings."
  def normalize_kind(kind) when is_binary(kind) do
    case kind |> String.trim() |> String.downcase() |> String.replace(~r/[\s\-]+/, "_") do
      k when k in @kinds -> k
      "launches" -> "rocket_launches"
      "launch" -> "rocket_launches"
      "space_launches" -> "rocket_launches"
      _ -> nil
    end
  end

  def normalize_kind(_), do: nil

  # ====================================================================
  # TOPIC CONTRACT
  # ====================================================================

  def fetch(%{"kind" => kind} = params) do
    case normalize_kind(kind) do
      nil -> {:error, "events: unsupported kind #{inspect(kind)}"}
      k -> fetch_kind(k, params)
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: events requires \"kind\""}

  def classify(_params), do: {:events, :launch_library}

  @doc """
  Adaptive cadence: hourly at rest, 5 minutes when the next event is inside
  two hours (launch nets slip minute-to-minute near T-0).
  """
  def next_poll_ms(value) when is_list(value) do
    soon? =
      Enum.any?(value, fn e ->
        with %{"starts_at" => at} when is_binary(at) <- e,
             {:ok, dt, _} <- DateTime.from_iso8601(at) do
          diff = DateTime.diff(dt, DateTime.utc_now(), :minute)
          diff >= 0 and diff <= 120
        else
          _ -> false
        end
      end)

    if soon?, do: 5 * 60_000, else: 60 * 60_000
  end

  def next_poll_ms(_), do: 60 * 60_000

  # ====================================================================
  # ROCKET LAUNCHES — Launch Library 2
  # ====================================================================

  defp fetch_kind("rocket_launches", params) do
    query =
      case params["query"] do
        q when is_binary(q) and q != "" -> q |> String.trim() |> String.downcase()
        _ -> nil
      end

    cache_keys = %{"kind" => "rocket_launches", "query" => query || ""}

    Autogenesis.Warehouse.get_or_fetch("events_upstream", cache_keys, @cache_ttl_seconds, fn ->
      fetch_ll2_upcoming(query)
    end)
    |> case do
      {:ok, %{"rows" => rows}} -> {:ok, rows}
      {:ok, rows} when is_list(rows) -> {:ok, rows}
      {:error, _} = err -> err
    end
  end

  defp fetch_ll2_upcoming(query) do
    req_params =
      [limit: @max_items, hide_recent_previous: true]
      |> then(fn p -> if query, do: Keyword.put(p, :search, query), else: p end)

    case ProviderHTTP.get(
           :launch_library,
           "#{@ll2_base}/launch/upcoming/",
           [params: req_params, receive_timeout: 10_000],
           # The TopicServer poll already charged a :launch_library token.
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"results" => results}}} when is_list(results) ->
        rows =
          results
          |> Enum.map(&normalize_launch/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.sort_by(& &1["starts_at"])
          |> Enum.take(@max_items)

        {:ok, %{"rows" => rows}}

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status}} ->
        {:error, "launch schedule returned HTTP #{status}"}

      {:error, :circuit_open} ->
        {:error, "launch schedule provider unavailable"}

      {:error, limited} when limited in [:rate_limited, :budget_exhausted] ->
        {:error, :provider_rate_limited}

      {:error, reason} ->
        {:error, "launch schedule request failed: #{inspect(reason)}"}
    end
  end

  defp normalize_launch(%{"name" => name} = launch) when is_binary(name) do
    status = get_in(launch, ["status", "abbrev"]) || get_in(launch, ["status", "name"]) || ""

    %{
      "id" => to_string(launch["id"] || :erlang.phash2(name)),
      "title" => name,
      "starts_at" => iso_or_empty(launch["net"] || launch["window_start"]),
      "ends_at" => iso_or_empty(launch["window_end"]),
      "location" => get_in(launch, ["pad", "location", "name"]) || get_in(launch, ["pad", "name"]) || "",
      "status" => normalize_status(status),
      "url" => launch_url(launch),
      "image_url" => to_string(launch["image"] || ""),
      "detail" =>
        Enum.join(
          Enum.filter(
            [
              get_in(launch, ["launch_service_provider", "name"]),
              get_in(launch, ["rocket", "configuration", "full_name"]) ||
                get_in(launch, ["rocket", "configuration", "name"]),
              get_in(launch, ["mission", "description"]) |> truncate(200)
            ],
            &(is_binary(&1) and &1 != "")
          ),
          " — "
        ),
      "tags" =>
        Enum.filter(
          [
            get_in(launch, ["launch_service_provider", "name"]),
            get_in(launch, ["mission", "type"])
          ],
          &(is_binary(&1) and &1 != "")
        )
    }
  end

  defp normalize_launch(_), do: nil

  # LL2 statuses → the contract's small closed set. Unknowns pass through
  # downcased rather than being dropped — a new upstream status must never
  # hide an event.
  defp normalize_status(status) do
    case String.downcase(to_string(status)) do
      s when s in ["go", "go for launch"] -> "confirmed"
      s when s in ["tbc", "to be confirmed"] -> "tentative"
      s when s in ["tbd", "to be determined"] -> "tentative"
      s when s in ["success", "launch successful"] -> "completed"
      s when s in ["failure", "launch failure", "partial failure"] -> "completed"
      s when s in ["hold", "on hold"] -> "delayed"
      s when s in ["in flight"] -> "live"
      "" -> "scheduled"
      other -> other
    end
  end

  defp launch_url(launch) do
    case launch["slug"] do
      slug when is_binary(slug) and slug != "" -> "https://thespacedevs.com/launch/#{slug}"
      _ -> to_string(launch["url"] || "")
    end
  end

  defp iso_or_empty(nil), do: ""
  defp iso_or_empty(v) when is_binary(v), do: v
  defp iso_or_empty(_), do: ""

  defp truncate(nil, _), do: nil

  defp truncate(s, max) when is_binary(s) do
    if String.length(s) > max, do: String.slice(s, 0, max) <> "…", else: s
  end

  defp truncate(other, _), do: other
end
