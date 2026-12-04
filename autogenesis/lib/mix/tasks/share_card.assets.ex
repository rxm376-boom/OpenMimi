defmodule Mix.Tasks.ShareCard.Assets do
  @shortdoc "Download the fixed-branding fonts for OG share cards into priv/"
  @moduledoc """
  Fetches the Montserrat faces used for the `mimi` wordmark on personalized OG
  share cards (`Autogenesis.ShareCard`) and writes them to
  `priv/share_card/fonts/` so the wordmark renders correctly in the Docker
  image WITHOUT a runtime Google-Fonts fetch.

  Run once and commit the result:

      mix share_card.assets

  Re-download even if the files exist:

      mix share_card.assets --force

  Only the *fixed-branding* font is bundled here. Per-app fonts (each app's
  `title_font`, each owner's `signature_font`) are fetched and cached at render
  time because you can't predict which family a user picked. App icons are
  emojis (inlined Twemoji at render time) — nothing icon-related to bundle.
  """

  use Mix.Task

  # The brand typeface is Montserrat (see the app's widgets/mimi_wordmark.dart:
  # `kBrandFont = 'Montserrat'`, wordmark = Black w900 italic). We bundle the
  # italic faces the card wordmark needs (900 = black italic to match the app;
  # 700 as a nearest-match fallback).
  @family "Montserrat"
  @weights [700, 900]

  # PREFERRED source: the exact TTFs the Flutter app already ships, in the
  # sibling frontend repo — byte-identical rendering, no network needed.
  @frontend_fonts "../autogenesis_frontend/assets/fonts"
  @frontend_files %{700 => "Montserrat-BoldItalic.ttf", 900 => "Montserrat-BlackItalic.ttf"}

  # FALLBACK source: Google Fonts. It serves a different format per User-Agent
  # and only hands out TTF to a UA it does NOT recognize as a modern browser.
  # An IE 6 UA (what this used to send) returns CSS with no font URL at all —
  # same bug as ShareCard.Assets had. Tried in order; nil = Req's default UA.
  @font_uas [
    nil,
    "Mozilla/5.0 (Macintosh; U; Intel Mac OS X 10_6_8; en-us) AppleWebKit/533.21.1 (KHTML, like Gecko) Version/5.0.5 Safari/533.21.1",
    "Mozilla/5.0"
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, switches: [force: :boolean])
    force? = Keyword.get(opts, :force, false)

    Application.ensure_all_started(:req)

    dir = Path.join([File.cwd!(), "priv", "share_card", "fonts"])
    File.mkdir_p!(dir)

    results =
      Enum.map(@weights, fn weight ->
        path = Path.join(dir, "montserrat-#{weight}-italic.ttf")

        cond do
          File.exists?(path) and not force? -> {:skip, weight, path}
          (src = local_font(weight)) != nil -> copy(src, path, weight)
          true -> download(weight, path)
        end
      end)

    report(results, dir)
  end

  # The committed frontend TTF for a weight, if the sibling repo is present.
  defp local_font(weight) do
    src = Path.expand(Path.join(@frontend_fonts, @frontend_files[weight]), File.cwd!())
    if File.exists?(src), do: src, else: nil
  end

  defp copy(src, dest, weight) do
    case File.cp(src, dest) do
      :ok -> {:copied, weight, dest}
      {:error, reason} -> {:error, weight, reason}
    end
  end

  defp download(weight, path) do
    case fetch(weight) do
      {:ok, bytes} ->
        File.write!(path, bytes)
        {:ok, weight, path}

      {:error, reason} ->
        {:error, weight, reason}
    end
  end

  # Ask Google Fonts for one italic weight, scrape the TTF URL, download it.
  defp fetch(weight) do
    css_url =
      "https://fonts.googleapis.com/css2?family=" <>
        URI.encode(@family) <> ":ital,wght@1,#{weight}&display=swap"

    with {:ok, ttf_url} <- scrape_ttf_url(css_url, @font_uas, "no UA tried"),
         {:ok, %{status: 200, body: bytes}} when is_binary(bytes) <- get(ttf_url, []),
         true <- valid_font?(bytes) do
      {:ok, bytes}
    else
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  rescue
    e -> {:error, e}
  end

  # Walk the UA list until Google returns CSS carrying a .ttf URL.
  defp scrape_ttf_url(_css_url, [], last_reason), do: {:error, last_reason}

  defp scrape_ttf_url(css_url, [ua | rest], _last_reason) do
    headers = if is_binary(ua), do: [{"user-agent", ua}], else: []

    case get(css_url, headers) do
      {:ok, %{status: 200, body: css}} ->
        case Regex.run(~r/src:\s*url\(([^)]+\.ttf)\)/i, css) do
          [_, ttf_url] -> {:ok, ttf_url}
          _ -> scrape_ttf_url(css_url, rest, "CSS carried no .ttf URL (UA #{inspect(ua)})")
        end

      {:ok, %{status: status}} ->
        scrape_ttf_url(css_url, rest, "CSS request returned HTTP #{status} (UA #{inspect(ua)})")

      {:error, reason} ->
        scrape_ttf_url(css_url, rest, "CSS request failed: #{inspect(reason)}")
    end
  end

  defp get(url, headers) do
    Req.get(url, headers: headers, receive_timeout: 15_000, retry: false, decode_body: false)
  end

  defp valid_font?(<<0, 1, 0, 0, _::binary>>), do: true
  defp valid_font?(<<"true", _::binary>>), do: true
  defp valid_font?(<<"OTTO", _::binary>>), do: true
  defp valid_font?(<<"ttcf", _::binary>>), do: true
  defp valid_font?(_), do: false

  defp report(results, dir) do
    for r <- results do
      case r do
        {:copied, w, path} -> Mix.shell().info("  copied      Montserrat #{w} italic (from frontend) -> #{path}")
        {:ok, w, path} -> Mix.shell().info("  downloaded  Montserrat #{w} italic -> #{path}")
        {:skip, w, _} -> Mix.shell().info("  exists      Montserrat #{w} italic (use --force to refetch)")
        {:error, w, reason} -> Mix.shell().error("  FAILED      Montserrat #{w} italic: #{inspect(reason)}")
      end
    end

    failed = Enum.count(results, &match?({:error, _, _}, &1))

    if failed == 0 do
      Mix.shell().info("\nDone. Commit #{Path.relative_to_cwd(dir)} so the wordmark ships in the image.")
    else
      Mix.shell().error("\n#{failed} face(s) failed — check network egress to fonts.googleapis.com / fonts.gstatic.com.")
    end
  end
end
