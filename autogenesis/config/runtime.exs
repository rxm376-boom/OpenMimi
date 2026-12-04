import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

if System.get_env("PHX_SERVER") do
  config :autogenesis, AutogenesisWeb.Endpoint, server: true
end

# Dynamically read the port assigned by Dokku/Docker
port = String.to_integer(System.get_env("PORT") || "4000")

config :autogenesis, AutogenesisWeb.Endpoint,
  http: [port: port]

config :autogenesis, :page_quality_sample_every, String.to_integer(System.get_env("MIMI_REVIEW_SAMPLE_EVERY", "0"))

config :autogenesis,
  anthropic_api_key: System.get_env("ANTHROPIC_API_KEY"),
  platform_model: System.get_env("MIMI_PLATFORM_MODEL", "claude-sonnet-5")

config :autogenesis, Autogenesis.Screening.Gemini,
  api_key: System.get_env("GEMINI_API_KEY"),
  model: System.get_env("SCREENING_GEMINI_MODEL", "gemini-flash-latest")

if config_env() in [:dev, :test] do
  config :autogenesis, AutogenesisWeb.Endpoint,
    secret_key_base: System.get_env("SECRET_KEY_BASE") || Base.encode64(:crypto.strong_rand_bytes(64))
end

if config_env() == :prod do
  # --- DATABASE CONFIGURATION (Postgres) ---
  # Dokku Postgres automatically injects the DATABASE_URL environment variable.
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  config :autogenesis, Autogenesis.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")

  ca_file = System.get_env("MIMI_DATABASE_CA_FILE")
  if ca_file || System.get_env("MIMI_DATABASE_TLS") in ["true", "1"] do
    ca = if ca_file, do: [cacertfile: String.to_charlist(ca_file)], else: [cacerts: :public_key.cacerts_get()]
    config :autogenesis, Autogenesis.Repo, ssl: [verify: :verify_peer] ++ ca
  end

  # --- SECRET KEY BASE ---
  # Validated, not just required: a short secret doesn't fail here — it fails
  # LATER, at the first session/flash write, as a runtime 500 (this is exactly
  # what a 28-char production secret did to the magic-link failure path).
  # Invalid config must be a failed deploy, never a runtime failure.
  secret_key_base =
    case System.get_env("SECRET_KEY_BASE") do
      s when is_binary(s) and byte_size(s) >= 64 ->
        s

      s when is_binary(s) ->
        raise """
        SECRET_KEY_BASE is only #{byte_size(s)} bytes; Phoenix's cookie store
        requires at least 64. Generate a proper one with: mix phx.gen.secret
        NOTE: rotating it invalidates all outstanding signed tokens (guest
        identities, socket handshake tokens, legacy sessions). DB-backed API
        sessions survive rotation.
        """

      nil ->
        raise """
        environment variable SECRET_KEY_BASE is missing.
        You can generate one by calling: mix phx.gen.secret
        """
    end

  # --- PUBLIC URLS ---
  # Boot-validated: with these unset, magic-link emails would silently point at
  # http://localhost:4000 and the web verify would redirect into the void.
  backend_url =
    System.get_env("BACKEND_URL") ||
      raise "environment variable BACKEND_URL is missing (magic-link emails would point at localhost). e.g. https://api.mimi.example"

  frontend_url =
    System.get_env("FRONTEND_URL") ||
      raise "environment variable FRONTEND_URL is missing (the verify redirect would point at localhost). e.g. https://mimi.example"

  config :autogenesis, public_web_base_url: String.trim_trailing(frontend_url, "/")

  config :autogenesis, :urls,
    backend: String.trim_trailing(backend_url, "/"),
    frontend: String.trim_trailing(frontend_url, "/")

  # --- RESEND WEBHOOK (email delivery observability) ---
  # Optional: without it the /webhooks/resend endpoint refuses everything.
  # Set it from the Resend dashboard's webhook signing secret ("whsec_...").
  config :autogenesis, :resend_webhook_secret, System.get_env("RESEND_WEBHOOK_SECRET")

