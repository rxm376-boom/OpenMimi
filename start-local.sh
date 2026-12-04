#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ ! -f .env ]]; then
  umask 077
  env_file=$(mktemp .env.XXXXXX)
  trap 'rm -f -- "$env_file"' EXIT
  db_password=$(openssl rand -hex 32)
  secret_key=$(openssl rand -hex 64)
  cat > "$env_file" <<EOF
POSTGRES_PASSWORD=$db_password
DATABASE_URL=ecto://mimi:$db_password@db:5432/mimi
SECRET_KEY_BASE=$secret_key
FRONTEND_URL=http://localhost:${WEB_PORT:-3000}
BACKEND_URL=http://localhost:${API_PORT:-4000}
EOF
  # A simultaneous start may have already installed its credentials.
  ln "$env_file" .env || [[ -f .env ]]
fi

docker compose -f compose.yaml -f compose.local.yaml up --build -d
