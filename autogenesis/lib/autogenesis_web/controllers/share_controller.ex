defmodule AutogenesisWeb.ShareController do
  @moduledoc """
  Crawler-facing share pages: rich link previews (OpenGraph / Twitter cards)
  for shared apps, so a link dropped into a group chat unfurls as a full card
  — title, description, branded image — instead of a blank SPA shell.

  Phoenix is the API origin; the web app is a static-hosted SPA whose HTML
  crawlers can't read (they don't execute JS). Point share-link traffic here
  at the edge — bots only, or all of it (human visitors are bounced to the
  SPA by the inline redirect below):

    • mimi.example/<handle>/<event>  →  GET <api>/share/a/:handle/:event
    • mimi.example/e/:token          →  GET <api>/e/:token  (also /share/e/:token)
    • <slug>.mimi.example/*          →  GET <api>/  with the slug host
                                          (also /share/s/:slug)

  PRIVACY: invite-only builds — and unknown addresses — render the GENERIC
  Mimi card: no title leak, and no ugly 404 preview in the chat bubble.

  SEARCH (UX-AUDIT-4 L1): every answer here is `noindex` (header and meta)
  unless the host showed the event to everyone – `AutogenesisWeb.Robots`
  holds the rule; this module only says which event an answer is about.
  """
  use AutogenesisWeb, :controller

  require Logger

  alias Autogenesis.Sandbox

  # Hosts that are never app slugs when the web origin is pointed here.
  @reserved_subdomains ~w(www api app mail admin staging dev push cdn)

  # /e/<param>: the param is a SHARE TOKEN — what links looked like before
  # events had addresses, so old shares don't rot. Legacy /e/<integer-id>
  # links resolve too, but an id never opens anything (see share_view/2).
  def by_id(conn, %{"id" => id}) do
    {build, presented?} = lookup(id)

    track_link_hit(conn, build, if(presented?, do: "token", else: "id"), presented?)
    render_share(conn, build, presented?, invite_of(conn, build))
  end

  def by_slug(conn, %{"slug" => slug}) do
    build = slug_build(slug)
    track_link_hit(conn, build, "slug", true)
    render_share(conn, build, true, invite_of(conn, build))
  end

  # /share/a/<handle>/<event> — the event's address (ADDRESS-PLAN). The edge
  # sends crawlers here; people get the app, which resolves the same pair.
  def by_address(conn, %{"handle" => handle, "path" => path}) do
    build = Autogenesis.Addresses.resolve(handle, path)
    track_link_hit(conn, build, "address", true)
    render_share(conn, build, true, invite_of(conn, build))
  end

  # UX-AUDIT-3 L1 — AN INVITATION PREVIEWS AS THE EVENT. A per-person link to
  # an invite-only event unfurled as the Mimi brand card in iMessage, WhatsApp
  # and Slack, because the no-leak rule reads the build's visibility alone.
  # But a link carrying a valid invitation code for THIS event is already
  # addressed to somebody allowed to see it, so it may show the event's card:
  # its title, date and art – never the place, which neither the card nor the
  # description carries. The code, when it is one, rides the click-through so
  # the app opens the invitation. Only while the invitation is live.
  defp invite_of(conn, %{id: build_id}) when is_integer(build_id) do
    with code when is_binary(code) and code != "" <- conn.query_params["invite"],
         normalized = code |> String.trim() |> String.upcase(),
         %{absorbed_at: nil} <- Autogenesis.Participants.get_by_claim_code(build_id, normalized) do
      normalized
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp invite_of(_conn, _build), do: nil

  # The answer an email button carried (UX-AUDIT-4 M3), from the closed three.
  defp email_answer(conn) do
    case conn.query_params["answer"] do
      a when is_binary(a) -> if a in Autogenesis.Invites.email_answers(), do: a
      _ -> nil
    end
  end

  @doc """
  What a share door may show for `build`, given whether the request came
  through an ADDRESS — the handle path, the custom address, or an /e/<token>
  link — or only through an id.

    * `:token`   – an address to an anyone-with-the-link build: the
                   personalised page, and the redirect carries the token (every
                   address resolves to it; that is what an address is).
    * `:generic` – everything else: an invite-only or hidden build, an unknown
                   address, or ANY build reached by bare id — exactly what an
                   unknown link gets.

  THE RULE: ids count up, so an id is never convertible into the join key –
  the same refusal `PublicController.resolve_token/2` makes for the JSON door.
  An address is guessable and that is fine; walking every event is not.
  """
  def share_view(build, via_address?)

  def share_view(%{visibility: "link"}, true), do: :token
  def share_view(_, _), do: :generic

  # An /e/, card or ics segment: a legacy integer id (presented nothing) or a
  # share token (a hit IS presentation – the lookup matched the stored token).
  defp lookup(raw) do
    raw = to_string(raw)

    case Integer.parse(raw) do
      {n, ""} -> {safe_get_build(n), false}
      _ -> {safe_get_build_by_token(raw), true}
    end
  end

  # GAP-PLAN D1: the server-side head of the guest funnel — a link resolved
  # here, before any client code ran. Crawlers hit this path too (that is
  # the point of it), so the row says whether the visitor looked like a bot;
  # the UA itself is never stored (Funnel rules). build_id only when the
  # link actually resolved to a shareable event.
  defp track_link_hit(conn, build, via, presented?) do
    shareable? = share_view(build, presented?) != :generic

    attrs = %{
      # indexable: the answer let a search engine keep it (UX-AUDIT-4 L1) –
      # with bot, how often crawlers meet a link-only event and are refused.
      props: %{
        "via" => via,
        "bot" => bot_ua?(conn),
        "resolved" => shareable?,
        "indexable" => shareable? and AutogenesisWeb.Robots.indexable?(build)
      },
      platform: "web"
    }

    attrs = if shareable?, do: Map.put(attrs, :build_id, build.id), else: attrs
    Autogenesis.Funnel.track("link_hit", attrs)
  rescue
    _ -> :ok
  end

  @bot_markers ~w(bot crawl spider slurp facebookexternalhit whatsapp telegram twitter slack discord preview embed skype linkedin pinterest imessage)
  @doc false
  # Public for PublicPageController's page row – one list of markers.
  def bot_ua?(conn) do
    ua = conn |> get_req_header("user-agent") |> List.first() |> to_string() |> String.downcase()
    ua == "" or Enum.any?(@bot_markers, &String.contains?(ua, &1))
  end

  # /share/card/<token>.png — the crawler-facing OG IMAGE (not the HTML page).
  # `id` is a share token or legacy integer id (with a ".png" suffix the router
  # keeps in the segment). Private/unknown builds fall back to the generic
  # brand card — same no-leak rule as the HTML share page.
  def card(conn, %{"id" => id}) do
    {build, presented?} = lookup(String.replace_suffix(to_string(id), ".png", ""))
    serve_card(conn, build, presented?)
  end

  # /share/email/<signed>.png — VISUAL-PLAN §2, the header for any email about
  # an event.
  #
  # NOT the crawler route, and deliberately NOT gated on visibility: the people
  # holding this URL were invited by the host or joined the event, and the same
  # email's subject line already carries its name. The token is a signed build
  # id rather than the share token, so it is a picture key and never an access
  # key. Anything that does not verify falls back to the generic brand card,
  # exactly like an unknown crawler link.
  def email_card(conn, %{"token" => token}) do
    build =
      with {:ok, id} <- Autogenesis.ShareCard.email_build_id(String.replace_suffix(to_string(token), ".png", "")),
           %{} = build <- safe_get_build(id) do
        build
      else
        _ -> nil
      end

    # A 200 WITH NO BYTES IS THE ONE ANSWER THIS ROUTE MUST NEVER GIVE.
    #
    # It used to: generic_card_bytes/0 answers <<>> when the brand PNG cannot
    # be read, and that went out as a 200. A client cannot tell a zero-byte
    # picture from a broken one, so the Shareables preview drew its
    # "didn't come back from the server" fallback while the server was
    # reporting success — and nothing in the log said why. Both failures are
    # now logged, and an empty body 404s.
    png =
      case build && Autogenesis.ShareCard.png(build) do
        {:ok, bytes} ->
          bytes

        other ->
          if build do
            Logger.warning(
              "share card render failed for build #{build.id} " <>
                "(#{inspect(other)}); serving the generic card"
            )
          end

          generic_card_bytes()
      end

    if png == <<>> do
      Logger.warning("no share card and no generic card at #{generic_card_path()}")
      conn |> put_status(404) |> text("Not found")
    else
      conn
      |> put_resp_content_type("image/png")
      # Short, like the shareable card: this image carries live facts (the
      # days-to-go chip rotates daily by construction), and a mail opened a week
      # later should not show last week's count.
      |> put_resp_header("cache-control", "public, max-age=900")
      |> send_resp(200, png)
    end
  end

  # /share/poster/<signed>.png - the STORY frame (1080x1920), the surface a
  # host saves and posts rather than one a crawler fetches.
  #
  # Same shape and same reasoning as the email header above: a signed BUILD ID,
  # not the share token, because whatever the host posts this to will fetch it
  # with no credentials, and a bearer URL that was also an access key would be
  # a real leak. Anything that does not verify 404s rather than falling back to
  # the generic brand card - a poster IS the event, so there is no honest
  # generic one to serve, and a silent wrong picture is worse than nothing.
  def poster(conn, %{"token" => token}) do
    build =
      with {:ok, id} <-
             Autogenesis.SharePoster.poster_build_id(
               String.replace_suffix(to_string(token), ".png", "")
             ),
           %{} = build <- safe_get_build(id) do
        build
      else
        _ -> nil
      end

    case build && Autogenesis.SharePoster.png(build) do
      {:ok, png} ->
        conn
        # Posted wherever the host likes, but searchable only by the rule.
        |> AutogenesisWeb.Robots.for_event(build)
        |> put_resp_content_type("image/png")
        # Longer than the card's 900s: a poster carries the date and the place,
        # which do not rotate daily the way the card's countdown chip does, and
        # a host who saves one wants the same picture their guests will see.
        |> put_resp_header("cache-control", "public, max-age=3600")
        |> put_resp_header(
          "content-disposition",
          ~s|inline; filename="#{Autogenesis.SharePoster.filename(build)}"|
        )
        |> send_resp(200, png)

      _ ->
        conn |> put_status(404) |> text("Not found")
    end
  end

  # /share/flyer/<poster token>-a4.png | -letter.png – MEDIA-AUDIT U3, the
  # printable flyer. The poster's own signed token with the paper named, and
  # the poster's rules: a picture key, never an access key, 404 on anything
  # that does not verify.
  def flyer(conn, %{"token" => raw}) do
    raw = to_string(raw)

    {token, format} =
      cond do
        String.ends_with?(raw, "-a4.png") -> {String.replace_suffix(raw, "-a4.png", ""), :a4}
        String.ends_with?(raw, "-letter.png") -> {String.replace_suffix(raw, "-letter.png", ""), :letter}
        true -> {nil, nil}
      end

    build =
      with true <- is_binary(token),
           {:ok, id} <- Autogenesis.SharePoster.poster_build_id(token),
           %{} = build <- safe_get_build(id) do
        build
      else
        _ -> nil
      end

    case build && Autogenesis.SharePoster.png(build, format) do
      {:ok, png} ->
        Autogenesis.Funnel.track("flyer_fetched", %{build_id: build.id, props: %{"paper" => to_string(format)}})

        conn
        |> AutogenesisWeb.Robots.for_event(build)
        |> put_resp_content_type("image/png")
        |> put_resp_header("cache-control", "public, max-age=3600")
        |> put_resp_header(
          "content-disposition",
          ~s|inline; filename="#{Autogenesis.SharePoster.filename(build, format)}"|
        )
        |> send_resp(200, png)

      _ ->
        conn |> put_status(404) |> text("Not found")
    end
  end

  # /share/ics/<token>.ics — GAP-PLAN E2, the event as a calendar entry.
  # Same no-leak rule as the card: private/unknown builds 404; an event with
  # no calendar shape (ongoing, tbd) 404s too.
  #
  # A PRIVATE EVENT'S CALENDAR IS SIGNED FOR ITS VIEWER. It has no link anyone
  # may use, so every "Add to calendar" pointed here and got a 404. A `v`
  # claim minted by `GuestPrivacy.ics_url_for/2` for somebody the event still
  # admits opens it now – the same claim that already decided the street – and
  # the response is never cached publicly, because it is one person's.
  def ics(conn, %{"id" => id} = params) do
    claim = params["v"]
    {build, presented?} = lookup(String.replace_suffix(to_string(id), ".ics", ""))
    view = share_view(build, presented?)
    signed? = view == :generic and not is_nil(build) and Autogenesis.GuestPrivacy.ics_claim_admits?(build, claim)

    ics =
      if view != :generic or signed? do
        Autogenesis.EventIcs.render(build,
          url: Autogenesis.Addresses.url_for(build),
          description:
            Autogenesis.ShareCopy.description(build, cached_pulse(build), Date.utc_today(),
              pitch: cached_pitch(build)
            ),
          # Guest privacy: the street only for a signed, admitted viewer.
          full_location: Autogenesis.GuestPrivacy.ics_claim_allows?(build, claim),
          # VIRTUAL-PLAN §1: and the join link only for one who has ANSWERED,
          # which is a rung past being admitted to the street. Resolved through
          # Channel so the floor lives in one place; nil for an unsigned or
          # unanswered download, which is most of them.
          join_url:
            Autogenesis.Channel.link_for(
              build,
              Autogenesis.GuestPrivacy.ics_claim_key(build, claim)
            ),
          # The itinerary is the Agenda: the page's declared schedule rides along.
          agenda: Autogenesis.Agenda.items(build)
        )
      end

    case ics do
      nil ->
        send_resp(conn, 404, "")

      text ->
        conn
        |> put_resp_content_type("text/calendar")
        |> put_resp_header(
          "content-disposition",
          ~s|attachment; filename="#{Autogenesis.EventIcs.filename(build)}"|
        )
        |> put_resp_header("cache-control", if(signed?, do: "private, max-age=900", else: "public, max-age=900"))
        |> send_resp(200, text)
    end
  end

  # Host-based root — <slug>.mimi.example routed wholesale to Phoenix. A
  # non-slug host (the API apex itself) gets the generic brand card.
  def root(conn, _params) do
    case slug_from_host(conn.host) do
      nil -> render_share(conn, nil, false, nil)
      slug -> slug_share(conn, slug)
    end
  end

  @doc """
  EVENT-PAGE-PLAN §1 — THE EVENT'S HEAD, for the app's own page.

  A person who opens an event address gets the app's `index.html` straight
  from the edge, and the edge stitches THIS into its `<head>` (an nginx SSI
  include, `/__event_head`). It carries three things the app would otherwise
  wait for:

    * the link-preview tags, in the SAME words the crawler page writes
      (`share_meta/4`) – so one document serves people and crawlers alike and
      the preview can never describe a different event from the page;
    * `window.__mimiEvent.resolved` – the address already resolved, exactly
      what `/api/v1/public/resolve*` answers, so the app skips that round trip;
    * `window.__mimiEvent.splash` – the event's title, day and colours (and
      the host's picture when the top of the page is their photo), so the
      loading screen is the event's rather than Mimi's.

  The same no-leak rule as every share door: an invite-only event without a
  live code, or an unknown address, gets the plain Mimi head. A released
  custom address that still reaches its memory sends the browser on before
  the app is even fetched.

  The original request arrives in headers the edge sets (`x-original-uri`,
  `x-original-host`); `uri` / `host` params stand in for them in tests.
  """
  def head(conn, params) do
    uri = conn |> get_req_header("x-original-uri") |> List.first() || params["uri"] || "/"
    host = conn |> get_req_header("x-original-host") |> List.first() || params["host"] || ""
    %URI{path: path, query: query} = URI.parse(to_string(uri))
    # invite_of/2 and email_answer/1 read the ORIGINAL link's query.
    conn = %{conn | query_params: URI.decode_query(query || "")}

    {build, presented?, via, resolved} = locate_event(host, path || "/")

    if build, do: track_link_hit(conn, build, via, presented?)

    %{conn: conn, view: view, title: title, description: description, canonical: canonical, image: image} =
      share_meta(conn, build, presented?, invite_of(conn, build))

    bot? = bot_ua?(conn)
    if resolved && not bot?, do: track_inline_resolve(via, build, resolved)

    data = %{
      "view" => Atom.to_string(view),
      "resolved" => resolved,
      "splash" => if(view != :generic, do: splash_of(build))
    }

    moved =
      case resolved do
        %{"moved" => true, "url" => "http" <> _ = to} when not bot? ->
          "<script>window.location.replace(#{Jason.encode!(to, escape: :html_safe)});</script>\n"

        _ ->
          ""
      end

    theme = if view != :generic, do: get_in(data, ["splash", "bg"]), else: nil

    html =
      moved <>
        meta_tags(conn, title, description, canonical, image) <>
        if(theme, do: ~s|<meta name="theme-color" content="#{html_escape(theme)}">\n|, else: "") <>
        "<script>window.__mimiEvent=#{Jason.encode!(data, escape: :html_safe)};</script>\n"

    conn
    |> put_resp_content_type("text/html")
    # One person's arrival (an invitation code rides the query), and live
    # facts: never cached anywhere.
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, html)
  end

  # {build, presented?, via, resolved} for the address a person opened. The
  # three doors are the edge's three: a custom address (host), /e/<token>, and
  # /<handle>/<event>. `resolved` is byte-for-byte what the app's resolve call
  # answers for the same address (PublicController), nil for nothing there.
  defp locate_event(host, path) do
    segments = String.split(path, "/", trim: true)

    case {slug_from_host(to_string(host)), segments} do
      {slug, _} when is_binary(slug) ->
        case slug_build(slug) do
          %{visibility: v} = build when v != "hidden" ->
            {build, true, "slug", AutogenesisWeb.PublicController.address_payload(build)}

          _ ->
            case Autogenesis.PublicMemories.held_build(slug) do
              %{visibility: v} = build when v != "hidden" ->
                {build, true, "slug", Map.put(AutogenesisWeb.PublicController.address_payload(build), "moved", true)}

              _ ->
                {nil, false, "slug", nil}
            end
        end

      {nil, ["e", key]} ->
        case lookup(key) do
          # A legacy id resolves to its id and nothing more – never the join key.
          {%{id: id} = build, false} -> {build, false, "id", %{"build_id" => id}}
          {%{id: id} = build, true} -> {build, true, "token", %{"build_id" => id, "share_token" => key}}
          _ -> {nil, false, "token", nil}
        end

      {nil, [handle, event]} ->
        case Autogenesis.Addresses.resolve(handle, event) do
          %{} = build -> {build, true, "address", AutogenesisWeb.PublicController.address_payload(build)}
          _ -> {nil, false, "address", nil}
        end

      _ ->
        {nil, false, "other", nil}
    end
  rescue
    _ -> {nil, false, "other", nil}
  end

  # What the loading screen shows while the app arrives: the event's name, its
  # day, and its colours – the accent the page opens on and the ink that reads
  # on it (`PublicPages.css/1`, the same roles the host page and the embeds
  # wear). Its picture: the host's photo when the top of the page IS their
  # photo, and otherwise the event's own drawing (owner, Sep 25 2026 – the
  # same card the home and the app's own loading screen draw,
  # `Archive.card_svg/1`). The drawing is a few KB of SVG the browser shows as
  # an image, so it can never run anything.
  #
  # THE BACKDROP (owner, Sep 28 2026): the picture sits whole at its own shape
  # – the one the event page draws it at (`Motif.cover_aspect/1`) – over a
  # blur of itself, beside what the event is. So the splash also carries that
  # shape, and the place: the venue NAME, "Online", or nothing – the one line
  # the rail may carry because it survives every gate (`Place.line/1`). An
  # unset place is the host's to fix and says nothing to a person waiting.
  defp splash_of(build) do
    vars = Autogenesis.PublicPages.css(Autogenesis.ShareCard.theme_of(build)).vars

    when_line =
      if Map.get(build, :cancelled_at),
        do: "Called off",
        else: Autogenesis.ShareCopy.when_phrase(build)

    image = Autogenesis.Motif.artwork(build)["cover_image"]
    art = if(is_binary(image) and image != "", do: nil, else: Autogenesis.Archive.card_svg(build))

    # A called-off event says so on its when line and nothing else.
    where =
      case !Map.get(build, :cancelled_at) && Autogenesis.Place.line(build) do
        line when is_binary(line) -> if(line == Autogenesis.Place.unset(), do: nil, else: line)
        _ -> nil
      end

    %{
      "title" => to_string(Map.get(build, :title) || ""),
      "when" => to_string(when_line || ""),
      "where" => where,
      "image" => image,
      "aspect" => if(is_binary(image) and image != "", do: Autogenesis.Motif.cover_aspect(build)),
      # The photo's light or dark, once a host's app has read it (COVER-PLAN
      # §3): the page uses it rather than reading the picture itself.
      "tone" => if(is_binary(image) and image == Autogenesis.Motif.cover_for(build), do: Autogenesis.CoverTone.tone_for(build)),
      # COVER-PLAN §5: the photo's point and zoom, and its tint, so the
      # loading screen draws it the way the page does.
      "focus" => if(is_binary(image) and image != "", do: Autogenesis.CoverFocus.for_build(build)),
      "tint" => if(is_binary(image) and image != "", do: Autogenesis.CoverTint.colours(Autogenesis.ShareCard.theme_of(build))),
      "art" => art,
      # The ground the drawing sits on – the one the home card gives it
      # (`Archive.art/1`'s `surface`), so the two look like one drawing.
      "surface" => if(art, do: Autogenesis.Motif.Palette.resolve(Autogenesis.ShareCard.theme_of(build))["surface"]),
      "bg" => vars["--sky"],
      "ink" => vars["--onsky"]
    }
  rescue
    _ -> nil
  end

  # The app used to count its own resolve (`address_resolved`, PublicController);
  # an address answered here never makes that call, so the row is written here
  # instead, marked `inline` – people only, like the app's.
  defp track_inline_resolve(via, build, resolved) do
    Autogenesis.Funnel.track("address_resolved", %{
      build_id: build.id,
      platform: "web",
      props: %{
        "via" => via,
        "resolved" => true,
        "current" => resolved["moved"] != true,
        "inline" => true
      }
    })
  rescue
    _ -> :ok
  end

  defp slug_share(conn, slug) do
    build = slug_build(slug)
    track_link_hit(conn, build, "slug", true)
    render_share(conn, build, true, invite_of(conn, build))
  end

  defp slug_build(slug) do
    Sandbox.get_build_by_slug(slug)
  rescue
    _ -> nil
  end

  defp safe_get_build(id) do
    try do
      Sandbox.get_build!(id)
    rescue
      _ -> nil
    end
  end

  defp safe_get_build_by_token(token) do
    try do
      Sandbox.get_build_by_token(token)
    rescue
      _ -> nil
    end
  end

  # ==========================================================================
  # RENDER
  # ==========================================================================

  defp render_share(conn, build, presented?, invite) do
    %{conn: conn, title: title, description: description, dest: dest, canonical: canonical, image: image} =
      share_meta(conn, build, presented?, invite)

    t = html_escape(title)
    d = html_escape(description)
    u = html_escape(dest)

    html = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      #{meta_tags(conn, title, description, canonical, image)}
      <meta name="theme-color" content="#87CEEB">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <script>window.location.replace(#{Jason.encode!(dest)});</script>
      <style>
        body { margin:0; font-family: system-ui, sans-serif; background:#87CEEB;
               min-height:100vh; display:flex; align-items:center; justify-content:center; }
        .card { background:#fff; border-radius:16px; padding:40px 48px; text-align:center;
                box-shadow:0 8px 32px rgba(0,0,0,.12); max-width:420px; }
        h1 { margin:0 0 8px; font-size:26px; }
        p  { margin:0 0 20px; color:#556; font-size:15px; line-height:1.4; }
        a  { display:inline-block; background:#87CEEB; color:#fff; text-decoration:none;
             padding:12px 28px; border-radius:10px; font-weight:600; }
      </style>
    </head>
    <body>
      <div class="card">
        <h1>#{t}</h1>
        <p>#{d}</p>
        <a href="#{u}">Open</a>
      </div>
    </body>
    </html>
    """

    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header("cache-control", "public, max-age=300")
    |> send_resp(200, html)
  end

  # What a share door says about `build`: which view it may show, the title,
  # description, picture and address it names, and where a person who clicks
  # through lands. ONE reading for both doors – this crawler page and the
  # event head the edge stitches into the app's own page (`head/2`) – so a
  # link preview and the page a person opens can never describe two events.
  defp share_meta(conn, build, presented?, invite) do
    # Only an anyone-with-the-link build reached by an address is shareable;
    # invite-only, hidden and bare ids are not – see share_view/2. A live
    # invitation code for this build is the one exception (UX-AUDIT-3 L1).
    view =
      case share_view(build, presented?) do
        :generic when is_binary(invite) -> :invited
        v -> v
      end

    shareable? = view != :generic

    # UX-AUDIT-4 L1: out of search unless the host put the event on their
    # public page. The router already said noindex; only an event's own card
    # at its address may lift it – an invitation link is one person's, and the
    # generic card is not the event at all. The Open Graph tags below are
    # untouched: unfurlers do not read robots directives.
    conn = if view == :token, do: AutogenesisWeb.Robots.for_event(conn, build), else: conn

    {title, description} =
      if shareable? do
        icon = to_string(Map.get(build, :icon) || "")
        prefix = if emoji?(icon), do: icon <> " ", else: ""

        # GAP-PLAN A: the description is per time shape and carries the
        # page's pulse (same source as the card, so the preview never
        # contradicts its own image). Vocabulary: "event", never "app".
        {prefix <> to_string(Map.get(build, :title) || "Mimi"),
         Autogenesis.ShareCopy.description(build, cached_pulse(build), Date.utc_today(),
           pitch: cached_pitch(build)
         )}
      else
        {"Mimi", "Create a custom event page for anything you're planning – and run it together, live."}
      end

    # Where a HUMAN who clicks through lands: the /e/ PATH, which the edge
    # serves as the app itself (EVENT-PAGE-PLAN §1). It used to be the
    # /#/e/ hash route, because the edge sent crawlers on a path back here and
    # a crawler running this script would have looped; the edge no longer
    # sends anyone here, and nothing after a `#` ever reaches a server.
    #
    # UX-AUDIT-4 M3: a guest's own code and the answer they tapped in the
    # email ride the click-through too, on a link event as on an invitation –
    # otherwise a person who lands here arrives as a stranger with nothing
    # picked. The answer only ever travels WITH a code: it has to land on
    # somebody's own place.
    carry =
      case {invite, email_answer(conn)} do
        {code, answer} when is_binary(code) and is_binary(answer) -> "?invite=#{code}&answer=#{answer}"
        {code, _} when is_binary(code) -> "?invite=#{code}"
        _ -> ""
      end

    dest =
      case view do
        :token -> web_base() <> "/e/#{Map.get(build, :share_token) || Map.get(build, :id)}" <> carry
        # The invitation opens by its code; the id alone opens nothing.
        :invited -> web_base() <> "/e/#{build.id}" <> carry
        :generic -> web_base()
      end

    # The address the preview NAMES (og:url) is the event's own, so a chat
    # that dedupes by it shows one card for one event.
    canonical =
      case view do
        :token ->
          case Autogenesis.Addresses.url_for(build) do
            u when is_binary(u) and u != "" -> u
            _ -> dest
          end

        # Not the event's address: an invite-only event's address opens
        # nothing to anyone without a code, so the preview names this link.
        _ ->
          dest
      end

    %{
      conn: conn,
      view: view,
      title: title,
      description: description,
      dest: dest,
      canonical: canonical,
      image: share_image(view, build)
    }
  end

  # Personalized card for shareable builds; generic brand card otherwise (no
  # title/identity leak on invite-only or unknown links).
  #
  # AN INVITATION'S PICTURE IS THE SIGNED ONE. `/share/card/<token>` answers
  # share_view/2, which is :generic for every invite-only event – so an
  # invitation link used to unfurl with the event's own title over Mimi's brand
  # card. The email header's signed URL draws the same card and grants nothing:
  # it is a picture key, never an access key (`ShareCard.email_image_url/1`).
  defp share_image(:token, build), do: Autogenesis.ShareCard.image_url(build)
  defp share_image(:invited, build), do: Autogenesis.ShareCard.email_image_url(build)
  defp share_image(:generic, _build), do: url(~p"/images/share-card.png")

  # The head tags every share door writes, in the view's own words.
  defp meta_tags(conn, title, description, canonical, image) do
    t = html_escape(title)
    d = html_escape(description)
    c = html_escape(canonical)
    i = html_escape(image)

    """
    <title>#{t}</title>
      #{AutogenesisWeb.Robots.meta(conn)}
      <meta name="description" content="#{d}">
      <meta property="og:type" content="website">
      <meta property="og:site_name" content="Mimi">
      <meta property="og:title" content="#{t}">
      <meta property="og:description" content="#{d}">
      <meta property="og:image" content="#{i}">
      <meta property="og:image:width" content="1200">
      <meta property="og:image:height" content="630">
      <meta property="og:url" content="#{c}">
      <link rel="canonical" href="#{c}">
      <meta name="twitter:card" content="summary_large_image">
      <meta name="twitter:title" content="#{t}">
      <meta name="twitter:description" content="#{d}">
      <meta name="twitter:image" content="#{i}">
    """
  end

  defp serve_card(conn, build, presented?) do
    # Same rule as the page: the picture carries the title and the date, so
    # an invite-only build, a hidden one or a bare id gets the brand card.
    shareable? = share_view(build, presented?) != :generic

    png =
      with true <- shareable?,
           {:ok, bytes} <- Autogenesis.ShareCard.png(build) do
        bytes
      else
        _ -> generic_card_bytes()
      end

    # GAP-PLAN A2: the card now carries live facts (pulse, days-to-go), so
    # crawler staleness is bounded HERE — a short TTL on a shareable card —
    # rather than by S3 invalidation (the S3 key is content-addressed and
    # rotates on its own). The generic brand card can stay cached for a day.
    ttl = if shareable?, do: 900, else: 86_400

    # The picture carries what the page does, so it follows the page's rule
    # (AutogenesisWeb.Robots): an image search keeps only an everyone event's.
    conn = if shareable?, do: AutogenesisWeb.Robots.for_event(conn, build), else: conn

    conn
    |> put_resp_content_type("image/png")
    |> put_resp_header("cache-control", "public, max-age=#{ttl}")
    |> send_resp(200, png)
  end

  # FACTS-HANDOFF §2: the event's own line, resolved HERE for the same reason
  # the pulse is — ShareCopy is pure over a build map and reads no store. Same
  # rescue, and for the same reason: a link preview is not worth an exception.
  defp cached_pitch(build) do
    Autogenesis.Pitch.of(build)
  rescue
    _ -> nil
  end

  defp cached_pulse(build) do
    case Autogenesis.Sandbox.Store.get_raw(build.id, "pulse", nil) do
      %{"text" => t} when is_binary(t) -> t
      # HOST-PLAN §1d: fall back to the RSVP headline when no pulse is declared.
      _ -> Autogenesis.Rsvps.headline(Autogenesis.Rsvps.counts(build.id), Map.get(build, :capacity))
    end
  rescue
    _ -> nil
  end

  defp generic_card_bytes do
    case File.read(generic_card_path()) do
      {:ok, bytes} -> bytes
      _ -> <<>>
    end
  end

  # Named so the warning can PRINT it. In dev on Windows this resolves under
  # _build, not priv/ — Mix copies priv rather than symlinking it there, so a
  # PNG added to priv/static after the last compile is not necessarily the one
  # this reads.
  defp generic_card_path do
    Path.join(to_string(:code.priv_dir(:autogenesis)), "static/images/share-card.png")
  end

  # ==========================================================================
  # HELPERS
  # ==========================================================================

  # Build icons are either an emoji or a "hero-*" icon name; only a real emoji
  # belongs in the preview title.
  defp emoji?(icon) do
    icon != "" and not String.starts_with?(icon, "hero-") and
      not Regex.match?(~r/^[\x00-\x7F]+$/, icon)
  end

  defp html_escape(s), do: Plug.HTML.html_escape(to_string(s))

  defp web_base do
    Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")
  end

  # "<slug>.mimi.example" -> "slug"; the apex, reserved subdomains, multi-level
  # hosts, and foreign hosts (the API's own domain) -> nil.
  defp slug_from_host(host) do
    apex = URI.parse(web_base()).host || "localhost"

    cond do
      host in [nil, "", apex] ->
        nil

      not String.ends_with?(host, "." <> apex) ->
        nil

      true ->
        sub = String.slice(host, 0, String.length(host) - String.length(apex) - 1)

        if sub == "" or String.contains?(sub, ".") or sub in @reserved_subdomains,
          do: nil,
          else: sub
    end
  end
end
