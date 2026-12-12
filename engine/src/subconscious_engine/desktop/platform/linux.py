"""Linux (X11) backend: mss capture, XTest input, EWMH windows, AT-SPI and tesseract.

WRITTEN BUT NOT RUN: this module was developed on Windows and has not been executed on Linux.
Only X11 sessions are supported. Wayland refuses screen capture and input injection to ordinary
programs, so the engine does not offer desktop control there (see ``interactive_session``).
The accessibility tree uses AT-SPI through ``pyatspi``, which comes from the distribution
(for example ``python3-pyatspi``) rather than from PyPI; without it there is no tree and the
tools fall back to screenshots and OCR.
"""

from __future__ import annotations

import logging
import threading
import time
from typing import Any

from PIL import Image

from ..keys import KeyCombo
from ..models import (
    FAILED, UNSUPPORTED, Capabilities, DesktopError, OcrLine, Rect, ScreenInfo, TreeResult, UiNode,
    WindowInfo,
)

_LOG = logging.getLogger(__name__)

_KEYSYMS = {
    "enter": "Return", "tab": "Tab", "escape": "Escape", "backspace": "BackSpace", "delete": "Delete",
    "insert": "Insert", "home": "Home", "end": "End", "pageup": "Prior", "pagedown": "Next",
    "up": "Up", "down": "Down", "left": "Left", "right": "Right", "space": "space",
    "capslock": "Caps_Lock", "printscreen": "Print",
    **{f"f{n}": f"F{n}" for n in range(1, 25)},
}
_MODIFIER_KEYSYMS = {"ctrl": "Control_L", "alt": "Alt_L", "shift": "Shift_L", "meta": "Super_L"}
_CLICKABLE_ROLES = {"push button", "menu item", "check box", "radio button", "link", "page tab",
                    "toggle button", "combo box", "list item", "table cell", "tree item"}


