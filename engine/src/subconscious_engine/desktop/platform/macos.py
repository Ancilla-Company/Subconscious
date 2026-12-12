"""macOS backend: mss capture, Quartz events, the Accessibility (AX) API and Vision OCR.

WRITTEN BUT NOT RUN: this module was developed on Windows and has not been executed on a Mac.
It needs two permissions the user grants in System Settings, Privacy & Security:
Screen Recording (to see the screen) and Accessibility (to read elements and send input).
Missing permissions are reported in the capabilities, and the matching tools are not offered.
"""

from __future__ import annotations

import io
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

# ANSI-layout virtual key codes (HIToolbox kVK_*). Keys that are characters follow the US layout.
_KEYCODES = {
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
    "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
    "m": 46, ".": 47, "`": 50,
    "enter": 36, "tab": 48, "space": 49, "backspace": 51, "escape": 53, "delete": 117, "home": 115,
    "end": 119, "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
    "f10": 109, "f11": 103, "f12": 111,
}
_CLICKABLE_ROLES = {"AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXLink",
                    "AXTab", "AXRow", "AXMenuBarItem", "AXDisclosureTriangle", "AXComboBox"}


class MacBackend:
    name = "macos"

    def __init__(self) -> None:
        import mss  # noqa: F401
        import Quartz  # noqa: F401
        import ApplicationServices  # noqa: F401

        self._local = threading.local()
        self._ocr_available = self._probe_ocr()

    # --- capabilities -----------------------------------------------------------------------
    def capabilities(self) -> Capabilities:
        import ApplicationServices
        import Quartz

        trusted = bool(ApplicationServices.AXIsProcessTrusted())
        recording = bool(Quartz.CGPreflightScreenCaptureAccess())
        notes = []
        if not trusted:
            notes.append("Grant Accessibility access to the engine in System Settings, Privacy & Security.")
        if not recording:
            notes.append("Grant Screen Recording access to the engine in System Settings, Privacy & Security.")
        return Capabilities(
            platform="macos", backend=self.name, screenshot=recording, accessibility=trusted,
            ocr=self._ocr_available and recording, windows=True, input=trusted,
            unicode_text=True, physical_input_detection=True, notes=tuple(notes))

    @staticmethod
    def _probe_ocr() -> bool:
        try:
            import Vision  # noqa: F401

            return True
        except Exception:
            _LOG.info("desktop.macos: Vision OCR is not available", exc_info=True)
            return False

    # --- seeing ---------------------------------------------------------------------------------
    def _capturer(self) -> Any:
        import mss

        if not hasattr(self._local, "sct"):
            self._local.sct = mss.mss()
        return self._local.sct

    def screens(self) -> list[ScreenInfo]:
        # mss reports points on macOS, which is also what Quartz events use.
        monitors = self._capturer().monitors[1:]
        result = [ScreenInfo(index, Rect(m["left"], m["top"], m["left"] + m["width"], m["top"] + m["height"]),
                             primary=index == 1) for index, m in enumerate(monitors, 1)]
        return result

    def capture(self, region: Rect) -> Image.Image:
        shot = self._capturer().grab({"left": region.left, "top": region.top,
                                      "width": region.width, "height": region.height})
        image = Image.frombytes("RGB", shot.size, shot.bgra, "raw", "BGRX")
        if image.size != (region.width, region.height):  # Retina: bring pixels back to points
            image = image.resize((region.width, region.height), Image.LANCZOS)
        return image

    def list_windows(self) -> list[WindowInfo]:
        import AppKit
        import Quartz

        front = AppKit.NSWorkspace.sharedWorkspace().frontmostApplication()
        front_pid = front.processIdentifier() if front is not None else -1
        options = Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements
        found: list[WindowInfo] = []
        focused_taken = False
        for entry in Quartz.CGWindowListCopyWindowInfo(options, Quartz.kCGNullWindowID) or []:
            if entry.get(Quartz.kCGWindowLayer, 0) != 0:
                continue
            bounds = entry.get(Quartz.kCGWindowBounds) or {}
            width, height = int(bounds.get("Width", 0)), int(bounds.get("Height", 0))
            if width < 40 or height < 40:
                continue
            owner = str(entry.get(Quartz.kCGWindowOwnerName, ""))
            title = str(entry.get(Quartz.kCGWindowName, "") or owner)
            is_front = entry.get(Quartz.kCGWindowOwnerPID) == front_pid and not focused_taken
            focused_taken = focused_taken or is_front
            found.append(WindowInfo(
                id=f"{entry.get(Quartz.kCGWindowOwnerPID)}:{entry.get(Quartz.kCGWindowNumber)}",
                title=title, process=owner,
                bounds=Rect(int(bounds.get("X", 0)), int(bounds.get("Y", 0)),
                            int(bounds.get("X", 0)) + width, int(bounds.get("Y", 0)) + height),
                focused=is_front))
        return found

    def focus_window(self, window_id: str) -> None:
        import AppKit

        pid = int(window_id.split(":")[0])
        app = AppKit.NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)
        if app is None or not app.activateWithOptions_(AppKit.NSApplicationActivateIgnoringOtherApps):
            raise DesktopError(FAILED, "macOS would not bring that application to the front.")

    # --- accessibility --------------------------------------------------------------------------
    @staticmethod
    def _attribute(element: Any, name: str) -> Any:
        import ApplicationServices as AS

        error, value = AS.AXUIElementCopyAttributeValue(element, name, None)
        return value if error == 0 else None

    def read_tree(self, window_id: str | None, max_nodes: int, deadline: float) -> TreeResult:
        import AppKit
        import ApplicationServices as AS

        if window_id:
            pid = int(window_id.split(":")[0])
        else:
            front = AppKit.NSWorkspace.sharedWorkspace().frontmostApplication()
            if front is None:
                raise DesktopError(FAILED, "There is no foreground application to read.")
            pid = front.processIdentifier()
        application = AS.AXUIElementCreateApplication(pid)
        count, truncated = [0], [False]

        def frame_of(element: Any) -> Rect | None:
            position, size = self._attribute(element, AS.kAXPositionAttribute), self._attribute(element, AS.kAXSizeAttribute)
            if position is None or size is None:
                return None
            ok_p, point = AS.AXValueGetValue(position, AS.kAXValueCGPointType, None)
            ok_s, extent = AS.AXValueGetValue(size, AS.kAXValueCGSizeType, None)
            if not (ok_p and ok_s) or extent.width <= 0 or extent.height <= 0:
                return None
            return Rect(int(point.x), int(point.y), int(point.x + extent.width), int(point.y + extent.height))

        def convert(element: Any, depth: int) -> UiNode | None:
            if count[0] >= max_nodes or time.monotonic() > deadline:
                truncated[0] = True
                return None
            role = str(self._attribute(element, AS.kAXRoleAttribute) or "")
            bounds = frame_of(element)
            if bounds is None and role != "AXApplication":
                return None
            subrole = str(self._attribute(element, AS.kAXSubroleAttribute) or "")
            flags: list[str] = []
            if role in _CLICKABLE_ROLES:
                flags.append("clickable")
            if role in ("AXTextField", "AXTextArea", "AXComboBox"):
                flags.append("editable")
            if subrole == "AXSecureTextField":
                flags.append("password")
            if self._attribute(element, AS.kAXFocusedAttribute):
                flags.append("focused")
            if self._attribute(element, AS.kAXEnabledAttribute) is False:
                flags.append("disabled")
            title = self._attribute(element, AS.kAXTitleAttribute) or self._attribute(element, AS.kAXValueAttribute)
            node = UiNode(
                role=role.removeprefix("AX").lower() or "element",
                text=str(title) if isinstance(title, str) else "",
                description=str(self._attribute(element, AS.kAXDescriptionAttribute) or ""),
                automation_id=str(self._attribute(element, "AXIdentifier") or ""),
                bounds=bounds, flags=tuple(flags), handle=element)
            count[0] += 1
            if depth < 25:
                for child in self._attribute(element, AS.kAXChildrenAttribute) or []:
                    converted = convert(child, depth + 1)
                    if converted is not None:
                        node.children.append(converted)
            return node

        root = convert(application, 0)
        return TreeResult([root] if root else [], count[0], truncated[0])

    def invoke(self, node: UiNode, action: str) -> bool:
        import ApplicationServices as AS

        try:
            if action == "focus":
                return AS.AXUIElementSetAttributeValue(node.handle, AS.kAXFocusedAttribute, True) == 0
            if action == "click":
                return AS.AXUIElementPerformAction(node.handle, AS.kAXPressAction) == 0
        except Exception:
            _LOG.debug("desktop.macos: native %s failed", action, exc_info=True)
        return False

    def set_text(self, node: UiNode, text: str) -> bool:
        import ApplicationServices as AS

        try:
            return AS.AXUIElementSetAttributeValue(node.handle, AS.kAXValueAttribute, text) == 0
        except Exception:
            _LOG.debug("desktop.macos: setting a value failed", exc_info=True)
            return False

    # --- OCR ---------------------------------------------------------------------------------------
    def ocr(self, image: Image.Image) -> list[OcrLine]:
        if not self._ocr_available:
            raise DesktopError(UNSUPPORTED, "OCR is not available on this computer.")
        import Quartz
        import Vision

        buffer = io.BytesIO()
        image.convert("RGB").save(buffer, "PNG")
        data = buffer.getvalue()
        source = Quartz.CGImageSourceCreateWithData(data, None)
        cg_image = Quartz.CGImageSourceCreateImageAtIndex(source, 0, None)
        request = Vision.VNRecognizeTextRequest.alloc().init()
        request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
        handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(cg_image, None)
        ok, error = handler.performRequests_error_([request], None)
        if not ok:
            raise DesktopError(FAILED, f"macOS text recognition failed: {error}")
        width, height = image.size
        lines: list[OcrLine] = []
        for observation in request.results() or []:
            candidates = observation.topCandidates_(1)
            if not candidates:
                continue
            box = observation.boundingBox()  # normalised, origin at the bottom left
            lines.append(OcrLine(str(candidates[0].string()), Rect(
                round(box.origin.x * width), round((1 - box.origin.y - box.size.height) * height),
                round((box.origin.x + box.size.width) * width), round((1 - box.origin.y) * height))))
        return lines

    # --- acting ------------------------------------------------------------------------------------
    @staticmethod
    def _post(event: Any) -> None:
        import Quartz

        Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)

    def cursor_position(self) -> tuple[int, int]:
        import Quartz

        location = Quartz.CGEventGetLocation(Quartz.CGEventCreate(None))
        return int(location.x), int(location.y)

    def move(self, x: int, y: int) -> None:
        import Quartz

        self._post(Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (x, y), Quartz.kCGMouseButtonLeft))

    def click(self, x: int, y: int, button: str, count: int) -> None:
        import Quartz

        kinds = {
            "left": (Quartz.kCGEventLeftMouseDown, Quartz.kCGEventLeftMouseUp, Quartz.kCGMouseButtonLeft),
            "right": (Quartz.kCGEventRightMouseDown, Quartz.kCGEventRightMouseUp, Quartz.kCGMouseButtonRight),
            "middle": (Quartz.kCGEventOtherMouseDown, Quartz.kCGEventOtherMouseUp, Quartz.kCGMouseButtonCenter),
        }
        down, up, which = kinds[button]
        self.move(x, y)
        time.sleep(0.03)
        for number in range(1, count + 1):
            for kind in (down, up):
                event = Quartz.CGEventCreateMouseEvent(None, kind, (x, y), which)
                Quartz.CGEventSetIntegerValueField(event, Quartz.kCGMouseEventClickState, number)
                self._post(event)
                time.sleep(0.02)

    def drag(self, x1: int, y1: int, x2: int, y2: int, duration: float) -> None:
        import Quartz

        self.move(x1, y1)
        self._post(Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseDown, (x1, y1), Quartz.kCGMouseButtonLeft))
        steps = 12
        for step in range(1, steps + 1):
            point = (round(x1 + (x2 - x1) * step / steps), round(y1 + (y2 - y1) * step / steps))
            self._post(Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseDragged, point, Quartz.kCGMouseButtonLeft))
            time.sleep(max(0.005, duration / steps))
        self._post(Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseUp, (x2, y2), Quartz.kCGMouseButtonLeft))

    def scroll(self, x: int, y: int, dx: int, dy: int) -> None:
        import Quartz

        self.move(x, y)
        # Positive wheel values scroll up/left, ours are down/right.
        self._post(Quartz.CGEventCreateScrollWheelEvent(None, Quartz.kCGScrollEventUnitLine, 2, -dy, -dx))

    def type_text(self, text: str) -> None:
        import Quartz

        for start in range(0, len(text), 16):
            chunk = text[start:start + 16]
            for is_down in (True, False):
                event = Quartz.CGEventCreateKeyboardEvent(None, 0, is_down)
                Quartz.CGEventKeyboardSetUnicodeString(event, len(chunk), chunk)
                self._post(event)
            time.sleep(0.01)

    def press(self, combo: KeyCombo) -> None:
        import Quartz

        code = _KEYCODES.get(combo.key)
        if code is None:
            raise DesktopError(UNSUPPORTED, f"The key '{combo.key}' is not supported on this keyboard layout.")
        masks = {"ctrl": Quartz.kCGEventFlagMaskControl, "alt": Quartz.kCGEventFlagMaskAlternate,
                 "shift": Quartz.kCGEventFlagMaskShift, "meta": Quartz.kCGEventFlagMaskCommand}
        flags = 0
        for name in combo.modifiers:
            flags |= masks[name]
        for is_down in (True, False):
            event = Quartz.CGEventCreateKeyboardEvent(None, code, is_down)
            Quartz.CGEventSetFlags(event, flags)
            self._post(event)
            time.sleep(0.01)
