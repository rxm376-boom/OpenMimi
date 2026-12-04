defmodule Autogenesis.PublicPage do
  @moduledoc """
  A HOST'S PUBLIC FACE (PUBLIC-PAGE-PLAN, Sep 18 2026).

  The owner's ICP is a small-business host with no technical team – a
  restaurant with a trivia night every Thursday, a teacher, a coordinator
  running three clubs. They need two things the in-app person card could
  never give them, because that card only opens for people who already know
  the host:

    * a link for an Instagram bio – `mimi.example/<handle>`, THE PAGE;
    * their events on their own website, set up once and current for ever –
      THE EMBEDS: every public event (`kind: :all`), or one event (`:one`),
      because a club with its own site wants that club and nothing else.

  One renderer draws all three frames, so they look alike and a design change
  lands everywhere. Server-drawn HTML on purpose: the page is the first thing
  a stranger from Instagram sees, it has to open instantly in an in-app
  browser, and a crawler has to be able to read it.

  ## What it may show

  Nothing here widens access. Every event row is an anyone-with-the-link
  event the host put on their public page (`share_with` "everyone",
  `Sandbox.list_public_events/1`), and anybody with its address could already
  open it. The host's name, photo and socials are the facets that are
  already public on every event they host (`CapabilityPolicy`'s owner
  public-fill).

  THE PAGE EXISTS ONLY WHEN THE HOST SWITCHED IT ON (`on?/1`, owner, Sep 27
  2026). It used to exist for anybody who hosted one anyone-with-the-link
  event – which is nearly everybody, since that is the usual setting – so a
  friend throwing a party had their name, photo, socials and a strangers'
  sign-up form on the open internet without ever asking for it. The page is
  mostly for businesses and clubs; everyone else wants the in-app profile.
  Memories are the ones the host HOSTED and shows on their profile – a
  stranger's page never says which events somebody went to as a guest.

  A one-event embed does not need "everyone": putting an event on your own
  website is already the host choosing to show it. It still draws only an
  anyone-with-the-link event, and says nothing about one that has since gone
  invite-only or hidden.

  This is not My Page (CLEANUP-PLAN §10). That was a generated page per
  person; this is a list the platform draws, with no tree in it.
  """

  import Ecto.Query, warn: false

  alias Autogenesis.{Addresses, Repo, Sandbox, ShareCopy}
  alias Autogenesis.Accounts.User
  alias Autogenesis.Sandbox.Build

  @go_salt "public event go v1"
  @embed_salt "event embed v1"
  @socials ~w(instagram tiktok twitter linkedin)

  # ── who ────────────────────────────────────────────────────────────────────

  @doc """
  The host at `/<handle>`: `{:ok, user, current?}`, or `:none` for nobody –
  an unknown handle, or a host whose page is switched off.
  """
  def host(handle) do
    with {id, current?} <- Addresses.host_at(handle),
         %User{} = user <- Repo.get(User, id),
         true <- on?(id) do
      {:ok, user, current?}
    else
      _ -> :none
    end
  rescue
    _ -> :none
  end

  @doc "Is this person's public page switched on? (`PublicPages.on?/1`)"
  def on?(user_id), do: Autogenesis.PublicPages.on?(user_id)

  @doc "The name a stranger sees: the signature name, else the handle."
  def name(%User{} = user), do: User.signature_name(user)

  # ── what ───────────────────────────────────────────────────────────────────

  @doc """
  The host's public events as rows the frames draw, in the host's order –
  pinned first (`PublicPages.order/2`), then soonest first.
  """
  def rows(%User{id: id} = user, from, settings \\ nil) do
    settings = settings || Autogenesis.PublicPages.get(id)
    handle = Addresses.handle_for(id) || user.username
    word = get_in(settings, ["words", "button"])

    id
    |> Sandbox.list_public_events()
    |> Autogenesis.PublicPages.order(settings)
    |> Enum.map(&row(&1, from, handle, word))
  end

  @doc """
  One event as a row: `from` is where a tap came from (page | all | one), and
  `button_word` the host's own word for the button, when they wrote one.
  """
  def row(%Build{} = build, from, handle \\ nil, button_word \\ nil) do
    facts = safe(fn -> Autogenesis.ShareCard.card_facts(build) end, %{})

    %{
      id: build.id,
      title: title(build),
      kicker: Map.get(facts, :kicker),
      chip: Map.get(facts, :chip),
      pulse: public_pulse(Map.get(facts, :pulse)),
      details: safe(fn -> ShareCopy.details_line(build) end, nil),
      pitch: safe(fn -> Autogenesis.Pitch.of(build) end, nil),
      image: image(build),
      url: Addresses.url_for(build, handle),
      go: go_url(build, from),
      button: if(is_binary(button_word) and button_word != "", do: button_word, else: button(build))
    }
  end

  @doc """
  The pulse as a STRANGER reads it (WALK-LOG journey 6, note 10). A zero is a
  fact to the host and a verdict to everyone else: Book Club's card said "0
  going · 0 checked in", which on a public page reads as "nobody is coming".
  Each " · " part that leads with a zero count is dropped, and a pulse left
  with none is nil – the card then has no count line at all, rather than a
  bare one. The host's own surfaces (rail, desk, share preview) keep the
  zeros; only the public page and its two embeds come through here.
  """
  def public_pulse(pulse) when is_binary(pulse) do
    case pulse |> String.split(" · ") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "" or zero_part?(&1))) do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  def public_pulse(_), do: nil

  # "0 going", "0 of 20 claimed", "$0 raised", "£0 of £2,000" – one optional
  # currency mark, then a zero that is not the start of a longer number
  # ("0.5 miles", "05:00" stay).
  defp zero_part?(part), do: Regex.match?(~r/^[^\p{L}\p{N}\s]?0(?![\d.,:])/u, part)

  @doc """
  The memories on the host's public page: past events they HOSTED and show
  on their profile (`PublicMemories.shown?/3`), newest first.
  """
  def memories(%User{id: id} = user) do
    handle = Addresses.handle_for(id) || user.username

    # TEAMS-PLAN §2: a team was at none of its events, so its memories are
    # the public ones it hosted; a person's are theirs, not their teams'.
    if Autogenesis.Teams.team?(user) do
      from(b in Build, where: b.team_id == ^id and is_nil(b.cancelled_at), order_by: [desc: b.updated_at], limit: 60)
      |> Autogenesis.Repo.all()
      |> Enum.filter(&Autogenesis.PublicMemories.listed?/1)
    else
      id
      |> Autogenesis.PublicMemories.candidates()
      |> Enum.filter(&(&1.owner_id == id and is_nil(&1.team_id) and Autogenesis.PublicMemories.shown?(&1, id)))
    end
    |> Enum.take(12)
    |> Enum.map(fn b ->
      tile = Autogenesis.PublicMemories.tile(b)
      Map.merge(tile, %{"url" => Addresses.url_for(b, handle), "go" => go_url(b, "page")})
    end)
  rescue
    _ -> []
  end

  @doc """
  What a one-event embed shows, as `{state, build}`:

    * `:live`     – coming up (a club always shows its next round)
    * `:memory`   – it happened and its memory is public
    * `:happened` – it happened, and its memory is kept for the people who went
    * `:off`      – called off
    * `:closed`   – not anyone-with-the-link (any more): nothing about it
  """
  def event_state(%Build{visibility: "link"} = build) do
    cond do
      not is_nil(build.cancelled_at) -> {:off, build}
      Autogenesis.Memberships.happened?(build) and Autogenesis.PublicMemories.public?(build) -> {:memory, build}
      Autogenesis.Memberships.happened?(build) -> {:happened, build}
      true -> {:live, build}
    end
  end

  def event_state(_), do: {:closed, nil}

  @doc """
  What the host's own Profile settings draw (`public_page` / `set_public_page`
  on the user channel, and the Ask Mimi card's reply): the address, the embed
  code, the events on the page in the page's order with which are pinned,
  and every setting with the words' defaults beside them.
  """
  def for_owner(%User{id: user_id} = user) do
    settings = Autogenesis.PublicPages.get(user_id)
    has_page = settings["enabled"] == true
    handle = if has_page, do: Addresses.handle_for(user_id), else: nil
    pins = settings["pins"]

    events =
      user_id
      |> Sandbox.list_public_events()
      |> Autogenesis.PublicPages.order(settings)
      |> Enum.map(
        &%{"id" => &1.id, "title" => &1.title || "Untitled event", "icon" => &1.icon || "", "pinned" => &1.id in pins}
      )

    %{
      # The switch (the page exists exactly when it is on).
      "has_page" => has_page,
      "handle" => handle || "",
      "url" => if(handle, do: Addresses.page_url(handle), else: ""),
      "embed_code" => if(has_page, do: embed_code(:all, user), else: ""),
      "embed_preview" => if(handle, do: embed_all_src(handle), else: ""),
      # Customize's preview of the page, straight from the server that draws
      # it. `url` is the address people share, which reaches this page only
      # through the web server's forwarding – so a preview built on it showed
      # the app's own home wherever that forwarding is not in front (WALK-LOG
      # journey 6).
      "page_preview" => if(handle, do: page_src(handle), else: ""),
      "events" => events,
      "settings" => settings,
      "word_defaults" => Autogenesis.PublicPages.word_defaults()
    }
  end

  # ── the links ──────────────────────────────────────────────────────────────

  @doc "Where the page, and the all-events embed, live."
  def embed_all_src(handle), do: api() <> "/embed/host/" <> handle

  @doc "The page itself, on the server that draws it (Customize's preview)."
  def page_src(handle), do: api() <> "/p/" <> handle

  @doc "The one-event embed's frame. A signed id, so a renamed event keeps its embed."
  def embed_one_src(%{id: id}), do: embed_one_src(id)

  def embed_one_src(id) when is_integer(id) do
    api() <> "/embed/event/" <> Phoenix.Token.sign(AutogenesisWeb.Endpoint, @embed_salt, id, signed_at: 0)
  end

  def embed_build_id(token) when is_binary(token) do
    Phoenix.Token.verify(AutogenesisWeb.Endpoint, @embed_salt, token, max_age: :infinity)
  end

  def embed_build_id(_), do: {:error, :invalid}

  @doc """
  The code a host pastes: the frame, plus a one-line script that fits the
  frame's height to its content. A builder that strips scripts still shows
  the frame at its minimum height, scrolling inside.

  It decides NOTHING but the window (PUBLIC-PAGE-PLAN part 2): the width cap,
  the look, the words, the order and the layout all live in the page the
  frame loads, so the host changes them in Mimi and never pastes again.
  """
  def embed_code(:all, %User{} = user) do
    handle = Addresses.handle_for(user.id) || user.username
    frame(embed_all_src(handle), "Events by #{name(user)}", 480)
  end

  def embed_code(:one, %Build{} = build), do: frame(embed_one_src(build), title(build), 420)

  defp frame(src, title, min) do
    ~s|<iframe src="#{esc(src)}" title="#{esc(title)}" loading="lazy" | <>
      ~s|style="width:100%;min-height:#{min}px;border:0;display:block" | <>
      ~s|data-mimi-embed></iframe><script async src="#{esc(api())}/embed.js"></script>|
  end

  @doc "A signed tap-through to the event: counted, then sent to its address."
  def go_url(%{id: id}, from) when is_integer(id) do
    token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @go_salt, id, signed_at: 0)
    api() <> "/share/go/" <> token <> "?f=" <> URI.encode_www_form(to_string(from))
  end

  def go_build_id(token) when is_binary(token) do
    Phoenix.Token.verify(AutogenesisWeb.Endpoint, @go_salt, token, max_age: :infinity)
  end

  def go_build_id(_), do: {:error, :invalid}

  # ── the frames ─────────────────────────────────────────────────────────────

  @doc """
  mimi.example/<handle>, in the host's look, words and layout (`settings`
  is `PublicPages.get/1`; read here when not handed in).
  """
  def page_html(%User{} = user, rows, memories, settings \\ nil) do
    settings = settings || Autogenesis.PublicPages.get(user.id)
    look = Autogenesis.PublicPages.css(settings["theme"])
    layout = settings["layout"]
    w = &Autogenesis.PublicPages.word(settings, &1)
    name = name(user)
    handle = Addresses.handle_for(user.id) || user.username
    canonical = Addresses.page_url(handle)

    desc =
      case {w.("tagline"), rows} do
        {t, _} when t != "" -> t
        {_, []} -> "#{name} on Mimi."
        {_, [_]} -> "#{name} has 1 event coming up. Open it and join in – no install, nothing to sign up for."
        {_, _} -> "#{name} has #{length(rows)} events coming up. Open one and join in – no install, nothing to sign up for."
      end

    og_image =
      case rows do
        [%{image: img} | _] -> img
        _ -> avatar(user) || AutogenesisWeb.Endpoint.url() <> "/images/share-card.png"
      end

    events =
      case rows do
        [] -> ~s|<p class="empty">#{esc(w.("empty"))}</p>|
        _ -> list_html(rows, layout, false)
      end

    mem =
      if memories == [] or layout["memories"] == false do
        ""
      else
        ~s|<h2>#{esc(w.("memories_title"))}</h2><div class="mems">| <>
          Enum.map_join(memories, "", &memory_tile/1) <> "</div>"
      end

    tagline =
      case w.("tagline") do
        "" -> ""
        t -> ~s|<p class="tagline">#{esc(t)}</p>|
      end

    photo = if look.image, do: " photo", else: ""

    head(name, desc, og_image, canonical, look) <>
      """
      <body class="page#{photo}">
      <main>
        <header class="host">
          #{avatar_html(user)}
          <h1>#{esc(name)}</h1>
          #{tagline}
          #{socials_html(user)}
        </header>
        <h2>#{esc(w.("events_title"))}</h2>
        #{events}
        #{follow_html(handle, name)}
        #{mem}
        <footer><a href="#{esc(web())}">Plan yours on Mimi</a></footer>
      </main>
      </body></html>
      """
  end

  # UX-AUDIT-6 H1: "tell me about their next one", for a stranger who found
  # the host on Instagram. A plain form, so it works in any in-app browser
  # with nothing loaded; the address follows only once it confirms
  # (`HostAudience.request_follow/3`), because anybody can type anybody's.
  defp follow_html(handle, name) when is_binary(handle) and handle != "" do
    """
    <form class="follow" method="post" action="#{esc(api())}/p/#{esc(handle)}/follow">
      <label for="follow-email">Hear about #{esc(name)}'s new events</label>
      <div class="row">
        <input id="follow-email" type="email" name="email" required autocomplete="email" placeholder="you@example.com" />
        <button class="btn" type="submit">Tell me</button>
      </div>
    </form>
    """
  end

  defp follow_html(_, _), do: ""

  @doc """
  The all-events embed, in the host's look and layout: cards or a list,
  pictures or not, as many as they chose, on a card or see-through.
  """
  def embed_all_html(%User{} = user, rows, settings \\ nil) do
    settings = settings || Autogenesis.PublicPages.get(user.id)
    look = Autogenesis.PublicPages.css(settings["theme"])
    layout = settings["layout"]

    rows =
      case layout["count"] do
        n when is_integer(n) and n > 0 -> Enum.take(rows, n)
        _ -> rows
      end

    body =
      case rows do
        [] -> ~s|<p class="empty">#{esc(Autogenesis.PublicPages.word(settings, "empty"))}</p>|
        _ -> list_html(rows, layout, true)
      end

    ground = if layout["background"] == "clear", do: "clear", else: "ground"

    embed_head("Events by #{name(user)}", look) <>
      ~s|<body class="embed #{ground}">#{body}#{credit()}#{resize()}</body></html>|
  end

  @doc """
  The one-event embed, in THAT EVENT's own look – everything about an event
  wears the event's theme – with the host's own button word.
  """
  def embed_one_html({:live, build}) do
    word = get_in(Autogenesis.PublicPages.get(Autogenesis.Teams.host_id(build)), ["words", "button"])

    embed_head(title(build), event_look(build)) <>
      ~s|<body class="embed one ground">#{card(row(build, "one", nil, word), true, true)}#{credit()}#{resize()}</body></html>|
  end

  def embed_one_html({:memory, build}) do
    r = %{row(build, "one") | kicker: "IT HAPPENED", chip: nil, button: "See the memories", details: nil}

    embed_head(title(build), event_look(build)) <>
      ~s|<body class="embed one ground">#{card(r, true, true)}#{credit()}#{resize()}</body></html>|
  end

  def embed_one_html({state, build}) when state in [:happened, :off] do
    line =
      if state == :off,
        do: "This event was called off.",
        else: "This event has happened – its memory is kept for the people who went."

    embed_head(title(build), event_look(build)) <>
      ~s|<body class="embed one ground"><div class="note"><strong>#{esc(title(build))}</strong><p>#{esc(line)}</p></div>| <>
      "#{credit()}#{resize()}</body></html>"
  end

  def embed_one_html(_) do
    embed_head("Mimi", Autogenesis.PublicPages.css(%{})) <>
      ~s|<body class="embed one clear"><div class="note"><p>This event isn't public.</p></div>#{resize()}</body></html>|
  end

  defp event_look(build) do
    case safe(fn -> Autogenesis.ShareCard.theme_of(build) end, %{}) do
      t when is_map(t) and map_size(t) > 0 -> Autogenesis.PublicPages.css(t)
      _ -> Autogenesis.PublicPages.css(%{})
    end
  end

  @doc "The small script a host's site loads with the frame: fits it to its content."
  def resize_script do
    origin = api()

    """
    (function(){if(window.__mimiEmbed)return;window.__mimiEmbed=1;
    window.addEventListener("message",function(e){
    if(e.origin!==#{Jason.encode!(origin)}||!e.data||e.data.mimiEmbed!==1)return;
    var f=document.querySelectorAll("iframe[data-mimi-embed]");
    for(var i=0;i<f.length;i++){if(f[i].contentWindow===e.source){
    f[i].style.height=Math.ceil(e.data.height)+"px";f[i].style.minHeight="0";}}});})();
    """
  end

  # ── pieces ─────────────────────────────────────────────────────────────────

  defp list_html(rows, layout, embed?) do
    pictures? = layout["pictures"] != false
    kind = if layout["style"] == "list", do: "list", else: "grid"
    ~s|<div class="#{kind}">| <> Enum.map_join(rows, "", &card(&1, embed?, pictures?)) <> "</div>"
  end

  defp card(r, embed?, pictures?) do
    target = if embed?, do: ~s| target="_blank" rel="noopener"|, else: ""

    kicker = if r.kicker, do: ~s|<div class="kicker">#{esc(r.kicker)}</div>|, else: ""
    chip = if r.chip, do: ~s|<span class="chip">#{esc(r.chip)}</span>|, else: ""
    details = if r.details, do: ~s|<p class="details">#{esc(r.details)}</p>|, else: ""
    pitch = if r.pitch && r.pitch != "", do: ~s|<p class="pitch">#{esc(r.pitch)}</p>|, else: ""
    pulse = if r.pulse && r.pulse != "", do: ~s|<p class="pulse">#{esc(r.pulse)}</p>|, else: ""

    # GIPHY's mark is a condition of their free tier wherever their picture
    # shows (Cover.attribution/1); a cover the platform picked can be one.
    # CSS keeps it off the list layout's thumbnail, which is smaller than it.
    giphy =
      if Autogenesis.Cover.attribution(r.image) == :giphy,
        do: ~s|<span class="giphy">Powered by GIPHY</span>|,
        else: ""

    art =
      if pictures?,
        do:
          ~s|<a class="art" href="#{esc(r.go)}"#{target} tabindex="-1" aria-hidden="true"><img src="#{esc(r.image)}" alt="" loading="lazy">#{giphy}</a>|,
        else: ""

    """
    <article class="card">
      #{art}
      <div class="body">
        #{kicker}
        <h3><a href="#{esc(r.go)}"#{target}>#{esc(r.title)}</a></h3>
        #{pitch}#{details}#{pulse}
        <div class="actions"><a class="btn" href="#{esc(r.go)}"#{target}>#{esc(r.button)}</a>#{chip}</div>
      </div>
    </article>
    """
  end

  defp memory_tile(t) do
    cover = t["cover"] || ""
    art = if cover != "", do: ~s|<img src="#{esc(cover)}" alt="" loading="lazy">|, else: ~s|<span class="icon">#{esc(emoji_or_blank(t["icon"]))}</span>|
    date =
      cond do
        is_binary(t["range_label"]) -> ~s|<span class="date">#{esc(t["range_label"])}</span>|
        t["date"] -> ~s|<span class="date">#{esc(ShareCopy.day_phrase(t["date"]) || "")}</span>|
        true -> ""
      end

    ~s|<a class="mem" href="#{esc(t["go"])}"><div class="mart">#{art}</div><strong>#{esc(t["title"])}</strong>#{date}</a>|
  end

  defp title(%{title: t, icon: icon}) do
    t = String.trim(to_string(t || "Untitled event"))
    case emoji_or_blank(icon) do
      "" -> t
      e -> e <> " " <> t
    end
  end

  defp emoji_or_blank(icon) do
    icon = to_string(icon || "")

    if icon != "" and not String.starts_with?(icon, "hero-") and not Regex.match?(~r/^[\x00-\x7F]+$/, icon),
      do: icon,
      else: ""
  end

  # A dated or recurring event is answered; anything else is opened.
  defp button(%{lifecycle: l}) when l in ["dated", "recurring", "tbd"], do: "RSVP"
  defp button(_), do: "Open"

  # The host's own picture when they set one, else the event's share card –
  # the same artwork a link preview shows.
  defp image(%{cover_image: "https://" <> _ = url}), do: url
  defp image(build), do: Autogenesis.ShareCard.image_url(build)

  defp avatar(%User{profile_icon_url: "https://" <> _ = url}), do: url
  defp avatar(_), do: nil

  defp avatar_html(%User{} = user) do
    case {avatar(user), user.profile_icon_emoji} do
      {url, _} when is_binary(url) -> ~s|<img class="avatar" src="#{esc(url)}" alt="">|
      {_, e} when is_binary(e) and e != "" -> ~s|<span class="avatar emoji">#{esc(e)}</span>|
      _ -> ~s|<span class="avatar emoji">#{esc(String.first(name(user)) || "")}</span>|
    end
  end

  defp socials_html(%User{} = user) do
    links =
      user
      |> User.socials()
      |> Map.take(@socials)
      |> Enum.flat_map(fn {k, v} ->
        case social_url(k, v) do
          nil -> []
          url -> [~s|<a href="#{esc(url)}" rel="noopener me" target="_blank">#{social_label(k)}</a>|]
        end
      end)

    if links == [], do: "", else: ~s|<nav class="socials">| <> Enum.join(links, "") <> "</nav>"
  end

  @doc false
  def social_url(_k, "https://" <> _ = url), do: url

  def social_url(k, v) when is_binary(v) do
    h = v |> String.trim() |> String.trim_leading("@")

    cond do
      h == "" or not Regex.match?(~r/^[A-Za-z0-9._-]{1,60}$/, h) -> nil
      k == "instagram" -> "https://instagram.com/" <> h
      k == "tiktok" -> "https://www.tiktok.com/@" <> h
      k == "twitter" -> "https://x.com/" <> h
      k == "linkedin" -> "https://www.linkedin.com/in/" <> h
      true -> nil
    end
  end

  def social_url(_, _), do: nil

  defp social_label("instagram"), do: "Instagram"
  defp social_label("tiktok"), do: "TikTok"
  defp social_label("twitter"), do: "X"
  defp social_label("linkedin"), do: "LinkedIn"

  defp credit, do: ~s|<p class="credit"><a href="#{esc(web())}" target="_blank" rel="noopener">Made with Mimi</a></p>|

  # Inside the frame: tell the host's page how tall we are.
  defp resize do
    """
    <script>(function(){function s(){parent.postMessage({mimiEmbed:1,height:document.documentElement.scrollHeight},"*")}
    window.addEventListener("load",s);if(window.ResizeObserver){new ResizeObserver(s).observe(document.body)}s();})();</script>
    """
  end

  defp head(title, desc, image, canonical, look) do
    """
    <!DOCTYPE html>
    <html lang="en"><head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>#{esc(title)} – Mimi</title>
    <meta name="description" content="#{esc(desc)}">
    <meta property="og:type" content="profile">
    <meta property="og:site_name" content="Mimi">
    <meta property="og:title" content="#{esc(title)}">
    <meta property="og:description" content="#{esc(desc)}">
    <meta property="og:image" content="#{esc(image)}">
    <meta property="og:url" content="#{esc(canonical)}">
    <link rel="canonical" href="#{esc(canonical)}">
    <meta name="twitter:card" content="summary_large_image">
    <meta name="theme-color" content="#{esc(look.vars["--sky"])}">
    #{fonts(look)}
    <style>#{vars(look)}#{css()}</style>
    </head>
    """
  end

  # "noindex, indexifembedded" (UX-AUDIT-4 L1): a bare frame stays out of
  # search, but a search engine may read it as part of the host's own site –
  # plain noindex kept the host's events out of their website's results.
  defp embed_head(title, look) do
    """
    <!DOCTYPE html>
    <html lang="en"><head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="#{AutogenesisWeb.Robots.embed_directive()}">
    <title>#{esc(title)}</title>
    #{fonts(look)}
    <style>#{vars(look)}#{css()}</style>
    </head>
    """
  end

  # UX-AUDIT-12 M5: the page's faces from our own server (FontMirror), so a
  # visitor's browser – on the page or a host's website embed – never asks
  # Google for them.
  defp fonts(look) do
    families = Enum.map_join(look.fonts, "&", fn f -> "family=" <> String.replace(f, " ", "+") end)
    base = AutogenesisWeb.Endpoint.url()

    ~s|<link rel="preconnect" href="#{esc(base)}" crossorigin>| <>
      ~s|<link href="#{esc(base)}/fonts/css2?#{esc(families)}&display=swap" rel="stylesheet">|
  end

  # The look's custom properties, and its background photo when it has one –
  # behind a wash of the page colour so every card and word stays readable.
  defp vars(look) do
    root = ":root{" <> Enum.map_join(look.vars, "", fn {k, v} -> "#{k}:#{v};" end) <> "}"

    photo =
      case look.image do
        nil ->
          ""

        url ->
          "body.photo::before{content:\"\";position:fixed;inset:0;z-index:-1;" <>
            "background:linear-gradient(color-mix(in srgb,var(--page) 72%,transparent),var(--page) 420px)," <>
            "url(\"#{String.replace(url, "\"", "")}\") center/cover no-repeat}"
      end

    root <> photo
  end

  # DESIGN-SYSTEM.md's shapes – one card per group, one hairline, heavy
  # headings – in whatever look the host chose (`PublicPages.css/1`).
  defp css do
    """
    *{box-sizing:border-box}
    body{margin:0;font-family:var(--bodyfont);color:var(--text);-webkit-font-smoothing:antialiased}
    body.page{background:linear-gradient(180deg,var(--wash) 0,var(--page) 320px) no-repeat,var(--page);min-height:100vh}
    body.page.photo{background:var(--page)}
    body.embed{padding:4px}
    body.embed.clear{background:transparent}
    body.embed.ground{background:var(--page);padding:14px;border-radius:var(--radius)}
    main{max-width:960px;margin:0 auto;padding:32px 16px 48px}
    h1,h2,h3,.kicker{font-family:var(--display)}
    .host{text-align:center;margin-bottom:28px}
    .avatar{width:96px;height:96px;border-radius:50%;object-fit:cover;display:inline-flex;align-items:center;justify-content:center;background:var(--ground);font-size:44px;border:3px solid var(--card);box-shadow:0 6px 24px rgba(0,0,0,.12)}
    h1{font-weight:800;font-size:28px;margin:14px 0 6px;overflow-wrap:anywhere}
    .tagline{margin:0 auto 4px;max-width:520px;color:var(--muted);font-size:15px;line-height:1.4}
    h2{font-weight:800;font-size:17px;margin:28px 0 12px}
    .socials{display:flex;gap:8px;justify-content:center;flex-wrap:wrap;margin-top:10px}
    .socials a{background:var(--ground);color:var(--ink);text-decoration:none;font-weight:600;font-size:14px;padding:7px 14px;border-radius:999px}
    .grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,300px),1fr));gap:16px;max-width:960px;margin:0 auto}
    .list{display:flex;flex-direction:column;gap:10px;max-width:960px;margin:0 auto}
    .one>.card{max-width:560px;margin:0 auto}
    .card{background:var(--card);border:1px solid var(--hair);border-radius:var(--radius);overflow:hidden;display:flex;flex-direction:column;transition:transform .15s,box-shadow .15s}
    .card:hover{transform:translateY(-2px);box-shadow:0 8px 24px rgba(0,0,0,.10)}
    .art{display:block;aspect-ratio:1200/630;background:var(--ground);position:relative}
    .art .giphy{position:absolute;left:8px;bottom:8px;padding:3px 8px;border-radius:20px;background:rgba(0,0,0,.42);color:#fff;font:800 9px/1.2 system-ui,sans-serif;letter-spacing:.07em;text-transform:uppercase}
    .list .art .giphy{display:none}
    .art img{width:100%;height:100%;object-fit:cover;display:block}
    .list .card{flex-direction:row;align-items:stretch}
    .list .art{width:132px;flex:none;aspect-ratio:auto}
    .list .pitch{display:none}
    .list .body{padding:10px 14px}
    .list h3{font-size:16px}
    @media (max-width:420px){.list .art{width:88px}}
    .body{padding:14px 16px 16px;display:flex;flex-direction:column;gap:6px;flex:1;min-width:0}
    .kicker{font-weight:800;font-size:12px;letter-spacing:.06em;color:var(--ink)}
    h3{font-weight:800;font-size:18px;margin:0;line-height:1.25;overflow-wrap:anywhere}
    h3 a{color:inherit;text-decoration:none}
    .pitch,.details,.pulse{margin:0;font-size:14px;line-height:1.4;color:var(--muted)}
    .pulse{color:var(--text);font-weight:600}
    .actions{display:flex;align-items:center;gap:10px;flex-wrap:wrap;margin-top:auto;padding-top:8px}
    .btn{background:var(--sky);color:var(--onsky);font-weight:700;text-decoration:none;padding:10px 20px;border-radius:999px;font-size:15px}
    .btn:focus-visible,a:focus-visible{outline:3px solid var(--ink);outline-offset:2px}
    .chip{background:var(--ground);color:var(--ink);font-size:13px;font-weight:600;padding:5px 10px;border-radius:999px}
    .empty{color:var(--muted);text-align:center;padding:24px;background:var(--card);border:1px solid var(--hair);border-radius:var(--radius);margin:0}
    .mems{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,160px),1fr));gap:12px}
    .mem{display:flex;flex-direction:column;gap:4px;text-decoration:none;color:var(--text)}
    .mart{aspect-ratio:1;border-radius:var(--radius);overflow:hidden;background:var(--ground);display:flex;align-items:center;justify-content:center}
    .mart img{width:100%;height:100%;object-fit:cover}
    .mart .icon{font-size:40px}
    .mem strong{font-size:14px;overflow-wrap:anywhere}
    .mem .date{font-size:12px;color:var(--muted)}
    .note{background:var(--card);border:1px solid var(--hair);border-radius:var(--radius);padding:20px;text-align:center;max-width:560px;margin:0 auto}
    .note p{margin:6px 0 0;color:var(--muted)}
    .follow{background:var(--card);border:1px solid var(--hair);border-radius:var(--radius);padding:16px;max-width:560px;margin:20px auto 0;text-align:center}
    .follow label{display:block;font-weight:700;font-size:15px;margin-bottom:10px;overflow-wrap:anywhere}
    .follow .row{display:flex;gap:8px;flex-wrap:wrap;justify-content:center}
    .follow input{flex:1 1 200px;min-width:0;padding:10px 14px;border-radius:999px;border:1px solid var(--hair);font-size:15px;font-family:inherit;background:var(--page);color:var(--text)}
    .follow .btn{border:0;cursor:pointer;font-family:inherit}
    footer{text-align:center;margin-top:40px}
    footer a,.credit a{color:var(--ink);font-weight:600;text-decoration:none;font-size:14px}
    .credit{text-align:center;margin:12px 0 0}
    .credit a{font-size:12px}
    """
  end

  defp api, do: AutogenesisWeb.Endpoint.url()
  defp web, do: Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")

  defp esc(s), do: s |> to_string() |> Plug.HTML.html_escape()

  defp safe(fun, default) do
    fun.()
  rescue
    _ -> default
  end
end
