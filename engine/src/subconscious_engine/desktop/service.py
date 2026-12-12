"""Desktop automation: the behaviour behind the ``desktop_*`` tools.

The service turns a platform backend plus the control session into a handful of operations.
Every operation returns a JSON-shaped dict. Failures are results (``ok: False`` with a stable
code), never exceptions, so the model can read them and carry on.

Coordinates the model sends are in the pixel space of the *last screenshot it was given*; the
service maps them back to real screen coordinates. Element references (``n12``) are valid only
until the next observation.
"""

from __future__ import annotations

import asyncio
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
import logging
import math
import time
from typing import Any, Callable

from PIL import Image

from subconscious_engine.media.tool_media import IMAGE, MEDIA_KEY, MediaPart, MediaPolicy

from . import imaging
from .backend import DesktopBackend
from .interrupt import EscapeWatcher
from .keys import parse_combo
from .models import (
    FAILED, INVALID, NO_PERCEPTION, NOT_FOUND, NOT_OBSERVED, STALE_REF, UNSUPPORTED, USER_INPUT,
    Capabilities, DesktopError, OcrLine, Rect, ScreenInfo, UiNode, WindowInfo,
)
from .session import ControlSession, SessionManager

_LOG = logging.getLogger(__name__)

MAX_TEXT = 5_000
MAX_NODES = 600
DEFAULT_NODES = 250
TREE_SECONDS = 3.0
CURSOR_TOLERANCE = 8
OBSERVE_MODES = ("auto", "tree", "screenshot", "both", "ocr", "none")


@dataclass(slots=True)
class Caller:
    """Who is asking: the identity a control session is bound to, and what the model can see."""

    principal: str
    label: str = ""
    media: MediaPolicy = field(default_factory=MediaPolicy)


@dataclass(slots=True)
class Observation:
    id: str
    region: Rect | None
    scale: float
    image_size: tuple[int, int] | None
    refs: dict[str, UiNode]


