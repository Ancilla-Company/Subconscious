"""Tools that let the assistant create and apply custom app themes from chat.

There is deliberately no screen for building a theme: the assistant is the only way to make one.
Saved themes then appear in Settings > General next to the built-in ones.

Policy: themes are cosmetic and reversible, so nothing here forces approval. Creating, changing
and deleting a saved theme follow the user's normal create/update/delete policy; applying a theme,
the borders switch and reading never ask.
Every problem (a bad colour code, an unknown theme, no app window to apply to) comes back as
``{"ok": False, "error": ...}`` for the model to read and fix. Nothing here raises.
"""

from __future__ import annotations

import logging
from collections.abc import Awaitable, Callable, Collection
from typing import Any

from pydantic_ai import Tool

from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.services import ui_themes as themes_module
from subconscious_engine.services.ui_themes import (
    BRIGHTNESS, BUILT_IN_THEMES, COLOR_GROUPS, MAX_THEMES, check_contrast, clean_brightness,
    clean_name, find_theme, load_themes, normalize_colors, save_themes, unique_id)

_LOG = logging.getLogger(__name__)

# Client frames. The app reloads its theme list on CHANGED, and applies APPLY / BORDERS to itself.
THEMES_CHANGED = "ui.themes.changed"
THEME_APPLY = "ui.theme.apply"
THEME_BORDERS = "ui.theme.borders"

# Sends one frame: to every client when ``client_id`` is None, else to that client. Returns False
# when that client is not connected.
ThemeSender = Callable[[str, dict[str, Any], str | None], Awaitable[bool]]

# The tools that change the saved list; they follow the user's approval policy.
_SAVING = frozenset({"theme_create", "theme_update", "theme_delete"})

_ROLE_HELP = "; ".join(f"{group}: {', '.join(roles)}" for group, roles in COLOR_GROUPS.items())
_COLORS_HELP = (
    "`colors` maps role names to hex codes (#RRGGBB, or #AARRGGBB with alpha). Any role you leave out is "
    "derived from `brightness` and the `primary` colour, so a few colours are enough: "
    "{\"primary\": \"#1A73E8\", \"surface\": \"#FFFFFF\"}. Roles - " + _ROLE_HELP + ". Text colours "
    "(onPrimary, onSurface, ...) are chosen for you when left out; when you set both a text colour and "
    "its background, keep the contrast at least 4.5:1 (the result lists any pair below that).")


def _error(message: str, **extra: Any) -> dict[str, Any]:
    return {"ok": False, "error": message, **extra}


def _summary(theme: dict[str, Any]) -> dict[str, Any]:
    return {"id": theme["id"], "name": theme["name"], "brightness": theme["brightness"],
            "showBorders": theme["showBorders"], "colors": dict(theme["colors"])}


