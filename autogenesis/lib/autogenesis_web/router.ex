defmodule AutogenesisWeb.Router do
  use AutogenesisWeb, :router

  import AutogenesisWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AutogenesisWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  require AutogenesisWeb.MCPOAuthRoutes
  AutogenesisWeb.MCPOAuthRoutes.routes()

  # Credentialed proxy for PRIVATE uploaded files. No :accepts restriction —
  # it streams images/PDFs/CSVs, and the client's Accept header varies.
  scope "/", AutogenesisWeb do
    get "/files/*key", FileController, :show

    # One event's photos and videos as a ZIP, for a browser. The token in the
    # query is the whole authorization (Autogenesis.MediaExport).
    get "/exports/album.zip", AlbumZipController, :show

    # Public map-tile proxy (key injected server-side, CDN-cacheable). No
    # :accepts restriction — it streams image/png.
    get "/maps/tiles/:style/:z/:x/:y", MapTileController, :tile
  end

  # SHARE PREVIEWS — crawler-facing OpenGraph pages so shared app links unfurl
  # as full cards in chats/social. Humans are bounced to the SPA; private and
  # unknown builds get the generic brand card (no title leak, no 404 preview).
  # Route mimi.example/e/* and <slug>.mimi.example here at the edge.
  #
  # UX-AUDIT-4 L1: every answer here starts as `x-robots-tag: noindex`, and a
  # door lifts it only for what the host made public (AutogenesisWeb.Robots).
  pipeline :crawler do
    plug AutogenesisWeb.Robots
  end

  scope "/", AutogenesisWeb do
    pipe_through :crawler

    get "/e/:id", ShareController, :by_id
    get "/share/e/:id", ShareController, :by_id
    get "/share/s/:slug", ShareController, :by_slug
    # ADDRESS-PLAN: mimi.example/<handle>/<event>, for crawlers (the edge
    # rewrites the two-segment path here; people get the app).
    get "/share/a/:handle/:path", ShareController, :by_address
    # EVENT-PAGE-PLAN §1: the event's head, which the edge stitches into the
    # app's own index.html for every event address (people and crawlers).
    get "/share/head", ShareController, :head
    # Crawler-facing OG image (personalized per app+owner). ":id" is a share
    # token (or legacy id) carrying a ".png" suffix.
    get "/share/card/:id", ShareController, :card
    # VISUAL-PLAN §2: the header image for any email about an event. ":token"
    # is a SIGNED build id (not the share token), so an email client can fetch
    # it with no credentials while the URL grants no access to anything.
    get "/share/email/:token", ShareController, :email_card
    # GAP-PLAN E2: add-to-calendar. ":id" is a share token (or legacy id)
    # carrying a ".ics" suffix; shareable dated/recurring events only.
    # The STORY frame a host saves and posts. ":token" is a SIGNED build id
    # like the email header's, for the same reason: whatever it is posted to
    # fetches it anonymously, so it must be a bearer URL that grants nothing.
    get "/share/poster/:token", ShareController, :poster
    # MEDIA-AUDIT U3 – the printable flyer, A4 or US Letter, on the poster's token.
    get "/share/flyer/:token", ShareController, :flyer
    get "/share/ics/:id", ShareController, :ics
    # PUBLIC-PAGE-PLAN: the host's public page (the edge proxies
    # mimi.example/<handle> here), the two website embeds, the script that
    # sizes them, and the counted tap-through to an event.
    get "/p/:handle", PublicPageController, :page
    get "/embed/host/:handle", PublicPageController, :embed_host
    get "/embed/event/:token", PublicPageController, :embed_event
    get "/embed.js", PublicPageController, :embed_js
    get "/share/go/:token", PublicPageController, :go
    get "/", ShareController, :root
  end

  # UX-AUDIT-12 M5: the fonts every event wears, from our own server
  # (Autogenesis.FontMirror) – no session, no auth, cached for a year.
  scope "/fonts", AutogenesisWeb do
    get "/a/:file", FontController, :file
    get "/g/*path", FontController, :gstatic
    get "/css2", FontController, :css
  end

  scope "/api/v1", AutogenesisWeb do
    pipe_through :api

    get "/health/ready", ReadinessController, :show

    get "/agent/drafts/:id/preview", AgentPreviewController, :show
    post "/page-documents/:operation", AgentPreviewController, :document

    post "/auth/magic-link", AuthController, :send_magic_link
    post "/auth/verify", AuthController, :verify_magic_link
    # 6-digit code entry — the reliable cross-device/cross-browser completion
    # path; works no matter where (or whether) the emailed link was opened.
    post "/auth/verify-code", AuthController, :verify_code
    # ADDING A SECOND ADDRESS to a signed-in account (audit review, Sep 19
    # 2026). Bearer-authenticated inside the controller, like the integrations
    # below; neither of these ever mints a session — the code proves an inbox
    # and nothing more.
    post "/auth/add-email", AuthController, :add_email
    post "/auth/add-email/verify", AuthController, :add_email_verify
    # One-time 60s handoff code (minted by the web verify) -> real session.
    post "/auth/agent-session", AgentBrowserController, :redeem
    get "/auth/agent-session", AgentBrowserController, :status
    delete "/auth/agent-session", AgentBrowserController, :close
    post "/auth/exchange", AuthController, :exchange_handoff
    # 2-minute socket handshake token (Authorization: Bearer <api session>).
    post "/auth/socket-token", AuthController, :socket_token
    # Server-side revocation — logout actually kills the session now.
    post "/auth/logout", AuthController, :logout
    post "/auth/login", AuthController, :login_with_password
    post "/auth/register", AuthController, :register_with_password
    # Sign in with Google / Apple. The client completes the provider flow and
    # posts the ID token; the server verifies it and mints a normal session.
    # Sign-up is implicit — an unknown provider account creates a user (201).
    post "/auth/oauth", AuthController, :oauth

    # THIRD-PARTY SERVICE CONNECTIONS (Spotify). Distinct from /auth/* above:
    # these link a service to an ALREADY signed-in account and never mint a
    # session. Bearer-authenticated per-action inside the controller (this
    # pipeline has no auth plug). The browser-facing callback is separate, in
    # the :interstitial scope below.
    post "/integrations/:provider/start", Api.IntegrationsController, :start
    get "/integrations/:provider/status", Api.IntegrationsController, :status
    post "/integrations/:provider/disconnect", Api.IntegrationsController, :disconnect

    # Unauthenticated catalog for the logged-out landing page.
    get "/public/templates", PublicController, :templates
    # The gallery's artwork, split from the list above so the names arrive
    # instantly and the pictures fill in behind them.
    get "/public/template-art", PublicController, :template_art
    # Resolve a subdomain slug (<slug>.mimi.example) to its build id.
    get "/public/resolve/:slug", PublicController, :resolve
    get "/public/resolve_address/:handle/:path", PublicController, :resolve_address
    # Resolve an /e/ share token (or legacy integer id) to a build id for the
    # SPA. Echoes the token back ONLY when the caller presented it.
    get "/public/resolve_token/:token", PublicController, :resolve_token
    # PUBLIC-MEMORIES-PLAN: the memory a past event's address offers somebody
    # who was not there.
    get "/public/memory/:token", PublicController, :public_memory
    # TEAMS-PLAN §1: the domain door for somebody with no account – a code to
    # their school address, and the invitation it earns.
    post "/public/door/code", DoorController, :code
    post "/public/door/verify", DoorController, :verify
  end

  scope "/.well-known", AutogenesisWeb do
    #pipe_through :api 

    get "/apple-app-site-association", WellKnownController, :apple
    get "/assetlinks.json", WellKnownController, :android
  end

  # Magic-link verify: DELIBERATELY outside the :browser pipeline. No session,
  # no flash, no CSRF — the emailed token IS the credential, the interstitial
  # form is same-origin, and the old flash-on-failure path is what 500'd when
  # the cookie secret was misconfigured. GET renders the non-consuming
  # interstitial (mail scanners GET links before humans do); POST consumes.
  pipeline :interstitial do
    plug :accepts, ["html"]
    plug :put_secure_browser_headers
  end

  scope "/", AutogenesisWeb do
    pipe_through :interstitial
    get "/verify", AuthController, :verify_magic_link_web
    post "/verify", AuthController, :verify_magic_link_web_submit

    # Sign in with Apple (web). Apple form_posts the signed token here — a
    # browser POST with no CSRF token, which is why it belongs in this
    # pipeline and not :browser. Must match the Return URL registered against
    # the Services ID in the Apple developer portal, EXACTLY.
    post "/auth/apple/callback", AuthController, :apple_callback

    # Spotify redirects the BROWSER here after consent — a bare GET with no
    # session and no CSRF token, which is why it belongs in this pipeline and
    # not :api or :browser. The signed `state` param is what binds the callback
    # to the account that started the flow. Must match the Redirect URI
    # registered in the Spotify dashboard EXACTLY, path included.
    get "/auth/spotify/callback", Api.IntegrationsController, :spotify_callback
    # CALLS-PLAN §3.1: Zoom's OAuth return, bound to the account by `state`.
    # Must match the Zoom app's redirect URL EXACTLY.
    get "/auth/zoom/callback", Api.IntegrationsController, :zoom_callback
  end

  # Email-provider webhooks (Svix-signed; raw body via AutogenesisWeb.BodyCache).
  scope "/webhooks", AutogenesisWeb do
    pipe_through :api
    post "/resend", WebhookController, :resend
    # CALLS-PLAN §3.4 / §4: Zoom's events (who joined, meeting ended,
    # recording ready, app removed), signed with the app's Secret Token.
    post "/zoom", ZoomWebhookController, :event
  end

  # Email unsubscribe (CAN-SPAM/CASL). In the :interstitial pipeline for the
  # magic link's reason: the signed token IS the credential, and the POST has
  # no CSRF token – a mail client's RFC 8058 one-click cannot carry one. GET
  # asks what should stop and changes nothing (mail scanners open every link);
  # POST acts (UX-AUDIT M9).
  scope "/", AutogenesisWeb do
    pipe_through :interstitial
    # Account-less participants.
    get "/u/:token", ParticipantController, :unsubscribe
    post "/u/:token", ParticipantController, :unsubscribe_submit
    # ACCOUNT holders' alert emails.
    get "/eu/:token", ParticipantController, :unsubscribe_account
    post "/eu/:token", ParticipantController, :unsubscribe_account_submit
    # UX-AUDIT-6 H1: a host's people (Autogenesis.HostAudience) – stop
    # hearing from a host, confirm following one, and the public page's form.
    get "/h/:token", HostAudienceController, :stop
    post "/h/:token", HostAudienceController, :stop_submit
    # ASSISTANT-BLUEPRINT §3.6: stop or send one of Mimi's queued sends from
    # the host's email. GET shows it; the POST from that page acts.
    get "/d/:token", DecisionController, :show
    post "/d/:token", DecisionController, :act
    get "/hf/:token", HostAudienceController, :confirm
    # CALLS-PLAN §2: a guest's own way into the call. GET is a page that
    # changes nothing; its script POSTs, and only the POST records the join
    # and redirects to the call (mail scanners open every link).
    get "/j/:code", JoinController, :show
    post "/j/:code", JoinController, :go
    post "/hf/:token", HostAudienceController, :confirm_submit
    post "/p/:handle/follow", HostAudienceController, :follow_submit
  end

  # Other scopes may use custom stacks.
  # scope "/api", AutogenesisWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:autogenesis, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: AutogenesisWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

end
