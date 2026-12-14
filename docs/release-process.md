# Release process

Releases follow "build once, publish many". The GitHub Release is the canonical record. Store
promotion happens later, from that release, and never rebuilds.

```
push to main (merged PR or direct push)
  └─► release.yml
        ├─ version      reads VERSION, runs set_version.py --check, looks for tag vX.Y.Z
        ├─ extension    subconscious-extension-vX.Y.Z.zip
        ├─ windows      portable zip + unsigned MSIX
        ├─ unix         linux-x64 / macos-arm64 tarballs (best effort)
        └─ release      checksums.txt + GitHub Release vX.Y.Z
              │
  promote independently (manual, from the Actions tab, `gh`, or the API)
              ├─► publish-edge.yml
              ├─► publish-msstore.yml
              └─► publish-docker.yml     later: Chrome, Play, ...
```

## Triggers

Only pushes to `main` run `release.yml`, which covers a merged pull request and a direct push.
Unmerged pull requests do nothing. If the tag `v<version>` already exists, the version job
reports it and every build and the release job are skipped, so ordinary merges cost nothing.
Bump `VERSION` to cut a release.

## Versioning

The root `VERSION` file (`X.Y.Z`) is the single source of truth. To change it:

```shell
python scripts/set_version.py 0.2.0   # writes VERSION and stamps every file below
python scripts/set_version.py --check # exits 1 if anything disagrees (CI runs this)
```

The script (standard library only) stamps `pubspec.yaml`, every `apps/*/pubspec.yaml` (an existing
`+build` suffix is kept), `engine/pyproject.toml`, `apps/chromium_extension/manifest.json` and the
engine's `__version__` (written as `vX.Y.Z`, its existing format). Those files stay committed so a
fresh checkout, `flutter run` and the Docker build (whose context is `engine/`) work without extra
steps. Never edit them by hand.

Build numbers: CI passes `--build-name=<VERSION> --build-number=<run number>` to Flutter, so the
store and OS build code increases on every run. The MSIX uses `X.Y.Z.0`. The TUI is not built or shipped.

## Artifacts

GitHub Release assets (`release-assets-*` workflow artifacts feed them):

| Asset | Source |
| --- | --- |
| `subconscious-extension-vX.Y.Z.zip` | `scripts/build_extension.ps1 -Zip` (production) |
| `subconscious-windows-x64-portable.zip` | `gui/`, `engine/` |
| `subconscious-linux-x64.tar.gz` | best effort |
| `subconscious-macos-arm64.tar.gz` | best effort, unsigned |
| `checksums.txt` | SHA-256 of every asset above |

Deployment artifacts, kept as workflow artifacts (90 days) and not attached to the release:

| Artifact | Content |
| --- | --- |
| `deploy-msstore-vX.Y.Z` | `subconscious-vX.Y.Z.msix`, unsigned. Microsoft signs it on ingestion. Never link the unsigned file to end users. |

## Publish workflows

Each target is a `workflow_dispatch` workflow taking a `version` input (for example `v0.1.0`).
It downloads from that GitHub Release, verifies `checksums.txt`, and submits. `release.yml`
does not change when a target is added. Credentials are never in the repo: each workflow runs in
its own GitHub Environment, which holds the secrets and can require reviewers for approval.

| Workflow | Status | Environment | Secrets to configure in that environment |
| --- | --- | --- | --- |
| `release.yml` | done | none | none (uses the built-in `GITHUB_TOKEN`) |
| `publish-edge.yml` | done | `stores` | `EDGE_CLIENT_ID`, `EDGE_API_KEY`, `EDGE_PRODUCT_ID` |
| `publish-msstore.yml` | done | `stores` | `MSSTORE_TENANT_ID`, `MSSTORE_CLIENT_ID`, `MSSTORE_CLIENT_SECRET`, `MSSTORE_SELLER_ID`, `MSSTORE_PRODUCT_ID` |
| `publish-docker.yml` | done | `stores` | none (uses the built-in `GITHUB_TOKEN` with `packages: write`) |
| `publish-chrome.yml` | planned | `stores` | Chrome Web Store client id, client secret, refresh token, extension id |
| `publish-android.yml` | planned | `play` | Play service account JSON, upload keystore and passwords |

The Edge and Store workflows share one `stores` environment (secret names do not collide), so one
reviewer rule gates every store promotion. Split it into per-store environments later if you
need different approvers.

`publish-msstore.yml` inputs: `version` and `submit` (default false: upload to the draft
submission, then submit from Partner Center). It reads the MSIX from the `deploy-msstore-<tag>`
artifact of the release run, which expires after 90 days. It uses the `msstore` CLI
(`microsoft/setup-msstore-cli`), written from memory and not yet run, so check the
[msstore CLI docs](https://learn.microsoft.com/en-us/windows/apps/publish/msstore-dev-cli/overview)
for flag names on the first run. The first Store submission must be created in Partner Center
by hand; this workflow updates an existing product.

`publish-docker.yml` pushes the headless engine to `ghcr.io/<owner>/<repo>-engine` (lowercased),
tagged `X.Y.Z` and `X.Y`, plus `latest` only when the `latest` input is true. Inputs: `version`,
`latest`, `platforms` (default `linux/amd64`; add `linux/arm64` if wanted). The image is built from
`packaging/docker/Dockerfile.engine` at the release tag, since an image is not a release asset. Make
the package visible (public, or grant the server's pull token) in the GitHub package settings.

Running the image: mount a volume at `/data` and pass `SUBCONSCIOUS_FERNET_KEY` (a url-safe base64
32 byte key) at run time, from the server's secret store, never baked into the image. Other
settings use the engine's `SUBCONSCIOUS_*` variables (`SUBCONSCIOUS_PORT`, `SUBCONSCIOUS_SERVER_URL`,
`SUBCONSCIOUS_NODE_ID`). The image listens on all interfaces on port 51516; the engine's API token is
printed in the container log at startup, so put a firewall or TLS proxy in front of it. The
container has no OS keyring, so anything the engine stores through `keyring` (such as the account
session token) needs a decision before relying on it headless. The image has not been built or run yet.

`publish-edge.yml` inputs: `version` (release tag) and `submit` (false uploads the package as the
draft without sending it for certification). Re-running it with the same version is safe.

## Known limits

- Android is not built here. The release build is still signed with the debug key
  (`apps/unified_app/android/app/build.gradle.kts`), so an AAB for the Play Store needs a real
  upload keystore first.
- Linux and macOS are `experimental` in `release.yml`: a failure there does not block the release.
- Third-party actions are pinned to major tags. Pin to commit SHAs if you need stricter supply-chain control.
- Flutter is pinned to `FLUTTER_VERSION` in `release.yml`. Keep it in line with the local toolchain.
- `publish-edge.yml` follows the Edge Add-ons publish API v1.1 from memory and has not been run against the store.