class ThemeTools:
    """Per-engine collaborators for the theme tools; :meth:`tools` builds one turn's set."""

    def __init__(self, database: Any, send: ThemeSender | None = None) -> None:
        self.database = database
        self.send = send

    async def _notify(self, frame_type: str, data: dict[str, Any], client_id: str | None) -> bool:
        if self.send is None:
            return False
        try:
            return await self.send(frame_type, data, client_id)
        except Exception:
            # A client that cannot be reached must not turn a saved change into a failure.
            _LOG.warning("services.theme_tools.ThemeTools._notify: %s was not delivered", frame_type,
                         exc_info=True)
            return False

    def tools(self, approval: ApprovalConfig, *, client_id: str | None = None,
              reserved: Collection[str] = ()) -> list[Tool[Any]]:
        """The theme tools for a chat driven by ``client_id`` (the app window they apply to)."""

        async def theme_list() -> dict[str, Any]:
            try:
                saved = await load_themes(self.database)
            except Exception as failure:
                _LOG.warning("services.theme_tools.theme_list: could not read themes", exc_info=True)
                return _error(f"Could not read the saved themes: {failure}")
            return {"ok": True, "builtIn": list(BUILT_IN_THEMES),
                    "custom": [{"id": t["id"], "name": t["name"], "brightness": t["brightness"],
                                "showBorders": t["showBorders"], "colorCount": len(t["colors"])}
                               for t in saved],
                    "roles": {group: list(roles) for group, roles in COLOR_GROUPS.items()}}

        async def theme_get(theme: str) -> dict[str, Any]:
            try:
                found, problem = find_theme(await load_themes(self.database), theme)
            except Exception as failure:
                return _error(f"Could not read the saved themes: {failure}")
            return _error(problem or "Unknown theme.") if found is None else {"ok": True, **_summary(found)}

        async def theme_create(name: str, brightness: str = "light", colors: dict[str, str] | None = None,
                               show_borders: bool = True) -> dict[str, Any]:
            clean, problem = clean_name(name)
            mode, mode_problem = clean_brightness(brightness)
            palette, color_problems = normalize_colors(colors)
            problems = [p for p in (problem, mode_problem) if p] + color_problems
            if problems:
                return _error(" ".join(problems), problems=problems)
            warnings, failures = check_contrast(palette, mode or "light")
            if failures:
                return _error("The theme was not saved: " + " ".join(failures), problems=failures,
                              warnings=warnings)
            try:
                saved = await load_themes(self.database)
                if len(saved) >= MAX_THEMES:
                    return _error(f"At most {MAX_THEMES} custom themes can be saved; delete one first.")
                if any(t["name"].casefold() == (clean or "").casefold() for t in saved):
                    return _error(f"A custom theme named '{clean}' already exists; use theme_update "
                                  "to change it or pick another name.")
                theme = {"id": unique_id(clean or "", {t["id"] for t in saved}), "name": clean,
                         "brightness": mode, "showBorders": show_borders is not False, "colors": palette}
                await save_themes(self.database, [*saved, theme])
            except Exception as failure:
                _LOG.warning("services.theme_tools.theme_create: could not save", exc_info=True)
                return _error(f"Could not save the theme: {failure}")
            await self._notify(THEMES_CHANGED, {}, None)
            return {"ok": True, "id": theme["id"], "name": theme["name"], "warnings": warnings,
                    "next": "Call theme_apply to show it."}

        async def theme_update(theme: str, name: str | None = None, brightness: str | None = None,
                               colors: dict[str, str | None] | None = None, replace_colors: bool = False,
                               show_borders: bool | None = None) -> dict[str, Any]:
            if name is None and brightness is None and colors is None and show_borders is None:
                return _error("Nothing to change: pass name, brightness, colors or show_borders.")
            try:
                saved = await load_themes(self.database)
                found, problem = find_theme(saved, theme)
                if found is None:
                    return _error(problem or "Unknown theme.")
                updated = {**found, "colors": dict(found["colors"])}
                problems: list[str] = []
                if name is not None:
                    clean, issue = clean_name(name)
                    if issue:
                        problems.append(issue)
                    elif any(t is not found and t["name"].casefold() == (clean or "").casefold()
                             for t in saved):
                        problems.append(f"A custom theme named '{clean}' already exists.")
                    else:
                        updated["name"] = clean
                if brightness is not None:
                    mode, issue = clean_brightness(brightness)
                    if issue:
                        problems.append(issue)
                    else:
                        updated["brightness"] = mode
                if colors is not None:
                    # A null or empty value removes that role, so it is derived again.
                    removals = {key for key, value in colors.items() if value in (None, "")}
                    palette, issues = normalize_colors({k: v for k, v in colors.items() if k not in removals})
                    problems.extend(issues)
                    gone = {themes_module.role_name(key) for key in removals}
                    updated["colors"] = {} if replace_colors else {
                        role: code for role, code in updated["colors"].items() if role not in gone}
                    updated["colors"].update(palette)
                if show_borders is not None:
                    updated["showBorders"] = bool(show_borders)
                if problems:
                    return _error(" ".join(problems), problems=problems)
                warnings, failures = check_contrast(updated["colors"], updated["brightness"])
                if failures:
                    return _error("The theme was not changed: " + " ".join(failures), problems=failures,
                                  warnings=warnings)
                await save_themes(self.database, [updated if t is found else t for t in saved])
            except Exception as failure:
                _LOG.warning("services.theme_tools.theme_update: could not save", exc_info=True)
                return _error(f"Could not save the theme: {failure}")
            await self._notify(THEMES_CHANGED, {}, None)
            return {"ok": True, "id": updated["id"], "name": updated["name"], "warnings": warnings}

        async def theme_delete(theme: str) -> dict[str, Any]:
            try:
                saved = await load_themes(self.database)
                found, problem = find_theme(saved, theme)
                if found is None:
                    return _error(problem or "Unknown theme.")
                await save_themes(self.database, [t for t in saved if t is not found])
            except Exception as failure:
                _LOG.warning("services.theme_tools.theme_delete: could not save", exc_info=True)
                return _error(f"Could not delete the theme: {failure}")
            await self._notify(THEMES_CHANGED, {}, None)
            return {"ok": True, "removed": found["name"],
                    "note": "A window showing it falls back to the Default theme."}

        async def theme_apply(theme: str) -> dict[str, Any]:
            wanted = (theme or "").strip()
            built_in = next((b for b in BUILT_IN_THEMES if b.casefold() == wanted.casefold()), None)
            target = built_in
            shown = built_in
            if built_in is None:
                try:
                    found, problem = find_theme(await load_themes(self.database), wanted)
                except Exception as failure:
                    return _error(f"Could not read the saved themes: {failure}")
                if found is None:
                    return _error(f"{problem} Built-in themes: {', '.join(BUILT_IN_THEMES)}.")
                target, shown = f"custom:{found['id']}", found["name"]
            if not await self._notify(THEME_APPLY, {"theme": target}, client_id):
                return _error("No app window is connected to show the theme. Open the Subconscious app "
                              "and try again.")
            return {"ok": True, "applied": shown}

        async def theme_set_borders(show: bool | None = None, theme: str | None = None) -> dict[str, Any]:
            if theme:
                if show is None:
                    return _error("Pass show=true or show=false to change a theme's borders.")
                return await theme_update(theme, show_borders=show)
            if not await self._notify(THEME_BORDERS, {"show": show}, client_id):
                return _error("No app window is connected to change borders. Open the Subconscious app "
                              "and try again.")
            if show is None:
                return {"ok": True, "borders": "follow the theme"}
            return {"ok": True, "borders": "shown" if show else "hidden"}

        entries: tuple[tuple[Callable[..., Awaitable[Any]], str, str], ...] = (
            (theme_list, "theme_list",
             "List the app themes: the built-in ones (names) and the saved custom ones (id, name, "
             "brightness, whether borders show), plus the colour roles a custom theme can set."),
            (theme_get, "theme_get",
             "Show one custom theme with every colour it sets. `theme` is its id or name."),
            (theme_create, "theme_create",
             "Create a custom colour theme and save it; it then appears in Settings > General next to the "
             "built-in themes. `name` must be new. `brightness` is 'light' or 'dark' (the base the "
             "unspecified colours come from). `show_borders` false hides field, card and outline "
             "borders. " + _COLORS_HELP + " The result lists contrast warnings; fix them with "
             "theme_update. Then call theme_apply to show it."),
            (theme_update, "theme_update",
             "Change a custom theme. Only what you pass changes. `colors` is merged into the saved "
             "colours (set a role to null to drop it and derive it again; `replace_colors` true replaces "
             "them all). " + _COLORS_HELP),
            (theme_delete, "theme_delete",
             "Delete a custom theme. A window showing it falls back to the Default theme."),
            (theme_apply, "theme_apply",
             "Switch the app window the user is chatting from to a theme: a custom theme (id or name) or "
             "a built-in one (" + ", ".join(BUILT_IN_THEMES) + ")."),
            (theme_set_borders, "theme_set_borders",
             "Show or hide borders (fields, cards, outlines, dividers). With `theme` (id or name), saves "
             "the choice in that custom theme. Without it, sets a global switch for this app window that "
             "overrides the theme; show=null makes the window follow its theme again. Draggable panel "
             "dividers still highlight on hover when borders are hidden."),
        )
        built: list[Tool[Any]] = []
        for function, name, description in entries:
            if name in reserved:
                _LOG.warning("services.theme_tools.ThemeTools.tools: %s skipped, name already in use", name)
                continue
            # Nothing forces approval. Saving or deleting a theme follows the user's normal
            # create/update/delete policy; switching what the window shows (apply, borders) and
            # reading never ask. A per-tool policy still applies (ApprovalConfig.apply_to).
            needs = approval.requires(name) if name in _SAVING else False
            built.append(Tool(function, name=name, description=description, requires_approval=needs))
        return built


__all__ = ["BRIGHTNESS", "THEMES_CHANGED", "THEME_APPLY", "THEME_BORDERS", "ThemeTools"]
