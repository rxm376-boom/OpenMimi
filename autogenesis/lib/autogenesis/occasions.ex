defmodule Autogenesis.Occasions do
  @moduledoc """
  COLD-START-PLAN §1 — the occasions a new person's rail is prefilled with.

  THE PROBLEM. Every surface in this product is empty on day one and the rail
  worst of all: "Nothing today" is the first thing a new account sees, and it
  is an accurate description of what the product is worth at that moment. For
  a product whose thesis is accumulation, the first two weeks are the whole
  risk.

  THE ANSWER IS NOT AN EMPTY-STATE SCREEN. It is the SAME RAIL, carrying a
  handful of the templates we already have, sitting on the days they would
  actually happen — Friendsgiving on the Saturday before Thanksgiving, a
  secret santa the week before Christmas, an egg hunt at Easter. The home
  never changes shape, there is no separate surface to design and no
  transition out of it, and a dated occasion on a date answers "what is this
  for" without a tour, a modal or a checklist.

  NOTHING IS SEEDED (§0.3). A row here is NOT a build, and nothing is written
  into anybody's events: it is a pointer at a template and a day. Tapping one
  runs the ordinary `clone_template_to_build` — the template, opened, with its
  date already set, no model call and no wait screen — so the first event a
  person owns is one they chose. A fabricated first event would be a lie in
  the one surface that has to be trustworthy.

  STAMPED ONCE, THEN THE PERSON'S. The set is computed on the first read that
  knows their country and persisted on the user row. It does not recompute, it
  does not retreat when real events arrive, and each row is deleted like any
  other row on the rail. That is deliberate: a set that reshuffles underneath
  somebody is not a rail they can learn, and there is no "onboarding is over"
  flag to get wrong because there is no flag at all.

  COUNTRY-KEYED, OR ABSENT. `Providers.Holidays` answers per country, and a US
  Thanksgiving shown to somebody in Berlin is not a charming miss — it is the
  exact signal that the product is not for them. The country comes from the
  person's stored locale, else the device tag their socket carried, and
  NOWHERE ELSE. `Locale.derived_facets/2` is the function that always answers
  and it falls back to "US"; it must never be in this path. No country means
  no stamp and the next session tries again.

  NO MAPPING MEANS NO ROW. The table below is curated and will be culturally
  lopsided for a long time; silence in Jakarta is much better than an egg
  hunt. A country the table cannot speak to is stamped EMPTY on purpose — the
  answer is settled once rather than re-asked of the provider every session.
  """

  require Logger

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.Accounts.User
  alias Autogenesis.{Locale, Repo, Templates}
  alias Autogenesis.Providers.Holidays

  # ====================================================================
  # THE TABLE — §1.4. holiday key -> {occasion label, template slug, offset}
  # ====================================================================
  # THE LABEL IS THE OCCASION; THE TEMPLATE IS THE SHAPE. There is no
  # `friendsgiving` template and there does not need to be — the corpus
  # already holds the shapes, and what a row supplies is a name and a day.
  #
  # THE OFFSET IS LOAD-BEARING. Friendsgiving is the weekend before
  # Thanksgiving; a secret santa is the week before Christmas, not on it. A
  # row on the holiday itself is usually a row on the one day the person is
  # already busy.
  #
  # Seasonal-but-UNDATED occasions (camping in July, an open house in spring)
  # are deliberately out: the strength here is that the thing sits on a
  # specific day, and an occasion with no date cannot ride a date spine.
  # Names in title case, like every event name on the rail they sit beside
  # ("Office Secret Santa") – walk, Sep 28 2026.
  @mapping %{
    "thanksgiving" => {"Friendsgiving", "potluck", -5},
    "christmas" => {"Secret Santa", "gift-exchange", -5},
    "easter" => {"Egg Hunt", "egg-hunt", 0}
  }

  # Sorted so the match order is deterministic rather than map-order.
  @mapping_keys @mapping |> Map.keys() |> Enum.sort()

  # ====================================================================
  # WHERE A PERSON IS, as their device's own time zone says it.
  # ====================================================================
  # See `country_for/2` for why a zone outranks a language tag. This table is
  # deliberately partial and a miss falls through to the tag, so it can only
  # improve the answer. One zone per country where a country has one; the
  # populous ones where it has several.
  @zone_countries %{
    "America/New_York" => "US",
    "America/Detroit" => "US",
    "America/Chicago" => "US",
    "America/Denver" => "US",
    "America/Phoenix" => "US",
    "America/Los_Angeles" => "US",
    "America/Anchorage" => "US",
    "Pacific/Honolulu" => "US",
    "America/Toronto" => "CA",
    "America/Vancouver" => "CA",
    "America/Edmonton" => "CA",
    "America/Winnipeg" => "CA",
    "America/Halifax" => "CA",
    "America/St_Johns" => "CA",
    "America/Mexico_City" => "MX",
    "America/Monterrey" => "MX",
    "America/Tijuana" => "MX",
    "America/Sao_Paulo" => "BR",
    "America/Bahia" => "BR",
    "America/Fortaleza" => "BR",
    "America/Manaus" => "BR",
    "America/Argentina/Buenos_Aires" => "AR",
    "America/Santiago" => "CL",
    "America/Bogota" => "CO",
    "America/Lima" => "PE",
    "America/Caracas" => "VE",
    "America/Montevideo" => "UY",
    "America/Asuncion" => "PY",
    "America/La_Paz" => "BO",
    "America/Guayaquil" => "EC",
    "America/Panama" => "PA",
    "America/Costa_Rica" => "CR",
    "America/Guatemala" => "GT",
    "America/Jamaica" => "JM",
    "America/Havana" => "CU",
    "America/Santo_Domingo" => "DO",
    "America/Puerto_Rico" => "PR",
    "Europe/London" => "GB",
    "Europe/Dublin" => "IE",
    "Europe/Lisbon" => "PT",
    "Europe/Madrid" => "ES",
    "Europe/Paris" => "FR",
    "Europe/Brussels" => "BE",
    "Europe/Amsterdam" => "NL",
    "Europe/Luxembourg" => "LU",
    "Europe/Berlin" => "DE",
    "Europe/Zurich" => "CH",
    "Europe/Vienna" => "AT",
    "Europe/Rome" => "IT",
    "Europe/Malta" => "MT",
    "Europe/Copenhagen" => "DK",
    "Europe/Oslo" => "NO",
    "Europe/Stockholm" => "SE",
    "Europe/Helsinki" => "FI",
    "Atlantic/Reykjavik" => "IS",
    "Europe/Tallinn" => "EE",
    "Europe/Riga" => "LV",
    "Europe/Vilnius" => "LT",
    "Europe/Warsaw" => "PL",
    "Europe/Prague" => "CZ",
    "Europe/Bratislava" => "SK",
    "Europe/Budapest" => "HU",
    "Europe/Ljubljana" => "SI",
    "Europe/Zagreb" => "HR",
    "Europe/Sarajevo" => "BA",
    "Europe/Belgrade" => "RS",
    "Europe/Podgorica" => "ME",
    "Europe/Skopje" => "MK",
    "Europe/Tirane" => "AL",
    "Europe/Bucharest" => "RO",
    "Europe/Sofia" => "BG",
    "Europe/Athens" => "GR",
    "Europe/Nicosia" => "CY",
    "Europe/Chisinau" => "MD",
    "Europe/Kyiv" => "UA",
    "Europe/Minsk" => "BY",
    "Europe/Moscow" => "RU",
    "Asia/Yekaterinburg" => "RU",
    "Europe/Istanbul" => "TR",
    "Asia/Jerusalem" => "IL",
    "Asia/Tokyo" => "JP",
    "Asia/Seoul" => "KR",
    "Asia/Shanghai" => "CN",
    "Asia/Hong_Kong" => "HK",
    "Asia/Taipei" => "TW",
    "Asia/Singapore" => "SG",
    "Asia/Kuala_Lumpur" => "MY",
    "Asia/Jakarta" => "ID",
    "Asia/Manila" => "PH",
    "Asia/Bangkok" => "TH",
    "Asia/Ho_Chi_Minh" => "VN",
    "Asia/Kolkata" => "IN",
    "Asia/Karachi" => "PK",
    "Asia/Dhaka" => "BD",
    "Asia/Colombo" => "LK",
    "Asia/Kathmandu" => "NP",
    "Asia/Dubai" => "AE",
    "Asia/Riyadh" => "SA",
    "Asia/Qatar" => "QA",
    "Asia/Kuwait" => "KW",
    "Asia/Amman" => "JO",
    "Asia/Beirut" => "LB",
    "Africa/Cairo" => "EG",
    "Africa/Casablanca" => "MA",
    "Africa/Tunis" => "TN",
    "Africa/Algiers" => "DZ",
    "Africa/Lagos" => "NG",
    "Africa/Accra" => "GH",
    "Africa/Nairobi" => "KE",
    "Africa/Johannesburg" => "ZA",
    "Australia/Sydney" => "AU",
    "Australia/Melbourne" => "AU",
    "Australia/Brisbane" => "AU",
    "Australia/Perth" => "AU",
    "Australia/Adelaide" => "AU",
    "Pacific/Auckland" => "NZ"
  }

  # ====================================================================
  # COMPILE-TIME GUARD — the §1.4 table against the routing set.
  # ====================================================================
  # These are the first things a new person ever opens, so a row aimed at a
  # template that routing no longer reaches is worse than no row: it taps into
  # nothing. Hiding or renaming a slug now fails the BUILD rather than
  # producing a dead row, which is the same discipline @topic_briefs uses in
  # ai.ex. `Templates` references nothing here, so the compile dependency is
  # one-way and there is no cycle.
  @unroutable_mapped @mapping
                     |> Map.values()
                     |> Enum.map(fn {_label, slug, _offset} -> slug end)
                     |> Enum.uniq()
                     |> Enum.reject(&(&1 in Templates.routable_slugs()))

  if @unroutable_mapped != [] do
    raise "Occasions: @mapping points at templates routing cannot reach: " <>
            "#{inspect(@unroutable_mapped)}. Un-hide the slug, or drop the occasion — " <>
            "a row that taps into nothing is worse than no row (COLD-START-PLAN §1.5)."
  end

  @doc "The §1.4 table, for tests and tooling."
  def mapping, do: @mapping

  # ====================================================================
  # READ
  # ====================================================================

  @doc """
  This person's occasion rows, soonest first, stamping the set on the first
  read that knows their country. Rows whose day has passed are not returned.

  `device` is what the socket knows about the caller: `%{"locale" => tag,
  "timezone" => iana}`, or the BCP-47 tag on its own. Neither is required and
  a person the platform cannot place is left unstamped, to be asked again.
  Never raises: an occasion set is a courtesy, and the rail behind it is not.
  """
  def for_user(user, device_locale, today \\ Date.utc_today())

  def for_user(%User{home_occasions: %{"rows" => rows} = stored} = user, device_locale, today)
      when is_list(rows) do
    if stale?(stored, today) do
      stamp(user, device_locale, today)
    else
      upcoming(rows, today)
    end
  end

  def for_user(%User{} = user, device_locale, today) do
    stamp(user, device_locale, today)
  end

  def for_user(_user, _device_locale, _today), do: []

  @doc """
  THE ROW'S JOB IS DONE ONCE THE PERSON HAS THE EVENT (owner, Oct 1 2026).
  A host who made "Friendsgiving" for Nov 21 saw "Friendsgiving · Start one
  from a template" on Nov 21 right under it. The set itself still never
  reshuffles – this is a read-time filter, so the row comes back if that
  event is deleted or called off – but a suggestion for something the person
  already has is noise.

  Taken: an event they own, not called off, whose title carries the
  occasion's name (every word of the label, or the holiday's own word –
  "Thanksgiving dinner" takes Friendsgiving's row), dated within a week of
  the row or not dated yet.
  """
  def drop_taken(rows, %User{id: uid}) when is_list(rows) and rows != [] and is_integer(uid) do
    dates = rows |> Enum.map(&Map.get(&1, "date")) |> Enum.filter(&is_binary/1)

    case dates do
      [] ->
        rows

      _ ->
        lo = dates |> Enum.min() |> shift_iso(-7)
        hi = dates |> Enum.max() |> shift_iso(7)

        owned =
          Repo.all(
            from(b in Autogenesis.Sandbox.Build,
              where:
                b.owner_id == ^uid and is_nil(b.cancelled_at) and
                  (is_nil(b.next_date) or (b.next_date >= ^lo and b.next_date <= ^hi)),
              select: {b.title, b.next_date}
            )
          )

        Enum.reject(rows, fn row -> Enum.any?(owned, &taken_by?(row, &1)) end)
    end
  rescue
    _ -> rows
  end

  def drop_taken(rows, _user), do: rows

  defp taken_by?(row, {title, next}) do
    words = word_set(title)
    label_words = word_set(Map.get(row, "label"))
    key = row |> Map.get("key", "") |> to_string() |> String.split("-") |> List.last()

    named? =
      (MapSet.size(label_words) > 0 and MapSet.subset?(label_words, words)) or
        (is_binary(key) and MapSet.member?(words, key))

    near? =
      case {next, Map.get(row, "date")} do
        {nil, _} -> true
        {n, d} when is_binary(n) and is_binary(d) -> abs(Date.diff(iso_date(n), iso_date(d))) <= 7
        _ -> false
      end

    named? and near?
  rescue
    _ -> false
  end

  defp word_set(text) when is_binary(text) do
    text |> String.downcase() |> String.split(~r/[^a-z]+/, trim: true) |> MapSet.new()
  end

  defp word_set(_), do: MapSet.new()

  defp iso_date(s), do: s |> String.slice(0, 10) |> Date.from_iso8601!()

  defp shift_iso(s, days), do: s |> iso_date() |> Date.add(days) |> Date.to_iso8601()

  @doc """
  Remove one row, permanently, for this person — deletion, like any other row
  on the rail. Returns what is left.
  """
  def dismiss(user, key, today \\ Date.utc_today())

  def dismiss(%User{} = user, key, today) when is_binary(key) do
    stored = stored_map(user)

    case Map.get(stored, "rows") do
      rows when is_list(rows) ->
        kept = Enum.reject(rows, &(Map.get(&1, "key") == key))
        write(user, Map.get(stored, "country"), kept, Map.get(stored, "stamped_at") || iso(today))
        upcoming(kept, today)

      _ ->
        # NOTHING STORED, NOTHING TO DISMISS — and writing the empty set here
        # would be the worst answer available. It settles a person who was
        # never stamped (their stamp's write failed and was swallowed, which
        # is the only way they can be holding rows that are not in the
        # column), settles them EMPTY, and stamps a nil country, so the
        # feature is over for them for good. Refusing costs one stale row on
        # screen until the next read, which restamps.
        []
    end
  end

  def dismiss(_user, _key, _today), do: []

  @doc """
  The country these occasions are read for, best signal first: the person's
  stored locale, then the device's TIME ZONE, then the device's language tag,
  else nil. `Locale.derived_facets/2` is deliberately not consulted — its "US"
  fallback is the exact failure §1.2 exists to prevent.

  THE ZONE BEATS THE LANGUAGE TAG, and that ordering is the whole point of
  this function. A BCP-47 tag says what somebody READS; a zone says where they
  ARE. An English speaker living in Berlin with the device set to English
  (United States) — an ordinary configuration, not an edge case — sends
  `en-US` and was stamped US, so their rail offered them Friendsgiving on the
  Saturday before American Thanksgiving. §1.2 names that exact row as the
  reason this is country-keyed at all: not a charming miss, the signal that
  the product is not for them. And because the stamp is once-only, it did not
  wash out.

  `device` is the socket's own view of the caller: either the BCP-47 tag on
  its own (what the tests pass, and what this took before the zone existed) or
  `%{"locale" => tag, "timezone" => iana}`.
  """
  def country_for(user, device)

  def country_for(%User{} = user, device) do
    Locale.region_of(user.locale) || zone_country(device_zone(device)) ||
      Locale.region_of(device_locale(device))
  end

  def country_for(_user, device) do
    zone_country(device_zone(device)) || Locale.region_of(device_locale(device))
  end

  defp device_locale(%{"locale" => l}), do: l
  defp device_locale(l) when is_binary(l), do: l
  defp device_locale(_), do: nil

  defp device_zone(%{"timezone" => tz}) when is_binary(tz), do: tz
  defp device_zone(_), do: nil

  @doc """
  The country an IANA zone name is in, or nil.

  DELIBERATELY PARTIAL, and it falls back rather than guessing. A zone this
  table does not name simply hands the question on to the language tag, which
  is where the answer came from before — so the table can only ever improve an
  answer, never invent one. It covers the zones of the countries the holidays
  provider actually answers for, which is the only place a country code is
  spent.

  Zones are one-per-country wherever a country has one; the multi-zone
  countries (US, CA, AU, BR, RU, MX) list the populous ones. A country that
  is not in `@mapping` costs nothing to include and makes the table read as
  what it is: a residence lookup, not an occasions list.
  """
  def zone_country(zone) when is_binary(zone), do: Map.get(@zone_countries, String.trim(zone))
  def zone_country(_), do: nil

  # ====================================================================
  # THE PURE HALF — no clock, no provider, no database.
  # ====================================================================

  @doc """
  The occasion rows for a country, given a `Providers.Holidays` list and the
  day to measure from. Pure, so the table and the offsets are testable
  without a network call.
  """
  def rows_from(holidays, cc, today) when is_list(holidays) and is_binary(cc) do
    holidays
    |> Enum.filter(&nationwide?/1)
    |> Enum.reduce(%{}, fn holiday, acc -> collect(acc, holiday, cc, today) end)
    |> Map.values()
    |> Enum.sort_by(&Map.get(&1, "date"))
  end

  def rows_from(_holidays, _cc, _today), do: []

  # ONE OCCASION, ONE ROW, EARLIEST WINS. A country that lists "Christmas
  # Eve", "Christmas Day" and "Second Christmas Day" offers the same key three
  # times, and the provider hands them over soonest-first — so the first one
  # through is the one the offset was written against and the `has_key?` gate
  # drops the echoes.
  defp collect(acc, holiday, cc, today) do
    with key when is_binary(key) <- occasion_key(Map.get(holiday, "name")),
         false <- Map.has_key?(acc, key),
         {:ok, on} <- occasion_date(Map.get(holiday, "date"), key),
         true <- Date.compare(on, today) != :lt do
      Map.put(acc, key, row(cc, key, on))
    else
      _ -> acc
    end
  end

  defp row(cc, key, on) do
    {label, slug, _offset} = Map.fetch!(@mapping, key)

    %{
      "key" => "#{cc}-#{iso(on)}-#{key}",
      "label" => label,
      "slug" => slug,
      "icon" => template_icon(slug),
      "date" => iso(on)
    }
  end

  # THE ROW WEARS THE TEMPLATE'S OWN FACE. A rail row needs a leading glyph and
  # the alternative was a fourth column in the §1.4 table — a second place to
  # decide what a potluck looks like, drifting away from the first the moment
  # somebody re-illustrates the gallery. This is a lookup over compile-time
  # data, so `rows_from/3` stays pure.
  defp template_icon(slug) do
    case Templates.get_by_slug(slug) do
      %{"icon" => icon} when is_binary(icon) and icon != "" -> icon
      _ -> "📅"
    end
  end

  # The holiday's own date, moved by the table's offset.
  defp occasion_date(date, key) when is_binary(date) do
    {_label, _slug, offset} = Map.fetch!(@mapping, key)

    case Date.from_iso8601(date) do
      {:ok, d} -> {:ok, Date.add(d, offset)}
      _ -> :error
    end
  end

  defp occasion_date(_date, _key), do: :error

  # WHOLE WORDS, NOT SUBSTRINGS — the lesson `Shape`'s food words already paid
  # for, where `String.contains?` found "eat" inside great, seat and repeat.
  # Here the trap is narrower and just as real: "christmas" sits inside
  # "Christmas Eve" and "Second Christmas Day", both of which are entries in
  # some countries, and matching them as words is what lets `collect/4` treat
  # them as echoes of one occasion rather than three of them.
  defp occasion_key(name) when is_binary(name) do
    tokens =
      name
      |> String.downcase()
      |> String.split(~r/[^a-z]+/, trim: true)
      |> MapSet.new()

    Enum.find(@mapping_keys, fn key -> MapSet.member?(tokens, key) end)
  end

  defp occasion_key(_name), do: nil

  # A holiday that applies only to some regions of a country is the same class
  # of miss as the wrong country, one rung down.
  defp nationwide?(holiday), do: Map.get(holiday, "nationwide") != false

  defp upcoming(rows, today) when is_list(rows) do
    cutoff = iso(today)

    rows
    |> Enum.filter(fn r -> is_binary(Map.get(r, "date")) and Map.get(r, "date") >= cutoff end)
    |> Enum.sort_by(&Map.get(&1, "date"))
  end

  defp upcoming(_rows, _today), do: []

  # ====================================================================
  # THE STAMP
  # ====================================================================

  # WHAT IS AND IS NOT WRITTEN, because the difference is the whole design:
  #
  #   no country            write NOTHING. A person whose first join carried
  #                         no locale tag must not be permanently empty
  #                         because of one session; the next one tries again.
  #   provider unreachable  write NOTHING, for the same reason.
  #   country, no mapping   write the EMPTY SET. Silence in Jakarta is the
  #                         settled answer (§1.4), not a question to re-ask
  #                         the provider on every session.
  #   country NOT COVERED   write the EMPTY SET too, and this is the third
  #                         case the first version of this collapsed into the
  #                         second. A 404 from the provider is as settled as
  #                         "no mapping": it covers about 110 countries of the
  #                         250 that are valid codes, and it will answer the
  #                         same way tomorrow. Treated as a retry it made
  #                         every app open and every pull-to-refresh issue a
  #                         live 8-second request inside the channel process,
  #                         for ever, for a person who can never get a row.
  defp stamp(user, device_locale, today) do
    with cc when is_binary(cc) <- country_for(user, device_locale),
         {:ok, holidays} when is_list(holidays) <- fetch_for(cc) do
      rows = rows_from(holidays, cc, today)
      write(user, cc, rows, iso(today))
      upcoming(rows, today)
    else
      {:settled, cc} ->
        write(user, cc, [], iso(today))
        []

      _ ->
        []
    end
  rescue
    error ->
      Logger.warning("Occasions stamp failed: #{inspect(error)}")
      []
  end

  # The provider's answer with the one error that is a DECISION lifted out of
  # the pile that are failures: `{:settled, cc}` means there is nothing there
  # and there never will be, so the caller stamps the empty set and stops
  # asking. Everything else falls through to the retry, which is right for a
  # timeout, a rate limit or an open circuit.
  defp fetch_for(cc) do
    case Holidays.fetch(%{"country" => cc}) do
      {:ok, rows} when is_list(rows) -> {:ok, rows}
      {:error, :not_covered} -> {:settled, cc}
      other -> other
    end
  end

  # A YEAR IS THE LIFE OF A STAMP, and without one the feature quietly ends.
  # The provider answers with the next 365 days, so a stamped set holds one
  # Christmas and one Thanksgiving; about thirteen months after signup the
  # rows have all gone past, `upcoming/2` returns nothing and the first clause
  # of `for_user/3` still matches — occasions over, for good, with no event
  # having happened. Re-stamping is also the only way a country the provider
  # did not cover at signup can start working, and the only way somebody who
  # has moved gets their own.
  #
  # A NEW STAMP IS A NEW YEAR'S ROWS, so a dismissal does not survive it. That
  # is deliberate: the keys are country-and-date scoped, and "not this year"
  # is a different sentence from "never again".
  defp stale?(stored, today) do
    case Date.from_iso8601(to_string(Map.get(stored, "stamped_at") || "")) do
      {:ok, %Date{} = d} -> Date.diff(today, d) >= 365
      _ -> false
    end
  end

  defp write(user, cc, rows, stamped_at) do
    user
    |> User.home_occasions_changeset(%{
      home_occasions: %{"country" => cc, "stamped_at" => stamped_at, "rows" => rows}
    })
    |> Repo.update()
    |> case do
      {:ok, _user} -> :ok
      {:error, _changeset} -> :ok
    end
  end

  defp stored_map(%User{home_occasions: m}) when is_map(m), do: m
  defp stored_map(_user), do: %{}

  defp iso(%Date{} = d), do: Date.to_iso8601(d)
end
