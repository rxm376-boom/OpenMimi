defmodule Autogenesis.SharePoster do
  @moduledoc """
  The event POSTER — a 1080×1920 story frame a host can save and post.

  ## Why this is a surface and not a crop of the share card

  A share card is fetched by a crawler and shown inside somebody else's chrome:
  it is a link preview, and its job is to make a tap happen. A poster is
  handed to the host as a FILE, posted to a story, and seen by people who have
  never heard of the event or of Mimi. Same identity, different job — so it
  gets its own composition (`Autogenesis.SharePoster.Svg`) and its own crop,
  and it prints the link because there is nothing else on a story to tap.

  Everything else is reused rather than rebuilt: the same `Motif` artwork, the
  same `Frame` legibility rule, the same `ShareCopy` facts, the same resvg
  renderer, the same content-addressed S3 cache. The only thing this module
  adds to the pipeline is a portrait canvas and a bearer URL.

  ## The URL is a picture key, never an access key

  Same reasoning as the email header (VISUAL-PLAN §2): the host is going to
  hand this image to a platform that fetches it with no credentials, so it had
  to be a bearer URL — and a bearer URL that also granted access to the event
  would be a real leak. The token signs a BUILD ID and grants nothing but the
  picture of that event's own poster.
  """

  require Logger

  alias Autogenesis.Motif
  alias Autogenesis.Motif.{Display, Frame}
  alias Autogenesis.ShareCard
  alias Autogenesis.ShareCard.{Assets, Renderer}
  alias Autogenesis.SharePoster.Svg

  @default_title_font "Poppins"

  # Must match Svg's canvas.
  @canvas_w 1080
  @canvas_h 1920
  # The figure is composed square and placed; see Svg's @figure_top.
  @figure_box 1080

  @poster_salt "event poster image v1"

  # THE PRINTABLE FLYER (MEDIA-AUDIT U3, Sep 28 2026). The same composition on
  # a paper-shaped canvas, with a big QR code: the hosts Mimi is for – a
  # restaurant's themed night, a campus coordinator, a volunteer group – put
  # things on walls. Canvas in layout points; `:scale` is how much larger the
  # PNG is drawn for print (~225 dpi at A4), which resvg does without blur.
  @formats %{
    poster: %{w: @canvas_w, h: @canvas_h, scale: 1.0, print: false},
    a4: %{w: 1240, h: 1754, scale: 1.5, print: true},
    letter: %{w: 1275, h: 1650, scale: 1.5, print: true}
  }

  @doc "The shapes a poster can be drawn in: the story frame and two papers."
  def formats, do: Map.keys(@formats)

  @doc """
  PNG bytes for a build's poster (or, with `format` `:a4` / `:letter`, its
  printable flyer), from cache or freshly rendered.
  Returns `{:ok, png}` or `{:error, reason}`.
  """
  def png(build, format \\ :poster) do
    format = if Map.has_key?(@formats, format), do: format, else: :poster
    # A saved poster is a picture on somebody's story: frozen, so only what
    # stays true (ShareCopy.lasting/2). A flyer on a wall even more so.
    facts = build |> ShareCard.card_facts() |> Autogenesis.ShareCopy.lasting(build)
    key = cache_key(build, facts, format)

    Autogenesis.ShareArt.cached(key, fn -> render(build, facts, format) end)
  end

  @doc """
  Signed, credential-free image URL for a build's poster.

  Takes a build or a bare id, mirroring `ShareCard.email_image_url/1`.
  `signed_at: 0` keeps it deterministic so the same event always has the same
  poster URL — the token is verified with `max_age: :infinity` by design, so
  the timestamp would buy nothing and would defeat every cache downstream.
  """
  def poster_url(%{id: id}), do: poster_url(id)

  def poster_url(id) when is_integer(id) do
    token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @poster_salt, id, signed_at: 0)
    AutogenesisWeb.Endpoint.url() <> "/share/poster/#{token}.png"
  end

  def poster_url(_), do: nil

  @doc """
  The printable flyer's address (MEDIA-AUDIT U3): the poster's own signed
  token, with the paper named. Same bearer rule – a picture key, never an
  access key.
  """
  def flyer_url(build, format) when format in [:a4, :letter] do
    case poster_url(build) do
      nil -> nil
      url -> String.replace_suffix(url, ".png", "") |> String.replace("/share/poster/", "/share/flyer/") |> Kernel.<>("-#{format}.png")
    end
  end

  def flyer_url(_, _), do: nil

  @doc "Resolve a signed poster token back to a build id."
  def poster_build_id(token) when is_binary(token) do
    Phoenix.Token.verify(AutogenesisWeb.Endpoint, @poster_salt, token, max_age: :infinity)
  end

  def poster_build_id(_), do: {:error, :invalid}

  @doc """
  A filename a host will recognise in their camera roll.

  "sunshine-class-bake-sale-poster.png", falling back to the build id — a
  download called "poster.png" is indistinguishable from every other one.
  """
  def filename(build, format \\ :poster) do
    slug =
      (Map.get(build, :title) || "event")
      |> to_string()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 48)

    kind = if format in [:a4, :letter], do: "flyer-#{format}", else: "poster"

    case slug do
      "" -> "event-#{Map.get(build, :id)}-#{kind}.png"
      s -> "#{s}-#{kind}.png"
    end
  end

  # ── render ──────────────────────────────────────────────────────────────────

  defp render(build, facts, format) do
    f = Map.fetch!(@formats, format)
    assigns = assigns(build, facts, format)
    family = Assets.ensure_font(assigns.title_family, @default_title_font) || @default_title_font
    Renderer.render_png(Svg.render(%{assigns | title_family: family}), width: round(f.w * f.scale))
  end

  @doc false
  def assigns(build, facts, format \\ :poster) do
    f = Map.get(@formats, format, @formats.poster)
    theme = ShareCard.theme_of(build)
    variant = Motif.variant_for(build)
    visual = visual(build, theme, variant, f)
    url = share_url(build)

    %{
      width: f.w,
      height: f.h,
      print: f.print,
      # The code opens the address the poster prints (MEDIA-AUDIT U3).
      qr: url,
      title: Map.get(build, :title) || "Untitled",
      title_family: title_family(build),
      kicker: facts[:kicker],
      details: detail_lines(build),
      pulse: facts[:pulse],
      url: url,
      accent: facts[:accent],
      icon_spec: Assets.icon_spec(Map.get(build, :icon), Map.get(build, :title)),
      frame: Frame.photo(theme),
      # The poster's FACE takes the event's own ground. Frame.photo/0's base is
      # the dark plate, which belongs behind the words and nowhere else.
      base: visual.base,
      ground: visual.ground,
      figure: visual.figure,
      display: visual.display,
      cover: visual.cover,
      # The photo's point (Sep 27 2026): the poster crops it as the app does.
      cover_place: visual[:cover_place],
      # …and tints it as the app does (COVER-PLAN §5).
      cover_tint: visual[:cover_tint],
      attribution: visual.attribution
    }
  end

  # The artwork, in two placed pieces rather than one cover-fit. A motif that
  # will not parse is not an error: the poster falls back to the plain plate on
  # the theme's own ground, which is still a poster.
  defp visual(build, theme, "photo", f) do
    url = Motif.cover_for(build)

    case Assets.cover_spec(url) do
      {:image_cover, _} = spec ->
        # Gated on the SPEC, not on the url: a picture that could not be
        # fetched is not on the poster, and a mark for a picture nobody can
        # see is a credit to nothing.
        %{
          ground: nil,
          figure: nil,
          display: nil,
          cover: spec,
          cover_place: Autogenesis.CoverFocus.placement(spec, build),
          cover_tint: Autogenesis.CoverTint.colours(theme),
          base: ground_of(theme),
          attribution: Autogenesis.Cover.attribution(url)
        }

      _ ->
        visual(build, theme, "ground", f)
    end
  rescue
    _ -> blank(theme)
  end

  defp visual(build, theme, variant, f) do
    case Map.get(build, :motif) do
      %{} = raw ->
        case Motif.parse(raw) do
          {:ok, spec} ->
            subs = Motif.substitutions(spec, theme)
            display = Motif.display_for(spec, build)

            %{
              ground:
                spec
                |> Motif.body_for(:poster_ground, f.w, f.h, variant)
                |> Motif.paint(subs),
              figure:
                spec
                |> Motif.body_for(:poster_figure, @figure_box, @figure_box, variant)
                |> Motif.paint(subs),
              display: display && Map.put(display, "color", Display.color(display, subs, nil)),
              cover: nil,
              attribution: nil,
              base: subs["surface"] || ground_of(theme)
            }

          {:error, _} ->
            blank(theme)
        end

      _ ->
        blank(theme)
    end
  rescue
    e ->
      Logger.warning("Poster artwork failed for build #{Map.get(build, :id)}: #{inspect(e)}")
      blank(theme)
  end

  defp blank(theme),
    do: %{
      ground: nil,
      figure: nil,
      display: nil,
      cover: nil,
      attribution: nil,
      base: ground_of(theme)
    }

  defp ground_of(theme), do: Autogenesis.Motif.Palette.resolve(theme)["surface"]

  # The heading font the host picked (`ShareCard.heading_font/1`); `render/3`
  # makes it available to the renderer, falling back to the default's face.
  defp title_family(build) do
    case ShareCard.heading_font(build) do
      f when is_binary(f) and f != "" -> f
      _ -> @default_title_font
    end
  end

  # Two lines at most: what somebody standing in front of the poster needs to
  # know beyond the name. The declared details line already composes time,
  # place and cost in the product's own words, so this adds only the venue
  # NAME when the details line did not already carry one.
  defp detail_lines(build) do
    details = Autogenesis.ShareCopy.details_line(build)
    when_line = when_phrase(build)

    [when_line, details]
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.uniq()
    |> Enum.take(2)
  rescue
    _ -> []
  end

  # The date in the poster's own words. `card_facts` already puts a short form
  # in the kicker, so this is the longer human line under the title — and it
  # goes through Occurrence, the ONE next-occurrence projection, rather than
  # reading lifecycle_param directly.
  defp when_phrase(build) do
    case Map.get(build, :lifecycle) do
      "recurring" ->
        Autogenesis.ShareCopy.cadence_phrase(Map.get(build, :lifecycle_param))
        |> case do
          nil -> nil
          phrase -> String.capitalize(phrase)
        end

      "dated" ->
        # MULTIDAY-PLAN §6: a several-day event prints its range – "Friday 3
        # – Sunday 5 October", the month once when both ends share it.
        case {Autogenesis.Occurrence.next(build), Autogenesis.Occurrence.last_day(build)} do
          {%Date{} = d, %Date{} = last} ->
            if {d.year, d.month} == {last.year, last.month},
              do: Calendar.strftime(d, "%A %-d") <> " – " <> Calendar.strftime(last, "%A %-d %B"),
              else: Calendar.strftime(d, "%A %-d %B") <> " – " <> Calendar.strftime(last, "%A %-d %B")

          {%Date{} = d, _} ->
            Calendar.strftime(d, "%A %-d %B")

          _ ->
            nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  # The link the poster prints. `Addresses.url_for/1` is the one place that
  # knows an event's address, and returns "" for one that has none — in which
  # case the poster simply has no pill, the honest result for an event nobody
  # can open.
  defp share_url(build) do
    case Autogenesis.Addresses.url_for(build) do
      url when is_binary(url) and url != "" -> url
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # ── cache ───────────────────────────────────────────────────────────────────

  # Same discipline as the card's key: everything that changes a pixel is in
  # here, because this cache is content-addressed with no invalidation path
  # other than the trailing constant.
  defp cache_key(build, facts, format) do
    inputs = [
      format,
      Map.get(build, :id),
      Map.get(build, :title),
      Map.get(build, :icon),
      Map.get(build, :title_font),
      ShareCard.heading_font(build),
      Map.get(build, :slug),
      Map.get(build, :visibility),
      Map.get(build, :share_token),
      # The printed address follows the title and the host's handle.
      share_url(build),
      Map.get(build, :lifecycle),
      Map.get(build, :lifecycle_param),
      # MULTIDAY-PLAN §6: the last day prints the range.
      Autogenesis.Occurrence.last_day_iso(build),
      Map.get(build, :start_time),
      Map.get(build, :end_time),
      Map.get(build, :location),
      Map.get(build, :cost_per_person),
      Map.get(build, :cost_currency),
      facts[:kicker],
      facts[:pulse],
      facts[:accent],
      theme_signature(build),
      motif_id(build),
      choice_signature(build),
      "poster-v2"
    ]

    hash =
      :sha256
      |> :crypto.hash(:erlang.term_to_binary(inputs))
      |> Base.url_encode64(padding: false)
      |> binary_part(0, 20)

    "share-posters/#{Map.get(build, :id)}/#{hash}.png"
  end

  defp theme_signature(build) do
    theme = ShareCard.theme_of(build)
    {theme["accent"], theme["accent2"], theme["surface"], theme["mode"], theme["cover_tint"]}
  end

  defp motif_id(build) do
    case Map.get(build, :motif) do
      %{"id" => id} -> id
      _ -> nil
    end
  end

  # The poster has no card frame to hash, but the variant, the host's display
  # string and their cover photo all change the picture.
  defp choice_signature(build) do
    declared =
      case Map.get(build, :motif) do
        %{} = raw -> {raw["display"], raw["palette"], raw["palette_dark"]}
        _ -> nil
      end

    {Motif.variant_for(build), Map.get(build, :motif_display), declared,
     Map.get(build, :cover_image), Autogenesis.CoverFocus.for_build(build)}
  end

  # ── storage ─────────────────────────────────────────────────────────────────
  #
  # One implementation, in ShareCard, reached through `Autogenesis.ShareArt`
  # (MEDIA-AUDIT S2) – the bucket, the failure policy and the one-render-per-
  # picture rule are the same for every surface.

  @doc """
  MEDIA-AUDIT S2 – draw the story poster now if it is not stored yet. The
  flyers are drawn when somebody asks for one: they are printed, rarely.
  """
  def warm(build) do
    facts = build |> ShareCard.card_facts() |> Autogenesis.ShareCopy.lasting(build)
    Autogenesis.ShareArt.warm(cache_key(build, facts, :poster), fn -> render(build, facts, :poster) end)
  end
end
