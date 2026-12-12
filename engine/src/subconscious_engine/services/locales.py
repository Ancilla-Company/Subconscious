"""Language packs: the engine owns them, every client follows the engine's language.

A pack is a JSON file ``<code>.json`` in ``<data directory>/locales``::

    {"_meta": {"name": "French", "nativeName": "Fran\u00e7ais", "locale": "fr",
               "version": 1, "baseVersion": 12},
     "settings.language.label": "Langue"}

The English template (``en.template.json``, bundled with the engine and rewritten on every
start) lists every key a client uses. The selected language is the engine-wide ``language``
setting (``system``, ``en`` or a pack code); ``system`` follows the engine host's locale.

Nothing here raises for a bad file: it is skipped, so one broken translation can never stop
the engine or a client.
"""

from __future__ import annotations

import json
import locale as _locale
import logging
import os
import re
import sys
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

_LOG = logging.getLogger(__name__)

LANGUAGE_SETTING = "language"
SYSTEM_LANGUAGE = "system"
ENGLISH = "en"
TEMPLATE_FILE = "en.template.json"
MAX_PACK_BYTES = 2 * 1024 * 1024
LANGUAGE_CHANGED = "ui.language.changed"

BUNDLED_TEMPLATE = Path(__file__).resolve().parents[1] / "locales" / TEMPLATE_FILE

_CODE = re.compile(r"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,3}$")
# Windows device names cannot be file names (``con.json`` included).
_RESERVED = frozenset({"con", "prn", "aux", "nul"})


class LocaleError(Exception):
    """A pack that cannot be accepted; ``status`` is the HTTP status to answer with."""

    def __init__(self, message: str, status: int = 400) -> None:
        super().__init__(message)
        self.status = status


def valid_code(code: str) -> bool:
    return bool(_CODE.match(code)) and code.lower() not in _RESERVED


def valid_setting(value: str) -> bool:
    return value == SYSTEM_LANGUAGE or valid_code(value)


def _normal(tag: str) -> str:
    return tag.replace("_", "-").strip().lower()


def host_locale_tag() -> str | None:
    """The engine host's language as a BCP 47 tag (``fr-FR``), or None when unknown.

    ``SUBCONSCIOUS_LOCALE`` overrides it (service installs often have no user locale).
    """
    try:
        override = os.environ.get("SUBCONSCIOUS_LOCALE", "").strip()
        if override:
            return _tag_from(override)
        if sys.platform == "win32":
            import ctypes

            buffer = ctypes.create_unicode_buffer(85)
            if ctypes.windll.kernel32.GetUserDefaultLocaleName(buffer, 85):  # type: ignore[attr-defined]
                return _tag_from(buffer.value)
        for name in ("LC_ALL", "LC_MESSAGES", "LANGUAGE", "LANG"):
            value = os.environ.get(name, "").split(":")[0].strip()
            if value:
                tag = _tag_from(value)
                if tag:
                    return tag
        if sys.platform == "darwin":
            import subprocess

            result = subprocess.run(["defaults", "read", "-g", "AppleLocale"],
                                    capture_output=True, text=True, timeout=3, check=False)
            if result.returncode == 0:
                return _tag_from(result.stdout.strip())
        value = _locale.getlocale()[0]
        return _tag_from(value) if value else None
    except Exception:
        _LOG.warning("services.locales.host_locale_tag: could not read the host locale",
                     exc_info=True)
        return None


def _tag_from(value: str) -> str | None:
    """``fr_FR.UTF-8`` -> ``fr-FR``; ``C``/``POSIX`` -> None."""
    text = value.split(".")[0].split("@")[0].replace("_", "-").strip()
    if not text or text.upper() in ("C", "POSIX"):
        return None
    return text if _CODE.match(text) else None


@dataclass(frozen=True, slots=True)
class LanguageEntry:
    code: str
    name: str
    native_name: str
    locale: str
    version: int
    base_version: int | None
    key_count: int

    @property
    def display_name(self) -> str:
        return self.native_name or self.name or self.code

    def to_json(self) -> dict[str, Any]:
        return {"code": self.code, "name": self.name, "nativeName": self.native_name,
                "locale": self.locale, "version": self.version,
                "baseVersion": self.base_version, "keyCount": self.key_count}


