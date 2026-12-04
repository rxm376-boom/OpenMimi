# Find eligible builder and runner images on Docker Hub. We use Ubuntu/Debian
# instead of Alpine to avoid DNS resolution issues in production.
#
# https://hub.docker.com/r/hexpm/elixir/tags?name=ubuntu
# https://hub.docker.com/_/ubuntu/tags
#
# This file is based on these images:
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the build image
#   - https://hub.docker.com/_/debian/tags?name=trixie-20260518-slim - for the release image
#   - https://pkgs.org/ - resource for finding needed packages
#   - Ex: docker.io/hexpm/elixir:1.19.5-erlang-28.1-debian-trixie-20260518-slim
#
ARG ELIXIR_VERSION=1.19.5
ARG OTP_VERSION=28.1
ARG DEBIAN_VERSION=trixie-20260518-slim

ARG BUILDER_IMAGE="docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="docker.io/debian:${DEBIAN_VERSION}"

FROM ${BUILDER_IMAGE} AS builder

# install build dependencies
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git curl \
  && rm -rf /var/lib/apt/lists/*

# prepare build dir
WORKDIR /app

# Pin archives from builds.hex.pm/installs/{hex,rebar}.csv for the builder OTP major.
# Check these two pins when changing the Elixir or OTP versions above.
# A build behind a TLS-inspecting proxy may supply its trusted CA bundle
# with --secret id=build_ca,src=/path/to/ca-bundle.crt.
ENV HEX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt MIX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt
RUN --mount=type=secret,id=build_ca \
  if [ -f /run/secrets/build_ca ]; then cat /run/secrets/build_ca >> /etc/ssl/certs/ca-certificates.crt; fi \
  && curl -fsSL --retry 3 https://builds.hex.pm/installs/1.19.0/hex-2.7.0-otp-28.ez -o /tmp/hex.ez \
  && echo "3f5afc39d819e45b699933c4a9bfdf9601f3fbbde9f3f73f19db9cda4bf878e0e0967d3084789b320732d1291341ba22d5e8b829cca1a113ac4ada7a9b3f59f2  /tmp/hex.ez" | sha512sum -c - \
  && mix archive.install /tmp/hex.ez --force \
  && curl -fsSL --retry 3 https://builds.hex.pm/installs/1.18.4/rebar3-3.28.0-otp-28 -o /usr/local/bin/rebar3 \
  && echo "518c2956c6a73a3522fd13b5c2a031c7524ee753c956161d37a38803be568ed1d7d7fae62ab31989d197271f12198ba9f2616fbc94bc042b6775b1be619eeedc  /usr/local/bin/rebar3" | sha512sum -c - \
  && chmod +x /usr/local/bin/rebar3
ENV MIX_REBAR3=/usr/local/bin/rebar3

# set build ENV
ENV MIX_ENV="prod"

# install mix dependencies
COPY mix.exs mix.lock ./
RUN mix deps.get --check-locked --only $MIX_ENV
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

RUN mix assets.setup

# Bind only release inputs. This also avoids duplicating the compiled dependency
# tree between steps on Docker engines that use the VFS storage driver.
RUN --mount=type=bind,source=lib,target=/src/lib \
    --mount=type=bind,source=priv,target=/src/priv \
    --mount=type=bind,source=assets,target=/src/assets \
    --mount=type=bind,source=rel,target=/src/rel \
    --mount=type=bind,source=config/runtime.exs,target=/src/runtime.exs \
    cp -a /src/lib /src/priv /src/assets /src/rel . \
    && mix compile \
    && mix assets.deploy \
    && cp /src/runtime.exs config/runtime.exs \
    && mix release

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
FROM ${RUNNER_IMAGE} AS final

# resvg = SVG->PNG rasterizer for personalized OG share cards (Autogenesis.ShareCard).
# fonts-dejavu-core = guaranteed system fallback face if a Google-Font fetch fails.
# If `resvg` is ever unavailable in apt, drop in a prebuilt binary
# (https://github.com/linebender/resvg/releases) and set RESVG_PATH to its path.
RUN apt-get update \
  && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 locales ca-certificates resvg fonts-dejavu-core \
  && rm -rf /var/lib/apt/lists/*

# Set the locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
  && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"
RUN chown nobody /app

# set runner ENV
ENV MIX_ENV="prod"

# Only copy the final release from the build stage
COPY --from=builder --chown=nobody:root /app/_build/${MIX_ENV}/rel/autogenesis ./

USER root
RUN chmod +x /app/bin/server
USER nobody

# If using an environment that doesn't automatically reap zombie processes, it is
# advised to add an init process such as tini via `apt-get install`
# above and adding an entrypoint. See https://github.com/krallin/tini for details
# ENTRYPOINT ["/tini", "--"]

CMD ["/app/bin/server"]
