"""Tells the user, with an operating system notification, when something controls this computer.

A notification is raised when a control session starts, pauses and ends (the same way other
apps announce an agent taking over), and the tray menu shows "Stop AI control" while one runs.
The user can also press Esc at any time to interrupt it (see ``interrupt.py``).
"""

from __future__ import annotations

import logging
import threading
from collections.abc import Callable
from typing import Any

_LOG = logging.getLogger(__name__)

TITLE = "Subconscious: computer control"


class SessionNotifier:
    """Callable used as an ``on_change`` listener of a SessionManager."""

    def __init__(self) -> None:
        self._app: Any = None
        self._notified: dict[str, str] = {}
        self._lock = threading.Lock()
        # The tray icon, when there is one: it shows a "Stop AI control" item during a session.
        self.tray: Any = None

    def attach(self, app: Any, loop: Any = None) -> None:
        self._app = app

    def bind_loop(self, loop: Any) -> None:  # kept for the host's start-up sequence
        return None

    def __call__(self, frame: dict[str, Any]) -> None:
        if self._app is None:
            return
        self._tray_menu(frame)
        self._announce(frame)

    def _tray_menu(self, frame: dict[str, Any]) -> None:
        setter = getattr(self.tray, "set_control_stop", None)
        if setter is None:
            return
        desktop = getattr(self._app.state, "desktop", None)
        live = frame.get("state") in ("active", "paused") and desktop is not None
        try:
            setter((lambda: desktop.sessions.stop("stopped from the tray menu")) if live else None)
        except Exception:
            _LOG.warning("desktop: could not update the tray menu", exc_info=True)

    def _announce(self, frame: dict[str, Any]) -> None:
        session_id, state = str(frame.get("session_id")), str(frame.get("state"))
        with self._lock:
            if self._notified.get(session_id) == state:
                return  # activity changes within a state are not announced
            self._notified[session_id] = state
            if state == "ended":
                self._notified.pop(session_id, None)
        notify: Callable[..., None] | None = getattr(self._app.state, "notify_desktop", None)
        if notify is None:
            return
        who = frame.get("principal") or "An assistant"
        reason = f" to: {frame['reason']}" if frame.get("reason") else ""
        if state == "active":
            message = f"{who} is controlling this computer{reason}. Press Esc to stop it."
        elif state == "paused":
            message = f"Control by {who} is paused."
        else:
            message = f"{who} is no longer controlling this computer" + (
                f" ({frame['end_reason']})." if frame.get("end_reason") else ".")
        try:
            notify(message, title=TITLE)
        except Exception:
            _LOG.warning("desktop: could not raise the notification", exc_info=True)