# --- REPLIES TO EVENT EMAILS (UX-AUDIT M2) ---
# The domain guests' replies are received on (e.g. reply.mimi.example): an MX
# record pointing at Resend, and the Resend webhook subscribed to
# `email.received`. Unset, event emails carry no Reply-To, exactly as before.
config :autogenesis, :reply_domain, System.get_env("REPLY_DOMAIN")

  # Updated fallback to your actual API domain
  backend = URI.new!(backend_url)
  host = System.get_env("PHX_HOST") || backend.host
  config :autogenesis, :upload_bucket, System.get_env("S3_BUCKET")
  storage_endpoint =
    case {System.get_env("S3_ENDPOINT"), System.get_env("R2_ACCOUNT_ID")} do
      {url, _} when is_binary(url) -> url
      {nil, nil} -> nil
      {nil, account} ->
        unless Regex.match?(~r/\A[0-9a-f]{32}\z/, account), do: raise("Invalid R2 account ID")
        "https://#{account}.r2.cloudflarestorage.com"
    end

  region = if System.get_env("R2_ACCOUNT_ID"), do: "auto", else: "us-east-1"
  config :ex_aws, region: System.get_env("AWS_REGION", region)
  if storage_endpoint do
    uri = URI.new!(storage_endpoint)
    unless uri.scheme in ["http", "https"] and uri.host not in [nil, ""] and
             uri.path in [nil, "", "/"] and is_nil(uri.userinfo) and is_nil(uri.query) and is_nil(uri.fragment),
      do: raise("S3_ENDPOINT must be an HTTP(S) origin")
    config :ex_aws, :s3, scheme: uri.scheme <> "://", host: uri.host, port: uri.port
  end
  frontend = URI.parse(frontend_url)
  frontend_wildcard = URI.to_string(%{frontend | host: "*." <> frontend.host, path: nil})

  staging_origins =
    case System.get_env("MIMI_STAGING_ORIGIN") do
      nil -> []
      origin ->
        uri = URI.new!(origin)
        unless uri.scheme == "https" and uri.host not in [nil, ""] and uri.path in ["", nil] and
                 is_nil(uri.userinfo) and is_nil(uri.query) and is_nil(uri.fragment),
          do: raise("MIMI_STAGING_ORIGIN must be an HTTPS origin")
        [origin]
    end

  config :autogenesis, :staging_web_origins, staging_origins

  config :autogenesis, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :autogenesis, AutogenesisWeb.Endpoint,
    url: [host: host, port: backend.port, scheme: backend.scheme],
    # Allow the apex AND any app-slug subdomain (<slug>.mimi.example) to open
    # the websocket — otherwise a page served from a slug subdomain is refused.
    # "//*.mimi.example" matches any subdomain on any scheme; native apps send
    # no Origin header, so they're unaffected.
    check_origin: Enum.uniq([frontend_url, frontend_wildcard] ++ staging_origins),
    http: [
      # Enable IPv6 and bind on all interfaces.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base

  # --- DIRECT MEDIA (MEDIA-AUDIT S1) ---
  # Photo thumbnails and viewing sizes go from storage to the device on a
  # short-lived signed address instead of through this app. Needs the bucket
  # to allow a browser GET from the web app's origin (S3 CORS: AllowedMethods
  # GET, AllowedOrigins the app's). Off until MEDIA_DIRECT=1.
  config :autogenesis, Autogenesis.Uploads, direct_media: System.get_env("MEDIA_DIRECT") in ["1", "true"]

  # --- CLOUDFLARE STREAM (in-app video uploads) ---
  # Autogenesis.Uploads.Stream reads its creds from THIS app config (not from
  # System.get_env directly), so without this block the env vars are invisible to
  # it and video uploads report "not configured yet". Set both on the backend app:
  #   dokku config:set mimi CLOUDFLARE_ACCOUNT_ID=... CLOUDFLARE_STREAM_API_TOKEN=...
  config :autogenesis, Autogenesis.Uploads.Stream,
    account_id: System.get_env("CLOUDFLARE_ACCOUNT_ID"),
    api_token: System.get_env("CLOUDFLARE_STREAM_API_TOKEN")

  config :autogenesis, :mail_from, System.get_env("MIMI_MAIL_FROM", "mimi@#{frontend.host}")
  config :autogenesis, :moderation_email, System.get_env("MIMI_MODERATION_EMAIL", "moderation@#{frontend.host}")
  cond do
    mailbox = System.get_env("MIMI_MAILPIT_URL") ->
      config :autogenesis, Autogenesis.Mailer, adapter: Swoosh.Adapters.Mailpit, base_url: mailbox
    key = System.get_env("RESEND_API_KEY") ->
      config :autogenesis, Autogenesis.Mailer, adapter: Swoosh.Adapters.Resend, api_key: key
    true ->
      config :autogenesis, Autogenesis.Mailer, adapter: Swoosh.Adapters.Local
      config :swoosh, local: true
  end

end

# --- PUSH NOTIFICATIONS (Firebase Cloud Messaging, HTTP v1) ---
# Env-agnostic (works in dev AND prod) — gated purely on the credential being
# present, so push stays inert until you set it. Provide the service-account key
# EITHER base64-encoded (FCM_CREDENTIALS_B64 — recommended, one safe line for
# Dokku: `base64 -w0 serviceAccount.json`) OR as raw JSON (FCM_CREDENTIALS_JSON).
# Get the key from Firebase console → Project settings → Service accounts →
# Generate new private key.
fcm_creds =
  cond do
    b64 = System.get_env("FCM_CREDENTIALS_B64") ->
      b64 |> Base.decode64!() |> Jason.decode!()

    json = System.get_env("FCM_CREDENTIALS_JSON") ->
      Jason.decode!(json)

    true ->
      nil
  end

# NOTE: the value MUST be a MAP. Autogenesis.Push pattern-matches
# `%{project_id: _, credentials: _}` and reads `cfg.project_id`. The bare keyword
# form (`config :autogenesis, :fcm, project_id: ...`) builds a KEYWORD LIST,
# which never matches — leaving `Push.configured?/0` false (and Goth unstarted)
# even though the credentials are present.
if fcm_creds do
  config :autogenesis, :fcm, %{
    project_id:
      System.get_env("FCM_PROJECT_ID") ||
        raise("FCM_PROJECT_ID is missing (set it alongside the FCM credentials)."),
    credentials: fcm_creds
  }
end

# ----------------------------------------------------------------------
# FEDERATED SIGN-IN AUDIENCES (Sign in with Google / Apple)
#
# These are OAuth CLIENT IDs, not secrets — they ship inside the app binary
# and the web bundle. They are configured here anyway because they differ per
# environment, and because Accounts.OAuth FAILS CLOSED: an empty list refuses
# every token for that provider rather than defaulting open. Leaving a
# provider unset is therefore a safe way to keep it dark.
#
# Google: one id per platform (web, iOS, Android) — all three are valid
#   audiences because the token's `aud` is whichever client minted it.
#   NOTE: Android's native sign-in also needs the WEB id as its serverClientId.
# Apple: the iOS bundle id for the native flow, and the Services ID for web.
#
# TOP-LEVEL ON PURPOSE. This block used to live INSIDE `if fcm_creds do`, which
# coupled two unrelated features: with no FCM credentials present the audience
# lists were never set, `audiences/1` returned [], and — because OAuth fails
# closed — EVERY Google and Apple sign-in was rejected with
# :audience_not_configured. Sign-in must not depend on push being configured.
# ----------------------------------------------------------------------
values = fn key ->
  System.get_env(key, "") |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
end

config :autogenesis, Autogenesis.Accounts.OAuth,
  google_audiences: values.("GOOGLE_OAUTH_AUDIENCES"),
  apple_audiences: values.("APPLE_OAUTH_AUDIENCES")

config :autogenesis, :android_app_links,
  package_name: System.get_env("ANDROID_PACKAGE_NAME", "com.example.mimi"),
  sha256_cert_fingerprints: values.("ANDROID_SHA256_FINGERPRINTS")

api_origin = System.get_env("BACKEND_URL", "http://localhost:4000") |> String.trim_trailing("/")

config :autogenesis, Autogenesis.Integrations.Spotify,
  client_id: System.get_env("SPOTIFY_CLIENT_ID"),
  client_secret: System.get_env("SPOTIFY_CLIENT_SECRET"),
  redirect_uri: System.get_env("SPOTIFY_REDIRECT_URI", api_origin <> "/auth/spotify/callback")

config :autogenesis, Autogenesis.Integrations.Zoom,
  client_id: System.get_env("ZOOM_CLIENT_ID"),
  client_secret: System.get_env("ZOOM_CLIENT_SECRET"),
  redirect_uri: System.get_env("ZOOM_REDIRECT_URI", api_origin <> "/auth/zoom/callback"),
  webhook_secret: System.get_env("ZOOM_WEBHOOK_SECRET")
