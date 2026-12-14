# Translating Subconscious

The app is written in English. You can add a language yourself with a text file; no rebuild is needed.

## How languages work

**The engine owns the languages, and every device follows the engine.** Language files live in a `locales` folder on the computer that runs the engine (the "engine host"). The language you pick in Settings > General > Language is saved on the engine, not on the device you picked it on, so the phone, the browser, the extension and the desktop app all switch together. A device that is not connected shows the last language it received (cached on that device), or English if it has never connected.

Because only the engine reads the folder, phones, the browser and the extension get languages too: they ask the engine over its normal API.

## Add a language

1. On the engine host, open the engine's data folder, then its `locales` folder. The engine creates it on first start.

   | Engine host | Folder |
   | ----------- | ------ |
   | Windows | `%APPDATA%\Subconscious\locales` |
   | macOS | `~/Library/Application Support/Subconscious/locales` |
   | Linux | `$XDG_CONFIG_HOME/subconscious/locales` (default `~/.config/subconscious/locales`) |

   A development engine adds `-dev` to the data folder name (`Subconscious-dev`, `subconscious-dev`), and `--data-dir` / `SUBCONSCIOUS_DATA_DIR` moves it. Settings > General > Language shows the exact folder the connected engine uses.
2. Copy `en.template.json` to a new file named with the language code, for example `fr.json` or `pt-BR.json`. The engine rewrites `en.template.json` on every start so it always matches its version; never edit it, and it is never listed as a language.
3. Edit the new file: set `_meta`, then translate the values (not the keys).
4. In Settings > General > Language press **Rescan languages** (the list is also refreshed whenever Settings opens) and pick your language.

**From another device:** press **Add language file...** in the same place and choose your finished `fr.json`. The app uploads it to the engine (the file name is the language code), and every device then lists it. This works on every platform, including the browser and phones, so you do not need access to the engine host's disk.

**System default** follows the *engine host's* language (the OS locale of the computer running the engine), not the device you are looking at. Set `SUBCONSCIOUS_LOCALE=fr-FR` to force it, for example for a headless or service install that has no user locale.

## File format

```json
{
  "_meta": {
    "name": "French",
    "nativeName": "Français",
    "locale": "fr",
    "version": 1,
    "baseVersion": 12
  },
  "settings.language.label": "Langue",
  "caption.activeWorkspace": "Espace de travail actif : {name}"
}
```

- `nativeName`: what the Language picker lists (falls back to `name`, then the file name). `locale` is a BCP 47 tag (`fr`, `pt-BR`); it is used by **System default**, which follows the engine host's language: exact tag first (`pt-BR`), then the plain language (`pt`), then any regional file of that language, otherwise English. It is also the language the assistant is asked to reply in.
- The code (file name) is letters and dashes only: `fr`, `pt-BR`. `en` is built in and cannot be replaced.
- `version` is yours. `baseVersion` is the `version` in `en.template.json` you translated from; when the template version goes up you can see which texts are new by diffing the template.
- **Missing keys fall back to English, one key at a time**, so a partial translation works. An empty value counts as missing. Unknown keys are ignored.
- A file that is not valid JSON, is bigger than 2 MB, or has no texts is skipped (the engine keeps working; the language just is not listed).

## Placeholders and plurals

- `{name}`, `{n}`, `{folder}`... are filled in by the app. Keep them exactly as written; you may move them. Unknown placeholders are left as is.
- There is no plural syntax. Where a text counts things, write a form that reads correctly for any number (for example "Elements : {n}"), or declare a separate key per form (`...one`, `...other`) in code.
- Texts are plain text. Do not translate product names, model names or file paths.

## Engine API

All routes need the normal engine authentication and work through the same paths as the rest of the REST API (local, LAN, the hive tunnel).

| Route | What it does |
| ----- | ------------ |
| `GET /api/v1/locales` | The language state: `folder`, `setting` (`system`, `en` or a code), `effective` (the code in use, `en` for English), `effectiveLocale`, `hostLocale`, `templateVersion`, `maxBytes` and `languages` (each with `code`, `name`, `nativeName`, `locale`, `version`, `baseVersion`, `keyCount`). Bad, oversized or empty files are skipped. |
| `GET /api/v1/locales/{code}` | One pack's JSON (404 if missing or unusable). |
| `PUT /api/v1/locales/{code}` | Adds or replaces a pack. The body is the pack's JSON, at most 2 MB, with at least one text; the code must look like `fr` or `pt-BR`; `en` and device names such as `con` are refused. Answers 400 or 413 with `{"error": ...}`. |
| `POST /api/v1/locales/rescan` | Looks in the folder again and returns the same as `GET /api/v1/locales`. |
| `PUT /api/v1/settings` with `{"key": "language", "value": "fr"}` | Sets the engine-wide language (no `client`, no `tag`). `value` is `system`, `en` or a code. Old per-device `language` and `reply_language` rows are ignored. |

Whenever the setting or a pack changes, the engine sends every connected client a `ui.language.changed` frame (`setting`, `effective`, `version`); a client answers by fetching `GET /api/v1/locales` and the pack again. A client does the same each time it connects, and keeps the last pack it received so the UI is translated before the engine answers.

## Updating the template (developers)

Texts are declared in code next to where they are used, with the English as the default:

```dart
context.tr('settings.language.label', 'Language')
context.tr('caption.activeWorkspace', 'Active Workspace: {name}', args: {'name': label})
trs('key', 'English')            // where there is no BuildContext
```

The default must be plain string literals (adjacent literals are joined; no `$` interpolation: use `{placeholders}`). After adding or changing one run, in `apps/unified_app`:

```
dart run tool/extract_strings.dart
```

which rewrites `assets/locales/en.json` (and raises its `version` when texts changed) and copies it to the engine. You normally do not need to run it: **running the tests does it**. `test/localization_test.dart` regenerates `en.json` from the code and copies it to `engine/src/subconscious_engine/locales/en.template.json` before it checks anything (`syncTemplates` in `tool/extract_strings.dart`), and `tests/test_locales.py` refreshes the engine copy from the app's `en.json` before it runs. The engine copy is packaged with the engine (`package-data` in `engine/pyproject.toml`, the data list in `packaging/engine/subconscious.spec`) and written to `<data folder>/locales/en.template.json` at every engine start. After adding texts, run the Flutter test, commit the regenerated files, and the tests pass. A declaration the extractor cannot read (not a plain string literal) still fails the test. `test/localization_guard_test.dart` counts the English literals still written straight into widgets and fails when a file gains one (baseline: `test/hardcoded_strings_baseline.json`; lower it with `UPDATE_BASELINE=1`).

Dropdowns that store a value (`Light`, `Left`) keep the English value and translate only what is shown (`AppDropdown.optionLabels`).

## Engine-side texts (separate)

These are not in the language files:

- **System prompts and the default graph** (`engine/src/subconscious_engine/graphs/conscious.json`, `subconscious.json`) are inline JSON strings inside the graph, not separate prompt files, so there is no per-language override folder. Models follow English instructions best, so they stay English.
- **Tool names and descriptions** the model reads stay English on purpose, for the same reason.
- **Reply language:** when the engine-wide language resolves to a non-English pack, the engine adds one line to the prompt asking the model to answer in that pack's `locale` (see `language_instruction` and `read_reply_language` in `engine/src/subconscious_engine/services/settings.py`). There is one language for the whole engine, so no device can disagree with another.
- Messages produced by the engine itself (error texts, meeting summaries) are English.
