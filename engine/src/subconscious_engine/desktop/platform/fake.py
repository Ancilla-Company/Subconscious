"""An in-memory desktop for tests and for developing the tools without a real screen."""

from __future__ import annotations

from typing import Any

from PIL import Image, ImageDraw

from ..keys import KeyCombo
from ..models import (
    Capabilities, DesktopError, OcrLine, Rect, ScreenInfo, TreeResult, UiNode, UNSUPPORTED, WindowInfo,
)


class FakeBackend:
    name = "fake"

    def __init__(self, *, accessibility: bool = True, ocr: bool = True, screenshot: bool = True,
                 windows: bool = True, input: bool = True, platform: str = "windows") -> None:
        self._caps = Capabilities(
            platform=platform, backend="fake", screenshot=screenshot, accessibility=accessibility,
            ocr=ocr, windows=windows, input=input)
        self.calls: list[tuple[Any, ...]] = []
        self.cursor = (10, 10)
        self.typed: list[str] = []
        self.save_button = UiNode(
            role="button", text="Save", bounds=Rect(100, 100, 180, 130), flags=("clickable",), handle="save")
        self.name_field = UiNode(
            role="edit", text="", description="Name", bounds=Rect(100, 200, 400, 230),
            flags=("editable",), handle="name")
        self.password = UiNode(role="edit", text="hunter2", bounds=Rect(100, 300, 400, 330),
                               flags=("editable", "password"), handle="pw")
        self.native_click = True
        self.screen_size = (1920, 1080)

    def capabilities(self) -> Capabilities:
        return self._caps

    def screens(self) -> list[ScreenInfo]:
        return [ScreenInfo(1, Rect(0, 0, *self.screen_size), primary=True)]

    def capture(self, region: Rect) -> Image.Image:
        if not self._caps.screenshot:
            raise DesktopError(UNSUPPORTED, "no screenshots")
        image = Image.new("RGB", (region.width, region.height), (240, 240, 240))
        ImageDraw.Draw(image).rectangle((100, 100, 180, 130), fill=(30, 120, 220))
        return image

    def list_windows(self) -> list[WindowInfo]:
        return [
            WindowInfo("w1", "Editor", "editor.exe", Rect(0, 0, 1000, 800), focused=True),
            WindowInfo("w2", "Browser", "browser.exe", Rect(500, 0, 1900, 900)),
        ]

    def focus_window(self, window_id: str) -> None:
        self.calls.append(("focus_window", window_id))

    def read_tree(self, window_id: str | None, max_nodes: int, deadline: float) -> TreeResult:
        root = UiNode(role="window", text="Editor", bounds=Rect(0, 0, 1000, 800),
                      children=[UiNode(role="pane", children=[self.save_button, self.name_field, self.password])])
        return TreeResult([root], node_count=5)

    def invoke(self, node: UiNode, action: str) -> bool:
        self.calls.append(("invoke", node.handle, action))
        return self.native_click

    def set_text(self, node: UiNode, text: str) -> bool:
        self.calls.append(("set_text", node.handle, text))
        return True

    def ocr(self, image: Image.Image) -> list[OcrLine]:
        return [OcrLine("Save", Rect(100, 100, 180, 130)), OcrLine("Welcome", Rect(300, 20, 420, 50))]

    def cursor_position(self) -> tuple[int, int]:
        return self.cursor

    def move(self, x: int, y: int) -> None:
        self.cursor = (x, y)
        self.calls.append(("move", x, y))

    def click(self, x: int, y: int, button: str, count: int) -> None:
        self.cursor = (x, y)
        self.calls.append(("click", x, y, button, count))

    def drag(self, x1: int, y1: int, x2: int, y2: int, duration: float) -> None:
        self.cursor = (x2, y2)
        self.calls.append(("drag", x1, y1, x2, y2))

    def scroll(self, x: int, y: int, dx: int, dy: int) -> None:
        self.calls.append(("scroll", x, y, dx, dy))

    def type_text(self, text: str) -> None:
        self.typed.append(text)
        self.calls.append(("type", text))

    def press(self, combo: KeyCombo) -> None:
        self.calls.append(("press", str(combo)))
