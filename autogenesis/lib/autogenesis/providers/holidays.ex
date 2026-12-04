defmodule Autogenesis.Providers.Holidays do
  @moduledoc """
  Public holidays provider. Wraps Nager.Date (https://date.nager.at) —
  keyless, free, ~110 countries.

  One endpoint does the whole job: `NextPublicHolidays/{CC}` returns every
  public holiday in the NEXT 365 DAYS, crossing the year boundary — so the
  topic never needs year math, never goes empty in December, and a single
  poll covers "what's coming up" for planners, family apps, and countdown
  heroes.

  ## Params

      %{"country" => "US"}   # ISO 3166-1 alpha-2, case-insensitive

  ## Output shape — a LIST, soonest-first (events-topic convention):

      [%{"id", "date", "name", "local_name", "weekday", "days_until",
         "is_today", "country", "nationwide"}]

  `days_until` is computed at fetch time; the poll cadence (6h) bounds its
  drift well under a day. The upstream data itself changes ~a few times a
  year, so the Warehouse read-through makes most polls a cache hit and the
  6h cadence is about keeping `days_until`/`is_today` honest, not the data
  fresh.
  """

  require Logger

  alias Autogenesis.ProviderHTTP

  @base "https://date.nager.at/api/v3"
  # Upstream holiday DATA moves on a yearly scale; cache the raw response a
  # day and let the normalize step recompute days_until on every poll.
  @cache_ttl_seconds 24 * 60 * 60

  def fetch(%{"country" => country}) when is_binary(country) do
    case normalize_country(country) do
      nil ->
        {:error, "holidays: \"country\" must be a 2-letter ISO code (got #{inspect(country)})"}

      cc ->
        case cached_upstream(cc) do
          {:ok, raw} when is_list(raw) ->
            today = Date.utc_today()

            {:ok,
             raw
             |> Enum.map(&normalize_holiday(&1, cc, today))
             |> Enum.reject(&is_nil/1)
             |> Enum.sort_by(& &1["date"])}

          {:error, _} = err ->
            err
        end
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: holidays requires {\"country\": \"US\"}"}

  def classify(_params), do: {:nager, :holidays}

  @doc "Uppercased 2-letter ISO country code, or nil."
  def normalize_country(country) when is_binary(country) do
    cc = country |> String.trim() |> String.upcase()
    if Regex.match?(~r/^[A-Z]{2}$/, cc), do: cc, else: nil
  end

  def normalize_country(_), do: nil

  defp cached_upstream(cc) do
    Autogenesis.Warehouse.get_or_fetch(
      "holidays_upstream",
      %{"country" => cc},
      @cache_ttl_seconds,
      fn -> fetch_upstream(cc) end
    )
    |> case do
      {:ok, %{"rows" => rows}} -> {:ok, rows}
      {:ok, rows} when is_list(rows) -> {:ok, rows}
      other -> other
    end
  end

  defp fetch_upstream(cc) do
    case ProviderHTTP.get(
           :nager,
           "#{@base}/NextPublicHolidays/#{cc}",
           [receive_timeout: 8_000],
           # The TopicServer poll path already charged a :nager token; the
           # one-shot resolver path passes through here too, where the
           # Warehouse hit rate makes double-charging a non-issue.
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: body}} when is_list(body) ->
        {:ok, %{"rows" => body}}

      {:ok, %{status: 404}} ->
        # Nager answers 404 for a syntactically-valid code it doesn't cover.
        #
        # AN ATOM, NOT A SENTENCE, because this is the one error here that is
        # a SETTLED ANSWER rather than a failure: the provider will say the
        # same thing tomorrow. A caller that retries every transport error
        # (`Occasions` does, deliberately) has to be able to tell the two
        # apart without matching on a message, and nothing renders this
        # string to a person.
        {:error, :not_covered}

      {:ok, %{status: status}} ->
        {:error, "holidays upstream returned HTTP #{status}"}

      {:error, :circuit_open} ->
        {:error, "holidays provider temporarily unavailable"}

      {:error, limited} when limited in [:rate_limited, :budget_exhausted] ->
        {:error, :provider_rate_limited}

      {:error, exception} ->
        Logger.warning("Nager.Date fetch failed: #{inspect(exception)}")
        {:error, "could not reach the holidays provider"}
    end
  end

  defp normalize_holiday(%{"date" => date, "name" => name} = h, cc, today)
       when is_binary(date) and is_binary(name) do
    case Date.from_iso8601(date) do
      {:ok, d} ->
        days = Date.diff(d, today)

        %{
          "id" => "#{cc}-#{date}-#{Base.encode16(:erlang.md5(name), case: :lower) |> binary_part(0, 8)}",
          "date" => date,
          "name" => name,
          "local_name" => h["localName"] || name,
          "weekday" => weekday_name(d),
          "days_until" => days,
          "is_today" => days == 0,
          "country" => cc,
          # false when the holiday applies only to some regions ("counties").
          "nationwide" => h["global"] != false
        }

      _ ->
        nil
    end
  end

  defp normalize_holiday(_, _, _), do: nil

  defp weekday_name(d),
    do: Enum.at(~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday), Date.day_of_week(d) - 1)
end
