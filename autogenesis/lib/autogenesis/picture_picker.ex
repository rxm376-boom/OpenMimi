defmodule Autogenesis.PicturePicker do
  @moduledoc """
  CREATE-PLAN §16 — THE HOST'S PICTURE PICKER (owner, Sep 21 2026: "a host doing
  their own search for sure should be a feature… i like the way partiful does
  it").

  Partiful's poster picker is a search box, mood chips, Posters / GIFs tabs and a
  grid you tap. The artwork section's old search ("Or name something and Mimi
  will find the cover") set the SINGLE top result, so a host could neither
  browse nor ask for a GIF. This module is the server half of the grid:

    * `search/3` — one PAGE of results for a tab and a query, from the provider
      that tab belongs to: Pexels photographs, GIPHY gifs, or the catalog
      resolvers for a named album, film, show, book or logo (one answer each —
      naming a thing has one right picture);
    * `moods/1` — the chips, drawn from THIS event rather than a fixed list;
    * `verify_pick/2` — the door a tapped result goes back through.

  ## Why a signed pick, not a URL

  `Cover.set/2` refuses any URL that is not one of our own uploads, and for a
  good reason: the share card and the email fetch and embed whatever is stored,
  so a client-chosen address would be the server fetching a URL a user typed.
  A picked result is not a user's URL — it is one this module handed out — so
  every result carries an `id` that is a signed token naming its full-size URL
  and the event it was searched for. Only a token this server signed, for this
  event, in the last day, turns back into a URL. Stateless: nothing is stored
  per search.

  ## Cost and limits

  Pages are cached by (tab, query, page) for twelve hours — the same reason
  `Providers.Gifs` caches: a new GIPHY key allows 100 searches an hour, and
  "birthday" is the same string for thousands of hosts. Each host is also held
  to 60 searches per ten minutes, so one busy thumb cannot spend the key for
  everybody. GIPHY stays at rating `pg`, the line `Providers.Gifs` pins.
  """

  require Logger

  alias Autogenesis.BoundedCache

  @tabs ~w(photos gifs music movie tv book logo)
  @per_page 24
  @cache :picture_picker
  @ttl_ms 12 * 60 * 60 * 1000
  @max_entries 2_000

  @pick_salt "picture_pick"
  @pick_max_age 24 * 60 * 60

  @budget :picture_picker_budget
  @budget_max 60
  @budget_window_ms 10 * 60 * 1000

  @pexels_search "https://api.pexels.com/v1/search"
  @pexels_curated "https://api.pexels.com/v1/curated"

  @giphy_search "https://api.giphy.com/v1/gifs/search"
  @giphy_trending "https://api.giphy.com/v1/gifs/trending"

  @giphy_rating "pg"

  @doc "The tabs the picker offers, in order."
  def tabs, do: @tabs

  @doc "Results per page."
  def per_page, do: @per_page

  # ── the chips ────────────────────────────────────────────────────────────

  # A few moods every occasion can use, after the event's own words. Partiful's
  # chips are occasions and moods ("Birthday", "Elegant", "Chill"); the occasion
  # half comes from the event itself here.
  @general ~w(celebration cozy elegant funny minimal colorful)

  @by_archetype %{
    "gathering" => ["dinner party", "friends"],
    "series" => ["club", "weekly"],
    "trip" => ["road trip", "travel"],
    "day_of" => ["festival", "celebration"],
    "decision" => ["plans", "friends"]
  }

  @doc """
  The mood chips for this event: what the platform recognizes in its title and
  sentence (`Cover.terms/1` – the words that are pictures of something), then
  its shape's, then a few general moods. At most eight.
  """
  def moods(build) when is_map(build) do
    archetype = Map.get(build, :archetype) || Map.get(build, "archetype")

    (Autogenesis.Cover.terms(build) ++ Map.get(@by_archetype, archetype, []) ++ @general)
    |> Enum.uniq()
    |> Enum.take(8)
  end

  def moods(_), do: @general

  # ── the search ───────────────────────────────────────────────────────────

  @doc """
  One page of results for `tab` and `query`, for `build`, searched by `user_id`.

  `{:ok, %{"results" => [...], "more" => boolean}}`, each result
  `%{"id", "thumb", "credit", "provider", "width", "height"}`. An empty query
  on Photos or GIFs is the provider's own trending / curated page, so the grid
  is never blank on open. `{:error, message}` for an unknown tab, a host over
  their budget, or a provider that could not answer.
  """
  def search(build, user_id, params) when is_map(build) and is_map(params) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: nil
    query = params["query"] |> to_string() |> String.trim() |> String.slice(0, 80)
    page = page_of(params["page"])

    cond do
      tab == nil ->
        {:error, "Pick Photos, GIFs or a kind of thing to find."}

      tab not in ["photos", "gifs"] and query == "" ->
        {:ok, %{"results" => [], "more" => false}}

      not allowed?(user_id) ->
        {:error, "That's a lot of searching – give it a few minutes."}

      true ->
        with {:ok, raw, more} <- cached(tab, query, page) do
          {:ok, %{"results" => Enum.map(raw, &sign(&1, build)), "more" => more}}
        end
    end
  end

  @doc """
  The full-size URL a tapped result stands for, or `:error`.

  Only a token this module signed, for THIS event, within a day.
  """
  def verify_pick(token, build_id) do
    case pick_details(token, build_id) do
      {:ok, %{"url" => url}} -> {:ok, url}
      :error -> :error
    end
  end

  @doc """
  What a tapped result stands for: `{:ok, %{"url", "provider", "credit"}}`, or
  `:error`. The provider and the credit ride in the same signed token, so the
  event can name the photographer (MEDIA-AUDIT U6) and Mimi can keep its own
  copy of a stock photo (S3) without trusting anything the client says.
  """
  def pick_details(token, build_id) when is_binary(token) and is_integer(build_id) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @pick_salt, token, max_age: @pick_max_age) do
      {:ok, %{"u" => url, "b" => ^build_id} = claims} when is_binary(url) and url != "" ->
        {:ok, %{"url" => url, "provider" => claims["p"], "credit" => claims["c"]}}

      _ ->
        :error
    end
  end

  def pick_details(_, _), do: :error

  defp sign(%{"url" => url} = r, build) do
    claims = %{"u" => url, "b" => build.id, "p" => r["provider"], "c" => r["credit"]}
    token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @pick_salt, claims)

    r
    |> Map.delete("url")
    |> Map.put("id", token)
  end

  defp page_of(n) when is_integer(n) and n >= 0 and n < 20, do: n
  defp page_of(n) when is_binary(n), do: n |> Integer.parse() |> then(fn {i, _} -> page_of(i); _ -> 0 end)
  defp page_of(_), do: 0

  # THE PROVIDER SAID STOP (MEDIA-AUDIT S3). The search allowance is the
  # platform's, shared by every host, so one 429 stands the tab down for
  # everybody for a few minutes instead of every host asking again and being
  # refused again. Cached pages keep answering meanwhile – only a query nobody
  # has searched in the last twelve hours waits.
  @throttled "Too many searches right now – try again in a few minutes."
  @cooldown_ms 5 * 60 * 1000

  defp cached(tab, query, page) do
    key = {tab, String.downcase(query), page}

    case BoundedCache.get(@cache, key) do
      {:ok, {results, more}} ->
        {:ok, results, more}

      _ ->
        if cooling?(tab) do
          {:error, @throttled}
        else
          case provider_page(tab, query, page) do
            {:ok, results, more} ->
              # Only an answer worth serving again: an empty page may be a bad
              # minute at the provider, and caching it would silence the query.
              if results != [], do: BoundedCache.put(@cache, key, {results, more}, @ttl_ms, @max_entries)
              {:ok, results, more}

            {:throttled, _} ->
              cool(tab)
              {:error, @throttled}

            other ->
              other
          end
        end
    end
  end

  defp provider_of("gifs"), do: "giphy"
  defp provider_of("photos"), do: "pexels"
  defp provider_of(other), do: other

  defp cooling?(tab), do: match?({:ok, _}, BoundedCache.get(@cache, {:cooldown, provider_of(tab)}))

  defp cool(tab) do
    BoundedCache.put(@cache, {:cooldown, provider_of(tab)}, true, @cooldown_ms, @max_entries)
    Autogenesis.Funnel.track("picture_search_throttled", %{props: %{"provider" => provider_of(tab)}})
  end

  # ── providers ────────────────────────────────────────────────────────────

  defp provider_page(tab, query, page) do
    provider_key = %{"photos" => "PEXELS_API_KEY", "gifs" => "GIPHY_API_KEY"}[tab]
    if provider_key && System.get_env(provider_key) in [nil, ""],
      do: {:ok, [], false},
      else: fetch(tab, query, page)
  end

  defp fetch("photos", query, page) do
    {url, params} =
      if query == "",
        do: {@pexels_curated, [per_page: @per_page, page: page + 1]},
        else: {@pexels_search, [query: query, per_page: @per_page, page: page + 1]}

    case get(url, params, [{"authorization", System.get_env("PEXELS_API_KEY") || ""}]) do
      {:ok, %{"photos" => photos} = body} when is_list(photos) ->
        {:ok, Enum.flat_map(photos, &pexels/1), is_binary(body["next_page"])}

      {:ok, _} ->
        {:ok, [], false}

      error ->
        error
    end
  end

  defp fetch("gifs", query, page) do
    base = [api_key: System.get_env("GIPHY_API_KEY") || "", limit: @per_page, offset: page * @per_page, rating: @giphy_rating]

    {url, params} =
      if query == "",
        do: {@giphy_trending, base},
        else: {@giphy_search, base ++ [q: query, lang: "en"]}

    case get(url, params, []) do
      {:ok, %{"data" => gifs} = body} when is_list(gifs) ->
        total = get_in(body, ["pagination", "total_count"])
        more = is_integer(total) and (page + 1) * @per_page < total
        {:ok, Enum.flat_map(gifs, &giphy/1), more}

      {:ok, _} ->
        {:ok, [], false}

      error ->
        error
    end
  end

  # A NAMED thing — an album, a film, a show, a book, a logo — has one right
  # picture, and the catalog resolvers answer with it.
  defp fetch(kind, query, _page) do
    case Autogenesis.Providers.Media.resolve_one(query, kind) do
      url when is_binary(url) and url != "" ->
        {:ok, [%{"url" => url, "thumb" => url, "credit" => "", "provider" => "catalog"}], false}

      _ ->
        {:ok, [], false}
    end
  rescue
    _ -> {:error, "Couldn't look that up just now."}
  end

  defp get(url, params, headers) do
    case Req.get(url,
           headers: headers,
           params: params,
           receive_timeout: 6_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %{status: 429}} ->
        Logger.warning("picture picker: provider rate limited (#{url})")
        {:throttled, url}

      {:ok, %{status: status}} ->
        Logger.warning("picture picker: #{url} returned #{status}")
        {:error, "Couldn't search just now."}

      {:error, e} ->
        Logger.warning("picture picker: #{url} failed #{inspect(e)}")
        {:error, "Couldn't search just now."}
    end
  end

  defp pexels(%{"src" => src} = photo) when is_map(src) do
    # large2x: sharp on a wide screen (Cover.sharp/1 says why).
    url = src["large2x"] || src["large"] || src["original"]

    if is_binary(url) do
      [
        %{
          "url" => url,
          "thumb" => src["medium"] || src["small"] || url,
          "credit" => photo["photographer"] || "",
          "provider" => "pexels",
          "width" => photo["width"],
          "height" => photo["height"]
        }
      ]
    else
      []
    end
  end

  defp pexels(_), do: []

  # `downsized_medium` for the cover, for the reason `Providers.Gifs` gives: a
  # full original can pass the 8 MB card fetch cap and then silently fall back.
  # The thumbnail is the small animated rendition, so the grid moves.
  defp giphy(%{"images" => images} = gif) when is_map(images) do
    full = rendition(images, ~w(downsized_medium downsized original))
    thumb = rendition(images, ~w(fixed_width_downsampled fixed_width downsized_small)) || full

    if full do
      [
        %{
          "url" => full,
          "thumb" => thumb,
          "credit" => gif["username"] || "",
          "provider" => "giphy",
          "width" => dim(images, "fixed_width", "width"),
          "height" => dim(images, "fixed_width", "height")
        }
      ]
    else
      []
    end
  end

  defp giphy(_), do: []

  defp rendition(images, keys) do
    Enum.find_value(keys, fn k ->
      case images[k] do
        %{"url" => u} when is_binary(u) and u != "" -> u
        _ -> nil
      end
    end)
  end

  defp dim(images, key, d) do
    case images[key] do
      %{^d => v} when is_binary(v) ->
        case Integer.parse(v) do
          {n, _} -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end

  # ── the budget ───────────────────────────────────────────────────────────

  # A fixed ten-minute window per host. Approximate by design: it exists to
  # stop one thumb spending the shared provider key, not to meter anybody.
  defp allowed?(user_id) when is_integer(user_id) do
    now = System.system_time(:millisecond)

    {count, started} =
      case BoundedCache.get(@budget, user_id) do
        {:ok, {c, s}} when now - s < @budget_window_ms -> {c, s}
        _ -> {0, now}
      end

    if count >= @budget_max do
      false
    else
      BoundedCache.put(@budget, user_id, {count + 1, started}, @budget_window_ms, 50_000)
      true
    end
  end

  defp allowed?(_), do: false

  @doc false
  # Test seam: the page a raw provider body normalizes to, with no network.
  def __normalize__("photos", body), do: Enum.flat_map(body["photos"] || [], &pexels/1)
  def __normalize__("gifs", body), do: Enum.flat_map(body["data"] || [], &giphy/1)
end
