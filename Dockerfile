# Multi-stage build → a self-contained Elixir release (.docs/06). Assets are built
# with the esbuild/tailwind standalone binaries (no Node needed in the build).
#
# Builder is the official `elixir:1.18-otp-27` image (bookworm-based). NOTE: the
# hexpm `…-erlang-27.2-…-slim` variant ships OTP 27.2, whose stricter TLS cert
# validation rejects the (legitimate) builds.hex.pm Let's Encrypt chain during
# `mix local.hex` (key_usage_mismatch) — the official image avoids it. Runner is
# the matching bookworm-slim so the bundled ERTS/NIFs are libc-compatible.
ARG BUILDER_IMAGE="elixir:1.18-otp-27"
ARG RUNNER_IMAGE="debian:bookworm-slim"

FROM ${BUILDER_IMAGE} AS builder

RUN apt-get update -y && apt-get install -y build-essential git curl ca-certificates \
    && update-ca-certificates \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

WORKDIR /app
RUN mix local.hex --force && mix local.rebar --force

ENV MIX_ENV=prod

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
RUN mkdir config
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY priv priv
COPY assets assets
COPY lib lib

# esbuild + tailwind (+ heroicons from deps) → digested static assets.
RUN mix assets.deploy
RUN mix compile

COPY config/runtime.exs config/
COPY rel rel
RUN mix release

# ---- Runtime image: just the release + runtime libs ----
FROM ${RUNNER_IMAGE} AS app

RUN apt-get update -y \
    && apt-get install -y libstdc++6 openssl libncurses6 locales ca-certificates \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8

WORKDIR /app
RUN useradd --create-home app
COPY --from=builder --chown=app:app /app/_build/prod/rel/nerve ./
COPY --chown=app:app rel/entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh

USER app
ENTRYPOINT ["/app/entrypoint.sh"]
CMD ["start"]
