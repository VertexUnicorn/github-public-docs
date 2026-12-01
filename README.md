# github-public-docs

This repo builds a container image of the [GitHub Docs site](https://github.com/github/docs)
for environments without internet access, and publishes it to the GitHub Container Registry:

```sh
docker pull ghcr.io/vertexunicorn/github-public-docs:latest
```

The upstream production image depends on GitHub-internal resources, so this repo uses its own
[`Dockerfile`](Dockerfile), adapted from the upstream one. The image differs from the
github.com site in these ways:

- It serves English only, because the translation repos are private.
- It doesn't include early-access content, which is also private.
- Pages for retired GitHub Enterprise Server versions are fetched from the internet when
  requested. Without internet access, those pages don't load.

## How builds run

The [build workflow](.github/workflows/build.yml) runs:

- **Daily at 04:23 UTC.** It skips the build when `:latest` already holds the current
  `github/docs` commit.
- **When you push a change** to `Dockerfile`, `scripts/`, or the workflow file to `main`.
- **When you start it manually.** Go to **Actions > Build docs image > Run workflow**, or run
  `gh workflow run build.yml`. You can pick a `github/docs` branch or commit, and force a build
  when `:latest` already holds that commit.

Each build does the following:

1. Fetches `github/docs` and builds the image with [`scripts/build.sh`](scripts/build.sh).
2. Smoke-tests the image: starts it and checks that a few pages load.
3. Pushes the image to GHCR with two tags: `latest`, and the build date plus the upstream
   commit, such as `20261201-3a9854131a`.
4. Deletes image versions older than the newest 30. Change `KEEP_VERSIONS` in the workflow to
   keep more.

GitHub pauses scheduled workflows in public repos after 60 days without repo activity. The
workflow re-enables itself on each run to keep the schedule going. If the schedule stops
anyway, enable the workflow again on the **Actions** tab.

### When the upstream Dockerfile changes

[`upstream/Dockerfile`](upstream/Dockerfile) is the copy of the upstream production
Dockerfile that this repo's `Dockerfile` was adapted from. When the upstream file changes,
the build still runs, and the workflow opens an issue that shows the diff. To resolve it:

1. Port the relevant changes to `Dockerfile`.
2. Copy the new upstream file to `upstream/Dockerfile`.
3. Push to `main`. The push starts a new build.

## Move an image into an offline environment

1. On a machine with internet access and Docker or Podman, clone this repo and bundle the
   latest image:

   ```sh
   scripts/bundle.sh
   ```

   The script pulls `ghcr.io/vertexunicorn/github-public-docs:latest` and writes these files
   to `dist/`:

   | File | Contents |
   | --- | --- |
   | `github-public-docs-<tag>.tar.gz` | The image, from `docker save`, gzipped. |
   | `IMAGE-INFO.txt` | The tag, upstream commit, base image digest, and Node version. |
   | `load-image.sh` | Verifies the checksums and loads the image. |
   | `SHA256SUMS` | Checksums for the other three files. |

   To bundle a specific version, pass it: `scripts/bundle.sh --pull ghcr.io/vertexunicorn/github-public-docs:<tag>`.

2. Copy the `dist` directory into the offline environment.
3. In the offline environment, verify and load the image:

   ```sh
   ./dist/load-image.sh
   ```

   To also push the image to an internal registry, tagged with its version and `latest`:

   ```sh
   ./dist/load-image.sh --push registry.example.com/github-public-docs
   ```

4. Run the image with the name that `load-image.sh` prints:

   ```sh
   docker run --rm -p 4000:4000 ghcr.io/vertexunicorn/github-public-docs:<tag>
   ```

   The site is at `http://localhost:4000`, and `/healthcheck` returns 200 once the server is
   ready. When the container is stopped, the server stops serving requests right away, but
   it only exits after 25 seconds. `docker stop` kills it after 10 seconds, which is
   harmless because the server keeps no state. To let it exit on its own, add
   `--stop-timeout 30`.

## Build locally

`scripts/build.sh` fetches `github/docs` into `.cache/docs`, builds and smoke-tests the image,
and writes the same bundle to `dist/`. It needs Docker or Podman, Git, and curl. The first
fetch downloads about 1 GB.

```sh
scripts/build.sh            # Build the latest commit on main.
scripts/build.sh <sha>      # Build a specific commit.
```

To build behind a proxy, set the usual `HTTP_PROXY` and `HTTPS_PROXY` variables. If the proxy
re-signs TLS traffic, also pass its root CA:

```sh
PROXY_CA=/path/to/proxy-root-ca.pem scripts/build.sh
```

The script mounts the CA file only into the build steps that download packages, so it doesn't
end up in the image. See the top of `scripts/build.sh` for the other options.

## Licenses

The GitHub Docs content is licensed under [CC-BY-4.0](https://github.com/github/docs/blob/main/LICENSE),
and its code under the [MIT license](upstream/LICENSE-CODE). `Dockerfile` and
`upstream/Dockerfile` come from that code.