class LinuxBackend:
    name = "linux-x11"

    def __init__(self) -> None:
        import mss  # noqa: F401
        from Xlib import display

        self._local = threading.local()
        probe = display.Display()  # fails when there is no X server to talk to
        probe.close()
        self._atspi = self._probe_atspi()
        self._ocr_available = self._probe_ocr()

    @staticmethod
    def _probe_atspi() -> bool:
        try:
            import pyatspi  # noqa: F401

            return True
        except Exception:
            _LOG.info("desktop.linux: AT-SPI (pyatspi) is not available", exc_info=True)
            return False

    @staticmethod
    def _probe_ocr() -> bool:
        try:
            import pytesseract

            pytesseract.get_tesseract_version()
            return True
        except Exception:
            _LOG.info("desktop.linux: tesseract is not available", exc_info=True)
            return False

    def capabilities(self) -> Capabilities:
        notes = []
        if not self._atspi:
            notes.append("No accessibility tree: install the python3-pyatspi package.")
        if not self._ocr_available:
            notes.append("No OCR: install the 'ocr' extra and the tesseract program.")
        notes.append("Typing is limited to characters on the current keyboard layout.")
        return Capabilities(
            platform="linux", backend=self.name, screenshot=True, accessibility=self._atspi,
            ocr=self._ocr_available, windows=True, input=True, unicode_text=False,
            physical_input_detection=True, notes=tuple(notes))

    # --- X connection ---------------------------------------------------------------------------
    def _display(self) -> Any:
        from Xlib import display

        if not hasattr(self._local, "display"):
            self._local.display = display.Display()
        return self._local.display

    def _capturer(self) -> Any:
        import mss

        if not hasattr(self._local, "sct"):
            self._local.sct = mss.mss()
        return self._local.sct

    # --- seeing ---------------------------------------------------------------------------------
    def screens(self) -> list[ScreenInfo]:
        monitors = self._capturer().monitors[1:]
        return [ScreenInfo(index, Rect(m["left"], m["top"], m["left"] + m["width"], m["top"] + m["height"]),
                           primary=index == 1) for index, m in enumerate(monitors, 1)]

    def capture(self, region: Rect) -> Image.Image:
        shot = self._capturer().grab({"left": region.left, "top": region.top,
                                      "width": region.width, "height": region.height})
        return Image.frombytes("RGB", shot.size, shot.bgra, "raw", "BGRX")

    def _property(self, window: Any, name: str, kind: Any = 0) -> Any:
        from Xlib import X

        atom = self._display().intern_atom(name)
        value = window.get_full_property(atom, kind or X.AnyPropertyType)
        return value.value if value is not None else None

    def list_windows(self) -> list[WindowInfo]:
        display = self._display()
        root = display.screen().root
        ids = self._property(root, "_NET_CLIENT_LIST") or []
        active = self._property(root, "_NET_ACTIVE_WINDOW")
        active_id = int(active[0]) if active else 0
        found: list[WindowInfo] = []
        for window_id in reversed(list(ids)):  # the list is oldest first; show the newest on top
            try:
                window = display.create_resource_object("window", int(window_id))
                title = self._property(window, "_NET_WM_NAME") or self._property(window, "WM_NAME") or b""
                title = title.decode("utf-8", "replace") if isinstance(title, bytes) else str(title)
                geometry = window.get_geometry()
                origin = window.translate_coords(root, 0, 0)
                left, top = -origin.x, -origin.y
                pid = self._property(window, "_NET_WM_PID")
                process = ""
                if pid:
                    try:
                        with open(f"/proc/{int(pid[0])}/comm", encoding="utf-8") as stream:
                            process = stream.read().strip()
                    except OSError:
                        process = ""
                state = self._property(window, "_NET_WM_STATE") or []
                hidden = display.intern_atom("_NET_WM_STATE_HIDDEN") in list(state)
                found.append(WindowInfo(
                    str(int(window_id)), title, process,
                    Rect(left, top, left + geometry.width, top + geometry.height),
                    focused=int(window_id) == active_id, minimized=hidden))
            except Exception:
                _LOG.debug("desktop.linux: skipped a window", exc_info=True)
        return found

    def focus_window(self, window_id: str) -> None:
        from Xlib import X, protocol

        display = self._display()
        root = display.screen().root
        window = display.create_resource_object("window", int(window_id))
        event = protocol.event.ClientMessage(
            window=window, client_type=display.intern_atom("_NET_ACTIVE_WINDOW"), data=(32, [1, X.CurrentTime, 0, 0, 0]))
        root.send_event(event, event_mask=X.SubstructureRedirectMask | X.SubstructureNotifyMask)
        display.flush()
        time.sleep(0.15)

    # --- accessibility --------------------------------------------------------------------------
    def read_tree(self, window_id: str | None, max_nodes: int, deadline: float) -> TreeResult:
        if not self._atspi:
            raise DesktopError(UNSUPPORTED, "The accessibility tree needs the python3-pyatspi package.")
        import pyatspi

        desktop = pyatspi.Registry.getDesktop(0)
        target = None
        for application in desktop:
            for window in application:
                try:
                    if window.getState().contains(pyatspi.STATE_ACTIVE):
                        target = window
                except Exception:
                    _LOG.debug("desktop.linux: could not read a window state", exc_info=True)
        if target is None:
            raise DesktopError(FAILED, "No active window was found through AT-SPI.")
        count, truncated = [0], [False]

        def convert(accessible: Any, depth: int) -> UiNode | None:
            if count[0] >= max_nodes or time.monotonic() > deadline:
                truncated[0] = True
                return None
            try:
                state = accessible.getState()
                if not state.contains(pyatspi.STATE_SHOWING):
                    return None
                extents = accessible.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
                if extents.width <= 0 or extents.height <= 0:
                    return None
                role = accessible.getRoleName()
                flags: list[str] = []
                if role in _CLICKABLE_ROLES:
                    flags.append("clickable")
                if state.contains(pyatspi.STATE_EDITABLE):
                    flags.append("editable")
                if role == "password text":
                    flags.append("password")
                if state.contains(pyatspi.STATE_FOCUSED):
                    flags.append("focused")
                if not state.contains(pyatspi.STATE_ENABLED):
                    flags.append("disabled")
                node = UiNode(role=role.replace(" ", ""), text=accessible.name or "",
                              description=accessible.description or "",
                              bounds=Rect(extents.x, extents.y, extents.x + extents.width, extents.y + extents.height),
                              flags=tuple(flags), handle=accessible)
            except Exception:
                _LOG.debug("desktop.linux: skipped an element", exc_info=True)
                return None
            count[0] += 1
            if depth < 25:
                for index in range(accessible.childCount):
                    try:
                        converted = convert(accessible.getChildAtIndex(index), depth + 1)
                    except Exception:
                        _LOG.debug("desktop.linux: could not read a child", exc_info=True)
                        continue
                    if converted is not None:
                        node.children.append(converted)
            return node

        root = convert(target, 0)
        return TreeResult([root] if root else [], count[0], truncated[0])

    def invoke(self, node: UiNode, action: str) -> bool:
        try:
            if action == "focus":
                return bool(node.handle.queryComponent().grabFocus())
            if action == "click":
                interface = node.handle.queryAction()
                return bool(interface.doAction(0)) if interface.nActions else False
        except Exception:
            _LOG.debug("desktop.linux: native %s failed", action, exc_info=True)
        return False

    def set_text(self, node: UiNode, text: str) -> bool:
        try:
            return bool(node.handle.queryEditableText().setTextContents(text))
        except Exception:
            _LOG.debug("desktop.linux: setting text failed", exc_info=True)
            return False

    # --- OCR ---------------------------------------------------------------------------------------
    def ocr(self, image: Image.Image) -> list[OcrLine]:
        if not self._ocr_available:
            raise DesktopError(UNSUPPORTED, "OCR needs the tesseract program and the 'ocr' extra.")
        import pytesseract

        data = pytesseract.image_to_data(image.convert("RGB"), output_type=pytesseract.Output.DICT)
        lines: dict[tuple[int, int, int], list[int]] = {}
        words: dict[tuple[int, int, int], list[str]] = {}
        for index, text in enumerate(data["text"]):
            if not text.strip() or float(data["conf"][index]) < 30:
                continue
            key = (data["block_num"][index], data["par_num"][index], data["line_num"][index])
            left, top = data["left"][index], data["top"][index]
            box = [left, top, left + data["width"][index], top + data["height"][index]]
            current = lines.setdefault(key, box)
            lines[key] = [min(current[0], box[0]), min(current[1], box[1]), max(current[2], box[2]), max(current[3], box[3])]
            words.setdefault(key, []).append(text)
        return [OcrLine(" ".join(words[key]), Rect(*box)) for key, box in lines.items()]

    # --- acting ------------------------------------------------------------------------------------
    def cursor_position(self) -> tuple[int, int]:
        pointer = self._display().screen().root.query_pointer()
        return pointer.root_x, pointer.root_y

    def _fake(self, kind: int, detail: int = 0, x: int = 0, y: int = 0) -> None:
        from Xlib.ext import xtest

        xtest.fake_input(self._display(), kind, detail, x=x, y=y)

    def move(self, x: int, y: int) -> None:
        from Xlib import X

        self._fake(X.MotionNotify, 0, x, y)
        self._display().sync()

    def click(self, x: int, y: int, button: str, count: int) -> None:
        from Xlib import X

        number = {"left": 1, "middle": 2, "right": 3}[button]
        self.move(x, y)
        time.sleep(0.03)
        for _ in range(count):
            self._fake(X.ButtonPress, number)
            self._fake(X.ButtonRelease, number)
            self._display().sync()
            time.sleep(0.04)

    def drag(self, x1: int, y1: int, x2: int, y2: int, duration: float) -> None:
        from Xlib import X

        self.move(x1, y1)
        self._fake(X.ButtonPress, 1)
        steps = 12
        for step in range(1, steps + 1):
            self.move(round(x1 + (x2 - x1) * step / steps), round(y1 + (y2 - y1) * step / steps))
            time.sleep(max(0.005, duration / steps))
        self._fake(X.ButtonRelease, 1)
        self._display().sync()

    def scroll(self, x: int, y: int, dx: int, dy: int) -> None:
        from Xlib import X

        self.move(x, y)
        for amount, negative, positive in ((dy, 4, 5), (dx, 6, 7)):  # buttons 4/5 vertical, 6/7 horizontal
            button = positive if amount > 0 else negative
            for _ in range(abs(amount)):
                self._fake(X.ButtonPress, button)
                self._fake(X.ButtonRelease, button)
        self._display().sync()

    def _keycode(self, name: str) -> tuple[int, bool]:
        """The key code for a key name or character and whether Shift is needed."""
        from Xlib import XK

        display = self._display()
        symbol = XK.string_to_keysym(_KEYSYMS.get(name) or _MODIFIER_KEYSYMS.get(name) or name)
        if symbol == 0 and len(name) == 1:  # punctuation: Latin-1 keysyms equal the code point
            point = ord(name)
            symbol = point if point < 0x100 else 0x01000000 + point
        if symbol == 0:
            raise DesktopError(UNSUPPORTED, f"'{name}' is not a key on the current layout.")
        code = display.keysym_to_keycode(symbol)
        if code == 0:
            raise DesktopError(UNSUPPORTED, f"'{name}' is not a key on the current layout.")
        return code, display.keycode_to_keysym(code, 0) != symbol

    def type_text(self, text: str) -> None:
        from Xlib import X

        shift, _ = self._keycode("shift")
        for character in text:
            name = {"\n": "enter", "\r": "enter", "\t": "tab", " ": "space"}.get(character, character)
            code, needs_shift = self._keycode(name)
            if needs_shift:
                self._fake(X.KeyPress, shift)
            self._fake(X.KeyPress, code)
            self._fake(X.KeyRelease, code)
            if needs_shift:
                self._fake(X.KeyRelease, shift)
            self._display().sync()
            time.sleep(0.005)

    def press(self, combo: KeyCombo) -> None:
        from Xlib import X

        modifiers = [self._keycode(name)[0] for name in combo.modifiers]
        code, needs_shift = self._keycode(combo.key)
        if needs_shift and "shift" not in combo.modifiers:
            modifiers.append(self._keycode("shift")[0])
        for modifier in modifiers:
            self._fake(X.KeyPress, modifier)
        self._fake(X.KeyPress, code)
        self._fake(X.KeyRelease, code)
        for modifier in reversed(modifiers):
            self._fake(X.KeyRelease, modifier)
        self._display().sync()