class DesktopService:
    def __init__(
        self, backend: DesktopBackend, sessions: SessionManager, *,
        sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.monotonic,
        interrupt: EscapeWatcher | None = None,
    ) -> None:
        self.backend = backend
        self.sessions = sessions
        # Esc ends the session. The watcher only runs while a session is live.
        self.interrupt = interrupt
        if interrupt is not None:
            interrupt._on_escape = lambda: sessions.stop("interrupted with the Esc key")
            sessions.add_listener(self._session_changed)
        self._sleep = sleep
        self._clock = clock
        self._executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="desktop-backend")
        self._lock = asyncio.Lock()
        self._observations: dict[str, Observation] = {}
        self._counter = 0
        self._cursor: tuple[int, int] | None = None
        self._cursor_session: str | None = None
        self._capabilities = backend.capabilities()

    @property
    def capabilities(self) -> Capabilities:
        return self._capabilities

    def close(self) -> None:
        if self.interrupt is not None:
            self.interrupt.stop()
        self._executor.shutdown(wait=False, cancel_futures=True)

    def _session_changed(self, frame: dict[str, Any]) -> None:
        if self.interrupt is None:
            return
        if frame.get("state") == "ended":
            self.interrupt.stop()
        else:
            self.interrupt.start()

    async def _run(self, function: Callable[..., Any], *args: Any) -> Any:
        return await asyncio.get_running_loop().run_in_executor(self._executor, function, *args)

    # ------------------------------------------------------------------------------------
    # control session
    # ------------------------------------------------------------------------------------
    async def request_control(self, caller: Caller, reason: str, minutes: Any, max_actions: Any) -> dict[str, Any]:
        """Open the session. The user's approval happens before this runs (a forced approval)."""
        try:
            if not caller.principal:
                raise DesktopError(UNSUPPORTED, "Desktop control is not available in this context.")
            caps = self._capabilities
            if not caps.usable:
                raise DesktopError(UNSUPPORTED, "This computer cannot be controlled: " + "; ".join(caps.notes))
            sees = caps.accessibility or caps.ocr or (caps.screenshot and caller.media.vision)
            if not sees:
                raise DesktopError(
                    NO_PERCEPTION,
                    "The selected model cannot view images and this computer offers no accessibility "
                    "tree or OCR, so the screen cannot be read. Choose a model that can see images.")
            session = self.sessions.start(caller.principal, caller.label, reason,
                                          minutes=minutes, max_actions=max_actions)
            if self.interrupt is not None and not self.interrupt.running:
                # The user's way to stop the agent is Esc; without it there is no control.
                self.sessions.stop("the Esc key cannot be watched on this system")
                raise DesktopError(
                    UNSUPPORTED, "Control is not offered because this system does not let the engine "
                                 "listen for the Esc key, which is how you interrupt the agent.")
            self._cursor = None
        except DesktopError as error:
            return error.to_result()
        return {"ok": True, "session_id": session.id, "expires_in_minutes": round((session.expires - session.started) / 60),
                "max_actions": session.max_actions,
                "next": "Call desktop_observe to see the screen, then act. The user can pause or stop at any time."}

    async def end_control(self, caller: Caller) -> dict[str, Any]:
        return {"ok": self.sessions.end_for(caller.principal, "finished by the assistant")}

    def capabilities_result(self, caller: Caller) -> dict[str, Any]:
        result = {"ok": True, **self._capabilities.to_json(), "vision": caller.media.vision}
        session = self.sessions.snapshot()
        result["control_session"] = session["state"] if session and session["state"] != "ended" else None
        try:
            result["screens"] = [
                {"index": screen.index, "primary": screen.primary, "size": [screen.bounds.width, screen.bounds.height]}
                for screen in self.backend.screens()]
        except Exception:
            _LOG.warning("desktop: could not list screens", exc_info=True)
        return result

    # ------------------------------------------------------------------------------------
    # observing
    # ------------------------------------------------------------------------------------
    async def observe(
        self, caller: Caller, mode: str = "auto", window: str | None = None, screen: int | None = None,
        max_nodes: int | None = None, max_edge: int | None = None, marks: bool = False,
    ) -> dict[str, Any]:
        try:
            self.sessions.touch(caller.principal)
            if mode not in OBSERVE_MODES:
                raise DesktopError(INVALID, f"mode must be one of {', '.join(OBSERVE_MODES)}.")
            async with self._lock:
                return await self._observe(caller, mode, window, screen, max_nodes, max_edge, marks)
        except DesktopError as error:
            return error.to_result()
        except Exception as error:
            _LOG.warning("desktop: observe failed", exc_info=True)
            return DesktopError(FAILED, f"Could not read the screen: {error}").to_result()

    async def list_windows(self, caller: Caller) -> dict[str, Any]:
        try:
            self.sessions.touch(caller.principal)
            if not self._capabilities.windows:
                raise DesktopError(UNSUPPORTED, "This platform cannot list windows.")
            windows = await self._run(self.backend.list_windows)
            return {"ok": True, "windows": [_window_json(item) for item in windows[:40]]}
        except DesktopError as error:
            return error.to_result()

    async def _observe(
        self, caller: Caller, mode: str, window: str | None, screen: int | None,
        max_nodes: int | None, max_edge: int | None, marks: bool,
    ) -> dict[str, Any]:
        caps = self._capabilities
        if mode == "auto":
            if caps.screenshot and caller.media.vision:
                mode = "both" if caps.accessibility else "screenshot"
            elif caps.accessibility:
                mode = "tree"
            elif caps.ocr:
                mode = "ocr"
            else:
                raise DesktopError(NO_PERCEPTION, "Nothing on this computer can be read by the selected model.")
        want_tree = mode in ("tree", "both") and caps.accessibility
        want_image = mode in ("screenshot", "both") and caps.screenshot and caller.media.vision
        want_ocr = mode == "ocr" or (mode == "both" and not caps.accessibility and caps.ocr)
        if mode in ("screenshot",) and not want_image:
            note = ("the selected model cannot view images" if not caller.media.vision
                    else "screenshots are not available on this computer")
            raise DesktopError(UNSUPPORTED, f"A screenshot was requested but {note}. Use mode 'tree' or 'ocr'.")
        if mode == "ocr" and not caps.ocr:
            raise DesktopError(UNSUPPORTED, "OCR is not available on this computer.")
        result: dict[str, Any] = {"ok": True}
        windows: list[WindowInfo] = []
        if caps.windows:
            windows = await self._run(self.backend.list_windows)
            result["windows"] = [_window_json(item) for item in windows[:12]]
        target = self._pick_window(windows, window)
        region: Rect | None = None
        scale, image_size, image = 1.0, None, None
        edge = imaging.clamp_edge(max_edge)
        try:
            region = await self._pick_region(screen, target)
        except DesktopError:
            if want_image or want_ocr:
                raise
        if region is not None:
            image_size = (region.width, region.height)
        if region is not None and (want_image or want_ocr):
            image = await self._run(self.backend.capture, region)
            shrunk, scale = imaging.downscale(image, edge)
            image_size = shrunk.size
        refs: dict[str, UiNode] = {}
        if want_tree:
            tree = await self._run(
                self.backend.read_tree, target.id if target else None,
                max(10, min(MAX_NODES, max_nodes or DEFAULT_NODES)), self._clock() + TREE_SECONDS)
            counter = [0]
            rendered = [item for root in tree.roots if (item := _render(root, region, scale, refs, counter))]
            result["tree"] = rendered
            if tree.truncated:
                result["tree_truncated"] = True
        if want_ocr and image is not None:
            lines = await self._run(self.backend.ocr, image)
            result["text"] = [{"text": line.text, "box": _box(line.bounds, region, scale, relative=False)}
                              for line in lines[:300]]
        self._counter += 1
        observation = Observation(f"o{self._counter}", region, scale, image_size, refs)
        self._observations[caller.principal] = observation
        result["observation_id"] = observation.id
        if region is not None and image_size is not None:
            result["screen"] = {"image_size": list(image_size), "scale": round(scale, 4),
                                "coordinates": "pixels of the attached screenshot"
                                if want_image else "pixels of the screen at this scale"}
        if want_image and image is not None:
            shown = image
            if marks and refs:
                scaled_image, _ = imaging.downscale(image, edge)
                shown = imaging.draw_marks(scaled_image, [
                    (ref, _scaled(node.bounds, region, scale)) for ref, node in refs.items() if node.bounds])
            encoded = imaging.encode(shown, edge)
            result[MEDIA_KEY] = [MediaPart(IMAGE, encoded.mime, encoded.data, encoded.width,
                                           encoded.height, "screenshot").to_json()]
        elif mode in ("screenshot", "both") and not caller.media.vision:
            result["note"] = "No screenshot: the selected model cannot view images. The text fields describe the screen."
        return result

    @staticmethod
    def _pick_window(windows: list[WindowInfo], wanted: str | None) -> WindowInfo | None:
        if wanted:
            matches = [item for item in windows if item.id == wanted] or [
                item for item in windows if wanted.casefold() in item.title.casefold()]
            if not matches:
                raise DesktopError(NOT_FOUND, f"No window matches '{wanted}'. Call desktop_list_windows.")
            if len(matches) > 1:
                names = "; ".join(f"{item.id}: {item.title[:40]}" for item in matches[:5])
                raise DesktopError(INVALID, f"'{wanted}' matches several windows ({names}). Use an id.")
            return matches[0]
        return next((item for item in windows if item.focused and not item.minimized), None)

    async def _pick_region(self, screen: int | None, window: WindowInfo | None) -> Rect:
        screens: list[ScreenInfo] = await self._run(self.backend.screens)
        if not screens:
            raise DesktopError(UNSUPPORTED, "No screen was found.")
        if screen is not None:
            found = next((item for item in screens if item.index == screen), None)
            if found is None:
                raise DesktopError(INVALID, f"There is no screen {screen}.")
            return found.bounds
        if window is not None:
            x, y = window.bounds.center
            found = next((item for item in screens if item.bounds.contains(x, y)), None)
            if found is not None:
                return found.bounds
        return next((item for item in screens if item.primary), screens[0]).bounds

    # ------------------------------------------------------------------------------------
    # acting
    # ------------------------------------------------------------------------------------
    async def click(self, caller: Caller, ref: str | None, x: int | None, y: int | None,
                    button: str = "left", clicks: int = 1, observe: str = "auto") -> dict[str, Any]:
        if button not in ("left", "right", "middle"):
            return DesktopError(INVALID, "button must be left, right or middle.").to_result()
        if clicks not in (1, 2, 3):
            return DesktopError(INVALID, "clicks must be 1, 2 or 3.").to_result()
        label = f"{'Double-clicking' if clicks == 2 else 'Clicking'}" + (f" {ref}" if ref else "")

        def work(session: ControlSession) -> None:
            node = self._node(caller, ref) if ref else None
            if node is not None and button == "left" and clicks == 1 and self.backend.invoke(node, "click"):
                return
            px, py = self._target(caller, node, x, y)
            self.backend.click(px, py, button, clicks)
        return await self._act(caller, label, work, observe)

    async def drag(self, caller: Caller, x1: int, y1: int, x2: int, y2: int,
                   observe: str = "auto") -> dict[str, Any]:
        def work(session: ControlSession) -> None:
            ax, ay = self._target(caller, None, x1, y1)
            bx, by = self._target(caller, None, x2, y2)
            self.backend.drag(ax, ay, bx, by, 0.4)
        return await self._act(caller, "Dragging", work, observe)

    async def scroll(self, caller: Caller, direction: str, amount: int = 5, ref: str | None = None,
                     x: int | None = None, y: int | None = None, observe: str = "auto") -> dict[str, Any]:
        if direction not in ("up", "down", "left", "right"):
            return DesktopError(INVALID, "direction must be up, down, left or right.").to_result()
        amount = max(1, min(50, amount if isinstance(amount, int) and not isinstance(amount, bool) else 5))

        def work(session: ControlSession) -> None:
            node = self._node(caller, ref) if ref else None
            if node is None and x is None and y is None:
                px, py = self.backend.cursor_position()
            else:
                px, py = self._target(caller, node, x, y)
            dx = {"left": -amount, "right": amount}.get(direction, 0)
            dy = {"up": -amount, "down": amount}.get(direction, 0)
            self.backend.scroll(px, py, dx, dy)
        return await self._act(caller, f"Scrolling {direction}", work, observe)

    async def type_text(self, caller: Caller, text: str, ref: str | None = None, replace: bool = False,
                        submit: bool = False, observe: str = "auto") -> dict[str, Any]:
        if not isinstance(text, str) or len(text) > MAX_TEXT:
            return DesktopError(INVALID, f"text must be a string of at most {MAX_TEXT} characters.").to_result()

        def work(session: ControlSession) -> None:
            node = self._node(caller, ref) if ref else None
            done = False
            if node is not None:
                if replace and self.backend.set_text(node, text):
                    done = True
                elif not self.backend.invoke(node, "focus"):
                    px, py = self._target(caller, node, None, None)
                    self.backend.click(px, py, "left", 1)
            if not done:
                if replace:
                    self.backend.press(parse_combo("meta+a" if self._is_mac() else "ctrl+a"))
                self.backend.type_text(text)
            if submit:
                self.backend.press(parse_combo("enter"))
        return await self._act(caller, "Typing", work, observe)

    async def press_keys(self, caller: Caller, keys: str, observe: str = "auto") -> dict[str, Any]:
        try:
            combos = [parse_combo(piece) for piece in str(keys).split()]
            if not combos or len(combos) > 10:
                raise DesktopError(INVALID, "Give between 1 and 10 key combinations separated by spaces.")
        except DesktopError as error:
            return error.to_result()

        def work(session: ControlSession) -> None:
            for combo in combos:
                if combo.key == "escape" and self.interrupt is not None:
                    self.interrupt.suppress()  # the agent's own Esc is not the user interrupting
                self.backend.press(combo)
                self._sleep(0.05)
        return await self._act(caller, f"Pressing {keys[:40]}", work, observe)

    async def focus_window(self, caller: Caller, window: str, observe: str = "auto") -> dict[str, Any]:
        if not self._capabilities.windows:
            return DesktopError(UNSUPPORTED, "This platform cannot focus windows.").to_result()

        def work(session: ControlSession) -> None:
            target = self._pick_window(self.backend.list_windows(), window)
            if target is None:
                raise DesktopError(NOT_FOUND, "No such window.")
            self.backend.focus_window(target.id)
        return await self._act(caller, "Switching window", work, observe)

    async def wait(self, caller: Caller, ms: int = 500, until_text: str | None = None,
                   observe: str = "auto") -> dict[str, Any]:
        """Wait for the screen to change; optionally until some text is visible."""
        try:
            self.sessions.touch(caller.principal)
            limit = max(0, min(10_000, ms if isinstance(ms, int) and not isinstance(ms, bool) else 500)) / 1000
            deadline = self._clock() + limit
            found: bool | None = None
            if until_text:
                needle = until_text.casefold()
                found = False
                while self._clock() < deadline and not found:
                    found = needle in (await self._visible_text(caller)).casefold()
                    if not found:
                        await asyncio.sleep(0.4)
            else:
                await asyncio.sleep(limit)
            result: dict[str, Any] = {"ok": True}
            if found is not None:
                result["found"] = found
            result.update(await self._after(caller, observe))
            return result
        except DesktopError as error:
            return error.to_result()

    # ------------------------------------------------------------------------------------
    # internals
    # ------------------------------------------------------------------------------------
    async def _act(self, caller: Caller, label: str, work: Callable[[ControlSession], None],
                   observe: str) -> dict[str, Any]:
        try:
            session = self.sessions.begin_action(caller.principal, label)
        except DesktopError as error:
            return error.to_result()
        try:
            async with self._lock:
                self._check_user_took_over(session)
                await self._run(work, session)
                self._remember_cursor(session)
                await self._settle()
            result: dict[str, Any] = {"ok": True, "did": label}
            result.update(await self._after(caller, observe))
            return result
        except DesktopError as error:
            return error.to_result()
        except Exception as error:
            _LOG.warning("desktop: action %r failed", label, exc_info=True)
            return DesktopError(FAILED, f"{label} failed: {error}").to_result()
        finally:
            self.sessions.end_action(session)

    async def _after(self, caller: Caller, observe: str) -> dict[str, Any]:
        if observe == "none":
            return {}
        observed = await self.observe(caller, observe if observe in OBSERVE_MODES else "auto")
        if observed.get("ok") is False:
            return {"observation_error": observed.get("message")}
        media = observed.pop(MEDIA_KEY, None)
        observed.pop("ok", None)
        result: dict[str, Any] = {"observation": observed}
        if media:
            result[MEDIA_KEY] = media
        return result

    async def _visible_text(self, caller: Caller) -> str:
        observed = await self.observe(caller, "tree" if self._capabilities.accessibility else "ocr")
        pieces: list[str] = []

        def collect(nodes: list[dict[str, Any]]) -> None:
            for node in nodes:
                pieces.extend(str(node.get(key, "")) for key in ("text", "description"))
                collect(node.get("children", []))
        collect(observed.get("tree", []))
        pieces.extend(item["text"] for item in observed.get("text", []))
        return "\n".join(pieces)

    async def _settle(self) -> None:
        if not self._capabilities.screenshot:
            await asyncio.sleep(0.3)
            return
        try:
            screens = await self._run(self.backend.screens)
            region = next((item for item in screens if item.primary), screens[0]).bounds
            await self._run(
                lambda: imaging.wait_until_settled(lambda: self.backend.capture(region),
                                                   sleep=self._sleep, clock=self._clock))
        except Exception:
            _LOG.warning("desktop: could not wait for the screen to settle", exc_info=True)
            await asyncio.sleep(0.3)

    def _node(self, caller: Caller, ref: str | None) -> UiNode:
        observation = self._observations.get(caller.principal)
        if observation is None:
            raise DesktopError(NOT_OBSERVED, "Call desktop_observe first; element refs come from it.")
        node = observation.refs.get(str(ref))
        if node is None:
            raise DesktopError(STALE_REF, f"'{ref}' is not in the latest observation. Observe again.")
        return node

    def _target(self, caller: Caller, node: UiNode | None, x: int | None, y: int | None) -> tuple[int, int]:
        """Screen coordinates for an element or for a point in the last screenshot."""
        if node is not None:
            if node.bounds is None or node.bounds.width <= 0:
                raise DesktopError(INVALID, "That element has no position; use coordinates.")
            return node.bounds.center
        if x is None or y is None:
            raise DesktopError(INVALID, "Give a ref or both x and y.")
        if any(isinstance(value, bool) or not isinstance(value, (int, float)) for value in (x, y)):
            raise DesktopError(INVALID, "x and y must be numbers.")
        observation = self._observations.get(caller.principal)
        if observation is None or observation.region is None or observation.image_size is None:
            raise DesktopError(NOT_OBSERVED, "Call desktop_observe with a screenshot before using coordinates.")
        width, height = observation.image_size
        if not (0 <= x < width and 0 <= y < height):
            raise DesktopError(INVALID, f"({x}, {y}) is outside the {width}x{height} screenshot.")
        return (observation.region.left + round(x * observation.scale),
                observation.region.top + round(y * observation.scale))

    def _check_user_took_over(self, session: ControlSession) -> None:
        if not self._capabilities.physical_input_detection:
            return
        if self._cursor_session != session.id:
            self._cursor, self._cursor_session = None, session.id
        if self._cursor is None:
            return
        x, y = self.backend.cursor_position()
        if math.hypot(x - self._cursor[0], y - self._cursor[1]) > CURSOR_TOLERANCE:
            self._cursor = None
            self.sessions.pause("the mouse was moved by the user", session_id=session.id)
            raise DesktopError(USER_INPUT, "The user moved the mouse, so control is paused. Stop acting and "
                                           "wait for the user to resume.")

    def _remember_cursor(self, session: ControlSession) -> None:
        if self._capabilities.physical_input_detection:
            self._cursor, self._cursor_session = self.backend.cursor_position(), session.id

    def _is_mac(self) -> bool:
        return self._capabilities.platform == "macos"


