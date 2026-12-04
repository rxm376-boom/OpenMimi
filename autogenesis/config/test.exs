import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :pbkdf2_elixir, :rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
# pool_size raised from 5 for the channel-join tests' fan-out (StateServer,
# collections, participants all hit the pool during one join).
#
# CREDENTIALS. There were none here, which worked by accident: Postgrex
# falls back to the PGUSER environment variable and then to USER, and USER
# is always set in a Unix shell. Windows sets USERNAME instead, so both
# lookups miss and Postgrex raises `key :username not found` before it ever
# reaches the database. Every value below still defers to the standard PG*
# variables first, so a Unix box or a CI runner that already exports them is
# unaffected – this only supplies the floor that was missing.
#
# DATABASE NAME. It was `Path.expand("../autogenesis_test.db", __DIR__)`, an
# absolute path left over from a SQLite-shaped config and handed to Postgres
# verbatim as the database NAME. Postgres caps an identifier at 63 bytes and
# that path is 66 on this machine, so the name was going to be rejected even
# once the credentials worked. A plain name also restores the
# MIX_TEST_PARTITION support the comment above promises.
config :autogenesis, Autogenesis.Repo,
  username: System.get_env("PGUSER") || "postgres",
  password: System.get_env("PGPASSWORD"),
  hostname: System.get_env("PGHOST") || "localhost",
  port: String.to_integer(System.get_env("PGPORT") || "5432"),
  database: "autogenesis_test#{System.get_env("MIX_TEST_PARTITION")}",
  socket_dir: System.get_env("PGSOCKET"),
  pool_size: 15,
  pool: Ecto.Adapters.SQL.Sandbox

# No Oban polling in tests: live queues + cron/stager pollers grabbed pool
# connections the moment a test did real DB work, intermittently starving the
# channel-join tests. queues/plugins false boots Oban as a bare supervisor —
# jobs can still be inserted, nothing executes. (Oban's proper testing mode
# is off the table until the Oban table migration is brought to v14 — it
# verifies the table version at boot; this disable does not.)
config :autogenesis, Oban, queues: false, plugins: false

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :autogenesis, AutogenesisWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  server: false

# In test we don't send emails
config :autogenesis, Autogenesis.Mailer, adapter: Swoosh.Adapters.Test

# MEDIA-AUDIT S3: never fetch a stock photo or write storage from a test.
config :autogenesis, Autogenesis.Uploads, adopt_stock: false
# MEDIA-AUDIT S2: no background drawing of previews from a test.
config :autogenesis, Autogenesis.ShareArt, warm: false
# The photo's own shape is read from its header – never over a network here.
config :autogenesis, :cover_shape_fetch, :off
# Report emails send in the caller so a test can assert on them.
config :autogenesis, :moderation_email_sync, true

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# CARE-PLAN §2b: no geocoder round-trips from the test suite.
config :autogenesis, :geocode_event_details, false

# IDEAS (Sep 23 2026): the pass that reads which ideas fit a new event runs
# beside every build. Off in the suite so no build test reaches a model; the
# tests written for it turn it on with a :tool_call_fixture.
config :autogenesis, :ideas_pass, false

# ASKING-PLAN §2: the pass that voices Mimi's lines for a new event is queued
# after every build. Off in the suite for the same reason; its own tests turn
# it on with a :tool_call_fixture and run the job by hand.
config :autogenesis, :voice_pass, false

# NO LIVE MODEL CALLS FROM A TEST (Sep 30 2026). Every model request leaves
# through `AI.Provider.model_post/2`; here it refuses and records where it
# came from, and test_helper fails the run. A test that needs a model
# answers it with :intake_fixture / :tool_call_fixture.
config :autogenesis, :live_model_calls, false

# Supply controlled model replies in the delegated and published-action tests.
config :autogenesis, :allow_model_fixtures, true

config :autogenesis, :upload_bucket, "test-uploads"