def _int(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    try:
        return int(str(value))
    except (TypeError, ValueError):
        return None


def parse_pack(code: str, source: str | bytes) -> tuple[LanguageEntry, dict[str, Any]] | None:
    """The entry and parsed JSON for a pack, or None when it is not a usable pack."""
    try:
        decoded = json.loads(source)
    except (ValueError, UnicodeDecodeError):
        return None
    if not isinstance(decoded, dict):
        return None
    meta = decoded.get("_meta")
    info = meta if isinstance(meta, dict) else {}

    def text(key: str) -> str:
        value = info.get(key)
        return value.strip() if isinstance(value, str) else ""

    keys = sum(1 for key, value in decoded.items()
               if not key.startswith("_") and isinstance(value, str))
    if keys == 0:
        return None
    entry = LanguageEntry(
        code=code, name=text("name"), native_name=text("nativeName"),
        locale=text("locale") or code, version=_int(info.get("version")) or 1,
        base_version=_int(info.get("baseVersion")), key_count=keys)
    return entry, decoded


class LocaleService:
    """The locales folder: list, read, add and resolve language packs."""

    def __init__(self, directory: Path, *, template: Path | None = None,
                 host_locale: Callable[[], str | None] = host_locale_tag) -> None:
        self.directory = directory
        self._template = template or BUNDLED_TEMPLATE
        self._host_locale = host_locale

    # -- template ------------------------------------------------------------------------

    def template_version(self) -> int | None:
        parsed = self._read_template()
        return parsed[0].version if parsed else None

    def _read_template(self) -> tuple[LanguageEntry, dict[str, Any]] | None:
        try:
            return parse_pack(ENGLISH, self._template.read_bytes())
        except OSError:
            return None

    def ensure_template(self) -> None:
        """Create the folder and (re)write ``en.template.json`` when it differs. Never raises."""
        try:
            self.directory.mkdir(parents=True, exist_ok=True)
            data = self._template.read_bytes()
            target = self.directory / TEMPLATE_FILE
            if target.exists() and target.read_bytes() == data:
                return
            target.write_bytes(data)
        except Exception:
            _LOG.warning("services.locales.ensure_template: could not write the template",
                         exc_info=True)

    # -- reading -------------------------------------------------------------------------

    def _files(self) -> list[Path]:
        try:
            return sorted(path for path in self.directory.iterdir()
                          if path.is_file() and path.suffix.lower() == ".json"
                          and not path.name.lower().endswith(".template.json"))
        except OSError:
            return []

    def list(self) -> list[LanguageEntry]:
        """Every usable pack, by display name. Bad or oversized files are skipped."""
        entries: list[LanguageEntry] = []
        for path in self._files():
            code = path.stem
            if not valid_code(code):
                continue
            try:
                if path.stat().st_size > MAX_PACK_BYTES:
                    continue
                parsed = parse_pack(code, path.read_bytes())
            except OSError:
                _LOG.warning("services.locales.list: could not read %s", path.name, exc_info=True)
                continue
            if parsed is not None:
                entries.append(parsed[0])
        entries.sort(key=lambda entry: (entry.display_name.lower(), entry.code))
        return entries

    def read(self, code: str) -> dict[str, Any] | None:
        """The pack's JSON, or None when it is missing or not usable."""
        if not valid_code(code):
            return None
        for path in self._files():
            if path.stem.lower() != code.lower():
                continue
            try:
                if path.stat().st_size > MAX_PACK_BYTES:
                    return None
                parsed = parse_pack(path.stem, path.read_bytes())
            except OSError:
                return None
            return parsed[1] if parsed else None
        return None

    # -- choosing ------------------------------------------------------------------------

    def resolve(self, setting: str | None) -> LanguageEntry | None:
        """The pack for ``setting`` (``system``, ``en`` or a code); None means English.

        ``system`` follows the engine host: the exact tag (``pt-BR``), then the plain
        language (``pt``), then any regional pack of it. A code with no file is English.
        """
        value = (setting or SYSTEM_LANGUAGE).strip() or SYSTEM_LANGUAGE
        packs = self.list()
        if value != SYSTEM_LANGUAGE:
            return next((p for p in packs if p.code.lower() == value.lower()), None)
        host = self._host_locale()
        if not host:
            return None
        full = _normal(host)
        language = full.split("-")[0]
        for pack in packs:
            if _normal(pack.locale) == full:
                return pack
        for pack in packs:
            if _normal(pack.locale) == language:
                return pack
        for pack in packs:
            if _normal(pack.locale).split("-")[0] == language:
                return pack
        return None

    def host_locale(self) -> str | None:
        return self._host_locale()

    # -- writing -------------------------------------------------------------------------

    def write(self, code: str, body: bytes) -> LanguageEntry:
        """Validate and store a pack uploaded by a client. Raises :class:`LocaleError`."""
        if not valid_code(code):
            raise LocaleError("The language code must look like fr or pt-BR.")
        if code.lower() == ENGLISH:
            raise LocaleError("English is built in and cannot be replaced.")
        if len(body) > MAX_PACK_BYTES:
            raise LocaleError("The language file is bigger than 2 MB.", 413)
        parsed = parse_pack(code, body)
        if parsed is None:
            raise LocaleError("The language file must be a JSON object with at least one text.")
        entry, decoded = parsed
        # Keep the file readable for translators; replace an existing pack of any letter case.
        text = json.dumps(decoded, ensure_ascii=False, indent=2) + "\n"
        try:
            self.directory.mkdir(parents=True, exist_ok=True)
            for path in self._files():
                if path.stem.lower() == code.lower() and path.stem != code:
                    path.unlink()
            target = self.directory / f"{code}.json"
            temporary = self.directory / f".{code}.json.tmp"
            temporary.write_text(text, encoding="utf-8")
            os.replace(temporary, target)
        except OSError as error:
            _LOG.warning("services.locales.write: could not store %s", code, exc_info=True)
            raise LocaleError(f"The engine could not store the file: {error.strerror or error}",
                              500) from error
        return entry