# ----------------------------------------------------------------------------------------
# rendering the accessibility tree for the model
# ----------------------------------------------------------------------------------------
def _window_json(window: WindowInfo) -> dict[str, Any]:
    value: dict[str, Any] = {"id": window.id, "title": window.title[:120], "app": window.process,
                             "box": window.bounds.as_list()}
    if window.focused:
        value["focused"] = True
    if window.minimized:
        value["minimized"] = True
    return value


def _scaled(bounds: Rect | None, region: Rect | None, scale: float) -> tuple[int, int, int, int]:
    if bounds is None:
        return 0, 0, 0, 0
    left, top = (region.left, region.top) if region is not None else (0, 0)
    ratio = scale if scale > 0 else 1.0
    return (round((bounds.left - left) / ratio), round((bounds.top - top) / ratio),
            round((bounds.right - left) / ratio), round((bounds.bottom - top) / ratio))


def _box(bounds: Rect, region: Rect | None, scale: float, relative: bool = True) -> list[int]:
    if not relative:  # OCR boxes are already relative to the captured image at full resolution
        ratio = scale if scale > 0 else 1.0
        return [round(bounds.left / ratio), round(bounds.top / ratio),
                round(bounds.right / ratio), round(bounds.bottom / ratio)]
    return list(_scaled(bounds, region, scale))


