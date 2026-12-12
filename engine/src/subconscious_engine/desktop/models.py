"""Plain data types shared by the desktop automation backends, service and tools."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

# Stable error codes. A tool never raises these at the model: it returns ``{"ok": False,
# "error": <code>, "message": <text>}`` so the model can read the reason and carry on.
NO_SESSION = "no_control_session"
SESSION_EXPIRED = "session_expired"
BUDGET_EXHAUSTED = "budget_exhausted"
PAUSED = "paused"
NOT_YOUR_SESSION = "session_owned_by_another_caller"
STALE_REF = "stale_ref"
NOT_OBSERVED = "observe_first"
UNSUPPORTED = "unsupported"
INVALID = "invalid_argument"
NO_PERCEPTION = "no_perception"
NOT_FOUND = "not_found"
FAILED = "action_failed"
USER_INPUT = "user_took_over"
BUSY = "session_in_use"


class DesktopError(Exception):
    """A failure with a stable code and a message that is safe to show to the model."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message

    def to_result(self) -> dict[str, Any]:
        return {"ok": False, "error": self.code, "message": self.message}


@dataclass(frozen=True, slots=True)
class Rect:
    left: int
    top: int
    right: int
    bottom: int

    @property
    def width(self) -> int:
        return max(0, self.right - self.left)

    @property
    def height(self) -> int:
        return max(0, self.bottom - self.top)

    @property
    def center(self) -> tuple[int, int]:
        return (self.left + self.right) // 2, (self.top + self.bottom) // 2

    def contains(self, x: int, y: int) -> bool:
        return self.left <= x < self.right and self.top <= y < self.bottom

    def intersects(self, other: "Rect") -> bool:
        return self.left < other.right and other.left < self.right \
            and self.top < other.bottom and other.top < self.bottom

    def as_list(self) -> list[int]:
        return [self.left, self.top, self.right, self.bottom]


@dataclass(frozen=True, slots=True)
class ScreenInfo:
    index: int
    bounds: Rect
    primary: bool = False
    scale: float = 1.0  # device pixels per logical pixel, informational


@dataclass(frozen=True, slots=True)
class WindowInfo:
    id: str
    title: str
    process: str
    bounds: Rect
    focused: bool = False
    minimized: bool = False


@dataclass(slots=True)
class UiNode:
    """One accessibility element. ``handle`` is the backend's own object and never leaves the engine."""

    role: str
    text: str = ""
    description: str = ""
    automation_id: str = ""
    bounds: Rect | None = None
    flags: tuple[str, ...] = ()
    children: list["UiNode"] = field(default_factory=list)
    handle: Any = None
    ref: str = ""


@dataclass(frozen=True, slots=True)
class TreeResult:
    roots: list[UiNode]
    node_count: int
    truncated: bool = False


@dataclass(frozen=True, slots=True)
class OcrLine:
    text: str
    bounds: Rect


@dataclass(frozen=True, slots=True)
class Capabilities:
    """What this machine can do, reported to the model and the settings UI."""

    platform: str
    backend: str
    screenshot: bool
    accessibility: bool
    ocr: bool
    windows: bool
    input: bool
    unicode_text: bool = True
    physical_input_detection: bool = True
    notes: tuple[str, ...] = ()

    def to_json(self) -> dict[str, Any]:
        return {
            "platform": self.platform, "backend": self.backend,
            "screenshot": self.screenshot, "accessibility_tree": self.accessibility,
            "ocr": self.ocr, "window_management": self.windows, "input": self.input,
            "unicode_text": self.unicode_text, "notes": list(self.notes),
        }

    @property
    def usable(self) -> bool:
        """Worth offering at all: something to see with and a way to act."""
        return self.input and (self.accessibility or self.screenshot)
