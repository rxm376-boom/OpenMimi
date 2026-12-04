defmodule Autogenesis.Locale do
  @moduledoc """
  Derive a user's locale from their COUNTRY (reverse-geocoded from device
  coords): measurement units and the Google News edition (hl/gl/ceid). Used by
  the locale-injection pass to de-US-center weather (°C vs °F), news (edition +
  language) and TV (country). Unknown country -> nil, and providers keep their
  safe defaults — so this only ever localizes, never breaks.
  """

  # Country (ISO-2, lower) -> primary language for the news edition. Default "en".
  @lang %{
    "us" => "en", "gb" => "en", "ca" => "en", "au" => "en", "ie" => "en",
    "nz" => "en", "in" => "en", "za" => "en", "ng" => "en", "ph" => "en", "sg" => "en",
    "es" => "es", "mx" => "es", "ar" => "es", "co" => "es", "cl" => "es", "pe" => "es",
    "fr" => "fr", "be" => "fr",
    "de" => "de", "at" => "de", "ch" => "de",
    "it" => "it",
    "pt" => "pt", "br" => "pt",
    "nl" => "nl", "se" => "sv", "no" => "no", "dk" => "da", "fi" => "fi",
    "pl" => "pl", "cz" => "cs", "ro" => "ro", "hu" => "hu",
    "ru" => "ru", "ua" => "uk", "tr" => "tr", "gr" => "el",
    "jp" => "ja", "kr" => "ko", "cn" => "zh", "tw" => "zh",
    "th" => "th", "vn" => "vi", "id" => "id",
    "sa" => "ar", "ae" => "ar", "eg" => "ar", "il" => "he"
  }

  # The handful of countries on imperial units day-to-day; everyone else metric.
  @imperial MapSet.new(~w(us lr mm))

  @doc "ISO-2 country code -> %{units, hl, gl, ceid, country_code} | nil."
  def from_country(cc) when is_binary(cc) and byte_size(cc) == 2 do
    cc = String.downcase(cc)
    lang = Map.get(@lang, cc, "en")
    gl = String.upcase(cc)

    %{
      "country_code" => cc,
      "units" => if(MapSet.member?(@imperial, cc), do: "imperial", else: "metric"),
      "hl" => "#{lang}-#{gl}",
      "gl" => gl,
      "ceid" => "#{gl}:#{lang}"
    }
  end

  def from_country(_), do: nil

  # ====================================================================
  # CANONICAL DERIVATION (Phase 2 — capability layer)
  # ====================================================================
  # The DISPLAY-side engine. Everything below is DERIVED from the canonical
  # `locale` (BCP-47), with `from_country` as the seed/fallback — never stored
  # independently, so a user's currency/units/date-format can't contradict their
  # locale. `inject_locale` (the data-fetch side) is the OTHER consumer of the
  # same country signal; these facets are the display side.

  # Eurozone + the rest. Country (ISO-2 lower) -> ISO-4217. Unknown -> "USD"
  # (a visible, safe default — matches the renderer's currency-pipe fallback).
  @eurozone ~w(at be cy de ee es fi fr gr ie it lt lu lv mt nl pt si sk hr)
  @currency %{
    "us" => "USD", "ca" => "CAD", "gb" => "GBP", "au" => "AUD", "nz" => "NZD",
    "jp" => "JPY", "cn" => "CNY", "in" => "INR", "br" => "BRL", "mx" => "MXN",
    "ch" => "CHF", "se" => "SEK", "no" => "NOK", "dk" => "DKK", "pl" => "PLN",
    "cz" => "CZK", "ru" => "RUB", "kr" => "KRW", "za" => "ZAR", "sg" => "SGD",
    "hk" => "HKD", "ae" => "AED", "sa" => "SAR", "tr" => "TRY", "th" => "THB",
    "id" => "IDR", "ph" => "PHP", "vn" => "VND", "il" => "ILS", "ar" => "ARS",
    "cl" => "CLP", "co" => "COP", "pe" => "PEN", "ng" => "NGN", "ua" => "UAH",
    "ro" => "RON", "hu" => "HUF", "tw" => "TWD", "my" => "MYR", "eg" => "EGP",
    "pk" => "PKR", "bd" => "BDT", "ke" => "KES"
  }

  # Day-to-day 12-hour-clock countries; everyone else 24h.
  @twelve_hour MapSet.new(~w(us ca au nz ph in pk bd eg sa co mx my))

  # Week-start. Most of the world Monday; a Sunday set and a Saturday set.
  @sunday_start MapSet.new(~w(us ca jp br mx ph za au nz))
  @saturday_start MapSet.new(~w(sa ae eg qa bh jo kw il))

  # ISO (YYYY-MM-DD) countries; US is month-first; everyone else day-first.
  @iso_date MapSet.new(~w(ca cn jp kr tw hu se lt))

  # A single representative IANA zone per country — the SEED for a member's
  # published timezone when they haven't set one (multi-zone countries pick the
  # most-populous; the user can override in settings). Not exhaustive; unknown
  # falls back to "UTC".
  @country_tz %{
    "us" => "America/New_York", "ca" => "America/Toronto", "gb" => "Europe/London",
    "ie" => "Europe/Dublin", "fr" => "Europe/Paris", "es" => "Europe/Madrid",
    "pt" => "Europe/Lisbon", "de" => "Europe/Berlin", "it" => "Europe/Rome",
    "nl" => "Europe/Amsterdam", "be" => "Europe/Brussels", "ch" => "Europe/Zurich",
    "at" => "Europe/Vienna", "se" => "Europe/Stockholm", "no" => "Europe/Oslo",
    "dk" => "Europe/Copenhagen", "fi" => "Europe/Helsinki", "pl" => "Europe/Warsaw",
    "cz" => "Europe/Prague", "ro" => "Europe/Bucharest", "hu" => "Europe/Budapest",
    "gr" => "Europe/Athens", "ru" => "Europe/Moscow", "ua" => "Europe/Kyiv",
    "tr" => "Europe/Istanbul", "au" => "Australia/Sydney", "nz" => "Pacific/Auckland",
    "jp" => "Asia/Tokyo", "kr" => "Asia/Seoul", "cn" => "Asia/Shanghai",
    "tw" => "Asia/Taipei", "hk" => "Asia/Hong_Kong", "sg" => "Asia/Singapore",
    "in" => "Asia/Kolkata", "id" => "Asia/Jakarta", "th" => "Asia/Bangkok",
    "vn" => "Asia/Ho_Chi_Minh", "ph" => "Asia/Manila", "my" => "Asia/Kuala_Lumpur",
    "pk" => "Asia/Karachi", "bd" => "Asia/Dhaka", "ae" => "Asia/Dubai",
    "sa" => "Asia/Riyadh", "il" => "Asia/Jerusalem", "eg" => "Africa/Cairo",
    "za" => "Africa/Johannesburg", "ng" => "Africa/Lagos", "ke" => "Africa/Nairobi",
    "br" => "America/Sao_Paulo", "mx" => "America/Mexico_City", "ar" => "America/Argentina/Buenos_Aires",
    "cl" => "America/Santiago", "co" => "America/Bogota", "pe" => "America/Lima"
  }

  @doc """
  The region (country) subtag of a BCP-47 locale, uppercased, or nil.
  "en-US" -> "US", "pt-BR" -> "BR", "zh-Hant-TW" -> "TW", "en" -> nil.
  """
  def region_of(locale) when is_binary(locale) do
    locale
    |> String.split(~r/[-_]/)
    |> Enum.drop(1)
    |> Enum.find(fn part -> Regex.match?(~r/^[A-Za-z]{2}$/, part) end)
    |> case do
      nil -> nil
      region -> String.upcase(region)
    end
  end

  def region_of(_), do: nil

  @doc """
  The canonical display facets DERIVED from a BCP-47 `locale`, with
  `country_fallback` (ISO-2, e.g. the session country) as the seed when the
  locale carries no region. Returns unprefixed keys:

      %{"locale", "currency", "measurement_system", "date_format",
        "time_format", "first_day_of_week"}

  Timezone is NOT here — it resolves differently per subject (caller = live
  session; owner/member = stored). Use `seed_timezone/1` for the stored seed.
  """
  def derived_facets(locale, country_fallback \\ nil) do
    cc =
      (region_of(locale) || country_fallback || "US")
      |> to_string()
      |> String.downcase()

    canonical =
      cond do
        is_binary(locale) and locale != "" -> locale
        true -> "#{Map.get(@lang, cc, "en")}-#{String.upcase(cc)}"
      end

    %{
      "locale" => canonical,
      "currency" => currency_for(cc),
      "measurement_system" => if(MapSet.member?(@imperial, cc), do: "imperial", else: "metric"),
      "date_format" => date_format_for(cc),
      "time_format" => if(MapSet.member?(@twelve_hour, cc), do: "12h", else: "24h"),
      "first_day_of_week" => first_day_for(cc)
    }
  end

  @doc """
  The full DISPLAY facet map for a subject — derived formatting facets plus a
  resolved timezone — assembled from stored + (caller-only) live-session values.

  `opts` (all optional): `:stored_locale`, `:stored_timezone`, `:device_locale`,
  `:device_timezone`. Precedence:

    * locale   — stored PREFERENCE wins, else the live device locale (a setting,
      not a location).
    * timezone — the live DEVICE zone wins (self-display must be current while
      travelling), else the stored published zone, else a country seed, else UTC.

  Owner/member callers simply omit the `device_*` keys and get stored-then-seed.
  Returns unprefixed string keys incl. `"timezone"`; the seam applies any prefix.
  """
  def display_facets(opts \\ []) do
    locale = first_present([opts[:stored_locale], opts[:device_locale]])
    facets = derived_facets(locale, nil)

    tz =
      first_present([
        opts[:device_timezone],
        opts[:stored_timezone],
        seed_timezone(region_of(facets["locale"]))
      ]) || "UTC"

    Map.put(facets, "timezone", tz)
  end

  @doc "Prefix every key of a facet map (e.g. \"caller_\" → \"caller_locale\")."
  def prefix_keys(map, prefix) when is_map(map) do
    Map.new(map, fn {k, v} -> {"#{prefix}#{k}", v} end)
  end

  defp first_present(list) do
    Enum.find(list, fn v -> is_binary(v) and v != "" end)
  end

  @doc "A representative IANA timezone for a country (seed), or \"UTC\"."
  def seed_timezone(cc) when is_binary(cc),
    do: Map.get(@country_tz, String.downcase(cc), "UTC")

  def seed_timezone(_), do: "UTC"

  # Eurozone members share EUR; otherwise the per-country map; else USD.
  defp currency_for(cc) do
    cond do
      cc in @eurozone -> "EUR"
      true -> Map.get(@currency, cc, "USD")
    end
  end

  defp date_format_for(cc) do
    cond do
      MapSet.member?(@iso_date, cc) -> "YYYY-MM-DD"
      cc == "us" -> "M/D/YYYY"
      true -> "D/M/YYYY"
    end
  end

  defp first_day_for(cc) do
    cond do
      MapSet.member?(@saturday_start, cc) -> "saturday"
      MapSet.member?(@sunday_start, cc) -> "sunday"
      true -> "monday"
    end
  end
end
