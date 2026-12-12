"""What a platform has to provide for desktop automation.

A backend is one object with the methods below. A platform that cannot do something raises
``DesktopError(UNSUPPORTED, ...)`` from that method *and* reports the gap in
``capabilities()``, so the service and the tools never pretend. Methods are synchronous; the
service runs them in worker threads.
"""

from __future__ import annotations

from typing import Any, Protocol

from PIL import Image

from .keys import KeyCombo
from .models import Capabilities, OcrLine, Rect, ScreenInfo, TreeResult, UiNode, WindowInfo


class DesktopBackend(Protocol):
    name: str

    def capabilities(self) -> Capabilities: ...

    # --- seeing ------------------------------------------------------------------------
    def screens(self) -> list[ScreenInfo]: ...

    def capture(self, region: Rect) -> Image.Image:
        """Pixels of ``region`` (virtual desktop coordinates) as an RGB image."""

    def list_windows(self) -> list[WindowInfo]: ...

    def focus_window(self, window_id: str) -> None: ...

    def read_tree(self, window_id: str | None, max_nodes: int, deadline: float) -> TreeResult:
        """The accessibility tree of a window (the foreground one when ``None``).

        Stops at ``max_nodes`` or when ``time.monotonic()`` passes ``deadline``.
        """

    def invoke(self, node: UiNode, action: str) -> bool:
        """Do ``click`` or ``focus`` natively on an element. ``False`` means "use the mouse"."""

    def set_text(self, node: UiNode, text: str) -> bool:
        """Set the value of an editable element natively. ``False`` means "type it"."""

    def ocr(self, image: Image.Image) -> list[OcrLine]: ...

    # --- acting --------------------------------------------------------------------------
    def cursor_position(self) -> tuple[int, int]: ...

    def move(self, x: int, y: int) -> None: ...

    def click(self, x: int, y: int, button: str, count: int) -> None: ...

    def drag(self, x1: int, y1: int, x2: int, y2: int, duration: float) -> None: ...

    def scroll(self, x: int, y: int, dx: int, dy: int) -> None:
        """Wheel notches; positive ``dy`` scrolls down, positive ``dx`` scrolls right."""

    def type_text(self, text: str) -> None: ...

    def press(self, combo: KeyCombo) -> None: ...


def describe(backend: Any) -> str:
    return getattr(backend, "name", backend.__class__.__name__)
