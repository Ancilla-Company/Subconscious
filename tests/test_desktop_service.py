import asyncio

import pytest

from subconscious_engine.desktop.models import Rect
from subconscious_engine.desktop.platform.fake import FakeBackend
from subconscious_engine.desktop.service import Caller, DesktopService
from subconscious_engine.desktop.session import SessionManager
from subconscious_engine.media.tool_media import MediaPolicy, shape_tool_result

SEEING = MediaPolicy(vision=True)


def run(coro):
    return asyncio.run(coro)


def make(**backend_options):
    backend = FakeBackend(**backend_options)
    frames = []
    service = DesktopService(backend, SessionManager(on_change=frames.append), sleep=lambda _: None)
    return service, backend, frames


def caller(media=SEEING, principal="thread:a"):
    return Caller(principal, "The assistant", media)


async def started(service, who=None, **kwargs):
    who = who or caller()
    result = await service.request_control(who, "Fill in the form", kwargs.get("minutes"), kwargs.get("max_actions"))
    assert result["ok"] is True, result
    return who


def test_no_tool_works_before_the_user_has_approved_a_session():
    service, backend, _ = make()
    for call in (service.observe(caller(), "tree"), service.click(caller(), "n1", None, None),
                 service.type_text(caller(), "x"), service.press_keys(caller(), "enter")):
        result = run(call)
        assert result["ok"] is False and result["error"] == "no_control_session"
    assert not [item for item in backend.calls if item[0] in ("click", "type", "press")]


def test_a_blind_model_on_a_machine_without_accessibility_or_ocr_cannot_start():
    service, _, _ = make(accessibility=False, ocr=False)
    result = run(service.request_control(caller(MediaPolicy()), "Do things", None, None))
    assert result["ok"] is False and result["error"] == "no_perception"
    ok = run(service.request_control(caller(SEEING), "Do things", None, None))
    assert ok["ok"] is True  # the same machine is fine for a model that can see


def test_auto_observe_gives_a_vision_model_the_tree_and_a_screenshot():
    service, _, _ = make()
    who = run(started(service))
    result = run(service.observe(who))
    assert result["ok"] and result["media"][0]["mime"] in ("image/png", "image/jpeg")
    assert result["screen"]["image_size"][0] <= 1568
    refs = _flatten(result["tree"])
    save = next(node for node in refs if node.get("text") == "Save")
    assert save["role"] == "button" and "clickable" in save["flags"]
    shaped = shape_tool_result(result, SEEING)
    assert shaped.content[1].media_type == result["media"][0]["mime"]


def test_a_model_that_cannot_see_gets_the_tree_and_no_pixels():
    service, _, _ = make()
    who = run(started(service, caller(MediaPolicy())))
    result = run(service.observe(who))
    assert result["ok"] and "media" not in result and result["tree"]
    explicit = run(service.observe(who, "screenshot"))
    assert explicit["ok"] is False and explicit["error"] == "unsupported"


def test_without_accessibility_a_blind_model_reads_the_screen_with_ocr():
    service, _, _ = make(accessibility=False)
    who = run(started(service, caller(MediaPolicy())))
    result = run(service.observe(who))
    assert "tree" not in result and {item["text"] for item in result["text"]} == {"Save", "Welcome"}


def test_passwords_are_never_sent_to_the_model():
    service, _, _ = make()
    who = run(started(service))
    text = str(run(service.observe(who)))
    assert "hunter2" not in text
    assert "content withheld" in text


def test_clicking_by_ref_uses_the_native_action_and_falls_back_to_the_mouse():
    service, backend, _ = make()
    who = run(started(service))
    tree = run(service.observe(who))["tree"]
    ref = next(node for node in _flatten(tree) if node.get("text") == "Save")["ref"]
    assert run(service.click(who, ref, None, None, observe="none"))["ok"] is True
    assert ("invoke", "save", "click") in backend.calls and not [c for c in backend.calls if c[0] == "click"]
    backend.native_click = False
    assert run(service.click(who, ref, None, None, observe="none"))["ok"] is True
    assert ("click", 140, 115, "left", 1) in backend.calls  # the centre of the element


def test_refs_expire_and_must_come_from_an_observation():
    service, _, _ = make()
    who = run(started(service))
    assert run(service.click(who, "n1", None, None))["error"] == "observe_first"
    run(service.observe(who))
    assert run(service.click(who, "n99", None, None))["error"] == "stale_ref"


def test_coordinates_are_in_screenshot_pixels_and_mapped_to_the_screen():
    service, backend, _ = make()
    backend.screen_size = (3136, 1764)  # twice the 1568 px limit: every screenshot pixel is 2 real ones
    who = run(started(service))
    shot = run(service.observe(who, "screenshot"))
    assert shot["screen"]["image_size"] == [1568, 882] and shot["screen"]["scale"] == 2.0
    run(service.click(who, None, 100, 50, observe="none"))
    assert ("click", 200, 100, "left", 1) in backend.calls
    outside = run(service.click(who, None, 5000, 5, observe="none"))
    assert outside["error"] == "invalid_argument"
    assert run(service.click(who, None, 5, None, observe="none"))["error"] == "invalid_argument"


