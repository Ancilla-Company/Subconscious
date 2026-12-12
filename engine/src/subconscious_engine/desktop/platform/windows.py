"""Windows backend: mss capture, SendInput, UI Automation and the built-in Windows OCR.

Every method is called from the single backend worker thread of the service, which is what UI
Automation (COM) and mss (GDI handles) need. Input goes through SendInput, which Windows
blocks for windows of a higher integrity level (elevated programs); that is reported in the
capabilities rather than hidden.
"""

from __future__ import annotations

import asyncio
import ctypes
from ctypes import wintypes as wt
import io
import logging
import os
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

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
dwmapi = ctypes.WinDLL("dwmapi", use_last_error=True)

ULONG_PTR = ctypes.c_size_t
INPUT_MOUSE, INPUT_KEYBOARD = 0, 1
KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, KEYEVENTF_UNICODE, KEYEVENTF_SCANCODE = 0x1, 0x2, 0x4, 0x8
MOUSEEVENTF = {
    ("left", True): 0x0002, ("left", False): 0x0004, ("right", True): 0x0008, ("right", False): 0x0010,
    ("middle", True): 0x0020, ("middle", False): 0x0040,
}
MOUSEEVENTF_WHEEL, MOUSEEVENTF_HWHEEL = 0x0800, 0x1000
WHEEL_DELTA = 120
SW_RESTORE = 9
DWMWA_EXTENDED_FRAME_BOUNDS, DWMWA_CLOAKED = 9, 14
GWL_EXSTYLE, WS_EX_TOOLWINDOW = -20, 0x00000080
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN = 76, 77, 78, 79


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wt.LONG), ("dy", wt.LONG), ("mouseData", wt.DWORD), ("dwFlags", wt.DWORD),
                ("time", wt.DWORD), ("dwExtraInfo", ULONG_PTR)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wt.WORD), ("wScan", wt.WORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD),
                ("dwExtraInfo", ULONG_PTR)]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [("uMsg", wt.DWORD), ("wParamL", wt.WORD), ("wParamH", wt.WORD)]


class _InputUnion(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]


class INPUT(ctypes.Structure):
    _anonymous_ = ("u",)
    _fields_ = [("type", wt.DWORD), ("u", _InputUnion)]


user32.SendInput.argtypes = (wt.UINT, ctypes.POINTER(INPUT), ctypes.c_int)
user32.SendInput.restype = wt.UINT
user32.GetForegroundWindow.restype = wt.HWND
user32.GetWindowTextLengthW.argtypes = (wt.HWND,)
user32.GetWindowTextW.argtypes = (wt.HWND, wt.LPWSTR, ctypes.c_int)
user32.IsWindowVisible.argtypes = (wt.HWND,)
user32.IsIconic.argtypes = (wt.HWND,)
user32.GetWindowRect.argtypes = (wt.HWND, ctypes.POINTER(wt.RECT))
user32.GetWindowThreadProcessId.argtypes = (wt.HWND, ctypes.POINTER(wt.DWORD))
user32.ShowWindow.argtypes = (wt.HWND, ctypes.c_int)
user32.SetForegroundWindow.argtypes = (wt.HWND,)
user32.GetWindowLongW.argtypes = (wt.HWND, ctypes.c_int)
user32.VkKeyScanW.argtypes = (wt.WCHAR,)
user32.VkKeyScanW.restype = ctypes.c_short
user32.MapVirtualKeyW.argtypes = (wt.UINT, wt.UINT)
kernel32.OpenProcess.restype = wt.HANDLE
kernel32.QueryFullProcessImageNameW.argtypes = (wt.HANDLE, wt.DWORD, wt.LPWSTR, ctypes.POINTER(wt.DWORD))

