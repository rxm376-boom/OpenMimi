# Mimi

Mimi is a collaborative event platform. Hosts can edit an event visually, ask Mimi to edit it, or authorize a personal agent through MCP. Phoenix enforces permissions and runs shared work such as notifications and moderation. Flutter renders the event for hosts and guests. Each installation controls its own origin, database, media and provider accounts.

## Start on your computer

1. Install Docker with the Compose plugin, Git, Bash and OpenSSL. On Windows, run the commands in WSL with Docker Desktop integration enabled.
2. From the root of this checkout, run `./start-local.sh`. The first run builds Flutter and Phoenix from source, creates a private `.env` with random credentials, initializes PostgreSQL and starts Mailpit. Later runs reuse the same database and secrets.
3. Open [Mimi](http://localhost:3000) and create an account. To read a sign-in code or invitation, open the [local inbox](http://localhost:8025). Open [API readiness](http://localhost:4000/api/v1/health/ready) to check the database connection.
4. Create an event manually or start from a template. For Mimi’s hosted AI, set `ANTHROPIC_API_KEY` and a model available to your account in `MIMI_PLATFORM_MODEL`, then rerun the start script. For uploads, configure object storage as described below.
5. Stop the local services with `docker compose -f compose.yaml -f compose.local.yaml down`. Data lives in the Compose volume. Keep the generated `.env` private and backed up.

## Choose where to host it

| Deployment | Compute | Database | Uploads |
| --- | --- | --- | --- |
| AWS | EC2 with Docker Compose, Dokku, or an ECS deployment of the images | RDS for PostgreSQL | Private S3 bucket |
| Cloudflare | Worker and Cloudflare Container running Nginx and Phoenix | Supabase PostgreSQL or another reachable PostgreSQL server | Private R2 bucket or another S3-compatible service |
| Other infrastructure | Linux Docker host or container service with WebSockets and persistent background workers | Self-managed or hosted PostgreSQL | S3-compatible storage reachable by browsers and Phoenix |

The Flutter and Phoenix Dockerfiles build independently. The web container serves Flutter, event links, share previews and WebSocket proxy routes. The Phoenix release runs the API, MCP, Ecto, and Oban workers. PostgreSQL is required. Supabase supplies ordinary PostgreSQL in this architecture. User accounts, sign-in and authorization live in Phoenix.

- [Deploy on AWS or another Docker host](deploy/self-host.md)
- [Deploy on Cloudflare Containers with Supabase and R2](deploy/cloudflare/README.md)
- [Configure services and mobile clients](deploy/configuration.md)

## Source and verification

- `autogenesis/` contains Phoenix, its migrations, platform services, page doctrine, MCP and tests.
- `autogenesis_frontend/` contains the Flutter editor, event renderer and native/web clients.
- `checks/` contains the cross-client contract and agent journey checks. The checkout includes both application trees.
- [Design system](DESIGN-SYSTEM.md) · [Product flows](PRODUCT-FLOW.md) · [MCP architecture](AGENT-FIRST-MCP.md)

For the paired contract suite, install Elixir/OTP and Flutter matching the two Dockerfiles. Start a disposable PostgreSQL instance, set `PGUSER`, `PGPASSWORD`, `PGHOST`, and `PGPORT`. Run `mix deps.get` in `autogenesis`, `flutter pub get` in `autogenesis_frontend`, then `python3 checks/verify_contract.py` from the root. Tests use a separate database named `autogenesis_test` plus an optional `MIX_TEST_PARTITION` suffix.

## License

Mimi's source code is available under the [Apache License 2.0](LICENSE). See the [third-party notices](THIRD_PARTY.md) for the terms that apply to bundled photos, fonts and dependencies.
