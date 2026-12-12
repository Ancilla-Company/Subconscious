"""The ``desktop`` tool group: how the model drives this computer.

Workflow the descriptions teach the model: ask for control (the user approves), observe the
screen, act, read the observation each action returns, and stop when done.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any, Literal

from .service import Caller, DesktopService

SLUG = "desktop"
REQUEST_CONTROL = "desktop_request_control"
# The user's approval of ``desktop_request_control`` is the consent for everything below, so
# these tools do not ask again per call. They fail unless a session is active for the caller.
SESSION_GATED = frozenset({
    "desktop_observe", "desktop_list_windows", "desktop_focus_window", "desktop_click",
    "desktop_drag", "desktop_scroll", "desktop_type", "desktop_key", "desktop_wait",
})
# Approval can never be relaxed for these, whatever the user's settings say.
FORCED_APPROVAL = frozenset({REQUEST_CONTROL})
DESKTOP_TOOL_NAMES = frozenset({REQUEST_CONTROL, "desktop_end_control", "desktop_capabilities"}) | SESSION_GATED

Observe = Literal["auto", "tree", "screenshot", "both", "ocr", "none"]
Entry = tuple[str, str, str, Callable[[Any], Callable[..., Any]]]


def caller_of(context: Any) -> Caller:
    return Caller(getattr(context, "principal", "") or "", getattr(context, "principal_label", "") or "",
                  getattr(context, "media", None) or Caller("").media)


def desktop_tool_entries(service: DesktopService | None) -> list[Entry]:
    """Registry entries for the tools this machine can really support; none when unusable."""
    if service is None or not service.capabilities.usable:
        return []
    caps = service.capabilities
    entries: list[Entry] = []

    def add(name: str, description: str, factory: Callable[[Any], Callable[..., Any]]) -> None:
        entries.append((SLUG, name, description, factory))

    def request_control_factory(context: Any):
        async def desktop_request_control(reason: str, minutes: int = 15, max_actions: int = 200) -> dict[str, Any]:
            """Ask the user for permission to control this computer.

            Args:
                reason: One sentence the user will read: what you are about to do.
                minutes: How long you need (1 to 60).
                max_actions: The most clicks, key presses and similar actions you expect to need.
            """
            return await service.request_control(caller_of(context), reason, minutes, max_actions)
        return desktop_request_control

    add(REQUEST_CONTROL,
        "Ask the user to let you control this computer (screen, mouse and keyboard). The user is "
        "asked to approve; nothing else in this group works until they do. Say plainly in 'reason' "
        "what you will do. Control ends by itself after the time limit, the action budget, or "
        "inactivity, and the user can stop it at any moment.",
        request_control_factory)

    def end_control_factory(context: Any):
        async def desktop_end_control() -> dict[str, Any]:
            """Give control of the computer back to the user when you are finished."""
            return await service.end_control(caller_of(context))
        return desktop_end_control

    add("desktop_end_control", "Give control of the computer back to the user when you are finished.",
        end_control_factory)

    def capabilities_factory(context: Any):
        def desktop_capabilities() -> dict[str, Any]:
            """Report what this computer supports (accessibility tree, OCR, screenshots, input)."""
            return service.capabilities_result(caller_of(context))
        return desktop_capabilities

    add("desktop_capabilities",
        "Report what desktop control supports on this computer and whether a session is active.",
        capabilities_factory)

    def observe_factory(context: Any):
        async def desktop_observe(mode: Observe = "auto", window: str | None = None, screen: int | None = None,
                                  max_nodes: int | None = None, max_edge: int | None = None,
                                  marks: bool = False) -> dict[str, Any]:
            """Look at the screen.

            Args:
                mode: auto, tree (accessibility elements), screenshot, both, ocr (text found by
                    OCR) or none. Auto picks the best the selected model can use.
                window: A window id or part of its title to look at instead of the foreground window.
                screen: A screen number (see desktop_capabilities); defaults to the main one.
                max_nodes: Limit on elements returned in the tree.
                max_edge: Longest side of the screenshot in pixels (256 to 4096).
                marks: Draw each element's ref on the screenshot.
            """
            return await service.observe(caller_of(context), mode, window, screen, max_nodes, max_edge, marks)
        return desktop_observe

    add("desktop_observe",
        "See the screen: the foreground window's accessibility tree (elements with refs such as n12), "
        "a screenshot when the model can view images, or OCR text. Coordinates you use afterwards are "
        "pixels of the screenshot you were given. Refs are valid until the next observation.",
        observe_factory)

    if caps.windows:
        def list_windows_factory(context: Any):
            async def desktop_list_windows() -> dict[str, Any]:
                """List the open windows."""
                return await service.list_windows(caller_of(context))
            return desktop_list_windows

        add("desktop_list_windows", "List the open windows with their ids, titles and positions.",
            list_windows_factory)

        def focus_window_factory(context: Any):
            async def desktop_focus_window(window: str, observe: Observe = "auto") -> dict[str, Any]:
                """Bring a window to the front.

                Args:
                    window: A window id from desktop_list_windows, or part of its title.
                    observe: What to return after the action (see desktop_observe).
                """
                return await service.focus_window(caller_of(context), window, observe)
            return desktop_focus_window

        add("desktop_focus_window", "Bring a window to the front by id or part of its title.",
            focus_window_factory)

    if caps.input:
        def click_factory(context: Any):
            async def desktop_click(ref: str | None = None, x: int | None = None, y: int | None = None,
                                    button: Literal["left", "right", "middle"] = "left", clicks: int = 1,
                                    observe: Observe = "auto") -> dict[str, Any]:
                """Click an element or a point.

                Args:
                    ref: An element ref from the latest observation (preferred).
                    x: Horizontal pixel in the latest screenshot, when there is no ref.
                    y: Vertical pixel in the latest screenshot, when there is no ref.
                    button: left, right or middle.
                    clicks: 1, 2 (double) or 3 (triple).
                    observe: What to return after the action (see desktop_observe).
                """
                return await service.click(caller_of(context), ref, x, y, button, clicks, observe)
            return desktop_click

        add("desktop_click", "Click an element by ref (preferred) or a point of the latest screenshot.", click_factory)

        def drag_factory(context: Any):
            async def desktop_drag(x1: int, y1: int, x2: int, y2: int, observe: Observe = "auto") -> dict[str, Any]:
                """Press at the first point, drag to the second and release (screenshot pixels)."""
                return await service.drag(caller_of(context), x1, y1, x2, y2, observe)
            return desktop_drag

        add("desktop_drag", "Drag from one point of the latest screenshot to another.", drag_factory)

        def scroll_factory(context: Any):
            async def desktop_scroll(direction: Literal["up", "down", "left", "right"], amount: int = 5,
                                     ref: str | None = None, x: int | None = None, y: int | None = None,
                                     observe: Observe = "auto") -> dict[str, Any]:
                """Scroll with the mouse wheel.

                Args:
                    direction: up, down, left or right.
                    amount: Wheel notches (1 to 50).
                    ref: Scroll over this element, or
                    x: a screenshot pixel (with y). Without either, scrolls where the pointer is.
                    y: Vertical screenshot pixel.
                    observe: What to return after the action (see desktop_observe).
                """
                return await service.scroll(caller_of(context), direction, amount, ref, x, y, observe)
            return desktop_scroll

        add("desktop_scroll", "Scroll the wheel over an element, a point, or where the pointer is.", scroll_factory)

        def type_factory(context: Any):
            async def desktop_type(text: str, ref: str | None = None, replace: bool = False,
                                   submit: bool = False, observe: Observe = "auto") -> dict[str, Any]:
                """Type text.

                Args:
                    text: The text to type (up to 5000 characters).
                    ref: The field to type into; it is focused first. Without it, types where focus is.
                    replace: Replace the field's current content instead of adding to it.
                    submit: Press Enter afterwards.
                    observe: What to return after the action (see desktop_observe).
                """
                return await service.type_text(caller_of(context), text, ref, replace, submit, observe)
            return desktop_type

        add("desktop_type", "Type text into a field (by ref) or wherever the keyboard focus is.", type_factory)

        def key_factory(context: Any):
            async def desktop_key(keys: str, observe: Observe = "auto") -> dict[str, Any]:
                """Press keys.

                Args:
                    keys: One or more combinations separated by spaces, e.g. 'enter', 'ctrl+s',
                        'alt+tab', 'ctrl+a ctrl+c'. Modifiers: ctrl, alt, shift, meta (win/cmd).
                    observe: What to return after the action (see desktop_observe).
                """
                return await service.press_keys(caller_of(context), keys, observe)
            return desktop_key

        add("desktop_key", "Press a key or key combination such as 'enter' or 'ctrl+s'.", key_factory)

    def wait_factory(context: Any):
        async def desktop_wait(ms: int = 500, until_text: str | None = None, observe: Observe = "auto") -> dict[str, Any]:
            """Wait for the screen to change.

            Args:
                ms: Longest time to wait in milliseconds (up to 10000).
                until_text: Return as soon as this text is visible.
                observe: What to return afterwards (see desktop_observe).
            """
            return await service.wait(caller_of(context), ms, until_text, observe)
        return desktop_wait

    add("desktop_wait", "Wait a moment, or until some text appears on screen.", wait_factory)
    return entries
