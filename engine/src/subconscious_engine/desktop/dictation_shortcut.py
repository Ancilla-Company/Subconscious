"""The system-wide dictation shortcut: Ctrl+Shift+Space (Cmd+Shift+Space on macOS) anywhere.

Off by default; the user turns it on in Settings, Audio. While it is on, a keyboard listener
watches for that one combination and tells the desktop app on this computer when it goes down
and up (``dictation.shortcut`` frames). The app then starts and stops dictation exactly as its
microphone button does. The listener keeps nothing: it only compares each key with the
shortcut. It runs only while the setting is on and the engine runs on someone's own desktop.

Platforms: Windows and X11 Linux work as they are. macOS asks for Input Monitoring permission the
first time. Wayland does not let programs watch the keyboard, so it is reported unavailable.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
import json
import logging
import os
from pathlib import Path
import sys
import threading
from typing import Any

_LOG = logging.getLogger(__name__)

FRAME = "dictation.shortcut"
SETTINGS_FILE = "dictation_shortcut.json"
CLIENT_TYPE = "desktop"
MODIFIERS = {"ctrl": ("Key.ctrl", "Key.ctrl_l", "Key.ctrl_r"),
             "shift": ("Key.shift", "Key.shift_l", "Key.shift_r"),
             "alt": ("Key.alt", "Key.alt_l", "Key.alt_r", "Key.alt_gr"),
             "cmd": ("Key.cmd", "Key.cmd_l", "Key.cmd_r")}


def label(platform: str | None = None) -> str:
    return "Cmd+Shift+Space" if (platform or sys.platform) == "darwin" else "Ctrl+Shift+Space"


def _modifier(name: str) -> str | None:
    return next((kind for kind, names in MODIFIERS.items() if name in names), None)


class ShortcutWatcher:
    """Turns key presses into "down" and "up" of the shortcut. Pure, so it is tested without a keyboard."""

    def __init__(self, emit: Callable[[str], None], platform: str | None = None) -> None:
        self._emit = emit
        self._main = "cmd" if (platform or sys.platform) == "darwin" else "ctrl"
        self._held: set[str] = set()
        self._down = False

    def pressed(self, key: Any) -> None:
        name = str(key)
        kind = _modifier(name)
        if kind is not None:
            self._held.add(kind)
            return
        if not _is_space(key) or self._down:
            return  # another key, or Space repeating while held
        if self._main in self._held and "shift" in self._held and "alt" not in self._held:
            self._down = True
            self._emit("down")

    def released(self, key: Any) -> None:
        kind = _modifier(str(key))
        if kind is not None:
            self._held.discard(kind)
            return
        if _is_space(key) and self._down:
            self._down = False
            self._emit("up")  # letting go of Space ends a hold, whatever was released first


def _is_space(key: Any) -> bool:
    return str(key) in ("Key.space", "' '") or getattr(key, "char", None) == " "


def availability(platform: str | None = None, environ: dict[str, str] | None = None) -> tuple[bool, str]:
    """Whether this computer can watch for the shortcut, and why not."""
    from . import interactive_session

    platform = platform or sys.platform
    ok, why = interactive_session(platform, environ)
    if not ok:
        return False, f"A system-wide shortcut cannot be used here: {why}."
    try:
        import pynput  # noqa: F401
    except Exception:
        _LOG.info("dictation shortcut: pynput is not available", exc_info=True)
        return False, "Install the engine's 'desktop' extra to use a system-wide shortcut."
    return True, ""


class DictationShortcut:
    def __init__(self, app: Any, directory: Path | None, *,
                 listener_factory: Callable[..., Any] | None = None,
                 check: Callable[[], tuple[bool, str]] = availability) -> None:
        self.app = app
        self._directory = directory
        self._factory = listener_factory or _pynput_listener
        self._check = check
        self._listener: Any = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._lock = threading.Lock()
        self.enabled = self._load()
        self.problem = ""

    # --- settings ------------------------------------------------------------------------
    def _load(self) -> bool:
        if self._directory is None:
            return False
        try:
            raw = json.loads((self._directory / SETTINGS_FILE).read_text("utf-8"))
        except FileNotFoundError:
            return False
        except (OSError, ValueError):
            _LOG.warning("dictation shortcut: %s could not be read; it stays off", SETTINGS_FILE, exc_info=True)
            return False
        return isinstance(raw, dict) and raw.get("enabled") is True

    def _save(self) -> None:
        if self._directory is None:
            return
        self._directory.mkdir(parents=True, exist_ok=True)
        target = self._directory / SETTINGS_FILE
        scratch = target.with_suffix(".tmp")
        scratch.write_text(json.dumps({"enabled": self.enabled}), "utf-8")
        scratch.replace(target)

    def status(self) -> dict[str, Any]:
        ok, why = self._check()
        return {"enabled": self.enabled, "active": self._listener is not None,
                "available": ok, "reason": (why or self.problem) or None, "shortcut": label()}

    async def configure(self, enabled: bool) -> str | None:
        """Turn it on or off. Returns why it cannot be turned on, or None."""
        if enabled:
            ok, why = self._check()
            if not ok:
                return why
        self.enabled = enabled
        try:
            self._save()
        except OSError as error:
            _LOG.warning("dictation shortcut: the setting could not be saved", exc_info=True)
            return f"The setting could not be saved: {error}"
        problem = self._apply()
        await self.announce()
        return problem

    # --- running ------------------------------------------------------------------------
    def start(self) -> None:
        """Called when the engine starts: listen if the user turned it on before."""
        self._loop = asyncio.get_running_loop()
        self._apply()

    def stop(self) -> None:
        with self._lock:
            listener, self._listener = self._listener, None
        if listener is not None:
            try:
                listener.stop()
            except Exception:
                _LOG.debug("dictation shortcut: the listener did not stop cleanly", exc_info=True)

    def _apply(self) -> str | None:
        if not self.enabled:
            self.stop()
            self.problem = ""
            return None
        if self._listener is not None:
            return None
        ok, why = self._check()
        if not ok:
            self.problem = why
            return why
        watcher = ShortcutWatcher(self._emit)
        try:
            listener = self._factory(watcher.pressed, watcher.released)
            listener.start()
        except Exception as error:
            _LOG.warning("dictation shortcut: the keyboard cannot be watched", exc_info=True)
            self.problem = f"The keyboard cannot be watched on this system: {error}"
            return self.problem
        with self._lock:
            self._listener = listener
        self.problem = ""
        return None

    def _emit(self, action: str) -> None:
        """From the listener's thread: tell the desktop app on this computer."""
        loop = self._loop
        if loop is None or loop.is_closed():
            return
        asyncio.run_coroutine_threadsafe(self._send({"action": action}), loop)

    async def _send(self, data: dict[str, Any]) -> int:
        try:
            return await self.app.state.client_registry.broadcast_to_type(FRAME, data, client_type=CLIENT_TYPE)
        except Exception:
            _LOG.warning("dictation shortcut: could not reach the desktop app", exc_info=True)
            return 0

    async def announce(self) -> None:
        """Tell the desktop app whether the system-wide shortcut is on (it then leaves the key to us)."""
        await self._send({"action": "state", "enabled": self.enabled and self._listener is not None})


def _pynput_listener(on_press: Callable[[Any], None], on_release: Callable[[Any], None]) -> Any:
    from pynput import keyboard

    return keyboard.Listener(on_press=on_press, on_release=on_release)
