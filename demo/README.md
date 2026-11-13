# Demo environment

A self-contained, committed showcase of Subconscious used to generate the
browser-extension store screenshots. It runs the **real** engine and the
**real** extension against **fake, committed demo data** — no real account, no
secrets, no dev/prod engine involved.

## What's here

- `demo.env` — non-secret environment values for the demo engine (fixed port,
  data directory, and a **throwaway** Fernet key). Safe to commit: it only ever
  protects fake data.
- `engine-data/` — the committed engine data directory (SQLite database,
  settings, graphs). This is the seeded demo state the screenshots are taken
  against. Regenerate it with `scripts/demo_seed.ps1`.
- The engine runs as the `demo` environment: port **51513**, token
  `subconscious-demo-token`, data directory `Subconscious-demo`.

## How it fits together

1. `scripts/demo_engine.ps1` starts the engine in the demo environment pointed
   at `demo/engine-data`.
2. `scripts/demo_seed.ps1` fills a fresh demo database with a demo workspace,
   threads, agents and a file via the engine's REST API, then the result is
   committed so screenshots don't need re-seeding each time.
3. `scripts/build_extension.ps1 -Demo` builds an extension wired to the demo
   engine (`http://127.0.0.1:51513/api/v1/` + the demo token).
4. `scripts/screenshots/` drives real Edge + the demo extension and captures
   the store screenshots.

Run the whole chain from VS Code: **Tasks: Run Task → "Extension: Screenshots"**.

## Why a throwaway Fernet key is committed

The engine encrypts stored model/tool credentials in `data.enc` with a key from
the OS keyring. A committed demo database must decrypt on any machine, so the
demo environment pins `SUBCONSCIOUS_FERNET_KEY` to the fixed value in
`demo.env`. It guards nothing but fabricated demo data and must never be reused
for a real environment.
