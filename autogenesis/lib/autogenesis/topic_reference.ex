defmodule Autogenesis.TopicReference do
  @moduledoc "Versioned live-data topic contracts shared by reference tools, validators and existing documents."

  @topic_schemas %{
    "air_quality" => """
    AIR QUALITY + POLLEN STATE SHAPE — fetch_data populates the target with:
    {
      "city": "Miami",
      "aqi": "42",                  // primary AQI as a display string
      "aqi_raw": 42,                // numeric — thresholds / charts / conditionals
      "category": "Good",           // Good / Moderate / Unhealthy for sensitive groups /
                                    // Unhealthy / Very unhealthy / Hazardous (US scale);
                                    // Good / Fair / Moderate / Poor / Very poor / Extremely poor (EU)
      "standard": "us",             // "us" (0-500) or "european" (0-100) — auto per country
      "us_aqi": 42, "european_aqi": 30,   // both scales always present
      "dominant": "PM2.5",          // worst pollutant (PM2.5 | PM10 | Ozone | NO2); may be null
      "pm2_5": "9 µg/m³", "pm2_5_raw": 9.1,
      "pm10": "14 µg/m³", "pm10_raw": 14.2,
      "ozone_raw": 61, "no2_raw": 8, "so2_raw": 2, "co_raw": 140,   // µg/m³
      "uv_index": "3.2", "uv_index_raw": 3.2,
      "uv_level": "Moderate",       // Low / Moderate / High / Very high / Extreme
      "pollen_available": true,     // ⚠ pollen is EUROPE-ONLY (Open-Meteo CAMS); false elsewhere
      "grass_pollen_raw": 12, "tree_pollen_raw": 3,
      "ragweed_pollen_raw": 0, "weed_pollen_raw": 0,   // grains/m³, null when unavailable
      "pollen_level": "Moderate",   // overall None/Low/Moderate/High/Very high; null when unavailable
      "as_of": "2026-06-11T14:00:00Z"   // ISO — use with | relative_time
    }

    THE topic for allergy / runner / parent apps: "is the air OK to go out",
    "pollen today", "AQI near me". Bind aqi + category to a big Stat with a colored
    Badge (conditional-style on "category" or aqi_raw), pollutants to a small grid,
    UV to its own stat.

    LOCATION in params (SAME rules as weather):
      • CURRENT/LOCAL ("air quality here", "pollen near me", "my local air"): DO NOT
        invent coordinates. Emit params WITHOUT lat/lon and WITHOUT a name
        (e.g. "params": {}). The runtime injects the user's real device coords.
      • A SPECIFIC named city the user asked for: include real coordinates and the
        name, e.g. "params": {"lat": 25.76, "lon": -80.19, "name": "Miami"}.

    STANDARD is automatic — the runtime picks the US or European AQI scale by the
    viewer's country. Do NOT set a "standard" param; "aqi"/"category" already
    reflect the right scale (us_aqi/european_aqi are there if you need a specific one).

    POLLEN IS EUROPE-ONLY. Outside Europe every pollen field is null and
    "pollen_available" is false. GATE the pollen section on it —
    {"...","visible_when":"$state.<target>.pollen_available"} — so it shows only
    where there's real data; NEVER render fake zeros. AQI, UV, and pollutants work
    worldwide.

    ALERTS: subscribe_notification with a trigger on aqi_raw (e.g. notify when
    aqi_raw >= 100) or a *_pollen_raw threshold — ideal for "tell me when the air is
    bad" / "warn me on high pollen days".

    FORBIDDEN: inventing pollen values where pollen_available is false; binding
    .value, .footer, .index (use .aqi_raw), .pollen (use the flat *_pollen_raw
    fields), or any field not listed above.
    """,
    "weather" => """
    WEATHER STATE SHAPE — fetch_data populates the target with:
    {
      "city": "Miami",                  // from "name" in params
      "temperature": "78°F",
      "feels_like": "82°F",
      "humidity": "65%",
      "wind_speed": "20.8 mph",
      "wind_direction": "SW",           // N, NE, E, SE, S, SW, W, NW
      "condition": "Partly cloudy",
      "icon": "⛅",
      "is_day": true,
      "timezone": "America/New_York", // IANA zone, authoritative for local time
      "timezone_abbreviation": "EDT",
      "utc_offset_seconds": -14400,
      "temperature_raw": 78.3,          // numeric versions for charts/conditionals
      "humidity_raw": 65,
      "wind_speed_raw": 20.8,
      "forecast": [                     // 7-day daily forecast, index 0 = today
        {"date": "2026-06-11", "day_name": "Today", "condition": "Partly cloudy",
         "icon": "⛅", "high": "82°", "low": "68°", "high_raw": 82.4, "low_raw": 67.9,
         "precip_chance": "20%", "precip_chance_raw": 20}
      ]
    }
    Use a List over $state.<target>.forecast for forecast strips/rows, or a
    Chart with data_source mapping high_raw. day_name is "Today"/"Tomorrow"/
    weekday abbreviations.

    ON AN EVENT WITH A DATE, THE READ FOLLOWS THE EVENT'S DAY BY ITSELF. When
    lat/lon bind $context.event.lat/lon, the platform points the fetch at the
    event's date: the headline fields become THAT day's forecast (temperature
    is the day's high), "for_label" says which day ("Saturday's forecast",
    "How it was" once it has passed, a date while it is too far out), and the
    event's day carries "is_event_day": true in the strip – EVERY day of an
    event that runs several days (a trip, a festival weekend), so the strip
    marks the whole run and you never pick the days out yourself. NEVER pass a date,
    never filter the forecast for the event's day, never write "today" beside
    it – WeatherCard labels itself.

    LOCATION in params:
      • CURRENT/LOCAL location ("weather here", "my local weather", "the weather
        today"): DO NOT invent coordinates. Emit params WITHOUT lat/lon and
        WITHOUT a name (e.g. "params": {}). The runtime injects the user's real
        device coordinates. NEVER write "my location" or guessed numbers.
      • A SPECIFIC named city the user asked for: include real coordinates and the
        name, e.g. "params": {"lat": 25.76, "lon": -80.19, "name": "Miami"}.
      When lat/lon are omitted, the runtime fills them and the returned "city"
      reflects the device location. Viewer-relative weather MUST target
      "$local.<key>", never shared state; if a partner needs to see it, publish
      the normalized weather/timezone under that caller's member profile.

    UNITS are automatic — the runtime localizes to the viewer's country (°C/km/h
    almost everywhere, °F/mph in the US). Don't set a units param or hardcode a
    scale; temperature/feels_like/wind already carry the right unit string.

    FORBIDDEN: do not bind to .temp, .wind, .feelsLike, .desc, .value, .footer — these keys do not exist.
    """,
    "markets" => """
    MARKETS STATE SHAPE — stocks, crypto and forex, one shape. fetch_data populates target with:
    {
      "symbol": "AAPL",                 // or crypto like "BTC", or a forex pair like "EUR/USD"
      "name": "Apple Inc.",
      "price": "$193.42",
      "price_raw": 193.42,
      "change": "+$2.31",
      "change_pct": "+1.21%",
      "change_raw": 2.31,
      "change_pct_raw": 1.21,
      "direction": "up",                // "up", "down", or "flat" — useful for conditional styling
      "currency": "USD",
      "market_state": "open"            // "open", "closed", "pre", "post"
    }

    CRITICAL: Each markets fetch_data MUST include "symbol" in params:
      "params": {"symbol": "AAPL"}    or    "params": {"symbol": "EUR/USD"}
    Forex pairs (BASE/QUOTE, 3-letter codes): "price" is the exchange rate
    (4 decimals, no $ sign) and rates update once per business day — don't
    promise intraday forex movement in the UI copy.

    WATCHLIST MODE — params {"symbols": ["AAPL","MSFT","BTC"]} (max 8) makes the
    target a LIST of the quote shape above. Bind a List/Table to the target and
    read $item.symbol / $item.price / $item.change_pct / $item.direction.
    Perfect for portfolio/watchlist apps — one fetch, one live-updating list.

    FORBIDDEN: .value, .footer, .title, .pct (use .change_pct).
    """,
    "news" => """
    NEWS STATE SHAPE — fetch_data populates target with:
    {
      "headline": "Markets close at record high",
      "summary": "Stocks rallied Tuesday after...",
      "source": "Reuters",
      "url": "https://...",
      "published_at": "2 hours ago",
      "category": "business",
      "image_url": "https://..."        // may be empty string
    }
    ATTRIBUTION & SOURCE LINK (REQUIRED): every article MUST be tappable through to
    its source — a headline with no way to reach the story is broken. Always show
    "source", and wire an "open_url" action to the item's "url": define one action
    {"type":"open_url"} and fire it from the article row (action_id + action_payload:
    "$item.url"), so the WHOLE MediaRow opens the source — or add a "Read at {source}"
    Button/Link that does. open_url opens the link in an in-app browser. (A news/
    article feed missing this is auto-repaired to add it, so build it right.)
    image_url MAY be empty — Image renders a designed gradient placeholder
    for empty/broken src, so you can bind it directly:
    {"type":"Image","src":"$item.image_url","seed":"$item.headline"} — no gating
    needed. (Set "seed" so each placeholder is distinct.)

    For multi-article feeds, use a list source instead — fetch_data target becomes an array:
    [{ "headline": ..., "summary": ..., ...}, ...]

    CRITICAL: fetch_data params must include "query", "category", or "location":
      "params": {"query": "AI regulation"}
      "params": {"category": "sports", "limit": 10}
      "params": {"location": "Miami"}              // headlines about/around a place

    LOCAL NEWS — when the user wants news for THEIR OWN area ("local news",
    "news near me"), emit "params": {"location": "", "category": "nation"}.
    The empty location is a marker: the runtime injects the device's real
    city; the category is the fallback if no location is available. Only
    write a literal place name when the user asked for a SPECIFIC named city.

    EDITION is automatic — the runtime serves the viewer's country/language
    edition of the feed (a reader in France gets the French edition). Don't set
    hl/gl/ceid or assume US/English.

    FORBIDDEN: .title (use .headline), .description (use .summary), .value, .footer.
    """,
    "feed" => """
    FEED — new posts from anywhere that publishes RSS/Atom: YouTube channels,
    subreddits, blogs/Substack/Medium, podcasts, GitHub releases.

    fetch_data params: {"url": <source>} — a site/blog URL, a YouTube channel
    URL ("https://www.youtube.com/@mkbhd"), a subreddit ("r/smallbusiness"),
    a GitHub repo URL, or a direct feed URL. The runtime resolves it to the
    real feed and keeps it fresh on a poll.

    Target becomes a LIST of {title, summary, author, source, url,
    published_at, image_url, id} — bind a List/MediaRow (read $item.title /
    $item.summary / $item.url); alert with subscribe_notification +
    {"op":"changed"}. PREFER feed over web_extract when the site publishes a
    feed (cheaper, faster, no LLM in the loop); web_extract is for pages
    WITHOUT feeds.
    """,
    "events" => """
    EVENTS — dated UPCOMING happenings as a clean, live list. THE topic for
    "tracker" apps built around scheduled events: bind a Countdown/Agenda/
    Calendar/List directly, no page-scraping guesswork.

    fetch_data params: {"kind": "rocket_launches"}  (optional "query" to
    filter, e.g. {"kind":"rocket_launches","query":"spacex"}).

    Supported kinds: rocket_launches.  (More are added server-side; if the
    user wants dated data of a kind NOT listed here, use web_extract against
    a source page instead — do NOT invent a kind.)

    Target becomes a LIST, soonest-first, of:
      {id, title, starts_at (ISO-8601 UTC), ends_at, location, status
       (confirmed|tentative|scheduled|delayed|live|completed), url,
       image_url, detail, tags}
    Bind a Countdown to $item.starts_at and an Agenda/List to the list.
    starts_at is a real timestamp, so `| relative_time`
    and Countdown work out of the box.

    LEAD-TIME ALERTS — "notify me 1 hour before a launch": use
    subscribe_notification with params {"kind":"rocket_launches",
    "lead_minutes": 60}. The alert fires once as each event crosses into the
    window (this is what "changed" CANNOT do — the schedule isn't changing,
    the clock is moving toward it).

    TAP A ROW → DETAIL: an action's params/values resolve at DISPATCH, where
    $item (the row token) is out of scope — so NEVER put $item in an action.
    Two correct shapes: (a) simplest — the row's action fires
    set_local_fields {"selected":"$action_payload"} with the row template
    passing action_payload:"$item" (the whole row), then the detail screen
    reads $local.selected.<field>; or (b) navigate with
    params:{"id":"$action_payload"} where the row passes action_payload:
    "$item.id", and the detail resolves the row with a derived array_find on
    $local.__screen_params__.id. A navigate whose params read "$item.id"
    resolves to null and the detail screen renders blank.
    """,
    "holidays" => """
    HOLIDAYS — every public holiday in the NEXT 365 DAYS for one country, as a
    clean soonest-first LIST (crosses the year boundary, so it never runs dry
    in December). fetch_data params: {"country": "US"} — a 2-letter ISO code,
    REQUIRED (pick the country the app is about; for a family app that's the
    user's own country from their prompt/context).

    Target becomes a LIST of:
      {id, date (ISO "2026-12-25"), name ("Christmas Day"),
       local_name (in the country's language), weekday ("Friday"),
       days_until (number — 0 means today), is_today (bool),
       country ("US"), nationwide (bool — false for regional-only days)}

    Bind a List/Agenda over the target for "coming up" strips; a Countdown to
    $item.date; the NEXT holiday is a derived array_first of the target
    (already soonest-first) — bind its .name / .days_until to a hero Stat.
    days_until is server-computed and fresh, so "in $item.days_until days"
    needs no date math. Filter regional noise with where nationwide == true.

    THE topic for family planners, countdown walls, PTO/leave planning,
    "is Monday a holiday", and schedule apps that should flag closures.
    FORBIDDEN: inventing holiday dates instead of fetching; binding .title or
    .holiday (the field is .name); guessing a country code that isn't 2 letters.
    """,
    "dictionary" => """
    DICTIONARY — one English word → definitions, as ONE map (a lookup, not a
    live feed). fetch_data params: {"word": "$local.word_draft"} — bindings
    resolve at dispatch, so wiring a SearchInput + Button straight into the
    fetch is the canonical shape.

    Target becomes:
      {word, found (bool), phonetic ("/ˌser.ənˈdɪp.ɪ.ti/"),
       part_of_speech ("noun"), definition (the first one), example,
       definitions: [{part_of_speech, definition, example}] (up to 6),
       synonyms: [...], antonyms: [...]}

    A miss is NOT an error: found is false and every field is empty — GATE the
    result card on "$state.<target>.found" and design the not-found state.
    The flat part_of_speech/definition/example mirror the FIRST entry for a
    one-card answer; bind a List over .definitions for the full breakdown and
    ChipGroup-style rows over .synonyms.

    THE topic for study tools, vocabulary builders, word-of-the-day apps, and
    word-game companions ("is that a real word?" — gate on .found).
    FORBIDDEN: .meaning/.definitions_text (not fields); treating a miss as an
    error state; non-English lookups (English only).
    """,
    "books" => """
    BOOKS — title/author/ISBN → real book metadata (Open Library), as ONE map.
    A lookup, not a live feed. fetch_data params: {"query": "$local.title_draft"}
    (free text) OR {"isbn": "9780525559474"} (exact), optional "limit" (≤10,
    default 5).

    Target becomes:
      {query, found (bool), count,
       results: [{title, author ("Matt Haig"), year (2020), pages,
                  isbn, cover_url (real covers.openlibrary.org URL or ""),
                  subjects: [...≤5], url (openlibrary.org page)}],
       first: {…the same row shape…}}

    `first` is the workhorse: "user types a title → the app fills the card"
    is one bind ($state.<target>.first.title, .first.cover_url on an Image,
    .first.pages). Bind a List over .results for a picker when the query is
    ambiguous. cover_url is real or "" — gate the Image on it, NEVER invent
    cover URLs.

    THE topic for book clubs (pair with a suggestion form: fetch → confirm →
    collection_insert the chosen row), reading trackers, home-library
    catalogs, and wishlists.
    FORBIDDEN: .cover/.image (the field is .cover_url); .authors (it's
    .author, already joined); binding results rows without a List iterator.
    """,
    "web_extract" => """
    WEB EXTRACT — STRUCTURED live rows from ANY web page. You declare the row
    schema; the runtime scrapes the page, extracts matching records with an
    LLM, and keeps them fresh on a poll (re-extracting only when the page
    changes). THE topic for tracking anything on the web that has no
    dedicated topic: event listings, leaderboards, prices on a specific
    site, release calendars, festival lineups.

    BEFORE reaching for web_extract, check for a dedicated topic — they are
    always more robust: rocket launches / dated events → EVENTS; scores →
    sports; headlines → news/feed; prices → markets. web_extract is the
    fallback for the genuinely uncovered.

    fetch_data params:
      {
        "url": "https://example.com/schedule",
        "urls": ["https://primary.example", "https://backup.example"],
        "fields": [
          {"name": "item",   "type": "string", "description": "row name"},
          {"name": "date",   "type": "date",   "description": "date, ISO"},
          {"name": "status", "type": "string", "description": "status"}
        ],
        "item_description": "one row per listed item"
      }
    Provide "urls" (a list, primary first) for REDUNDANCY — if the first page
    goes dark or renders empty, the runtime falls through to the next and the
    app keeps working. Field types: string | number | boolean | date. Max 12
    fields. The target becomes a LIST of rows with your field names (plus a
    stable "id") — bind a List/Table and read $item.<field>; filter with
    derived array_filter; alert with subscribe_notification + {"op":"changed"}.
    Keep it to a HANDFUL of web_extract sources per app (hard cap 6) — each is
    a recurring scrape + AI extraction.

    First load can take ~20-40s — the rows stream in live; show an EmptyState
    ("Loading the latest…") under the List.

    TWO HARD RULES:
    • NEVER wire web_extract to a URL your own research just returned empty
      or shell content from (navigation + "Show more" links + zero data rows
      = a JavaScript-rendered page; the scraper will see the same empty
      shell on every poll and the app stays empty FOREVER). Only wire a
      source whose actual data rows appeared in a tool result. Wikipedia
      pages extract reliably.
    • COMPLETED seasons/events/elections are STATIC HISTORY — research the
      final data and BAKE it into state; polling the past is waste that
      renders as an empty app. Wire web_extract/live topics only for
      ongoing or future data.

    FORBIDDEN: inventing fields the UI doesn't use; binding fields you didn't
    declare; using web_extract for topics that have a dedicated provider
    (weather, air_quality, markets, news/feed, sports, tv, events, images,
    geocode, places).
    """,
    "places" => """
    PLACES — "things to do / what's nearby": real points of interest around a
    location. THE topic for "recommend things to do", "restaurants near me",
    "attractions in <city>", a date-ideas or trip "what's around" feature — use
    this, NOT a web crawl or invented suggestions. Two param shapes:
      {"query":"Lisbon","category":"food"}   // geocodes the place, then POIs
      {"scope":"local","category":"things to do"}  // NO coords — runtime injects
                                                   // the user's location
    category (optional, friendly word): things to do | food | cafe | bars |
    nightlife | attractions | sights | entertainment | museums | parks |
    outdoors | shopping | hotels. Omit for a general mix.
    Target becomes a LIST of {name, category, address, lat, lon, distance} — bind
    a List (read $item.name / $item.category / $item.address) or a Map (each item
    carries lat/lon). Don't bake a hardcoded list of suggestions from memory.
    """,
    "images" => """
    IMAGES — pictures for your app. PICK THE SOURCE with the "kind" param by WHAT
    you are picturing:
      • "music" → REAL album / track / artist cover art (Apple/iTunes)
      • "movie" → REAL movie posters      • "tv" → REAL show posters
      • "book"  → REAL book covers (Open Library)
      • "logo"  → REAL logos: sports TEAM badges (+ brand logos when configured)
      • "photo" (DEFAULT) → generic / illustrative stock (Pexels): recipe cards,
        gift/date ideas, place/category headers, mood imagery — anything where ANY
        representative photo will do.
    NEVER use "photo"/Pexels for a SPECIFIC named album, movie, show, book, team,
    or brand — Pexels has no logos or covers, so you get a wrong stock photo (a mail
    truck for a team logo). Do not use Picsum or invented image URLs for real named
    content; Picsum is only acceptable for decorative, non-specific imagery.

    BAKE REAL ART INTO LISTS (do this): when a list / record set holds real named
    items (favorite albums, top movies, a bookshelf, teams), call the resolve_images
    TOOL once with ALL the {query, kind} items, then bake each returned url into that
    record's image field. Baked art = ZERO runtime latency (nothing is fetched when
    the app opens). A returned "" = none found → store "" and let the placeholder
    show (the owner can upload their own). NEVER invent image URLs.

    ONE STATIC IMAGE (not a list row): SKIP the tool — just write
    {"type":"Image","query":"The Matrix","kind":"movie"} (kind music|tv|book|logo, or
    omit kind for a generic photo) and the real picture is fetched + baked for you at
    build. The resolve_images TOOL is only for LIST rows, where each picture is data.

    DO NOT stock-photo a USER'S OWN specific real-world thing — a marketplace
    listing, a used item for sale, their pet, their car, a photo of their event. A
    pristine stock "couch" misrepresents the actual couch someone is selling, and
    the user never chose it. For those, let the user UPLOAD a real photo: put a
    {"type":"FileInput","bind":"$local.photo"} in the add/edit form, store it on the
    record, and bind the Image to it. A missing photo falls back to the designed
    gradient placeholder — that's honest; a fake stock photo is not. Stock
    illustration is for generic content; a real listing needs the real photo.

    fetch_data params:
      "params": {"query": "leather watch"}                 // required, non-empty
      "params": {"query": "night sky", "orientation": "landscape"}  // optional: landscape|portrait|square

    STATE SHAPE — fetch_data populates the target with a single object:
      {"url": "...", "thumbnail": "...", "photographer": "...",
       "source_url": "...", "query": "..."}
    "url" is "" when nothing matched — that's fine, the Image placeholder covers it.

    ONE-SHOT (the photo doesn't change), so this does NOT subscribe or poll —
    just fetch it once and store the url on your record. Two patterns:

    1) On create — resolve THEN insert (a sequence):
       [{"type":"fetch_data","topic":"images","target":"$local.found_image",
         "params":{"query":"$local.draft_title"}},
        {"type":"collection_insert","collection":"ideas",
         "value_source":{"title":"$local.draft_title",
           "image_url":"$local.found_image.url","created_at":"$now"}}]

    2) For an existing record missing an image — fetch into a temp, then write it
       with collection_set_field keyed by the row id:
       [{"type":"fetch_data","topic":"images","target":"$local.found_image",
         "params":{"query":"$action_payload.title"}},
        {"type":"collection_set_field","collection":"ideas",
         "match_value":"$action_payload.id","field":"image_url",
         "value":"$local.found_image.url"}]

    Then bind {"type":"Image","src":"$item.image_url","seed":"$item.title"}.
    Showing the photographer credit is a nice touch but not required.
    """,
    "tv" => """
    TV STATE SHAPE — fetch_data populates target with a LIST of tonight's
    episodes (sorted by air time):
    [{
      "show": "7 Days",                 // series name
      "episode": "Thursday June 12",    // episode title (may be "")
      "code": "S17E11",
      "season": 17, "number": 11,
      "airtime": "7:30 PM",             // display string
      "airstamp": "2026-06-12T07:30:00+00:00",  // ISO — use with | relative_time
      "runtime": 60,                    // minutes
      "network": "NBC",                 // broadcast network OR streaming service
      "genres": "Comedy, Game Show",    // joined string — filter with op "contains"
      "show_type": "Scripted",          // Scripted | Reality | News | Game Show | …
      "language": "English",
      "rating": "8.2", "rating_raw": 8.2,   // 0 when unrated
      "image": "https://...jpg",        // may be ""
      "summary": "…plain text…",
      "url": "https://www.tvmaze.com/episodes/…"
    }, ...]

    TWO MODES — params select the schedule:
      "params": {"country": "local"}    // the USER'S country broadcast schedule —
                                        // runtime fills their 2-letter code. PREFER
                                        // this for a "what's on tonight" app so it
                                        // works worldwide; only use a literal code
                                        // ("US","GB","JP") when the user names a country.
      "params": {"mode": "web"}         // today's STREAMING/web premieres
    Use BOTH (two fetch_data actions, two targets) for a complete "what's on
    tonight" app. The date is automatic (always today — rolls over at midnight
    and live-updates open apps).

    Filtering: derived array_filter with op "contains" on "genres" or "show",
    gte on "rating_raw" for quality bars. FORBIDDEN: .title (use .show),
    .time (use .airtime), .channel (use .network).
    """,
    "sports" => """
    SPORTS STATE SHAPE — fetch_data populates target with:
    {
      "league": "NBA",
      "home_team": "Lakers",
      "home_score": 110,
      "home_logo": "https://...",       // may be empty
      "away_team": "Celtics",
      "away_score": 105,
      "away_logo": "https://...",
      "status": "Final",                // "Final", "Q3 4:22", "Halftime", "Scheduled"
      "is_live": false,
      "winner": "home",                 // "home", "away", or null if not finished
      "game_time": "2026-05-26T01:00:00Z"
    }

    CRITICAL: fetch_data params must specify the matchup:
      "params": {"league": "nba", "home": "LAL", "away": "BOS"}

    SCOREBOARD MODE — params {"league": "nba"} (NO home/away) makes the target a
    LIST of the game shape above: today's slate, or the next scheduled games
    when nothing is on today.

    ON AN EVENT WITH A DATE, a matchup or a slate reads THE EVENT'S DAY, not
    today – by itself. A watch party for Saturday shows Saturday's fixture
    (Scheduled with its game_time), then the live score, then the Final, and
    the slate is that day's games or none. NEVER pass a date and never label
    the section "Today's games" on an event page. Bind a List to the target and read $item.home_team
    / $item.away_team / $item.home_score / $item.status / $item.is_live.
    These leagues resolve instantly: nba | nfl | mlb | nhl | mls | epl | laliga |
    seriea | bundesliga | ligue1 | ucl | worldcup. For ANY OTHER major league or
    tournament, just put its common name in "league" — "Copa America", "World Cup
    2026", "Euro 2028", "NWSL" — the runtime resolves it to real data (a trailing
    year is fine). ALWAYS use the sports topic for scores/fixtures — never a web
    crawl; it's accurate and auto-refreshes (20s while a game is live). Only omit a
    live-scores section if the competition is genuinely obscure. Use scoreboard
    mode for "around the league" apps; matchup mode for a single-game tracker.
    LOCAL MODE — params {"scope":"local"} (NO league, NO coords — the runtime
    injects the user's location) returns a LIST localized to wherever the user is:
    their country's league, and within a continent-spanning league (the US ones)
    their NEAREST team's recent + upcoming games. This is the right pick for a
    "local sports" / "my teams near me" feature so it works for a user in Madrid
    (LaLiga) or Fargo (Minnesota) alike — never hardcode a league for that. Same
    game fields, plus $item.local_team (the resolved team's name) for a heading.
    TOURNAMENTS (World Cup, etc.): use the tournament name in SCOREBOARD mode for
    live fixtures/results. NEVER bake a fixture list, group draw, or standings
    from memory: a tournament's draw/schedule is set shortly before kickoff, after
    your training cutoff, so you WILL get it wrong.
    STANDINGS MODE — params {"league": <league>, "mode": "standings"} returns the
    league TABLE as a LIST of ranked rows (NOT games). "league" accepts the SAME
    values as scores: a curated code (nba/epl/laliga/…) OR any real league name —
    the provider resolves the long tail (Eredivisie, Primeira Liga, Brasileirão, a
    domestic cup) through TheSportsDB's full catalog, so you are NOT limited to the
    curated codes. The SEASON is automatic — the runtime derives the current season and
    falls back to the last completed one between seasons, so NEVER put a season/
    year in params. Each row:
      {"rank": 1, "team": "Liverpool", "badge": "https://…",
       "played": 38, "win": 25, "draw": 9, "loss": 4,
       "goals_for": 86, "goals_against": 41, "goal_diff": 45, "points": 84,
       "form": "WWDLW",            // recent results, most-recent last; may be ""
       "zone": "Champions League", // qualification/relegation label; may be ""
       "season": "2024-2025", "league": "EPL"}
    Bind a Table (columns rank/team/points/played/goal_diff) or a List reading
    $item.rank / $item.team / $item.points / $item.form. Sort is already by rank.
    Non-league sports (single win/loss records) have no table — win/draw/loss
    suit soccer; for basketball/US leagues read win/loss and ignore draw. A league
    with no published table yet returns [] — put an EmptyState under the Table.
    This is THE way to add a standings section for ANY league the sports topic can
    resolve — which is nearly all of them (curated code OR real league name, via the
    dynamic catalog). Never web_extract a season-specific Wikipedia URL for a league:
    a template can't generalize a URL, but standings mode generalizes across leagues
    AND seasons. Reserve web_extract for the genuinely unresolvable (see below).

    For data the sports topic doesn't return (e.g. full group-stage STANDINGS
    tables for a TOURNAMENT, which standings mode does not cover — it serves
    LEAGUE tables), in priority order: (1) if a sports param returns it, use that;
    (2) else structured-extract it (fetch_web_search with `extract`) from a
    SCRAPEABLE source like Wikipedia or ESPN — NOT the official tournament site,
    which is JavaScript-rendered and returns nothing; (3) only omit the section
    if both fail. Don't invent it.

    FORBIDDEN: .title, .value, .footer, .score (use .home_score / .away_score separately).
    """,
    "owner_events" => """
    OWNER EVENTS STATE SHAPE — the host's OTHER upcoming events ("what else
    I'm running"). fetch_data populates the target with a LIST, soonest first:
    [{
      "id": "42",
      "title": "Spring Supper Club",
      "icon": "🍽️",                    // emoji or hero-icon name; may be ""
      "url": "https://mimi.example/sam/spring-supper-club",   // the event's address
      "date": "2026-04-18",                    // ISO — format with | date:medium
      "label": "Weekly · Thu"                  // cadence line; null unless recurring
    }, ...]

    PARAMS ARE EMPTY: "params": {} — the host's identity is injected
    server-side from the calling event and cannot be forged. Rows are only
    events the host shows people (anyone with the link, shown to friends) and
    never include this one, so this can never widen access: it lists what
    anyone with the address could already open. It carries NO records of any
    kind — a title, a date and a link. There is no way for one event to read
    another event's data, and asking for one is not a gap you can work around.
    Only events with a real DATE come back; an undated one has nothing to
    advertise yet, and a cancelled or finished one drops out.

    WHEN TO BUILD IT: when the host is running a SERIES OF SEPARATE OCCASIONS
    and would want guests at this one to know about the next — a supper club,
    a promoter's nights, a market's monthly dates, a coach's fixtures — or
    whenever they ask for it outright. Most events should NOT have this block:
    a birthday party is not an advert for another party.

    HOW: fetch in on_mount; bind a List, read $item.title / $item.icon and
    "$item.date | date:medium", and make each row tappable with one
    {"type":"open_url"} action fired with action_payload "$item.url" (same
    pattern as news rows). It belongs LAST, after the event's own content —
    never above the RSVP, the plan or the details. GATE THE WHOLE SECTION on
    the list itself — "visible_when":"$state.other_events" — because an empty
    list reads false, so a host with nothing else on never shows the block at
    all. That gate is the whole empty-state answer here: do not add a standalone
    EmptyState saying "no other events", because an advert with nothing to
    advertise is worse than no section.
    FORBIDDEN: .name (use .title), .link (use .url), params with any keys.
    """
  }

  # Defined here (not next to the catalog) because intake helpers earlier in
  # the file reference it — module attributes must precede their use.
  @available_topics ~w(weather air_quality markets news feed sports tv events holidays dictionary books images geocode places web_extract web_scrape user_activity owner_events)

  @doc "The closed live-data topic list (shared with Autogenesis.Intake)."
  def available_topics, do: @available_topics

  # ====================================================================
  # TOPIC BRIEFS — WHY and WHEN, one line per topic, for EVERY topic.
  # ====================================================================
  # @topic_schemas above answers "what SHAPE comes back" for eleven topics.
  # Nothing answered "why would I reach for this, and when should I not" for
  # ANY of them, and four topics (geocode, web_scrape, user_activity, and the
  # since-deleted app_data)
  # had no schema block either — they were emitted to the build model as a bare
  # comma-separated list of names under a note claiming their "contracts are
  # documented in the catalog above".
  #
  # That note was true for three of them and FALSE for web_scrape, which
  # appeared in the entire build prompt exactly twice: once inside a
  # subscribe_notification topic enum, and once in a parenthetical ("best for
  # web_scrape"). No description, no params, no shape, no fetch_data guidance.
  # A pointer to documentation that does not exist is worse than an omission,
  # because it stops the reader looking.
  #
  # Every topic now carries a brief, and the brief is emitted whether or not
  # the topic also has a schema block. Keep this list exhaustive over
  # @available_topics — topics_block/1 raises no error for a missing entry, it
  # just silently ships a topic nobody explained.
  @topic_briefs %{
    "weather" =>
      "Current conditions + 7-day forecast for one location. Use for anything " <>
        "weather-dependent (a run club, a picnic, a job site). Params {lat, lon, name}; " <>
        "OMIT them entirely to follow the viewer's device location.",
    "air_quality" =>
      "AQI, pollutants, UV and (in Europe) pollen for one location. Use alongside " <>
        "weather for outdoor-health apps — asthma, allergies, training. Same " <>
        "{lat, lon} params, same omit-to-follow-device rule.",
    "markets" =>
      "Stock/forex/crypto quotes for a symbol or a watchlist. Use for portfolio " <>
        "and price-watch apps — AND for currency conversion: a forex pair symbol " <>
        "(\"EUR/USD\", \"GBP/JPY\") returns the live ECB rate, so a converter is " <>
        "one fetch + one compute (amount * price_raw). NOT for arbitrary numbers — " <>
        "it is a quote feed, not a general finance API.",
    "news" =>
      "Headlines for a query or category. Use when the app is ABOUT the news. " <>
        "For one specific site's articles prefer feed.",
    "feed" =>
      "Article/RSS-style entries from a specific site. Use when the source is " <>
        "known and fixed (a team's blog, a shop's updates). For open-ended " <>
        "searching use news.",
    "sports" =>
      "League standings, scoreboards and matchups for the major leagues. Use for " <>
        "fan and pick'em apps. A league that fails to resolve is rejected at " <>
        "validation, so name a real one.",
    "tv" => "TV show schedule/info. Use for watchlists and what's-on apps.",
    "events" =>
      "Dated UPCOMING happenings as a live, soonest-first list with real " <>
        "timestamps — THE topic for launch/event trackers (Countdown/Agenda " <>
        "bind directly, and subscribe_notification with lead_minutes gives " <>
        "\"notify me before it starts\"). Params {kind}; supported kinds are " <>
        "curated (rocket_launches) — for uncovered dated data use web_extract.",
    "holidays" =>
      "Every public holiday in the next 365 days for one country, soonest-first " <>
        "with server-computed days_until. Use for family planners, countdown " <>
        "walls, PTO planning, and anything that should flag closures. Params " <>
        "{country: \"US\"} — 2-letter ISO code, required.",
    "dictionary" =>
      "One English word → phonetic, definitions, synonyms/antonyms. Use for " <>
        "study tools, vocab builders, and word-game companions. A miss is " <>
        "{found: false}, not an error — gate the card on it. Params {word}.",
    "books" =>
      "Title/author/ISBN → real book metadata with cover URLs (Open Library). " <>
        "Use for book clubs, reading trackers, and library catalogs — fetch, " <>
        "let the user confirm, then insert the chosen row. Params {query} or " <>
        "{isbn}.",
    "images" =>
      "Real stock-photo search, resolved ONCE at build time — not live. Use to " <>
        "give seeded records real photos. Never for user-uploaded images.",
    "geocode" =>
      "Place name or address → {lat, lon, formatted}. One-shot and cached. Use it " <>
        "INSIDE an add action, before the insert, so a user-entered address lands " <>
        "on the Map with real coordinates. Without it a Map silently drops every " <>
        "marker, because markers need numeric lat + lng/lon.",
    "places" =>
      "Nearby point-of-interest search. Use for 'things to do / what's around me'. " <>
        "For ONE known address use geocode instead.",
    "web_extract" =>
      "Live STRUCTURED extraction from one page: you name the fields, you get back " <>
        "ROWS. Use when a page holds a table or list the app should render (a menu, " <>
        "a roster, a schedule). Requires a non-empty \"fields\" list.",
    "web_scrape" =>
      "The WHOLE page as markdown plus a content_hash: {url, content, content_hash}. " <>
        "Params {url}. Use it for WATCHING a page — subscribe_notification on it and " <>
        "fire on any change, which is what content_hash exists for (it hashes " <>
        "normalized text, so whitespace and tracking-parameter churn do not " <>
        "false-fire). Do NOT bind \"content\" into the UI: it is a whole page of " <>
        "markdown, not a field. When you want ROWS out of a page, that is " <>
        "web_extract, not this.",
    "user_activity" =>
      "Who did what on THIS event — every action a guest or co-host dispatches on " <>
        "this page, newest first. The build id is injected server-side, so it can " <>
        "only ever be this event: there is no cross-event feed and no way to read " <>
        "another page's activity. Use it for a live \"what just happened\" strip on a " <>
        "busy event. NOT for alerts about the page's own data: 'tell me when X " <>
        "changes here' is a trigger, not a subscription.",
    "owner_events" =>
      "The host's OTHER upcoming events they show people, soonest first. Use it when the host " <>
        "runs a series of separate occasions and guests at this one would want the " <>
        "next — a supper club, a promoter's nights, a market's dates. A public " <>
        "listing, never records. No params — identity is server-injected."
  }

  # Compile-time guard. A topic added to @available_topics without a brief
  # would ship to the build model as a bare name again, which is the exact
  # failure this block exists to end — and it would be invisible, because
  # topics_block/1 simply omits the WHY/WHEN line.
  @topics_without_briefs @available_topics -- Map.keys(@topic_briefs)

  if @topics_without_briefs != [] do
    raise "Topics missing a @topic_briefs entry: #{inspect(@topics_without_briefs)}. " <>
            "Every topic in @available_topics needs at minimum a why/when line."
  end

  # ====================================================================
  # TOPIC INDEX — the one-line list INTAKE reads (LIVE-DATA-PLAN §7).
  # ====================================================================
  # Intake decides which topic schemas the build model is sent, and it chooses
  # from the prose list in its own prompt. That list was hand-typed in
  # intake.ex and had drifted from @available_topics: holidays, dictionary and
  # books were missing, so intake was never told they exist — while the
  # routable `big-days` and `book-club` exemplars fetch exactly those topics,
  # and a build whose intake lists no topic is told "This build needs NO
  # live-data topics" (topics_block/1). Not measured against real intake runs;
  # the gap is structural. The list now renders from here, and
  # the guard below makes a topic without a line a compile error, the same way
  # @topic_briefs is guarded.
  @topic_index [
    {"weather", "current conditions + forecast for a location (on a dated event, the event's day)"},
    {"air_quality", "AQI, pollutants, UV, pollen (Europe) for a location"},
    {"markets", "stock / crypto / forex quotes — a symbol or a watchlist; a forex pair converts currency"},
    {"news", "news headlines for a query/category"},
    {"feed", "article/RSS-style feeds from a site"},
    {"sports", "league standings / scoreboards / matchups (major leagues)"},
    {"tv", "TV show schedule/info"},
    {"events", "dated upcoming happenings (kind: rocket_launches) — launch/event trackers with countdowns + lead-time alerts"},
    {"holidays", "a country's public holidays in the next year, with days until each"},
    {"dictionary", "one English word → definitions, phonetic, synonyms"},
    {"books", "title/author/ISBN → real book metadata and covers (book clubs, reading lists)"},
    {"images", "real stock-photo search (accurate images for records)"},
    {"geocode", "place name → coordinates"},
    {"places", "nearby place / point-of-interest search"},
    {"web_extract", "live structured extraction from a specific web page"},
    {"web_scrape", "live scrape of a web page"},
    {"user_activity", "who did what on THIS event (its own activity feed)"},
    {"owner_events", "the host's OTHER upcoming events they show people (\"what else I'm running\") — only for a host running a series of separate occasions, or when they ask for it"}
  ]

  @topics_without_index @available_topics -- Enum.map(@topic_index, &elem(&1, 0))
  @index_without_topics Enum.map(@topic_index, &elem(&1, 0)) -- @available_topics

  if @topics_without_index != [] or @index_without_topics != [] do
    raise "@topic_index must list exactly @available_topics. Missing: " <>
            "#{inspect(@topics_without_index)}; unknown: #{inspect(@index_without_topics)}"
  end

  @doc "The closed topic list as intake reads it, one aligned line per topic."
  def topic_index_block do
    Enum.map_join(@topic_index, "\n", fn {topic, line} -> String.pad_trailing(topic, 15) <> line end)
  end

  @doc "Purpose and response shape of one live-data topic."
  def description(topic), do: Map.get(@topic_briefs, topic)
  def schema(topic), do: Map.get(@topic_schemas, topic)
end
