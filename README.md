# Subconscious

<div align="center">
  <img alt="Subconscious banner" src="docs/white_banner.png" width="100%" />
</div>

<p align="center">
  <em>A local-first, agentic AI platform. A Python engine runs your agents; Flutter and Dart clients connect to it from desktop, mobile, web, and the terminal.</em>
</p>

> **Status: pre-release (0.1.0).** APIs, configuration, and UI are still changing.

<!-- TODO: add a screenshot of the Flutter app, e.g. docs/screenshots/thread.png -->

## Features

- **Local-first**: chats, logs, and settings are stored on your machine in SQLite.
- **Bring your own models**: connect your own provider keys or local servers. Keys are encrypted at rest and never returned by the API.
- **Agent graphs**: a foreground interactive graph plus a background "subconscious" graph, both declared as JSON and run with `pydantic-graph`.
- **Built-in tools**: filesystem, calculator, time, weather, todo, memory, notes, contacts, knowledge, and more. Tool use is approval-gated.
- **Workspaces and threads**: organize threads by workspace, with file tagging, attachments, and file preview.
- **Local RAG**: index and search workspace files locally.
- **Multiple clients**: adaptive Flutter app, terminal UI, Chromium extension, and CLI.

## Repository layout

| Path | Description |
| --- | --- |
| `engine/` | Python engine: REST, SSE, and WebSocket API, persistence, agent execution, tools, CLI. See [engine/README.md](engine/README.md). |
| `apps/core_business_logic/` | Pure Dart models, API contracts, and repositories. |
| `apps/shared_ui_kit/` | Flutter design tokens, themes, and shared widgets. |
| `apps/unified_app/` | Adaptive Flutter app (Android, iOS, Linux, macOS, Web, Windows). See [apps/unified_app/README.md](apps/unified_app/README.md). |
| `apps/tui_app/` | Pure Dart terminal client. |
| `apps/chromium_extension/` | Manifest V3 browser extension. See [apps/chromium_extension/README.md](apps/chromium_extension/README.md). |
| `docs/` | Design notes and style guide. |
| `tests/` | Engine tests. |

## Getting started

### Prerequisites

- Python 3.11 or newer
- Flutter 3.47.2 or newer (Dart 3.13.2 or newer)
- A supported Flutter toolchain for your target platform (Windows desktop builds need Microsoft's Windows compiler toolchain)

### 1. Start the engine

```shell
cd engine
python -m pip install -e .
subconscious start --dev
```

Production is the default: port `51516`, a generated token, and the standard data directory. Set `SUBCONSCIOUS_ENV=development` (or pass `--dev`) for development mode: port `51515`, the token `subconscious-dev-token`, and a separate `-dev` data directory, so both can run on one machine. Run `subconscious --help` for all commands.

### 2. Run a client

```shell
flutter pub get
flutter run -d <device> -t apps/unified_app/lib/main.dart
```

Or the terminal client:

```shell
dart run apps/tui_app/bin/main.dart
```

### Checks

```shell
flutter analyze
python -m pytest
```

## Build output paths

All paths are relative to the repository root. The build directories (`build/`, `apps/unified_app/build/`, `apps/chromium_extension/app/`) are generated and git-ignored.

### Chromium extension (`scripts/build_extension.ps1`)

Each flavour builds into its own self-contained folder, so loading one flavour as an unpacked extension is never clobbered by the next flavour's build.

| Build | Output path |
| --- | --- |
| Loadable unpacked extension (dev) | `build/extension/dev/` |
| Loadable unpacked extension (demo) | `build/extension/demo/` |
| Loadable unpacked extension (production) | `build/extension/prod/` |
| Zipped for Edge Add-ons gallery | `build/extension/subconscious-extension-<flavour>-<version>.zip` |
| In-place base build (intermediate) | `apps/chromium_extension/app/` (plus generated `apps/chromium_extension/popup.html` and `sidepanel.html`) |
| Intermediate Flutter web build | `apps/unified_app/build/web/` |

### Android (`apps/unified_app`)

| Build | Output path |
| --- | --- |
| Standalone APK (release) | `apps/unified_app/build/app/outputs/flutter-apk/app-release.apk` |
| App Bundle / AAB (release) | `apps/unified_app/build/app/outputs/bundle/release/app-release.aab` |

### Windows desktop packaging

| Build | Output path |
| --- | --- |
| Engine (PyInstaller) | `build/packaging/pyinstaller/engine/` (`subconscious.exe` + `subconscious-desktop.exe`); work dir `build/packaging/pyinstaller-work/` |
| Flutter Windows GUI (release) | `apps/unified_app/build/windows/x64/runner/Release/` |
| TUI (Dart exe) | `build/packaging/tui/subconscious-tui.exe` |
| MSIX package | `build/packaging/Subconscious-<version>.msix` |
| MSIX layout (intermediate) | `build/packaging/msix-layout/` |
| Dev signing cert | `build/packaging/dev-cert/dev.pfx` |

### Live test stack

| Artifact | Output path |
| --- | --- |
| Live stack descriptor | `build/live-stack/stack.json` |

## Configuration

See [engine/README.md](engine/README.md) for the YAML configuration, account sessions, and the API surface.

## Roadmap

- Multi-device "swarm" access
- Custom and external tools, MCP server connections
- Voice input
- Computer interaction tools
- More model providers

## Contributing

Issues and pull requests are welcome. This is a pre-release, so expect rapid change.

## License

MIT. See [LICENSE](LICENSE). Bundled third-party document preview libraries carry their own licenses under `apps/unified_app/assets/document_preview/licenses/`.
