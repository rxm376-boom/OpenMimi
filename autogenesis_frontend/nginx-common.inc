# Shared by both server blocks in nginx.conf (the apex and the custom-address
# hosts). The .inc extension keeps the image's conf.d/*.conf glob from
# loading these location rules outside a server block.

location = /agents { try_files $uri /index.html; }
location = /agent/session { try_files $uri /index.html; }
location ^~ /agent/drafts/ { try_files $uri /index.html; }

# A self-host can use one public origin for the app, OAuth, MCP and Phoenix
# sockets. The matcher runs ahead of the public handle and event URL routes.
location ~ ^/(api/|oauth/|auth/(?:apple|spotify|zoom)/callback$|verify/?$|mcp(?:/|$)|(?:agent-)?socket/|fonts/|files/|exports/|maps/tiles/|webhooks/|(?:u|eu|h|d|hf|j|p)/|share/|embed/|embed\.js$) {
    proxy_pass ${MIMI_BACKEND_URL};
    proxy_ssl_server_name on;
    proxy_http_version 1.1;
    proxy_set_header Host $mimi_proxy_host;
    proxy_set_header X-Forwarded-Host $http_host;
    proxy_set_header X-Forwarded-Proto $mimi_scheme;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $mimi_connection;
    proxy_buffering off;
}

# ── compression ────────────────────────────────────────────────────────────
# tool/build_web.py writes a .gz beside every large file; gzip_static serves
# it with no work per request. Anything without one is compressed on the fly.
# index.html is NEVER precompressed: SSI cannot edit a gzipped body.
gzip on;
gzip_static on;
gzip_vary on;
gzip_min_length 1024;
gzip_types text/css application/javascript text/javascript application/json
           application/wasm image/svg+xml font/ttf font/otf;

# ── the page ───────────────────────────────────────────────────────────────
# The app shell must never be cached stale, or deploys take days to land.
# Every SPA fallback lands here (try_files' last argument). SSI stitches the
# event's head in on event addresses (index.html reads $mimi_event).
location = /index.html {
    ssi on;
    add_header Cache-Control "no-cache, must-revalidate";
    try_files $uri =404;
}

# The loader names the build's folder (/v/<build>/), so it is revalidated
# every time, like the page.
location = /flutter_bootstrap.js {
    add_header Cache-Control "no-cache, must-revalidate";
    try_files $uri =404;
}

# Everything under /v/<build>/ is named by its build and never changes:
# a returning guest's browser keeps it for a year and asks for nothing.
location ^~ /v/ {
    add_header Cache-Control "public, max-age=31536000, immutable";
    try_files $uri =404;
}

# ── the event's head (EVENT-PAGE-PLAN §1) ──────────────────────────────────
# Only ever an SSI subrequest from index.html. The API answers with the
# preview tags, the resolved address and the loading screen's facts
# (ShareController.head/2). Short timeouts: a slow API costs the page its
# event head, never the page itself – SSI falls back to the plain head.
location = /__event_head {
    internal;
    proxy_pass ${MIMI_BACKEND_URL}/share/head;
    proxy_ssl_server_name on;
    proxy_pass_request_body off;
    proxy_set_header Content-Length "";
    proxy_set_header Host $mimi_proxy_host;
    proxy_set_header X-Forwarded-Host $http_host;
    proxy_set_header X-Original-URI $request_uri;
    proxy_set_header X-Original-Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header User-Agent $http_user_agent;
    proxy_set_header Accept-Encoding "";
    proxy_connect_timeout 1s;
    proxy_send_timeout 1s;
    proxy_read_timeout 2s;
}
