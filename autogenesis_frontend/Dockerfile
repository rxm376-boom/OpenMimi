FROM debian:bookworm-slim AS flutter_build
ARG FLUTTER_VERSION=3.44.3
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git python3-fonttools unzip xz-utils && \
    rm -rf /var/lib/apt/lists/*
# Build environments with a private trust root may supply a CA bundle.
RUN --mount=type=secret,id=build_ca_bundle \
    if test -f /run/secrets/build_ca_bundle; then cat /run/secrets/build_ca_bundle >> /etc/ssl/certs/ca-certificates.crt; fi
RUN git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter.git /opt/flutter
ENV PATH="/opt/flutter/bin:${PATH}" FLUTTER_SUPPRESS_ANALYTICS=true TAR_OPTIONS=--no-same-owner
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get --enforce-lockfile
ARG MIMI_BACKEND_ORIGIN=""
ARG MIMI_WEB_ORIGIN=""
ARG GOOGLE_WEB_CLIENT_ID=""
ARG APPLE_SERVICES_ID=""
ARG APPLE_REDIRECT_URI=""
ARG MIMI_OPTIMIZE_IMAGES=""
ARG FIREBASE_API_KEY=""
ARG FIREBASE_APP_ID=""
ARG FIREBASE_MESSAGING_SENDER_ID=""
ARG FIREBASE_PROJECT_ID=""
ARG FIREBASE_AUTH_DOMAIN=""
ARG FIREBASE_STORAGE_BUCKET=""
ARG FIREBASE_WEB_VAPID_KEY=""
# The release compiler only reads its inputs; mounting them in this step keeps
# large Flutter SDK snapshots out of intermediate source-copy layers.
RUN --mount=type=bind,source=lib,target=/app/lib \
    --mount=type=bind,source=web,target=/app/web \
    --mount=type=bind,source=assets,target=/app/assets \
    --mount=type=bind,source=tool,target=/app/tool \
    python3 tool/build_web.py --no-pub --no-wasm-dry-run --no-web-resources-cdn --dart-define="MIMI_BACKEND_ORIGIN=${MIMI_BACKEND_ORIGIN}"

FROM nginx:alpine
ENV MIMI_BACKEND_URL=http://phoenix:4000 MIMI_WEB_HOST=localhost
ENV NGINX_ENVSUBST_FILTER="^MIMI_(BACKEND_URL|WEB_HOST)$"
# The stock nginx entrypoint expands the upstream only. Its own request,
# websocket and SSI variables remain nginx expressions.
COPY nginx.conf /etc/nginx/templates/default.conf.template
COPY nginx-common.inc /etc/nginx/templates/mimi-common.inc.template
COPY --from=flutter_build /app/build/web /usr/share/nginx/html
EXPOSE 80