def test_typing_replace_uses_the_native_value_and_falls_back_to_select_all():
    service, backend, _ = make()
    who = run(started(service))
    tree = run(service.observe(who))["tree"]
    field = next(node for node in _flatten(tree) if node.get("description") == "Name")["ref"]
    assert run(service.type_text(who, "Ada", field, replace=True, observe="none"))["ok"]
    assert ("set_text", "name", "Ada") in backend.calls and not backend.typed
    result = run(service.type_text(who, "x" * 6000, observe="none"))
    assert result["error"] == "invalid_argument"
    run(service.type_text(who, "hello", submit=True, observe="none"))
    assert backend.typed == ["hello"] and ("press", "enter") in backend.calls


def test_keys_scroll_and_drag_reach_the_backend():
    service, backend, _ = make()
    who = run(started(service))
    run(service.observe(who))
    assert run(service.press_keys(who, "ctrl+s enter", observe="none"))["ok"]
    assert ("press", "ctrl+s") in backend.calls and ("press", "enter") in backend.calls
    assert run(service.press_keys(who, "banana", observe="none"))["error"] == "invalid_argument"
    run(service.scroll(who, "down", 3, x=10, y=10, observe="none"))
    # the fake screen is 1920 wide, shown to the model at 1568: every shown pixel is 1.2245 real ones
    assert ("scroll", 12, 12, 0, 3) in backend.calls
    assert run(service.scroll(who, "sideways", 3))["error"] == "invalid_argument"
    run(service.drag(who, 10, 10, 50, 60, observe="none"))
    assert ("drag", 12, 12, 61, 73) in backend.calls


def test_an_action_returns_what_the_screen_looks_like_afterwards():
    service, _, _ = make()
    who = run(started(service))
    run(service.observe(who))
    result = run(service.press_keys(who, "enter"))
    assert result["ok"] and result["did"].startswith("Pressing") and result["observation"]["tree"]
    assert result["media"]  # a vision model gets the new screenshot with the action result


def test_the_user_moving_the_mouse_pauses_control():
    service, backend, frames = make()
    who = run(started(service))
    run(service.observe(who))
    run(service.press_keys(who, "enter", observe="none"))
    backend.cursor = (backend.cursor[0] + 300, backend.cursor[1])  # a person grabbed the mouse
    result = run(service.press_keys(who, "enter", observe="none"))
    assert result["error"] == "user_took_over"
    assert frames[-1]["state"] == "paused" and "mouse" in frames[-1]["pause_reason"]
    assert run(service.press_keys(who, "enter", observe="none"))["error"] == "paused"
    service.sessions.resume()
    assert run(service.press_keys(who, "enter", observe="none"))["ok"] is True


def test_stop_ends_everything_and_the_island_sees_it():
    service, _, frames = make()
    who = run(started(service))
    service.sessions.stop("stopped by the user")
    assert run(service.press_keys(who, "enter"))["error"] in ("no_control_session", "session_expired")
    assert frames[-1]["state"] == "ended" and frames[-1]["end_reason"] == "stopped by the user"


def test_another_conversation_cannot_use_a_session_it_did_not_start():
    service, _, _ = make()
    run(started(service))
    intruder = caller(principal="thread:b")
    assert run(service.observe(intruder))["error"] == "session_owned_by_another_caller"
    assert run(service.request_control(intruder, "Take over", None, None))["error"] == "session_in_use"


def test_windows_can_be_listed_and_focused_by_title():
    service, backend, _ = make()
    who = run(started(service))
    assert [w["id"] for w in run(service.list_windows(who))["windows"]] == ["w1", "w2"]
    assert run(service.focus_window(who, "brow", observe="none"))["ok"]
    assert ("focus_window", "w2") in backend.calls
    assert run(service.focus_window(who, "nothing like this", observe="none"))["error"] == "not_found"


def test_wait_can_look_for_text():
    service, _, _ = make()
    who = run(started(service))
    found = run(service.wait(who, 800, "save", observe="none"))
    assert found["ok"] and found["found"] is True
    missing = run(service.wait(who, 100, "never shown", observe="none"))
    assert missing["found"] is False


def test_capabilities_are_reported_honestly():
    service, _, _ = make(ocr=False, windows=False)
    report = service.capabilities_result(caller())
    assert report["ocr"] is False and report["window_management"] is False and report["vision"] is True
    assert run(service.list_windows(run(started(service))))["error"] == "unsupported"


def _flatten(nodes):
    for node in nodes:
        yield node
        yield from _flatten(node.get("children", []))
