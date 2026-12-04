defmodule Autogenesis.Providers.Media do
  @moduledoc """
  Category image resolvers — REAL cover art & logos for named things, the honest
  alternative to stock-photo guessing. Keyless where possible:

    * music / movie / tv → iTunes Search API (Apple, no key)
    * book               → Open Library covers (no key)
    * logo (sports team) → TheSportsDB team badge (free key "3")
    * logo (brand)       → Logo.dev (needs a free publishable token; config-gated)

  Every resolver returns a bare image URL string, or "" when nothing matched — the
  caller stores "" and the renderer shows its designed placeholder (and the owner
  can upload their own). This module NEVER invents a URL.
  """

  require Logger

  @itunes "https://itunes.apple.com/search"
  @openlib "https://openlibrary.org/search.json"
  @sportsdb "https://www.thesportsdb.com/api/v1/json"

  @kinds ~w(music movie tv book logo)

  @doc "Resolve ONE {query, kind} to an image URL (\"\" if none / on any error)."
  def resolve_one(query, kind) when is_binary(query) and is_binary(kind) do
    q = String.trim(query)

    cond do
      q == "" -> ""
      kind == "music" -> itunes(q, "album")
      kind == "movie" -> itunes(q, "movie")
      kind == "tv" -> itunes(q, "tvSeason")
      kind == "book" -> openlibrary(q)
      kind == "logo" -> logo(q)
      true -> ""
    end
  rescue
    e ->
      Logger.warning("Media.resolve_one(#{kind}) crashed: #{Exception.message(e)}")
      ""
  end

  def resolve_one(_, _), do: ""

  @doc """
  Batch-resolve (in parallel) for BUILD-TIME baking. `items` is a list of
  %{"query" => ..., "kind" => ...}; returns the same list with a "url" added.
  Capped + timed out so a slow vendor can never stall a build.
  """
  def resolve_many(items) when is_list(items) do
    items
    |> Enum.take(40)
    |> Task.async_stream(
      fn it ->
        Map.put(it, "url", resolve_one(to_string(it["query"] || ""), to_string(it["kind"] || "")))
      end,
      max_concurrency: 8,
      timeout: 8_000,
      on_timeout: :kill_task,
      ordered: true
    )
    |> Enum.zip(items)
    |> Enum.map(fn
      {{:ok, res}, _it} -> res
      {{:exit, _}, it} -> Map.put(it, "url", "")
    end)
  end

  def resolve_many(_), do: []

  @doc "Kinds this module resolves (everything else stays Pexels)."
  def kinds, do: @kinds

  # ====================================================================
  # iTunes — music / movie / tv (keyless)
  # ====================================================================
  defp itunes(term, entity) do
    case Autogenesis.ProviderHTTP.get(:media_lookup, @itunes,
           params: [term: term, entity: entity, limit: 1, country: "US"],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: body}} ->
        case itunes_results(body) do
          [first | _] when is_map(first) ->
            case first["artworkUrl100"] do
              art when is_binary(art) and art != "" ->
                # Apple serves square art at "100x100bb" — bump to 600 for a crisp card.
                String.replace(art, "100x100bb", "600x600bb")

              _ ->
                ""
            end

          _ ->
            ""
        end

      _ ->
        ""
    end
  end

  # iTunes Search replies with content-type "text/javascript; charset=utf-8",
  # which Req does NOT auto-decode as JSON — the body arrives as a raw string,
  # so matching on %{"results" => ...} silently missed EVERY music/movie/tv
  # lookup (book/sports worked only because those vendors send
  # application/json). Accept both: a decoded map if Req ever recognizes it,
  # else decode the string ourselves.
  defp itunes_results(%{"results" => results}) when is_list(results), do: results

  defp itunes_results(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{"results" => results}} when is_list(results) ->
        results

      _ ->
        Logger.warning("Media.itunes: undecodable body (#{String.slice(body, 0, 80)})")
        []
    end
  end

  defp itunes_results(_), do: []

  # ====================================================================
  # Open Library — book covers (keyless)
  # ====================================================================
  defp openlibrary(q) do
    case Autogenesis.ProviderHTTP.get(:media_lookup, @openlib,
           params: [q: q, limit: 1, fields: "cover_i"],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"docs" => [%{"cover_i" => id} | _]}}} when is_integer(id) ->
        "https://covers.openlibrary.org/b/id/#{id}-L.jpg"

      _ ->
        ""
    end
  end

  # ====================================================================
  # Logos — sports team badge (keyless) → brand (Logo.dev, config-gated)
  # ====================================================================
  defp logo(q) do
    case sports_team_badge(q) do
      badge when is_binary(badge) and badge != "" -> badge
      _ -> brand_logo(q)
    end
  end

  defp sports_team_badge(name) do
    case Autogenesis.ProviderHTTP.get(:media_lookup, "#{@sportsdb}/3/searchteams.php",
           params: [t: name],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"teams" => [team | _]}}} when is_map(team) ->
        badge = team["strTeamBadge"] || team["strBadge"] || ""
        if is_binary(badge), do: badge, else: ""

      _ ->
        ""
    end
  end

  # Logo.dev serves a brand logo straight off a constructed URL (no lookup) but
  # needs a free publishable token. Config-gated: with no token set we return ""
  # so brand logos fall to the placeholder + owner upload until a token is added.
  defp brand_logo(name) do
    token =
      Application.get_env(:autogenesis, :logo_dev_token) || System.get_env("LOGO_DEV_TOKEN")

    if is_binary(token) and token != "" do
      domain =
        name
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9]/, "")
        |> Kernel.<>(".com")

      "https://img.logo.dev/#{domain}?token=#{token}&format=png&size=400&retina=true"
    else
      ""
    end
  end
end
