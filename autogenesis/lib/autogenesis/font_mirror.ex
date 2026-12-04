defmodule Autogenesis.FontMirror do
  @moduledoc """
  OUR OWN FONT SERVER (UX-AUDIT-12 M5 step 2, owner Sep 26 2026).

  Every event wears its own heading and body faces, and every one of them
  used to be fetched by each guest's device straight from Google – a cold
  fetch on the first open of every event (the page painted in a stand-in face
  and re-wrapped when the real one landed), and a call to Google from every
  guest's device, which some hosts (the EU especially) will not want. Now the
  fonts come from us:

    * `file/1` – the app's font files. The app's font package asks for
      `fonts.gstatic.com/s/a/<sha256>.ttf`; the app sends that request here
      instead (`MimiFontClient`), we fetch the file from Google ONCE, check it
      against the hash it is named by, keep it, and serve it for a year. The
      package checks the hash again on the device, so nothing we serve can be
      anything but the font it asked for.
    * `gstatic/1` – a path under `fonts.gstatic.com/s/`: the web engine's
      fallback faces (other scripts, emoji) and the files the stylesheet
      below names.
    * `css/1` – Google's stylesheet for a set of families, with every file in
      it pointed back at `gstatic/1` – for the host's public page and its
      website embeds, which are plain HTML.

  Only those shapes are ever fetched, only from Google's two font hosts: this
  is a mirror, not a proxy anybody can point anywhere. A file we already keep
  costs nothing; a fetch is limited per visitor (`opts[:allow_fetch]`, the
  controller's rate limit), so made-up names cannot turn us into a crawler.

  Files are kept on disk (`:font_cache_dir`) – a cache, not a store: a fresh
  server fetches each face again the first time it is asked for, and the
  long `Cache-Control` on every answer lets the edge keep them in front of
  us. Tests replace the fetch with `:font_fetcher`.
  """

  require Logger

  @gstatic "https://fonts.gstatic.com/s/"
  @css_host "https://fonts.googleapis.com/css2?"
  @max_bytes 10 * 1024 * 1024
  # Google serves woff2 to a modern browser and ttf to an unknown client; the
  # stylesheet is fetched as the former, since every browser that reads it can.
  @css_agent "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"

  @hash_re ~r/\A[0-9a-f]{64}\z/
  @path_re ~r{\A[a-z0-9_]+(?:/[A-Za-z0-9_\-]+)*/[A-Za-z0-9_\-.]+\.(?:woff2|ttf|otf)\z}

  @doc """
  A font file by its content hash: `{:ok, bytes}` | `:not_found` | `:busy`
  (a fetch was due and `opts[:allow_fetch]` said no) | `:error`.
  """
  def file(hash, opts \\ [])

  def file(hash, opts) when is_binary(hash) do
    hash = String.downcase(hash)

    if Regex.match?(@hash_re, hash) do
      cached(["a", hash <> ".ttf"], opts, fn ->
        with {:ok, bytes} <- fetch(@gstatic <> "a/" <> hash <> ".ttf", []),
             true <- sha256(bytes) == hash || :mismatch do
          {:ok, bytes}
        else
          :mismatch ->
            Logger.warning("FontMirror: #{hash} did not match its hash")
            :error

          other ->
            other
        end
      end)
    else
      :not_found
    end
  end

  def file(_, _), do: :not_found

  @doc "A file under `fonts.gstatic.com/s/`, by its path there. As `file/2`."
  def gstatic(path, opts \\ [])

  def gstatic(path, opts) when is_binary(path) do
    if Regex.match?(@path_re, path) and not String.contains?(path, "..") do
      cached(["g" | String.split(path, "/")], opts, fn -> fetch(@gstatic <> path, []) end)
    else
      :not_found
    end
  end

  def gstatic(_, _), do: :not_found

  @doc """
  Google's stylesheet for `query` (`family=…&family=…&display=swap`), with its
  files served by us under `base` (this server's own address).
  """
  def css(query, base, opts \\ [])

  def css(query, base, opts) when is_binary(query) and is_binary(base) do
    with {:ok, query} <- clean_query(query),
         {:ok, css} <-
           cached(["css", sha256(query) <> ".css"], opts, fn -> fetch(@css_host <> query, [{"user-agent", @css_agent}]) end) do
      {:ok, String.replace(css, @gstatic, String.trim_trailing(base, "/") <> "/fonts/g/")}
    end
  end

  def css(_, _, _), do: :not_found

  @doc "The content type a served font file goes out with."
  def content_type(name) do
    cond do
      String.ends_with?(name, ".woff2") -> "font/woff2"
      String.ends_with?(name, ".otf") -> "font/otf"
      true -> "font/ttf"
    end
  end

  # Only families, weights and `display` – nothing else is ever asked of
  # Google on our behalf.
  defp clean_query(query) do
    params = URI.decode_query(query) |> Map.keys()
    pairs = String.split(query, "&", trim: true)

    cond do
      byte_size(query) > 2_000 or pairs == [] -> :not_found
      Enum.any?(params, &(&1 not in ["family", "display", "text"])) -> :not_found
      not Enum.any?(pairs, &String.starts_with?(&1, "family=")) -> :not_found
      true -> {:ok, Enum.join(pairs, "&")}
    end
  end

  # ── the cache ───────────────────────────────────────────────────────────────

  defp cached(parts, opts, fetch_fun) do
    path = Path.join([cache_dir() | parts])

    case File.read(path) do
      {:ok, bytes} ->
        {:ok, bytes}

      _ ->
        allow = Keyword.get(opts, :allow_fetch, fn -> true end)
        if allow.(), do: fetch_and_keep(path, fetch_fun), else: :busy
    end
  end

  defp fetch_and_keep(path, fetch_fun) do
    case fetch_fun.() do
      {:ok, bytes} when is_binary(bytes) ->
        keep(path, bytes)
        {:ok, bytes}

      :not_found ->
        :not_found

      _ ->
        :error
    end
  end

  # Written aside and renamed into place, so a reader never sees half a file.
  defp keep(path, bytes) do
    File.mkdir_p!(Path.dirname(path))
    tmp = path <> ".#{System.unique_integer([:positive])}.part"
    File.write!(tmp, bytes)
    File.rename!(tmp, path)
  rescue
    e -> Logger.warning("FontMirror: could not keep #{path}: #{Exception.message(e)}")
  end

  defp cache_dir, do: Application.get_env(:autogenesis, :font_cache_dir) || Path.join(System.tmp_dir!(), "mimi-fonts")

  # ── the fetch ───────────────────────────────────────────────────────────────

  defp fetch(url, headers) do
    case Application.get_env(:autogenesis, :font_fetcher) do
      f when is_function(f, 2) -> f.(url, headers)
      _ -> http_get(url, headers)
    end
  end

  defp http_get(url, headers) do
    case Req.get(url, headers: headers, receive_timeout: 15_000, retry: false, decode_body: false, max_redirects: 0) do
      {:ok, %{status: 200, body: body}} when is_binary(body) and byte_size(body) <= @max_bytes -> {:ok, body}
      {:ok, %{status: status}} when status in [400, 404, 410] -> :not_found
      {:ok, %{status: status}} ->
        Logger.warning("FontMirror: #{url} answered #{status}")
        :error

      {:error, e} ->
        Logger.warning("FontMirror: #{url} failed: #{inspect(e)}")
        :error
    end
  rescue
    e ->
      Logger.warning("FontMirror: #{url} raised: #{Exception.message(e)}")
      :error
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
