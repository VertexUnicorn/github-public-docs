# Builds github/docs without GitHub-internal resources. scripts/build.sh runs this file with a
# github/docs checkout as the build context.
#
# It is adapted from the github/docs production Dockerfile, which upstream/Dockerfile copies.
# The build workflow opens an issue when the upstream file changes. Differences:
# - The base image is the official Node image instead of the internal gh-base-noble image.
#   It already ships Node and a node user, so the build skips apt, NodeSource, and the
#   GitHub package mirror secrets. Nothing in the build or the server needs git.
# - The private docs-early-access and docs-internal.<lang> repos are not cloned, so the
#   image serves English only (ENABLED_LANGUAGES=en).
# - GitHub's deployment platform normally provides NODE_ENV, PORT, and ENABLED_LANGUAGES.
#   This image sets them itself.
#
# Behind an HTTP proxy, Podman forwards the host's *_PROXY variables to build steps by default.
# Docker needs them as build args, which scripts/build.sh passes.
# If the proxy re-signs TLS traffic, pass its root CA as the optional proxy-ca secret.
# The npm ci and warmup steps trust it through NODE_EXTRA_CA_CERTS, and no layer stores it.
# Without the secret, Node logs a harmless "Ignoring extra certs" warning.

# scripts/build.sh pins this tag to the digest it resolves at build time.
ARG NODE_IMAGE=docker.io/library/node:26-slim
FROM ${NODE_IMAGE} AS base
# Fail the build unless the image ships Node 26.x at 26.12.1 or later (CVE-2026-111497 brotli decoder fix).
RUN node -e 'const [maj, min, pat] = process.versions.node.split(".").map(Number); if (maj !== 26 || min < 12 || (min === 12 && pat < 1)) { throw new Error("Node 26.x >= 26.12.1 required (brotli CVE-2026-111497), got " + process.versions.node); }'
# Stages built FROM base inherit this ARG, so every later stage can use APP_HOME.
ARG APP_HOME="/home/node/app"
RUN mkdir -p $APP_HOME && chown -R node:node $APP_HOME

# The production build clones private early-access and translation repos in this stage.
# This build uses only the public content and leaves translations/ empty, so the later
# COPY --from=clones steps work the same as they do upstream.
FROM base AS clones
USER node:node
WORKDIR $APP_HOME
COPY --chown=node:node content content/
COPY --chown=node:node assets assets/
COPY --chown=node:node data data/
RUN mkdir translations

FROM base AS all_deps
USER node:node
WORKDIR $APP_HOME
COPY --chown=node:node package.json package-lock.json ./
RUN --mount=type=secret,id=proxy-ca,mode=0444 \
  NODE_EXTRA_CA_CERTS=/run/secrets/proxy-ca npm ci --registry https://registry.npmjs.org/

FROM all_deps AS prod_deps
RUN npm prune --omit=dev --ignore-scripts

FROM base AS build
USER node:node
WORKDIR $APP_HOME
COPY --chown=node:node src src/
COPY --chown=node:node package.json ./
COPY --chown=node:node next.config.ts ./
COPY --chown=node:node tsconfig.json ./
COPY --chown=node:node --from=clones $APP_HOME/data data/
COPY --chown=node:node --from=clones $APP_HOME/assets assets/
COPY --chown=node:node --from=clones $APP_HOME/content content/
COPY --chown=node:node --from=clones $APP_HOME/translations translations/
COPY --chown=node:node --from=all_deps $APP_HOME/node_modules node_modules/
RUN npm run build && rm -rf .next/cache/webpack

FROM build AS warmup_cache
# Native fetch ignores *_PROXY variables unless NODE_USE_ENV_PROXY=1. Without a proxy, it has no effect.
RUN --mount=type=secret,id=proxy-ca,mode=0444 \
  NODE_USE_ENV_PROXY=1 NODE_EXTRA_CA_CERTS=/run/secrets/proxy-ca npm run warmup-remotejson

FROM base AS production
USER node:node
WORKDIR $APP_HOME
COPY --chown=node:node src src/
COPY --chown=node:node package.json ./
COPY --chown=node:node next.config.ts ./
COPY --chown=node:node tsconfig.json ./
COPY --chown=node:node --from=clones $APP_HOME/data data/
COPY --chown=node:node --from=clones $APP_HOME/assets assets/
COPY --chown=node:node --from=clones $APP_HOME/content content/
COPY --chown=node:node --from=clones $APP_HOME/translations translations/
COPY --chown=node:node --from=prod_deps $APP_HOME/node_modules node_modules/
COPY --chown=node:node --from=build $APP_HOME/.next .next/
COPY --chown=node:node --from=warmup_cache $APP_HOME/.remotejson-cache .remotejson-cache/
# Expose the build SHA at runtime when callers pass --build-arg BUILD_SHA=abc123.
ARG BUILD_SHA
ENV BUILD_SHA=$BUILD_SHA
ENV NODE_ENV=production
ENV PORT=4000
ENV ENABLED_LANGUAGES=en
# --max-old-space-size-percentage needs Node 24+ and tracks the cgroup memory limit.
# 80% leaves headroom for off-heap memory (Buffers, V8 code cache, libuv) and the OS.
ENV NODE_OPTIONS="--max-old-space-size-percentage=80"
EXPOSE 4000
CMD ["node_modules/.bin/tsx", "src/frame/server.ts"]