_VK = {
    "enter": 0x0D, "tab": 0x09, "escape": 0x1B, "backspace": 0x08, "delete": 0x2E, "insert": 0x2D,
    "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22, "up": 0x26, "down": 0x28,
    "left": 0x25, "right": 0x27, "space": 0x20, "capslock": 0x14, "printscreen": 0x2C,
    **{f"f{n}": 0x70 + n - 1 for n in range(1, 25)},
}
_EXTENDED = {"delete", "insert", "home", "end", "pageup", "pagedown", "up", "down", "left", "right"}
_MODIFIER_VK = {"ctrl": 0xA2, "alt": 0xA4, "shift": 0xA0, "meta": 0x5B}

_CLICKABLE_ROLES = {"button", "menuitem", "listitem", "tabitem", "hyperlink", "checkbox", "radiobutton",
                    "combobox", "treeitem", "splitbutton", "dataitem"}
_MAX_DEPTH = 30


def _send(inputs: list[INPUT]) -> None:
    if not inputs:
        return
    array = (INPUT * len(inputs))(*inputs)
    sent = user32.SendInput(len(inputs), array, ctypes.sizeof(INPUT))
    if sent != len(inputs):
        error = ctypes.get_last_error()
        raise DesktopError(
            FAILED, "Windows refused the input"
            + (" (the target is probably running as administrator)" if error in (0, 5) else f" (error {error})"))


def _key_event(vk: int, up: bool, extended: bool = False) -> INPUT:
    flags = (KEYEVENTF_KEYUP if up else 0) | (KEYEVENTF_EXTENDEDKEY if extended else 0)
    return INPUT(type=INPUT_KEYBOARD, ki=KEYBDINPUT(vk, user32.MapVirtualKeyW(vk, 0), flags, 0, 0))


def _unicode_event(unit: int, up: bool) -> INPUT:
    return INPUT(type=INPUT_KEYBOARD, ki=KEYBDINPUT(
        0, unit, KEYEVENTF_UNICODE | (KEYEVENTF_KEYUP if up else 0), 0, 0))


def _mouse_event(flags: int, data: int = 0) -> INPUT:
    return INPUT(type=INPUT_MOUSE, mi=MOUSEINPUT(0, 0, data & 0xFFFFFFFF, flags, 0, 0))


