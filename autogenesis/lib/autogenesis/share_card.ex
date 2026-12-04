defmodule Autogenesis.ShareCard do
  @moduledoc """
  Personalized OpenGraph share cards for shared app links.

  When a `/e/<token>` or `<slug>.mimi.example` link is dropped into a chat,
  the crawler fetches `/share/card/<token>.png` and gets a 1200×630 card: the
  event's icon, its title (in the app's `title_font`), the owner's signature
  (their username in their `signature_font`), the lifecycle facts, and the
  event's own generated MOTIF as the ground. See `Autogenesis.ShareCard.Svg`
  for the layout.

  VISUAL-PLAN: an EVENT card carries no Mimi wordmark — the point of a shared
  event is the event. The generic fallback still does, since it stands in for
  Mimi itself rather than for an occasion.

  CACHING is content-addressed. The S3 key embeds a hash of every input that
  affects the pixels (title, icon, fonts, username), so a title/font/username
  change simply lands on a NEW key — no explicit invalidation, and a warm key
  is a plain S3 read. Rendering only happens on the first request for a given
  input tuple (the "lazy + cache" half of the plan; a share-time warm can call
  `png/1` ahead of the crawler).

  Everything degrades gracefully: any failure returns `{:error, _}` and the
  controller serves the generic static card instead.
  """

  require Logger

  alias Autogenesis.ShareCard.{Assets, Renderer, Svg}
  alias Autogenesis.Motif
  alias Autogenesis.Motif.{Display, Frame, Palette}
  alias Autogenesis.Accounts.User

  @default_title_font "Poppins"
  @default_sig_font "Dancing Script"
  @wordmark_font "Montserrat"

  # Must match ShareCard.Svg's canvas (its @w/@h). The motif is composed at
  # this size and drawn as the full-bleed ground under the white card.
  @canvas_w 1200
  @canvas_h 630

  # How long a request waits for a fresh card before the last good one is
  # served instead (MEDIA-AUDIT S2). Chat apps give an image a few seconds.
  @stale_after_ms 3_500

  @doc """
  PNG bytes for a build's share card, from cache or freshly rendered.
  Returns `{:ok, png}` or `{:error, reason}`.
  """
  def png(build) do
    # TEAMS-PLAN §2: the card is signed by the HOST – the team, on a team event.
    owner = Autogenesis.Teams.host_user(build)
    # FROZEN wherever it lands – a chat's preview, an email's header – so it
    # draws only what stays true (ShareCopy.lasting/2).
    facts = build |> card_facts() |> Autogenesis.ShareCopy.lasting(build)
    key = cache_key(build, owner, facts)

    # MEDIA-AUDIT S2: drawn once however many crawlers ask at once, a few at a
    # time, and – when a fresh drawing is slow – answered with the last good
    # card, because a crawler that gives up shows no preview at all.
    Autogenesis.ShareArt.cached(key, fn -> render(build, owner, facts) end,
      stale: stale_key(build),
      deadline: @stale_after_ms
    )
  end

  @doc false
  # The last card drawn for this event, whatever its inputs were.
  def stale_key(build), do: "share-cards/#{build.id}/latest.png"

  @doc """
  MEDIA-AUDIT S2 – draw this event's card and poster now, if they are not
  stored yet, so the first chat app to ask finds them made
  (`Workers.ShareArtWarm`).
  """
  def warm(build) do
    # TEAMS-PLAN §2: the card is signed by the HOST – the team, on a team event.
    owner = Autogenesis.Teams.host_user(build)
    facts = build |> card_facts() |> Autogenesis.ShareCopy.lasting(build)

    Autogenesis.ShareArt.warm(cache_key(build, owner, facts), fn -> render(build, owner, facts) end,
      stale: stale_key(build)
    )
  end

  @doc "Absolute URL for the build's card (used as og:image)."
  def image_url(build) do
    token = build.share_token || build.id
    AutogenesisWeb.Endpoint.url() <> "/share/card/#{token}.png"
  end

  # VISUAL-PLAN §2 — the header image for any email ABOUT AN EVENT.
  #
  # It cannot be the crawler route. `/share/card/` deliberately serves the
  # GENERIC brand card for anything not on the `link` or `public` rung, so a
  # crawler cannot leak a private event's title from a guessed URL — which is
  # right for a crawler and wrong here: these emails go to people the host
  # invited or who joined, and the subject line already says the event's name.
  #
  # So this is its own signed route instead. The token binds one build id, is
  # unguessable, and is NOT the share token — possession grants no access to
  # anything, only the picture of the event's own card. That distinction is the
  # point: an email client (Gmail proxies images anonymously) must be able to
  # fetch it with no credentials, so it had to be a bearer URL, and a bearer URL
  # that is also an access key would be a real leak.
  @email_image_salt "event email image v1"

  @doc """
  Signed, credential-free image URL for a build's email header.

  Takes a build or a bare id, because the callers differ: an invite has the
  struct in hand, an alert dispatch has only the id off the delivery row.
  """
  def email_image_url(%{id: id}), do: email_image_url(id)

  def email_image_url(id) when is_integer(id) do
    # `signed_at: 0` makes the token DETERMINISTIC. Phoenix.Token stamps the
    # current time by default, which would mint a different URL for the same
    # event on every send — so a mail client could never cache the image across
    # two emails about one event, and nothing downstream could be tested. The
    # timestamp buys nothing here because the token is verified with
    # `max_age: :infinity` by design (see `email_build_id/1`).
    token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @email_image_salt, id, signed_at: 0)
    AutogenesisWeb.Endpoint.url() <> "/share/email/#{token}.png"
  end

  def email_image_url(_), do: nil

  @doc """
  Resolve a signed email-header token back to a build id.

  No expiry: these emails are often opened long after they are sent, and an
  image that silently stops rendering months later is a worse failure than a
  token that outlives the event it names.
  """
  def email_build_id(token) when is_binary(token) do
    Phoenix.Token.verify(AutogenesisWeb.Endpoint, @email_image_salt, token, max_age: :infinity)
  end

  def email_build_id(_), do: {:error, :invalid}

  # ── render ──────────────────────────────────────────────────────────────────

  defp render(build, owner, facts) do
    # Make each referenced family available to resvg (best-effort; a family we
    # can't fetch falls back to a system face, never a crash).
    Assets.ensure_font(@wordmark_font, @wordmark_font)

    Renderer.render_png(Svg.render(app_assigns(build, owner, facts)))
  end

  # The lifecycle facts + pulse + accent the card draws. Public (doc false)
  # so the cache key and the tests share one source; pure apart from the
  # single Store read for the cached pulse text.
  @doc false
  def card_facts(build) do
    pulse =
      case Autogenesis.Sandbox.Store.get_raw(build.id, "pulse", nil) do
        %{"text" => t} when is_binary(t) -> t
        # HOST-PLAN §1d: no declared pulse → the RSVP headline ("12 going ·
        # 4 spots left"), platform-owned so the card is never blind.
        _ -> Autogenesis.Rsvps.headline(Autogenesis.Rsvps.counts(build.id), Map.get(build, :capacity))
      end

    build
    |> Autogenesis.ShareCopy.card_facts(pulse, Date.utc_today())
    |> Map.put(:accent, accent_of(build))
  rescue
    _ -> %{kicker: nil, chip: nil, pulse: nil, progress: nil, accent: nil}
  end

  # The page's own accent (its expanded theme's "accent"), read from the
  # stored AST. nil = brand default. Decoding is only paid at render/key
  # time, never on a list path.
  @doc false
  def accent_of(%{raw_code: json}) when is_binary(json) and json != "" do
    case Jason.decode(json) do
      {:ok, %{"theme" => %{"accent" => "#" <> hex}}} when byte_size(hex) in [3, 6] ->
        if Regex.match?(~r/^[0-9a-fA-F]+$/, hex), do: "#" <> hex, else: nil

      {:ok, %{"vibe" => vibe}} when is_binary(vibe) ->
        case Autogenesis.Vibes.expand(vibe) do
          %{"accent" => a} -> a
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  def accent_of(_), do: nil

  @doc """
  The page's EXPANDED theme block — the accent pair plus the surface family and
  mode the motif's ground tones are derived from. `accent_of/1` answers the
  same question for one field; this answers it for the whole palette.
  """
  #
  # COVER-PLAN §3: with the page's light or dark IN FORCE – a host who never
  # chose Light or Dark gets the cover's tone (`CoverTone.effective_theme/2`),
  # so every surface drawn from this draws the event the way its page does.
  def theme_of(%{raw_code: json} = build) when is_binary(json) and json != "" do
    theme =
      case Jason.decode(json) do
        {:ok, %{"theme" => theme}} when is_map(theme) ->
          theme

        {:ok, %{"vibe" => vibe}} when is_binary(vibe) ->
          Autogenesis.Vibes.expand(vibe) || %{}

        _ ->
          %{}
      end

    Autogenesis.CoverTone.effective_theme(theme, build)
  rescue
    _ -> %{}
  end

  def theme_of(_), do: %{}

  @doc """
  The face the event's name is drawn in: the heading font the host picked in
  Design (the theme's `heading_font`), else the build's own `title_font`.
  The poster, the flyer, the card and the email header drew Poppins over a
  race whose name was Teko on its page (walk, Journey 35).
  """
  def heading_font(build) do
    case theme_of(build)["heading_font"] do
      f when is_binary(f) and f != "" -> f
      _ -> Map.get(build, :title_font)
    end
  end

  # Only the fields the motif actually paints with. Deliberately not the whole
  # theme block: font/density/radius change the PAGE but never a pixel of the
  # card, and hashing them would rotate the key for nothing.
  defp theme_signature(build) do
    theme = theme_of(build)
    {theme["accent"], theme["accent2"], theme["surface"], theme["mode"], theme["cover_tint"]}
  end

  defp motif_id(build) do
    case Map.get(build, :motif) do
      %{"id" => id} -> id
      _ -> nil
    end
  end

  # The frame decides whether there is a panel at all and what the words are
  # drawn in, so it is as much a part of the image as the artwork. The motif's
  # own palette rides along: two motifs can share an id across a recolor.
  defp frame_signature(build) do
    case Map.get(build, :motif) do
      %{} = raw -> {raw["card"], raw["palette"], raw["palette_dark"]}
      _ -> nil
    end
  end

  # EVENT-IMAGE-PLAN — the variant decides whether the artwork is drawn on this
  # card at all, and the display is a glyph the size of a fifth of the face.
  # Both are the host's to change at any moment and neither is covered by the
  # motif's id, which survives a recolor and a variant switch untouched.
  defp choice_signature(build) do
    declared =
      case Map.get(build, :motif) do
        %{} = raw -> raw["display"]
        _ -> nil
      end

    {Motif.variant_for(build), Map.get(build, :motif_display), declared,
     Map.get(build, :cover_image), Autogenesis.CoverFocus.for_build(build)}
  end

  # APP card: title (in the app's title_font) + owner signature + icon, plus
  # the per-lifecycle facts (GAP-PLAN A1/A2/A3). The old "· Sat, Oct 31"
  # signature suffix is gone — the date is the kicker now.
  defp app_assigns(build, owner, facts) do
    visual = visual(build, facts[:accent])

    %{
      title: card_title(build),
      signature: signature(owner),
      title_family: resolve_family(heading_font(build), @default_title_font),
      sig_family: resolve_family(owner && owner.signature_font, @default_sig_font),
      icon_spec: Assets.icon_spec(build.icon, build.title),
      kicker: facts[:kicker],
      chip: facts[:chip],
      pulse: facts[:pulse],
      progress: facts[:progress],
      accent: facts[:accent],
      wordmark: false,
      motif: visual.markup,
      frame: visual.frame,
      display: visual.display,
      cover: visual.cover,
      # The photo's point (Sep 27 2026): the card crops it as the app does.
      cover_place: visual[:cover_place],
      # …and tints it as the app does (COVER-PLAN §5).
      cover_tint: visual[:cover_tint],
      attribution: visual.attribution
    }
  end

  # The title the card DRAWS, which is not always the title the row holds.
  #
  # A build carries the "Building…" placeholder from create until intake names
  # it a few seconds later, and a card is now rendered inside that window (the
  # wait screen watches this card assemble). "Building…" on the face of the card
  # is worse than no card, so it falls back to the person's own words — the same
  # substitution the home rail's in-flight row already makes, for the same
  # reason. NOTE the prompt does NOT need to be in the cache key: the title is,
  # and the two states have two titles, so the key rotates when the real name
  # lands. Anything else that renames the build rotates it the same way.
  @placeholders ["Building…", "Building...", "Building your page…", "Building your page..."]

  @doc false
  def card_title(build) do
    title = String.trim(to_string(build.title || ""))

    if title == "" or title in @placeholders do
      case String.trim(to_string(Map.get(build, :prompt) || "")) do
        "" -> "Untitled"
        prompt -> prompt |> String.split("\n") |> hd() |> String.trim() |> String.slice(0, 60)
      end
    else
      title
    end
  end

  # The event's artwork and its frame, resolved together — they share one
  # substitution map, so the ink the frame picks is measured against the same
  # colors the artwork is painted with.
  #
  # Any failure returns the DEFAULT frame and no artwork, which is exactly the
  # card this product shipped with. A motif is decorative; it never gets to be
  # the reason a card fails to render.
  defp visual(build, accent) do
    theme = theme_of(build)
    wash = Svg.wash(accent)
    variant = Motif.variant_for(build)

    if variant == "photo", do: photo(build, theme), else: artwork(build, theme, wash, variant)
  rescue
    e ->
      Logger.warning("Motif render failed for build #{Map.get(build, :id)}: #{inspect(e)}")
      plain(%{}, Svg.wash(accent))
  end

  # EVENT-IMAGE-PLAN §4 — the event's own picture, and the ONE frame that is
  # safe over one: full bleed with the platform's own scrim. The model does not
  # get a say here and neither does the motif, because the guarantee the card
  # makes is that its words are measured against a colour the platform chose,
  # and a photograph is not one.
  #
  # A picture that cannot be fetched is not a failure: the card falls back to
  # the event's ordinary artwork frame, which is the card it would have had.
  defp photo(build, theme) do
    url = Motif.cover_for(build)

    case Assets.cover_spec(url) do
      {:image_cover, _} = spec ->
        # Gated on the SPEC, not on the url: a picture that could not be
        # fetched is not on the card, and a mark for a picture nobody can see
        # is a credit to nothing.
        %{
          markup: nil,
          frame: Frame.photo(theme),
          display: nil,
          cover: spec,
          cover_place: Autogenesis.CoverFocus.placement(spec, build),
          cover_tint: Autogenesis.CoverTint.colours(theme),
          attribution: Autogenesis.Cover.attribution(url)
        }

      _ ->
        plain(theme, Svg.wash(accent_of(build)))
    end
  end

  defp artwork(build, theme, wash, variant) do
    case Map.get(build, :motif) do
      %{} = raw ->
        case Motif.parse(raw) do
          {:ok, spec} ->
            subs = Motif.substitutions(spec, theme)
            display = Motif.display_for(spec, build)

            %{
              markup:
                spec
                |> Motif.body_for(:card, @canvas_w, @canvas_h, variant)
                |> Motif.paint(subs),
              frame: Frame.resolve(spec["card"], subs, wash),
              # EVENT-IMAGE-PLAN §1 — the display carries a colour NAME like
              # everything else in a motif, so it resolves through the same
              # substitution map the artwork does. The card checks it for
              # legibility itself, against the ground it drew.
              display: display && Map.put(display, "color", Display.color(display, subs, nil)),
              cover: nil,
              attribution: nil
            }

          {:error, _} ->
            plain(theme, wash)
        end

      _ ->
        plain(theme, wash)
    end
  end

  # No motif, or one that would not parse: the card this product shipped with.
  defp plain(theme, wash) do
    %{
      markup: nil,
      frame: Frame.resolve(Frame.default(), Palette.resolve(theme), wash),
      display: nil,
      cover: nil,
      attribution: nil
    }
  end


  # Try the user's chosen family; on failure fall back to our default's NAME so
  # resvg can still resolve it (fetched if possible, system otherwise).
  defp resolve_family(user_family, default) do
    case Assets.ensure_font(user_family, default) do
      fam when is_binary(fam) -> fam
      _ -> Assets.ensure_font(default, default) || default
    end
  end

  defp signature(nil), do: ""

  defp signature(owner) do
    case owner.username && String.trim(to_string(owner.username)) do
      name when is_binary(name) and name != "" -> "— " <> name
      _ -> ""
    end
  end

  # ── cache key ────────────────────────────────────────────────────────────────

  # Every pixel-affecting input goes into the hash, so a change auto-rotates the
  # key and the old render is simply orphaned (harmless; cleanable later).
  defp cache_key(build, owner, facts) do
    inputs = [
      build.id,
      build.title,
      build.icon,
      build.title_font,
      heading_font(build),
      Map.get(build, :slug),
      owner && owner.username,
      owner && owner.signature_font,
      # Owner identity inputs — a name/avatar change rotates the key.
      owner && User.signature_name(owner),
      owner && owner.profile_icon_emoji,
      owner && owner.profile_icon_url,
      # Events pivot: the dated-page date rides the signature line, so a
      # lifecycle (re)classification or a moved date rotates the key.
      Map.get(build, :lifecycle),
      Map.get(build, :lifecycle_param),
      # MULTIDAY-PLAN §6: the last day draws the range, so a moved end
      # rotates the key even when nothing else on the card changed.
      Autogenesis.Occurrence.last_day_iso(build),
      # GAP-PLAN A: the resolved facts are pixels too — the cached pulse
      # text, the day-dependent chip ("3 days to go" rotates daily by
      # construction), the goal numbers, and the page's accent.
      facts[:kicker],
      facts[:chip],
      facts[:pulse],
      facts[:progress],
      facts[:accent],
      # VISUAL-PLAN: the motif paints from the WHOLE theme, not just the
      # accent, so accent2 / surface / mode are pixels now and must rotate the
      # key with it. The motif's own id covers a regenerate or a swap to a held
      # alternate. This cache is content-addressed with no invalidation path
      # other than the trailing constant below, so anything that changes the
      # image and is NOT in this list serves stale pixels forever.
      theme_signature(build),
      motif_id(build),
      frame_signature(build),
      choice_signature(build),
      "v5"
    ]

    hash =
      :sha256
      |> :crypto.hash(:erlang.term_to_binary(inputs))
      |> Base.url_encode64(padding: false)
      |> binary_part(0, 20)

    "share-cards/#{build.id}/#{hash}.png"
  end

  # ── S3 ───────────────────────────────────────────────────────────────────────
  #
  # TOTAL BY CONSTRUCTION, and the reason is worth keeping: with no credentials
  # in the environment ExAws falls back to the EC2 instance-metadata endpoint,
  # which on any machine that is not an EC2 box simply times out — and it fails
  # by EXITING a GenServer.call, not by raising, so the `rescue` that used to be
  # here caught nothing at all. The card request died with it and the client saw
  # a picture that would not load with no way to tell why. A CACHE MUST NEVER BE
  # ABLE TO TAKE THE REQUEST DOWN: a miss costs a render, a crash costs the card.
  #
  # The cooldown is the other half. That timeout is ~30 seconds, and without a
  # memory every render pays it again — so one failure stands the cache down for
  # a minute. It expires on its own, which a per-boot flag would not, so a
  # transient outage in production heals without a deploy while a laptop with no
  # AWS keys simply renders every time.
  #
  # Public (doc false) so SharePoster shares this one implementation rather than
  # keeping the second copy it used to have — the copy is how one of them ends
  # up fixed and the other does not.

  @s3_cooldown_ms 60_000

  @doc false
  def cache_get(key) do
    if s3_down?() do
      :miss
    else
      case ExAws.S3.get_object(Autogenesis.Uploads.bucket(), key) |> ExAws.request() do
        {:ok, %{body: body}} when is_binary(body) and byte_size(body) > 0 -> {:ok, body}
        _ -> :miss
      end
    end
  rescue
    e ->
      mark_s3_down("get", e)
      :miss
  catch
    :exit, reason ->
      mark_s3_down("get", reason)
      :miss
  end

  @doc false
  def cache_put(key, png) do
    if s3_down?() do
      {:error, :s3_unavailable}
    else
      ExAws.S3.put_object(Autogenesis.Uploads.bucket(), key, png, content_type: "image/png")
      |> ExAws.request()
    end
  rescue
    e ->
      mark_s3_down("put", e)
      {:error, :s3_put}
  catch
    :exit, reason ->
      mark_s3_down("put", reason)
      {:error, :s3_put}
  end

  defp s3_down? do
    case :persistent_term.get({__MODULE__, :s3_down_until}, nil) do
      until when is_integer(until) -> System.monotonic_time(:millisecond) < until
      _ -> false
    end
  end

  # One write and one log line per cooldown, not per request: persistent_term
  # writes are globally expensive and a per-request warning would bury the
  # first one, which is the only one that says anything.
  defp mark_s3_down(op, reason) do
    unless s3_down?() do
      Logger.warning(
        "ShareCard S3 #{op} failed (#{inspect(reason)}) - serving UNCACHED for " <>
          "#{div(@s3_cooldown_ms, 1000)}s. With no AWS credentials in the environment this " <>
          "is expected: every card is rendered fresh."
      )

      :persistent_term.put(
        {__MODULE__, :s3_down_until},
        System.monotonic_time(:millisecond) + @s3_cooldown_ms
      )
    end

    :ok
  end
end
