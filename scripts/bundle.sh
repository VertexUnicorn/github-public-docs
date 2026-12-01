#!/usr/bin/env bash
# Writes a transfer bundle for a github-public-docs image to dist/: the gzipped image archive,
# IMAGE-INFO.txt, load-image.sh, and SHA256SUMS. Copy dist/ to a machine without internet
# access and run load-image.sh there.
#
# Usage: scripts/bundle.sh [--pull] [IMAGE]
#   IMAGE   An image that scripts/build.sh built, including its tag. Defaults to
#           ghcr.io/vertexunicorn/github-public-docs:latest, which the script always pulls.
#   --pull  Pull IMAGE before bundling it.
#
# Set CONTAINER_ENGINE=docker or CONTAINER_ENGINE=podman to choose the engine. Otherwise the
# script uses Docker when its daemon is reachable, then Podman.
set -euo pipefail

usage="Usage: $0 [--pull] [IMAGE]"
pull=false
if [ "${1:-}" = --pull ]; then
  pull=true
  shift
fi
if [ $# -gt 1 ]; then
  echo "$usage" >&2
  exit 2
fi
image=${1:-}
if [ -z "$image" ]; then
  image=ghcr.io/vertexunicorn/github-public-docs:latest
  pull=true
fi

repo_root=$(cd "$(dirname "$0")/.." && pwd)
dist_dir=$repo_root/dist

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

if $pull; then
  echo "==> Pulling $image"
  "$engine" pull "$image"
fi

label() {
  "$engine" image inspect --format "{{index .Config.Labels \"$1\"}}" "$image"
}
tag=$(label org.opencontainers.image.version)
if [ -z "$tag" ] || [ "$tag" = "<no value>" ]; then
  echo "$image has no org.opencontainers.image.version label. Build it with scripts/build.sh." >&2
  exit 1
fi

# Name the archived image after its version, so loading it never depends on :latest.
case ${image##*:} in
  */*) repository=$image ;;
  *) repository=${image%:*} ;;
esac
versioned=$repository:$tag
"$engine" tag "$image" "$versioned"

echo "==> Writing the bundle for $versioned to $dist_dir"
rm -rf "$dist_dir"
mkdir -p "$dist_dir"
archive=github-public-docs-$tag.tar.gz
compress=gzip
if command -v pigz >/dev/null 2>&1; then compress=pigz; fi
"$engine" save "$versioned" | "$compress" >"$dist_dir/$archive"

upstream_commit=$(label org.opencontainers.image.revision)
runtime=$("$engine" run --rm --entrypoint node "$versioned" \
  -p 'process.version + " " + process.env.ENABLED_LANGUAGES')
cat >"$dist_dir/IMAGE-INFO.txt" <<EOF
TAG=$tag
IMAGE=$versioned
IMAGE_ID=$("$engine" image inspect --format '{{.Id}}' "$versioned")
ARCHIVE=$archive
UPSTREAM_COMMIT=$upstream_commit
UPSTREAM_COMMIT_URL=https://github.com/github/docs/commit/$upstream_commit
BASE_IMAGE=$(label org.opencontainers.image.base.name)
NODE_VERSION=${runtime%% *}
ENABLED_LANGUAGES=${runtime#* }
BUILT_AT=$(label org.opencontainers.image.created)
BUNDLED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
cp "$repo_root/scripts/load-image.sh" "$dist_dir/"
(cd "$dist_dir" && sha256sum -- "$archive" IMAGE-INFO.txt load-image.sh >SHA256SUMS)

echo "==> Done"
ls -lh "$dist_dir"