class WindowsBackend:
    name = "windows"

    def __init__(self) -> None:
        import mss  # noqa: F401  (fail early, with a clear message, when the extra is missing)
        import uiautomation  # noqa: F401

        try:
            user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))  # per-monitor v2
        except Exception:
            _LOG.debug("desktop.windows: DPI awareness was already set", exc_info=True)
        self._local = threading.local()
        self._ocr_available = self._probe_ocr()

    # --- capabilities -----------------------------------------------------------------------
    def capabilities(self) -> Capabilities:
        notes = ["Windows running as administrator cannot be controlled unless the engine is too."]
        if not self._ocr_available:
            notes.append("OCR is unavailable: install the 'ocr' extra and a Windows OCR language.")
        return Capabilities(
            platform="windows", backend=self.name, screenshot=True, accessibility=True,
            ocr=self._ocr_available, windows=True, input=True, unicode_text=True,
            physical_input_detection=True, notes=tuple(notes))

    @staticmethod
    def _probe_ocr() -> bool:
        try:
            from winrt.windows.media.ocr import OcrEngine

            return OcrEngine.try_create_from_user_profile_languages() is not None
        except Exception:
            _LOG.info("desktop.windows: OCR is not available", exc_info=True)
            return False

    # --- seeing ---------------------------------------------------------------------------------
    def _capturer(self) -> Any:
        import mss

        if not hasattr(self._local, "sct"):
            self._local.sct = mss.mss()
        return self._local.sct

    def screens(self) -> list[ScreenInfo]:
        monitors = self._capturer().monitors[1:]
        result = []
        for index, monitor in enumerate(monitors, 1):
            rect = Rect(monitor["left"], monitor["top"], monitor["left"] + monitor["width"],
                        monitor["top"] + monitor["height"])
            result.append(ScreenInfo(index, rect, primary=rect.contains(0, 0)))
        if result and not any(item.primary for item in result):
            result[0] = ScreenInfo(result[0].index, result[0].bounds, primary=True)
        return result

    def capture(self, region: Rect) -> Image.Image:
        shot = self._capturer().grab({"left": region.left, "top": region.top,
                                      "width": region.width, "height": region.height})
        return Image.frombytes("RGB", shot.size, shot.bgra, "raw", "BGRX")

    def list_windows(self) -> list[WindowInfo]:
        found: list[WindowInfo] = []
        foreground = user32.GetForegroundWindow()
        callback_type = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)

        def visit(hwnd: int, _: int) -> bool:
            try:
                info = self._describe(hwnd, foreground)
                if info is not None:
                    found.append(info)
            except Exception:
                _LOG.debug("desktop.windows: skipped a window", exc_info=True)
            return True

        user32.EnumWindows(callback_type(visit), 0)
        return found

    def _describe(self, hwnd: int, foreground: int) -> WindowInfo | None:
        if not user32.IsWindowVisible(hwnd):
            return None
        length = user32.GetWindowTextLengthW(hwnd)
        if length <= 0:
            return None
        if user32.GetWindowLongW(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW:
            return None
        cloaked = wt.DWORD()
        if dwmapi.DwmGetWindowAttribute(wt.HWND(hwnd), DWMWA_CLOAKED, ctypes.byref(cloaked), 4) == 0 and cloaked.value:
            return None
        buffer = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buffer, length + 1)
        title = buffer.value
        if title == "Program Manager":
            return None
        rect = wt.RECT()
        if dwmapi.DwmGetWindowAttribute(
                wt.HWND(hwnd), DWMWA_EXTENDED_FRAME_BOUNDS, ctypes.byref(rect), ctypes.sizeof(rect)) != 0:
            user32.GetWindowRect(hwnd, ctypes.byref(rect))
        return WindowInfo(
            id=str(hwnd), title=title, process=self._process_name(hwnd),
            bounds=Rect(rect.left, rect.top, rect.right, rect.bottom),
            focused=hwnd == foreground, minimized=bool(user32.IsIconic(hwnd)))

    @staticmethod
    def _process_name(hwnd: int) -> str:
        pid = wt.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
        if not handle:
            return ""
        try:
            size = wt.DWORD(1024)
            buffer = ctypes.create_unicode_buffer(1024)
            if kernel32.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size)):
                return os.path.basename(buffer.value)
        finally:
            kernel32.CloseHandle(handle)
        return ""

    def focus_window(self, window_id: str) -> None:
        hwnd = int(window_id)
        if not user32.IsWindow(hwnd):
            raise DesktopError(FAILED, "That window no longer exists.")
        if user32.IsIconic(hwnd):
            user32.ShowWindow(hwnd, SW_RESTORE)
        # Windows only lets the foreground process change the foreground window; a tap on Alt
        # releases that restriction for this call.
        _send([_key_event(0xA4, False), _key_event(0xA4, True)])
        user32.SetForegroundWindow(hwnd)
        time.sleep(0.1)
        if user32.GetForegroundWindow() != hwnd:
            raise DesktopError(FAILED, "Windows did not bring that window to the front.")

    # --- accessibility ----------------------------------------------------------------------
    def _uia(self) -> Any:
        import uiautomation as auto

        if not getattr(self._local, "uia", False):
            auto.InitializeUIAutomationInCurrentThread()
            self._local.uia = True
        return auto

    def read_tree(self, window_id: str | None, max_nodes: int, deadline: float) -> TreeResult:
        auto = self._uia()
        root = auto.ControlFromHandle(int(window_id)) if window_id else auto.GetForegroundControl()
        if root is None:
            raise DesktopError(FAILED, "There is no window to read.")
        count = [0]
        truncated = [False]

        def convert(control: Any, depth: int) -> UiNode | None:
            if count[0] >= max_nodes or time.monotonic() > deadline:
                truncated[0] = True
                return None
            try:
                if control.IsOffscreen:
                    return None
                rect = control.BoundingRectangle
                bounds = Rect(rect.left, rect.top, rect.right, rect.bottom)
                if bounds.width <= 0 or bounds.height <= 0:
                    return None
                role = control.ControlTypeName.replace("Control", "").lower()
                flags: list[str] = []
                if role in _CLICKABLE_ROLES:
                    flags.append("clickable")
                if role == "edit":
                    flags.append("editable")
                if role in ("checkbox", "radiobutton"):
                    flags.append("checkable")
                if control.HasKeyboardFocus:
                    flags.append("focused")
                if not control.IsEnabled:
                    flags.append("disabled")
                if control.IsPassword:
                    flags.append("password")
                node = UiNode(role=role, text=control.Name or "", description=control.HelpText or "",
                              automation_id=control.AutomationId or "", bounds=bounds,
                              flags=tuple(flags), handle=control)
            except Exception:
                _LOG.debug("desktop.windows: skipped an element", exc_info=True)
                return None
            count[0] += 1
            if depth < _MAX_DEPTH:
                try:
                    children = control.GetChildren()
                except Exception:
                    _LOG.debug("desktop.windows: could not list children", exc_info=True)
                    children = []
                for child in children:
                    converted = convert(child, depth + 1)
                    if converted is not None:
                        node.children.append(converted)
            return node

        tree = convert(root, 0)
        return TreeResult([tree] if tree else [], count[0], truncated[0])

    @staticmethod
    def _pattern(auto: Any, control: Any, name: str) -> Any:
        try:
            return control.GetPattern(getattr(auto.PatternId, name))
        except Exception:
            return None

    def invoke(self, node: UiNode, action: str) -> bool:
        auto = self._uia()
        control = node.handle
        try:
            if action == "focus":
                control.SetFocus()
                return True
            if action == "click":
                for pattern, method in (("InvokePattern", "Invoke"), ("TogglePattern", "Toggle"),
                                        ("SelectionItemPattern", "Select")):
                    handler = self._pattern(auto, control, pattern)
                    if handler is not None:
                        getattr(handler, method)()
                        return True
        except Exception:
            _LOG.debug("desktop.windows: native %s failed; falling back to the mouse", action, exc_info=True)
        return False

    def set_text(self, node: UiNode, text: str) -> bool:
        auto = self._uia()
        handler = self._pattern(auto, node.handle, "ValuePattern")
        if handler is None:
            return False
        try:
            handler.SetValue(text)
            return True
        except Exception:
            _LOG.debug("desktop.windows: ValuePattern.SetValue failed", exc_info=True)
            return False

    # --- OCR ---------------------------------------------------------------------------------------
    def ocr(self, image: Image.Image) -> list[OcrLine]:
        if not self._ocr_available:
            raise DesktopError(UNSUPPORTED, "OCR is not available on this computer.")
        buffer = io.BytesIO()
        image.convert("RGB").save(buffer, "PNG")
        return asyncio.run(_recognize(buffer.getvalue(), image.size))

    # --- acting ------------------------------------------------------------------------------------
    def cursor_position(self) -> tuple[int, int]:
        point = wt.POINT()
        user32.GetCursorPos(ctypes.byref(point))
        return point.x, point.y

    def move(self, x: int, y: int) -> None:
        if not user32.SetCursorPos(int(x), int(y)):
            raise DesktopError(FAILED, "Windows would not move the pointer.")

    def click(self, x: int, y: int, button: str, count: int) -> None:
        self.move(x, y)
        time.sleep(0.03)
        for _ in range(count):
            _send([_mouse_event(MOUSEEVENTF[(button, True)])])
            time.sleep(0.02)
            _send([_mouse_event(MOUSEEVENTF[(button, False)])])
            time.sleep(0.04)

    def drag(self, x1: int, y1: int, x2: int, y2: int, duration: float) -> None:
        self.move(x1, y1)
        time.sleep(0.05)
        _send([_mouse_event(MOUSEEVENTF[("left", True)])])
        steps = 12
        for step in range(1, steps + 1):
            self.move(round(x1 + (x2 - x1) * step / steps), round(y1 + (y2 - y1) * step / steps))
            time.sleep(max(0.005, duration / steps))
        _send([_mouse_event(MOUSEEVENTF[("left", False)])])

    def scroll(self, x: int, y: int, dx: int, dy: int) -> None:
        self.move(x, y)
        time.sleep(0.03)
        if dy:
            _send([_mouse_event(MOUSEEVENTF_WHEEL, -dy * WHEEL_DELTA)])
        if dx:
            _send([_mouse_event(MOUSEEVENTF_HWHEEL, dx * WHEEL_DELTA)])

    def type_text(self, text: str) -> None:
        pending: list[INPUT] = []
        for character in text:
            if character in "\r\n":
                pending += [_key_event(_VK["enter"], False), _key_event(_VK["enter"], True)]
            elif character == "\t":
                pending += [_key_event(_VK["tab"], False), _key_event(_VK["tab"], True)]
            else:
                encoded = character.encode("utf-16-le")
                for index in range(0, len(encoded), 2):
                    unit = int.from_bytes(encoded[index:index + 2], "little")
                    pending += [_unicode_event(unit, False), _unicode_event(unit, True)]
            if len(pending) >= 100:
                _send(pending)
                pending = []
                time.sleep(0.01)
        _send(pending)

    def press(self, combo: KeyCombo) -> None:
        key = combo.key
        extended = key in _EXTENDED
        modifiers = list(combo.modifiers)
        if key in _VK:
            vk = _VK[key]
        elif key in _MODIFIER_VK:
            vk, modifiers = _MODIFIER_VK[key], []
        else:
            scanned = user32.VkKeyScanW(key)
            if scanned == -1:
                raise DesktopError(UNSUPPORTED, f"The key '{key}' is not on the current keyboard layout.")
            vk = scanned & 0xFF
            if scanned & 0x100 and "shift" not in modifiers:
                modifiers.append("shift")
        down = [_key_event(_MODIFIER_VK[name], False) for name in modifiers]
        up = [_key_event(_MODIFIER_VK[name], True) for name in reversed(modifiers)]
        _send([*down, _key_event(vk, False, extended), _key_event(vk, True, extended), *up])


