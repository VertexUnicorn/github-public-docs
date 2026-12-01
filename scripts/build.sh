#!/usr/bin/env bash
# Builds the github/docs image from a fresh upstream checkout, smoke-tests it, and writes a
# transfer bundle to dist/ with scripts/bundle.sh. The CI workflow and local builds both run
# this script.
#
# Usage: scripts/build.sh [upstream-ref]
#   upstream-ref  github/docs branch or full commit SHA. Defaults to main.
#
# Optional environment variables:
#   PROXY_CA          Root CA file of a TLS-intercepting proxy. Only the npm ci and warmup
#                     build steps can read it, and the image doesn't store it.
#   CONTAINER_ENGINE  docker or podman. Defaults to docker when its daemon is reachable,
#                     otherwise podman.
#   TAG               Image and bundle tag. Defaults to <UTC date>-<first 10 chars of the SHA>.
#   NODE_IMAGE        Base image tag. Defaults to docker.io/library/node:26-slim. The script
#                     resolves it to a digest and builds from that digest.
#   IMAGE_SOURCE      URL for the org.opencontainers.image.source label. GHCR links the
#                     image to that repo. Defaults to https://github.com/github/docs.
#   SMOKE_TEST_PORT   Host port for the smoke test. Defaults to 4000.
#   SKIP_SMOKE_TEST   Set to 1 to skip starting the image and checking a few pages.
#   SKIP_BUNDLE       Set to 1 to skip writing the bundle to dist/.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
upstream_url=https://github.com/github/docs.git
ref=${1:-main}
image_name=github-public-docs
docs_dir=$repo_root/.cache/docs
node_image=${NODE_IMAGE:-docker.io/library/node:26-slim}

if [ -n "${CONTAINER_ENGINE:-}" ]; then
  engine=$CONTAINER_ENGINE
elif docker info >/dev/null 2>&1; then
  engine=docker
elif command -v podman >/dev/null 2>&1; then
  engine=podman
else
  echo "Neither a reachable Docker daemon nor Podman was found." >&2
  exit 1
fi

if [ -n "${PROXY_CA:-}" ] && [ ! -r "$PROXY_CA" ]; then
  echo "PROXY_CA is set to $PROXY_CA, but that file isn't readable." >&2
  exit 1
fi

echo "==> Fetching $upstream_url at $ref"
# .cache/docs belongs to this script, so a hard reset and clean can't lose anyone's work.
mkdir -p "$docs_dir"
if [ ! -d "$docs_dir/.git" ]; then
  git -C "$docs_dir" init -q -b main
  git -C "$docs_dir" remote add origin "$upstream_url"
fi
git -C "$docs_dir" fetch -q --depth 1 origin "$ref"
git -C "$docs_dir" checkout -q --force --detach FETCH_HEAD
git -C "$docs_dir" clean -q -fdx
sha=$(git -C "$docs_dir" rev-parse HEAD)
tag=${TAG:-$(date -u +%Y%m%d)-${sha:0:10}}
echo "    github/docs $sha, tag $tag"

echo "==> Resolving $node_image"
"$engine" pull -q "$node_image" >/dev/null
base_image=$("$engine" image inspect --format '{{index .RepoDigests 0}}' "$node_image")
echo "    $base_image"

echo "==> Building $image_name:$tag with $engine"
build_args=(
  build
  -f "$repo_root/Dockerfile"
  -t "$image_name:$tag"
  -t "$image_name:latest"
  --build-arg "NODE_IMAGE=$base_image"
  --build-arg "BUILD_SHA=$sha"
  --label "org.opencontainers.image.title=$image_name"
  --label "org.opencontainers.image.description=The GitHub Docs site from github/docs, in English, for environments without internet access"
  --label "org.opencontainers.image.licenses=CC-BY-4.0 AND MIT"
  --label "org.opencontainers.image.url=https://github.com/github/docs"
  --label "org.opencontainers.image.source=${IMAGE_SOURCE:-https://github.com/github/docs}"
  --label "org.opencontainers.image.revision=$sha"
  --label "org.opencontainers.image.version=$tag"
  --label "org.opencontainers.image.created=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  --label "org.opencontainers.image.base.name=$base_image"
)
if [ -n "${PROXY_CA:-}" ]; then
  build_args+=(--secret "id=proxy-ca,src=$PROXY_CA")
fi
if [ "$engine" = docker ]; then
  build_args+=(--progress=plain)
  # Podman forwards proxy variables to build steps on its own. Docker needs them as build args.
  for var in HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy; do
    if [ -n "${!var:-}" ]; then
      build_args+=(--build-arg "$var=${!var}")
    fi
  done
fi
"$engine" "${build_args[@]}" "$docs_dir"

smoke_test() {
  local image=$1 port=${SMOKE_TEST_PORT:-4000} name=$image_name-smoke-$$ ok=true path code
  echo "==> Smoke-testing $image on port $port"
  "$engine" run -d --rm --name "$name" -p "127.0.0.1:$port:4000" "$image" >/dev/null
  # --noproxy keeps local requests away from any configured proxy.
  if ! curl -fsS --noproxy '*' --retry 60 --retry-delay 2 --retry-all-errors --max-time 10 \
    -o /dev/null "http://127.0.0.1:$port/healthcheck"; then
    ok=false
  fi
  for path in /en /en/get-started /en/rest; do
    if ! $ok; then break; fi
    code=$(curl -sS --noproxy '*' -L -o /dev/null -w '%{http_code}' --max-time 120 \
      "http://127.0.0.1:$port$path") || code=000
    echo "    $path -> $code"
    if [ "$code" != 200 ]; then ok=false; fi
  done
  if ! $ok; then
    echo "Smoke test failed. Last container log lines:" >&2
    "$engine" logs "$name" 2>&1 | tail -n 40 >&2 || true
  fi
  "$engine" rm -f "$name" >/dev/null 2>&1 || true
  $ok
}

if [ "${SKIP_SMOKE_TEST:-}" != 1 ]; then
  smoke_test "$image_name:$tag"
fi

if [ "${SKIP_BUNDLE:-}" != 1 ]; then
  CONTAINER_ENGINE=$engine "$repo_root/scripts/bundle.sh" "$image_name:$tag"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "tag=$tag"
    echo "sha=$sha"
    echo "image=$image_name:$tag"
  } >>"$GITHUB_OUTPUT"
fi

echo "==> Built $image_name:$tag"
