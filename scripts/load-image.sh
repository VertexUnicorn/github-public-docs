#!/usr/bin/env bash
# Verifies and loads a github-public-docs image bundle. Each bundle includes a copy of this
# script, which reads the bundle files next to it. Loading needs Docker or Podman, but no
# network access unless you push to a registry.
#
# Usage: ./load-image.sh [--push REGISTRY/REPOSITORY]
#   --push  Also tag the image as REGISTRY/REPOSITORY:<tag> and REGISTRY/REPOSITORY:latest,
#           then push both tags.
#
# Set CONTAINER_ENGINE=docker or CONTAINER_ENGINE=podman to choose the engine. Otherwise the
# script uses Docker when its daemon is reachable, then Podman.
set -euo pipefail

usage="Usage: $0 [--push REGISTRY/REPOSITORY]"
push_to=
case "${1:-}" in
  --push)
    push_to=${2:-}
    if [ -z "$push_to" ]; then
      echo "$usage" >&2
      exit 2
    fi
    ;;
  "") ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac

cd "$(dirname "$0")"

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

echo "==> Verifying checksums"
sha256sum -c SHA256SUMS

tag=$(sed -n 's/^TAG=//p' IMAGE-INFO.txt)
archive=$(sed -n 's/^ARCHIVE=//p' IMAGE-INFO.txt)

echo "==> Loading $archive with $engine"
load_output=$("$engine" load -i "$archive")
echo "$load_output"
# The image keeps the name it had when it was bundled. Podman adds localhost/ to names
# without a registry.
image=$(printf '%s\n' "$load_output" | sed -n "s/^Loaded image: \(.*:$tag\)$/\1/p" | head -n 1)
if [ -z "$image" ]; then
  echo "Couldn't find an image tagged $tag in the load output." >&2
  exit 1
fi

if [ -n "$push_to" ]; then
  for push_tag in "$tag" latest; do
    echo "==> Pushing $push_to:$push_tag"
    "$engine" tag "$image" "$push_to:$push_tag"
    "$engine" push "$push_to:$push_tag"
  done
fi

echo "==> Loaded $image"
echo "Run it with: $engine run --rm -p 4000:4000 $image"