async def _recognize(png: bytes, size: tuple[int, int]) -> list[OcrLine]:
    from winrt.windows.graphics.imaging import BitmapDecoder
    from winrt.windows.media.ocr import OcrEngine
    from winrt.windows.storage.streams import DataWriter, InMemoryRandomAccessStream

    engine = OcrEngine.try_create_from_user_profile_languages()
    if engine is None:
        raise DesktopError(UNSUPPORTED, "No Windows OCR language is installed.")
    limit = OcrEngine.max_image_dimension
    if max(size) > limit:  # the engine rejects larger images; shrink and map the boxes back
        scaled = Image.open(io.BytesIO(png))
        ratio = limit / max(size)
        scaled = scaled.resize((max(1, round(size[0] * ratio)), max(1, round(size[1] * ratio))))
        buffer = io.BytesIO()
        scaled.save(buffer, "PNG")
        png, factor = buffer.getvalue(), 1 / ratio
    else:
        factor = 1.0
    stream = InMemoryRandomAccessStream()
    writer = DataWriter(stream)
    writer.write_bytes(png)
    await writer.store_async()
    writer.detach_stream()
    stream.seek(0)
    decoder = await BitmapDecoder.create_async(stream)
    bitmap = await decoder.get_software_bitmap_async()
    result = await engine.recognize_async(bitmap)
    lines: list[OcrLine] = []
    for line in result.lines:
        words = list(line.words)
        if not words:
            continue
        left = min(word.bounding_rect.x for word in words)
        top = min(word.bounding_rect.y for word in words)
        right = max(word.bounding_rect.x + word.bounding_rect.width for word in words)
        bottom = max(word.bounding_rect.y + word.bounding_rect.height for word in words)
        lines.append(OcrLine(line.text, Rect(round(left * factor), round(top * factor),
                                             round(right * factor), round(bottom * factor))))
    return lines
