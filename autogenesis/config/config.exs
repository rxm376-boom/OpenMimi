# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Scrub credentials from Phoenix parameter logging (magic-link tokens, handoff
# codes, socket tokens, guest tokens, passwords). Defense in depth — the
# primary fix is that long-lived credentials no longer travel in URLs at all.
config :phoenix, :filter_parameters, ["password", "token", "code", "guest", "socket_token"]

# Dev/test fallbacks for the public URLs (prod values are boot-validated in
# runtime.exs and override these).
config :autogenesis, :urls,
  backend: "http://localhost:4000",
  frontend: "http://localhost:3000"


config :autogenesis, :scopes,
  user: [
    default: true,
    module: Autogenesis.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: Autogenesis.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :autogenesis,
  ecto_repos: [Autogenesis.Repo],
  generators: [timestamp_type: :utc_datetime]

# Build-generation model. Switch this to A/B Haiku vs Sonnet vs Opus — every
# `generation_costs` row records the `model` used, plus duration_ms / cost /
# success, so you can compare them directly:
#
#   SELECT model, count(*),
#          avg(success::int)        AS success_rate,
#          avg(duration_ms)         AS avg_ms,
#          avg(calls)               AS avg_calls,
#          avg(cost_micro_usd)/1e6  AS avg_usd
#   FROM generation_costs WHERE kind = 'build' GROUP BY model;
#
# THE PLATFORM MODEL (AI-DOOR-PLAN, Sep 22 2026) — the ONE model every
# Anthropic call uses: the builder, intake, the edit rungs, the words pass,
# Ask Mimi, the alert translators, screening, the answer matcher. Owner: "a
# sonnet level intelligence across the platform." It replaced five per-lane
# settings (anthropic_model, intake_model_generate, intake_model,
# assistant_model, notif_model) plus an unconfigured sixth that quietly kept
# running on Haiku. Pricing follows it: Provider.platform_pricing/0.
# (Screening's video/voice judge is Gemini by capability, not tier — Claude
# takes neither — and is configured by GEMINI_API_KEY on its own.)
#
# NOTE: this line alone does NOT decide which PROVIDER runs a build — that is
# :build_backend below, forced to :claude.
config :autogenesis, :platform_model, "claude-sonnet-5"

# PROVIDER PER LANE — the switch that actually routes a build.
# ai.ex's @default_lane_backend is :cerebras; anything named here overrides it
# for that lane. Lanes are :generate | :evolve | :fix (see current_lane/0).
#
#   :generate -> :claude   FRESH BUILDS run on platform_model above
#                          (claude-sonnet-5), NOT zai-glm-4.7. The first build
#                          is the only call where quality compounds — it fixes
#                          the data model, the screens and every doctrine
#                          choice each later evolve inherits, so a weaker first
#                          build is not a slower app, it is a worse app
#                          forever. ~3000 tok/s buys latency on exactly the
#                          call where that trade is worst.
#
#   :evolve -> default :cerebras (gpt-oss-120b). Edits are the volume driver;
#              the cheap lane stays cheap.
#   :fix    -> default :cerebras (gpt-oss-120b). fix_code hands the model the
#              WHOLE AST and takes a whole AST back, so its cost shape is a
#              full re-emission — Cerebras's best case and Claude's worst. A
#              Sonnet-built AST therefore repairs on a cold Cerebras prefix.
#              Deliberate, and the same split this codebase ran before
#              generation moved to glm. Add `fix: :claude` here if repairs
#              start damaging Sonnet's data model.
#
# `config :autogenesis, :build_backend, :claude` (or :cerebras) still forces
# EVERY lane and BEATS this map — that is the panic switch, unset by default.
# INTAKE is unaffected either way: it posts to Anthropic via tool_call/4 and
# never consults build_backend/0.
#
# VISION follows the lane. With :generate on Claude an image-bearing FRESH
# BUILD reads the screenshot natively again; an image-bearing EVOLVE still
# routes to @cerebras_vision_model (Gemma), the weaker reader.
config :autogenesis, :build_backend_lanes, %{generate: :claude}

# ALL-SONNET (owner, Sep 3 2026; made permanent Sep 22 – AI-DOOR-PLAN).
# `:build_backend :claude` beats the per-lane map above and puts generate,
# evolve AND fix on Claude (the Cerebras plumbing stays in place, unreached —
# Cerebras is not in use). Every small call reads :platform_model above.
config :autogenesis, :build_backend, :claude

# The EDIT model: every evolve, and every fix_code pass — including the fix
# passes of a build Claude generated, because fix_code re-emits the WHOLE AST
# and a full document re-print is exactly where Cerebras's ~3000 tok/s pays.
# gpt-oss-120b is Cerebras's production model; override with CEREBRAS_MODEL at
# deploy time if needed.
config :autogenesis, cerebras_model: "gpt-oss-120b"

# gpt-oss reasoning effort for the EVOLVE lane. "high" — medium produced
# noticeably lesser builds on this rule-dense catalog, and the extra thinking
# earns its keep in fewer fix_code retries. Pairs with the 40k completion budget
# below (high reasoning + the AST must both fit). Text model only.
config :autogenesis, cerebras_reasoning_effort: "high"

# ...but NOT for the FIX lane, which now gets its own setting. fix_code has to
# print a COMPLETE AST inside the same 40k budget it reasons in, and overrunning
# it means finish_reason="length" with zero output — the failure that cost build
# 392 its entire app. "high" is for authoring; a repair is a bounded edit, and
# the budget belongs to the document rather than to thinking about it.
config :autogenesis, cerebras_fix_reasoning_effort: "medium"

# Logo.dev PUBLISHABLE key (pk_...) — brand logos for the "images" topic's
# kind:"logo" path (img.logo.dev CDN URLs baked into ASTs). Safe to ship to
# clients by design; the secret key is never used. NOTE: leave logo.dev's
# "Allowed domains only" OFF — native apps load these URLs with no browser
# referrer and would be blocked.


# Base URL of the WEB app (the Flutter web build) — where public/unlisted share
# links resolve and /e/:build_id boots the SPA. This is the web origin
# (mimi.example), NOT the API host (api.mimi.example). Override in dev.exs to
# your local `flutter run -d chrome` origin (e.g. "http://localhost:PORT").
config :autogenesis, public_web_base_url: "http://localhost:3000"

# ExAws — S3 presigned uploads (CSV datasets & design-inspiration images).
# ex_aws 2.7 unbundled its hackney HTTP client (its optional hackney dep is
# pinned to "~> 4.0", which no real hackney release satisfies), so with no
# client configured it reached for `ExAws.Request.Hackney` — a module that
# isn't compiled — and crashed. We point it at the Req client we already
# depend on. Setting region here means a missing AWS_REGION won't send
# credential resolution off to EC2 instance metadata (169.254.169.254).
# Credentials come from the standard chain (AWS_ACCESS_KEY_ID /
# AWS_SECRET_ACCESS_KEY env vars).
config :autogenesis, :upload_bucket, nil
config :ex_aws,
  http_client: ExAws.Request.Req,
  region: "us-east-1"

# Personalized OG share cards (Autogenesis.ShareCard). `resvg_path` is the
# rasterizer binary (installed in the Docker image; override for local dev via
# RESVG_PATH). `fonts_dir` is where fetched Google-Font TTFs are cached — must
# be writable by the app user; defaults to a tmp dir when unset.
config :autogenesis, Autogenesis.ShareCard,
  resvg_path: System.get_env("RESVG_PATH") || "resvg",
  fonts_dir: System.get_env("SHARE_CARD_FONTS_DIR")

# Configure the endpoint
config :autogenesis, AutogenesisWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: AutogenesisWeb.ErrorHTML, json: AutogenesisWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Autogenesis.PubSub,
  live_view: [signing_salt: "mimi-live-view"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :autogenesis, Autogenesis.Mailer, adapter: Swoosh.Adapters.Local

# MODERATION-PLAN: every new content report is emailed here
# (Autogenesis.Moderation.ReportMail) — the queue's only reader for now.
config :autogenesis, :mail_from, "mimi@localhost"
config :autogenesis, :moderation_email, "moderation@localhost"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  autogenesis: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  autogenesis: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :autogenesis, Oban,
  repo: Autogenesis.Repo,
  plugins: [
    # The Pruner keeps your database clean by deleting old completed jobs
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24},
    # The Cron plugin is where we define our "Cadence Map"
    {Oban.Plugins.Cron,
     crontab: [
       {"* * * * *", Autogenesis.Workers.NotificationSweeper},
       # "Minute Hour Day Month DayOfWeek"
       # Run the Crypto/Weather worker every single minute
       # {"* * * * *", Autogenesis.Workers.FastApiFetcher},
       # Apps' scheduled_actions (validated, 15-min minimum cadence) — the
       # 5-minute sweep gives at most ~5 min of cadence jitter.
       {"* * * * *", Autogenesis.Workers.ScheduleRunner},
       # UX-AUDIT-3 M9: a host's "send later" messages that are due.
       {"* * * * *", Autogenesis.Workers.ScheduledMessages},
       # Date-based "due" triggers — notify when a record's date field nears.
       {"*/5 * * * *", Autogenesis.Workers.ReminderSweeper},
       # Events pivot (Phase 4): platform-default countdown arc for
       # lifecycle-dated pages (week-away / tomorrow / today / wrap). Day
       # granularity, so a 15-min sweep is plenty.
       {"*/15 * * * *", Autogenesis.Workers.LifecycleSweeper},
       {"0 */6 * * *", Autogenesis.Workers.DataPruner},
       # Delete Cloudflare Stream videos no build references anymore (48h
       # grace) — abandoned uploads otherwise bill per stored minute forever.
       {"30 4 * * *", Autogenesis.Workers.VideoReclaimer},
       # Delete the files of photos taken down and of deleted events once
       # their grace has passed, if nothing still references them
       # (Autogenesis.Uploads, REMOVAL).
       {"*/10 * * * *", Autogenesis.Workers.UploadReclaimer}

       # (Future) Run the Basketball Python script every day at 3:00 AM
       # {"0 3 * * *", Autogenesis.Workers.PythonRunner}
     ]}
  ],
  # Define the queues and their concurrency limits
  #
  # `builds` is the bounded build/evolve runner. This number is THE scaling knob:
  # set it near Anthropic's sustainable concurrent-request ceiling. Normal load
  # sits well below it (jobs start immediately, no queue wait), so latency is
  # unchanged; it only engages during a spike — exactly where unbounded builds
  # would otherwise 429. Raise it as your Anthropic rate limit grows.
  # `motifs` is deliberately small and separate from `builds`: a motif is
  # decorative, so a spike of them must never take slots from the generation
  # queue that a user is actually waiting on.
  # `thumbs` is the same argument again: grid thumbnails (Workers.Thumbnail) are
  # a nicety, and an album of old photos opened for the first time asks for a
  # burst of them at once.
  # :additions is the ONE-PASS lane — one accepted suggestion per job, planned
  # and spliced as a fragment. Its own queue so a burst of accepts on one event
  # cannot starve fresh builds, and so it can be throttled independently.
  queues: [
    default: 10,
    data_fetching: 20,
    builds: 25,
    additions: 10,
    motifs: 5,
    thumbs: 3
  ]

# ====================================================================
# DOCTRINE RELEVANCE FILTER — OFF (Sep 2026)
# ====================================================================
# The sectioning work was built for a 130k Cerebras window at ~90%
# utilisation, where dropping up to ~32k tokens of reference doctrine per
# request was the difference between "the model reads rule #400" and "it
# doesn't". On Claude with a 1M window and prompt caching the arithmetic
# inverts, and `catalog_for/2` says so in its own comment: a relevance-
# filtered catalog VARIES PER REQUEST, so it is "not cacheable, and NOT
# prefix-cacheable on Anthropic either. Assemble fresh."
#
# That means every evolve and every fix was paying full price on ~95k tokens
# to avoid sending ~32k — a straight loss once cached input costs a fraction
# of uncached, plus the latency of re-reading a prefix that could have been
# cached. And the thing it withholds is capability documentation, which fails
# SILENTLY: the model simply never learns the feature exists (which is why
# `log_dropped_areas/2` exists at all).
#
# MODE sectioning stays ON. It drops generation-only doctrine from edit lanes,
# which is provably safe, and the result is still byte-stable per lane and
# memoized — so the cached prefix survives it.
#
# Revert with `true` if a fuller prompt measurably costs build quality; the
# withheld areas are already recorded per generation for exactly that
# comparison.
config :autogenesis, :doctrine_relevance_filter, false

# ==========================================================================
# THE TWO GENERATION PAUSES — BOTH OFF (Sep 2026)
# ==========================================================================
# Generation could stop and ask the owner a one-tap question, through one
# `pending_question` mechanism with two kinds. Both are now off; every piece of
# machinery below them is intact and either flag turns its kind back on.
#
# SUBJECT MODEL ("who will use this app?") predates the events pivot. It was
# right when a build could be anything and guessing the topology wrong was
# migration-hard. On an events platform the create sheet already declares the
# audience, which constrains intake's read, so the question buys a 20-second
# stall to re-ask something the host mostly answered. With it off, intake's own
# best guess is adopted immediately — exactly what the timed fallback did.
#
# REFRAME offered a counter-offer for the unbounded solo perpetual log. It is
# replaced, not deleted: THE EVENT READING in `Autogenesis.Intake` now tells the
# router to resolve any non-occasion request to the occasion around it and build
# that, silently, with the title showing what it decided. A question the model
# can answer better than the host should not be asked of the host.
#
# Revert either with `true`. Turning `reframe_pause` back on also restores the
# "reframe" decision to intake's schema and its policy section to the prompt.
config :autogenesis, :subject_model_pause, false
config :autogenesis, :reframe_pause, false

# VIRTUAL-PLAN §M2. Without this, `DateTime.new/4` with a zone name raises
# :utc_only_time_zone_database and every zoned event silently falls back to
# floating — which is the exact failure this exists to kill, arriving quietly.
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
