"""Esc interrupts the agent.

While a control session runs, a keyboard listener waits for the Esc key and ends the session.
It only looks for that one key, keeps nothing and runs only while a session is active. Esc
presses the engine sends itself (the agent pressing Escape) are ignored for a moment.
"""

from __future__ import annotations

from collections.abc import Callable
import logging
import threading
import time
from typing import Any

_LOG = logging.getLogger(__name__)

SUPPRESS_SECONDS = 0.6


class EscapeWatcher:
    def __init__(self, on_escape: Callable[[], None], *,
                 listener_factory: Callable[[Callable[[Any], None]], Any] | None = None,
                 clock: Callable[[], float] = time.monotonic) -> None:
        self._on_escape = on_escape
        self._factory = listener_factory or _pynput_listener
        self._clock = clock
        self._listener: Any = None
        self._suppress_until = 0.0
        self._lock = threading.Lock()

    @property
    def running(self) -> bool:
        with self._lock:
            return self._listener is not None

    def start(self) -> bool:
        """Begin listening. ``False`` when this system cannot watch the keyboard."""
        with self._lock:
            if self._listener is not None:
                return True
            try:
                listener = self._factory(self._pressed)
                listener.start()
            except Exception:
                _LOG.warning("desktop: the Esc key cannot be watched on this system", exc_info=True)
                return False
            self._listener = listener
            return True

    def stop(self) -> None:
        with self._lock:
            listener, self._listener = self._listener, None
        if listener is not None:
            try:
                listener.stop()
            except Exception:
                _LOG.debug("desktop: the keyboard listener did not stop cleanly", exc_info=True)

    def suppress(self, seconds: float = SUPPRESS_SECONDS) -> None:
        """Ignore Esc for a moment: the engine itself is about to press it."""
        self._suppress_until = self._clock() + seconds

    def _pressed(self, key: Any) -> None:
        if not _is_escape(key) or self._clock() < self._suppress_until:
            return
        try:
            self._on_escape()
        except Exception:
            _LOG.warning("desktop: ending control after Esc failed", exc_info=True)


def _is_escape(key: Any) -> bool:
    return str(key) in ("Key.esc", "esc") or getattr(key, "name", None) == "esc"


def _pynput_listener(on_press: Callable[[Any], None]) -> Any:
    from pynput import keyboard

    return keyboard.Listener(on_press=on_press)
