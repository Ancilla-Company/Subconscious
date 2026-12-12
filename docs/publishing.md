# Notes on Publishing Subconscious

## Browser extension origins and server CORS

The Chromium extension's side panel is a Flutter-web build that calls the
production API (`https://api.subconscious.chat`) as a normal browser `fetch`.
That request carries the page origin `chrome-extension://<id>` and is subject to
CORS, so **every extension id that talks to production must be listed in the
server's `CORS_ALLOWED_ORIGINS`** (exact origin, no trailing slash). Missing it
shows up as "No 'Access-Control-Allow-Origin' header" on the login preflight.

Each distribution channel has its own stable id:

| Channel | Origin to allow | Covers |
| --- | --- | --- |
| Chrome Web Store | `chrome-extension://<chrome-id>` | Chrome, Brave, Opera, Vivaldi and other Chromium browsers that install the Web Store build |
| Microsoft Edge Add-ons | `chrome-extension://<edge-id>` | Microsoft Edge |
| Local unpacked (pinned `key`) | `chrome-extension://<pinned-id>` | Any Chromium browser loading the folder unpacked |

Where to register them:

- Server defaults: `subconscious-server/app/config.py` (`cors_allowed_origins`,
  placeholders commented in).
- Server template: `subconscious-server/.env.example` (`CORS_ALLOWED_ORIGINS`).
- Production (authoritative): the `CORS_ALLOWED_ORIGINS` line in the deployed
  env (`secrets/prod.remote.env`). This overrides the defaults, so the real ids
  must be added here. After editing, redeploy/restart the server.

### Stable id for the unpacked build

Loaded unpacked, an extension's id is derived from its public key. Without a
pinned key the id is path-derived and differs per machine, which is useless for
an allowlist. Pin it by adding a `key` (the base64 public key) to
`apps/chromium_extension/manifest.json`; the id is then the same everywhere.
Generate a keypair and compute the id with Chrome's own derivation (or load the
folder once in developer mode, copy the assigned id and the generated key from
`chrome://extensions`), then record the id in the CORS allowlist above. Keep the
private key out of git (it belongs under `secrets/`).

## Edge Addons
[Subconscious Edge Addons Listing]()
[Microsoft Edge Addons](https://microsoftedge.microsoft.com/addons/Microsoft-Edge-Extensions-Home)
[Publishing API Documentation](https://learn.microsoft.com/en-us/microsoft-edge/extensions/update/api/using-addons-api?tabs=v1-1)

## Docker Hub
