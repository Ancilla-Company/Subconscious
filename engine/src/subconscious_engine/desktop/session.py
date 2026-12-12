"""The control session: the user's consent to let one caller drive this machine for a while.

A session belongs to one *principal* (a conversation here, or a hive peer). Nobody else can use
it. It ends on its own after a time limit, an action budget or a stretch of inactivity, and
the user can pause or stop it at any moment from the island or the tray.

Everything here is pure state, with an injectable clock, so it is tested without a desktop.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
import logging
import threading
import time
from typing import Any
from uuid import uuid4

from .models import (
    BUDGET_EXHAUSTED, BUSY, INVALID, NO_SESSION, NOT_YOUR_SESSION, PAUSED, SESSION_EXPIRED,
    DesktopError,
)

_LOG = logging.getLogger(__name__)

ACTIVE, PAUSED_STATE, ENDED = "active", "paused", "ended"
IDLE, WORKING, THINKING = "idle", "working", "thinking"
DEFAULT_MINUTES, MAX_MINUTES = 15, 60
DEFAULT_ACTIONS, MAX_ACTIONS = 200, 1000
DEFAULT_IDLE_SECONDS = 300.0


@dataclass(slots=True)
class ControlSession:
    id: str
    principal: str
    label: str
    reason: str
    scope: str
    started: float
    expires: float
    wall_expires: datetime
    max_actions: int
    used: int = 0
    state: str = ACTIVE
    activity: str = THINKING
    action: str = ""
    end_reason: str = ""
    pause_reason: str = ""
    last_activity: float = 0.0
    history: list[str] = field(default_factory=list)


class SessionManager:
    def __init__(
        self, *, clock: Callable[[], float] = time.monotonic,
        wall: Callable[[], datetime] = lambda: datetime.now(timezone.utc),
        on_change: Callable[[dict[str, Any]], None] | None = None,
        idle_seconds: float = DEFAULT_IDLE_SECONDS,
    ) -> None:
        self._clock = clock
        self._wall = wall
        self._listeners: list[Callable[[dict[str, Any]], None]] = [on_change] if on_change else []
        self._idle_seconds = idle_seconds
        self._lock = threading.RLock()
        self._session: ControlSession | None = None

    # --- reading -----------------------------------------------------------------------
    @property
    def current(self) -> ControlSession | None:
        with self._lock:
            self._expire_locked()
            return self._session if self._session and self._session.state != ENDED else None

    def snapshot(self) -> dict[str, Any] | None:
        with self._lock:
            session = self._session
            return self._frame(session) if session is not None else None

    # --- starting and ending ----------------------------------------------------------
    def start(self, principal: str, label: str, reason: str, *, minutes: Any = None,
              max_actions: Any = None, scope: str = "all screens") -> ControlSession:
        minutes_value = _bounded(minutes, DEFAULT_MINUTES, 1, MAX_MINUTES, "minutes")
        actions_value = _bounded(max_actions, DEFAULT_ACTIONS, 1, MAX_ACTIONS, "max_actions")
        with self._lock:
            self._expire_locked()
            live = self._session if self._session and self._session.state != ENDED else None
            if live is not None and live.principal != principal:
                raise DesktopError(
                    BUSY, f"{live.label} is already controlling this computer. Try again when it is done.")
            if live is not None:
                self._end_locked(live, "replaced by a new request from the same caller")
            now = self._clock()
            session = ControlSession(
                id=uuid4().hex[:12], principal=principal, label=label or "an assistant",
                reason=(reason or "").strip()[:300], scope=scope, started=now,
                expires=now + minutes_value * 60, wall_expires=self._wall() + timedelta(minutes=minutes_value),
                max_actions=actions_value, last_activity=now)
            self._session = session
            self._emit_locked(session)
            return session

    def stop(self, reason: str = "stopped by the user", *, session_id: str | None = None) -> bool:
        with self._lock:
            session = self._session
            if session is None or session.state == ENDED or (session_id and session.id != session_id):
                return False
            self._end_locked(session, reason)
            return True

    def end_for(self, principal: str, reason: str) -> bool:
        with self._lock:
            session = self._session
            if session is None or session.state == ENDED or session.principal != principal:
                return False
            self._end_locked(session, reason)
            return True

    # --- user controls --------------------------------------------------------------------
    def pause(self, reason: str = "paused by the user", *, session_id: str | None = None) -> bool:
        with self._lock:
            session = self.current
            if session is None or (session_id and session.id != session_id) or session.state != ACTIVE:
                return False
            session.state, session.pause_reason, session.activity = PAUSED_STATE, reason, IDLE
            self._emit_locked(session)
            return True

    def resume(self, *, session_id: str | None = None) -> bool:
        with self._lock:
            session = self.current
            if session is None or (session_id and session.id != session_id) \
                    or session.state != PAUSED_STATE:
                return False
            session.state, session.pause_reason, session.activity = ACTIVE, "", THINKING
            session.last_activity = self._clock()
            self._emit_locked(session)
            return True

    # --- using --------------------------------------------------------------------------
    def authorize(self, principal: str) -> ControlSession:
        """The caller's live session, or the reason there is none."""
        with self._lock:
            self._expire_locked()
            session = self._session
            if session is None or session.state == ENDED:
                if session is not None and session.principal == principal \
                        and session.end_reason.startswith(("interrupted", "stopped")):
                    raise DesktopError(
                        NO_SESSION,
                        f"The user ended control ({session.end_reason}). Stop what you are doing and "
                        "tell the user. Do not ask for control again unless they ask you to.")
                if session is not None and session.principal == principal and session.end_reason:
                    code = SESSION_EXPIRED if session.end_reason.startswith(("time limit", "idle")) \
                        else NO_SESSION
                    raise DesktopError(code, f"The control session ended: {session.end_reason}. "
                                             "Call desktop_request_control to ask again.")
                raise DesktopError(NO_SESSION,
                                   "No control session is active. Call desktop_request_control and "
                                   "wait for the user to approve it.")
            if session.principal != principal:
                raise DesktopError(NOT_YOUR_SESSION, "Another caller holds the control session.")
            if session.state == PAUSED_STATE:
                raise DesktopError(PAUSED, f"The user paused control ({session.pause_reason}). "
                                           "Stop acting and wait; ask the user to resume.")
            return session

    def begin_action(self, principal: str, text: str) -> ControlSession:
        with self._lock:
            session = self.authorize(principal)
            if session.used >= session.max_actions:
                self._end_locked(session, "action budget used up")
                raise DesktopError(BUDGET_EXHAUSTED,
                                   "The action budget for this session is used up. Ask the user for more.")
            session.used += 1
            session.activity, session.action = WORKING, text[:120]
            session.last_activity = self._clock()
            session.history = [*session.history[-9:], text[:120]]
            self._emit_locked(session)
            return session

    def end_action(self, session: ControlSession) -> None:
        with self._lock:
            if session.state == ENDED:
                return
            session.activity = THINKING if session.state == ACTIVE else IDLE
            session.last_activity = self._clock()
            self._emit_locked(session)

    def touch(self, principal: str) -> None:
        """Observation counts as activity but spends no budget."""
        with self._lock:
            session = self.authorize(principal)
            session.last_activity = self._clock()

    # --- internals -----------------------------------------------------------------------
    def _expire_locked(self) -> None:
        session = self._session
        if session is None or session.state == ENDED:
            return
        now = self._clock()
        if now >= session.expires:
            self._end_locked(session, "time limit reached")
        elif session.state == ACTIVE and now - session.last_activity >= self._idle_seconds:
            self._end_locked(session, "idle for too long")

    def _end_locked(self, session: ControlSession, reason: str) -> None:
        session.state, session.activity, session.action = ENDED, IDLE, ""
        session.end_reason = reason
        self._emit_locked(session)

    def add_listener(self, listener: Callable[[dict[str, Any]], None]) -> None:
        """Also call ``listener`` with every state change."""
        self._listeners.append(listener)

    def _emit_locked(self, session: ControlSession) -> None:
        frame = self._frame(session)
        for listener in self._listeners:
            try:
                listener(frame)
            except Exception:
                _LOG.warning("desktop.session: a change listener failed", exc_info=True)

    def _frame(self, session: ControlSession) -> dict[str, Any]:
        return {
            "session_id": session.id, "state": session.state, "activity": session.activity,
            "action": session.action or None, "scope": session.scope,
            "principal": session.label, "reason": session.reason or None,
            "expires_at": session.wall_expires.isoformat().replace("+00:00", "Z"),
            "actions_used": session.used, "actions_max": session.max_actions,
            "end_reason": session.end_reason or None,
            "pause_reason": session.pause_reason or None,
        }


def _bounded(value: Any, default: int, low: int, high: int, name: str) -> int:
    if value is None:
        return default
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise DesktopError(INVALID, f"{name} must be a number.")
    return max(low, min(high, int(value)))