def _render(node: UiNode, region: Rect | None, scale: float, refs: dict[str, UiNode],
            counter: list[int]) -> dict[str, Any] | None:
    """A compact JSON view of a node. Pure structure is folded away; secrets are never included."""
    if region is not None and node.bounds is not None and node.bounds.width > 0 \
            and not node.bounds.intersects(region):
        return None
    children = [item for child in node.children
                if (item := _render(child, region, scale, refs, counter))]
    secret = "password" in node.flags or "sensitive" in node.flags
    text = "" if secret else node.text.strip()[:200]
    description = "" if secret else node.description.strip()[:200]
    meaningful = bool(text or description or node.automation_id or
                      {"clickable", "editable", "scrollable", "checkable", "focused"} & set(node.flags))
    if not meaningful:
        if not children:
            return None
        if len(children) == 1:
            return children[0]
        return {"role": node.role, "children": children}
    counter[0] += 1
    ref = f"n{counter[0]}"
    refs[ref] = node
    value: dict[str, Any] = {"ref": ref, "role": node.role}
    if text:
        value["text"] = text
    if description and description != text:
        value["description"] = description
    if node.automation_id:
        value["id"] = node.automation_id[:80]
    if node.bounds is not None:
        value["box"] = list(_scaled(node.bounds, region, scale))
    if node.flags:
        value["flags"] = list(node.flags)
    if secret:
        value["hidden"] = "content withheld"
    if children:
        value["children"] = children
    return value
