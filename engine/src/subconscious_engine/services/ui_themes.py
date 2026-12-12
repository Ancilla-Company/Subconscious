"""Custom app themes: colour validation, contrast checks and the stored list.

The themes are created and changed only through the assistant's ``theme_*`` tools
(:mod:`subconscious_engine.services.theme_tools`); there is no screen for building one. They are
stored engine-wide as one JSON setting (``custom_themes``) so every client sees the same list;
which theme a client shows is that client's own ``colour_theme`` setting (``custom:<id>``).

The Flutter app derives every colour role a theme leaves out (from the base brightness and the
``primary`` colour), so a theme may name only a few roles. This module only validates what was
named, and never raises for bad input: callers return the problems to the model as text.
"""

from __future__ import annotations

import json
import logging
import re
from typing import Any

from sqlalchemy import select

from subconscious_engine.storage.models import AppState

_LOG = logging.getLogger(__name__)

SETTING_KEY = "custom_themes"
MAX_THEMES = 30
MAX_NAME = 60
BRIGHTNESS = ("light", "dark")
BUILT_IN_THEMES = ("Default", "Device", "Blue", "Purple", "Green", "Orange", "Red")

# Roles a theme may set, by group. Names match Flutter's ColorScheme where one exists.
COLOR_GROUPS: dict[str, tuple[str, ...]] = {
    "accent": ("primary", "onPrimary", "primaryContainer", "onPrimaryContainer",
               "secondary", "onSecondary", "secondaryContainer", "onSecondaryContainer",
               "tertiary", "onTertiary"),
    "surface": ("surface", "onSurface", "onSurfaceVariant", "surfaceContainerLowest",
                "surfaceContainerLow", "surfaceContainer", "surfaceContainerHigh",
                "surfaceContainerHighest", "inverseSurface", "onInverseSurface"),
    "lines": ("outline", "outlineVariant"),
    "error": ("error", "onError", "errorContainer", "onErrorContainer"),
    "status": ("statusConnected", "statusConnecting", "statusDisconnected"),
    "highlight": ("highlightFind", "highlightFindCurrent"),
}
ROLES: tuple[str, ...] = tuple(role for group in COLOR_GROUPS.values() for role in group)
_ROLE_LOOKUP = {re.sub(r"[^a-z]", "", role.lower()): role for role in ROLES}

# (text role, background role): text on its background must be readable.
TEXT_PAIRS: tuple[tuple[str, str], ...] = (
    ("onPrimary", "primary"), ("onSecondary", "secondary"), ("onTertiary", "tertiary"),
    ("onError", "error"), ("onPrimaryContainer", "primaryContainer"),
    ("onSecondaryContainer", "secondaryContainer"), ("onErrorContainer", "errorContainer"),
    ("onSurface", "surface"), ("onSurfaceVariant", "surface"),
    ("onSurface", "surfaceContainerLowest"), ("onSurface", "surfaceContainerLow"),
    ("onSurface", "surfaceContainer"), ("onSurface", "surfaceContainerHigh"),
    ("onSurface", "surfaceContainerHighest"), ("onInverseSurface", "inverseSurface"),
)
WARN_BELOW = 4.5
REJECT_BELOW = 2.0  # text this faint cannot be read; the theme is refused, not just flagged
# Stand-ins for a surface the theme leaves to the app to derive, close to what it derives.
_DEFAULT_SURFACE = {"light": "#FEF7FF", "dark": "#141218"}

_HEX = re.compile(r"^#(?:[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$")


def role_name(raw: str) -> str | None:
    """The canonical role for ``raw`` (case, spaces, ``_`` and ``-`` ignored), or None."""
    return _ROLE_LOOKUP.get(re.sub(r"[^a-z]", "", str(raw).lower()))


def parse_color(value: Any) -> tuple[str | None, str | None]:
    """``(normalised, None)`` for ``#RRGGBB`` / ``#AARRGGBB``, else ``(None, problem)``."""
    if not isinstance(value, str) or not _HEX.match(value.strip()):
        return None, f"{value!r} is not a colour code; use #RRGGBB or #AARRGGBB (for example #1A73E8)."
    return value.strip().upper(), None


def normalize_colors(raw: Any) -> tuple[dict[str, str], list[str]]:
    """Validate a role -> hex mapping. Returns the clean mapping and every problem found."""
    if raw is None:
        return {}, []
    if not isinstance(raw, dict):
        return {}, ['colors must be an object of role names to hex codes, for example {"primary": "#1A73E8"}.']
    colors: dict[str, str] = {}
    problems: list[str] = []
    for key, value in raw.items():
        role = role_name(key)
        if role is None:
            problems.append(f"'{key}' is not a colour role. Roles: {', '.join(ROLES)}.")
            continue
        code, problem = parse_color(value)
        if problem is not None:
            problems.append(f"{role}: {problem}")
            continue
        colors[role] = code or ""
    return colors, problems


def _channels(code: str) -> tuple[float, float, float, float]:
    digits = code.lstrip("#")
    alpha = int(digits[:2], 16) / 255 if len(digits) == 8 else 1.0
    digits = digits[-6:]
    return (int(digits[0:2], 16), int(digits[2:4], 16), int(digits[4:6], 16), alpha)


def _luminance(red: float, green: float, blue: float) -> float:
    def linear(channel: float) -> float:
        value = channel / 255
        return value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4

    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)


