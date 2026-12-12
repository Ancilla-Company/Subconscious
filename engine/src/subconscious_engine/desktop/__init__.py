"""Desktop automation: see the screen, click, type, with the user's explicit consent.

``build_desktop_service`` returns ``None`` whenever this process is not on someone's own
interactive desktop (a server, a service session, a Wayland-only Linux session) or the
platform libraries are missing. Nothing is registered then, so no tool pretends to work.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
import logging
import os
import sys
from typing import Any

from .interrupt import EscapeWatcher
from .service import DesktopService
from .session import SessionManager

_LOG = logging.getLogger(__name__)

ENVIRONMENT_VARIABLE = "SUBCONSCIOUS_DESKTOP_CONTROL"  # auto (default), off, or on


def interactive_session(platform: str | None = None, environ: Mapping[str, str] | None = None) -> tuple[bool, str]:
    """Whether this process runs inside a user's interactive desktop, and why not if it does not."""
    platform = platform or sys.platform
    environ = os.environ if environ is None else environ
    if platform == "win32":
        try:
            import ctypes
            session = ctypes.c_uint32()
            if not ctypes.windll.kernel32.ProcessIdToSessionId(os.getpid(), ctypes.byref(session)):
                return False, "the Windows session could not be determined"
            if session.value == 0:
                return False, "the engine runs as a Windows service (session 0), not on a user's desktop"
        except Exception as error:
            return False, f"the Windows session could not be determined ({error})"
        return True, ""
    if platform == "darwin":
        if environ.get("SSH_CONNECTION"):
            return False, "the engine was started over SSH"
        return True, ""
    if environ.get("XDG_SESSION_TYPE", "").casefold() == "wayland" or (
            environ.get("WAYLAND_DISPLAY") and not environ.get("DISPLAY")):
        return False, "Wayland sessions do not allow screen capture or input injection without a portal"
    if not environ.get("DISPLAY"):
        return False, "there is no graphical display (DISPLAY is not set)"
    return True, ""


def build_desktop_service(
    on_change: Callable[[dict[str, Any]], None] | None = None, *,
    platform: str | None = None, environ: Mapping[str, str] | None = None,
) -> DesktopService | None:
    environ = os.environ if environ is None else environ
    platform = platform or sys.platform
    setting = environ.get(ENVIRONMENT_VARIABLE, "auto").strip().casefold()
    if setting in ("off", "0", "false", "no"):
        _LOG.info("Desktop control is switched off (%s=%s).", ENVIRONMENT_VARIABLE, setting)
        return None
    if setting != "on":
        ok, why = interactive_session(platform, environ)
        if not ok:
            _LOG.info("Desktop control is not offered: %s.", why)
            return None
    try:
        if platform == "win32":
            from .platform.windows import WindowsBackend
            backend: Any = WindowsBackend()
        elif platform == "darwin":
            from .platform.macos import MacBackend
            backend = MacBackend()
        else:
            from .platform.linux import LinuxBackend
            backend = LinuxBackend()
    except Exception as error:
        _LOG.info("Desktop control is not offered: %s", error)
        return None
    if not backend.capabilities().usable:
        _LOG.info("Desktop control is not offered: %s", "; ".join(backend.capabilities().notes) or "no usable backend")
        return None
    return DesktopService(
        backend, SessionManager(on_change=on_change),
        interrupt=EscapeWatcher(lambda: None))  # wired to the session by the service