def contrast_ratio(foreground: str, background: str, base: str = "#FFFFFF") -> float:
    """WCAG contrast of ``foreground`` on ``background``; translucent colours are composited
    over ``base`` (and the foreground over the result)."""
    base_r, base_g, base_b, _ = _channels(base)
    back_r, back_g, back_b, back_a = _channels(background)
    back = (back_r * back_a + base_r * (1 - back_a), back_g * back_a + base_g * (1 - back_a),
            back_b * back_a + base_b * (1 - back_a))
    fore_r, fore_g, fore_b, fore_a = _channels(foreground)
    fore = (fore_r * fore_a + back[0] * (1 - fore_a), fore_g * fore_a + back[1] * (1 - fore_a),
            fore_b * fore_a + back[2] * (1 - fore_a))
    lighter, darker = sorted((_luminance(*fore), _luminance(*back)), reverse=True)
    return (lighter + 0.05) / (darker + 0.05)


def check_contrast(colors: dict[str, str], brightness: str) -> tuple[list[str], list[str]]:
    """``(warnings, errors)`` for the readable pairs the theme sets.

    A pair is checked when both colours are given, or (for ``onSurface`` / ``surface``) when one is
    given and the other will be derived. Below 4.5:1 is a warning; below 2:1 is an error.
    """
    warnings: list[str] = []
    errors: list[str] = []
    default_surface = _DEFAULT_SURFACE.get(brightness, _DEFAULT_SURFACE["light"])
    for text_role, background_role in TEXT_PAIRS:
        text = colors.get(text_role)
        background = colors.get(background_role)
        if background_role == "surface" and text_role == "onSurface":
            if text is None and background is None:
                continue
            background = background or default_surface
            if text is None:
                continue
        if text is None or background is None:
            continue
        ratio = contrast_ratio(text, background, base=default_surface)
        if ratio < REJECT_BELOW:
            errors.append(f"{text_role} {text} on {background_role} {background} has contrast "
                          f"{ratio:.2f}:1, which is unreadable (minimum 2:1, aim for 4.5:1).")
        elif ratio < WARN_BELOW:
            warnings.append(f"{text_role} {text} on {background_role} {background} has contrast "
                            f"{ratio:.2f}:1, below 4.5:1; pick a lighter or darker {text_role} "
                            f"(7:1 for best legibility).")
    outline, surface = colors.get("outline"), colors.get("surface", default_surface)
    if outline is not None and contrast_ratio(outline, surface, base=default_surface) < 3:
        warnings.append(f"outline {outline} on surface {surface} is below 3:1, so borders and "
                        "controls may be hard to see.")
    return warnings, errors


def slug(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40] or "theme"


def unique_id(name: str, taken: set[str]) -> str:
    base = slug(name)
    candidate, counter = base, 2
    while candidate in taken:
        candidate, counter = f"{base}-{counter}", counter + 1
    return candidate


def clean_name(value: Any) -> tuple[str | None, str | None]:
    name = value.strip() if isinstance(value, str) else ""
    if not name:
        return None, "A theme name is required."
    if len(name) > MAX_NAME:
        return None, f"The theme name is limited to {MAX_NAME} characters."
    if name.casefold() in {built_in.casefold() for built_in in BUILT_IN_THEMES}:
        return None, f"'{name}' is the name of a built-in theme; choose another name."
    return name, None


def clean_brightness(value: Any) -> tuple[str | None, str | None]:
    wanted = value.strip().casefold() if isinstance(value, str) else ""
    if wanted not in BRIGHTNESS:
        return None, "brightness must be 'light' or 'dark'."
    return wanted, None


def parse_stored(raw: str | None) -> list[dict[str, Any]]:
    """The stored themes; anything malformed is dropped rather than raised."""
    if not raw:
        return []
    try:
        value = json.loads(raw)
    except json.JSONDecodeError:
        _LOG.warning("services.ui_themes.parse_stored: stored themes are not JSON", exc_info=True)
        return []
    listed = value.get("themes") if isinstance(value, dict) else None
    themes: list[dict[str, Any]] = []
    for item in listed if isinstance(listed, list) else []:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str):
            continue
        name, _ = clean_name(item.get("name")) if item.get("name") else (None, None)
        brightness, _ = clean_brightness(item.get("brightness"))
        colors, _ = normalize_colors(item.get("colors"))
        themes.append({"id": item["id"], "name": name or item["id"], "brightness": brightness or "light",
                       "showBorders": item.get("showBorders") is not False, "colors": colors})
    return themes


def find_theme(themes: list[dict[str, Any]], wanted: str) -> tuple[dict[str, Any] | None, str | None]:
    """Resolve an id or name; the problem names the known themes."""
    key = (wanted or "").strip().casefold()
    if not key:
        return None, "A theme id or name is required."
    match = next((t for t in themes if t["id"].casefold() == key), None) \
        or next((t for t in themes if t["name"].casefold() == key), None)
    if match is not None:
        return match, None
    known = ", ".join(f"{t['name']} ({t['id']})" for t in themes) or "none yet"
    return None, f"No custom theme '{wanted}'. Custom themes: {known}."


async def load_themes(database: Any) -> list[dict[str, Any]]:
    async with database.session() as session:
        row = await session.scalar(select(AppState).where(
            AppState.key == SETTING_KEY, AppState.tag.is_(None), AppState.client.is_(None)))
    return parse_stored(row.value if row is not None else None)


async def save_themes(database: Any, themes: list[dict[str, Any]]) -> None:
    from subconscious_engine.api.extra_schemas import AppStateSettingDto
    from subconscious_engine.services.settings import SettingsService

    value = json.dumps({"themes": themes}, separators=(",", ":"))
    async with database.session() as session:
        await SettingsService(session).upsert([AppStateSettingDto(key=SETTING_KEY, value=value)])
