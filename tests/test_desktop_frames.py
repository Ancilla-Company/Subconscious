"""How the user is told about, and can interrupt, desktop control: notifications and Esc."""

from types import SimpleNamespace
from unittest.mock import Mock

from subconscious_engine.desktop.interrupt import EscapeWatcher
from subconscious_engine.desktop.notifier import TITLE, SessionNotifier
from subconscious_engine.desktop.platform.fake import FakeBackend
from subconscious_engine.desktop.service import Caller, DesktopService
from subconscious_engine.desktop.session import SessionManager
from subconscious_engine.media.tool_media import MediaPolicy

import asyncio


def run(coro):
    return asyncio.run(coro)


class FakeListener:
    def __init__(self, on_press):
        self.on_press, self.started, self.stopped = on_press, False, False

    def start(self):
        self.started = True

    def stop(self):
        self.stopped = True


class Clock:
    now = 100.0

    def __call__(self):
        return self.now


def make(**options):
    notifier = SessionNotifier()
    toasts = []
    app = SimpleNamespace(state=SimpleNamespace(
        notify_desktop=lambda message, title=None: toasts.append((title, message))))
    notifier.attach(app)
    listeners = []

    def factory(on_press):
        listeners.append(FakeListener(on_press))
        return listeners[-1]

    clock = Clock()
    watcher = EscapeWatcher(lambda: None, listener_factory=options.get("factory", factory), clock=clock)
    service = DesktopService(FakeBackend(), SessionManager(on_change=notifier), sleep=lambda _: None,
                             interrupt=watcher)
    app.state.desktop = service
    return service, toasts, listeners, watcher, clock, notifier


def caller():
    return Caller("thread:a", "The assistant", MediaPolicy(vision=True))


def test_the_user_is_told_with_a_notification_when_control_starts_pauses_and_ends():
    service, toasts, _, _, _, _ = make()
    run(service.request_control(caller(), "Fill in the form", None, None))
    session = service.sessions.current
    run(service.press_keys(caller(), "enter", observe="none"))  # activity inside a state is not announced
    service.sessions.pause(session_id=session.id)
    service.sessions.stop("finished by the assistant")
    messages = [message for _, message in toasts]
    assert len(messages) == 3 and all(title == TITLE for title, _ in toasts)
    assert "controlling this computer" in messages[0] and "Fill in the form" in messages[0]
    assert "Press Esc" in messages[0]
    assert "paused" in messages[1] and "no longer controlling" in messages[2]


def test_pressing_esc_ends_control_and_tells_the_model_not_to_ask_again():
    service, toasts, listeners, watcher, _, _ = make()
    run(service.request_control(caller(), "Tidy up", None, None))
    assert len(listeners) == 1 and listeners[0].started and watcher.running
    listeners[0].on_press("Key.esc")
    assert service.sessions.current is None
    assert "interrupted with the Esc key" in toasts[-1][1]
    result = run(service.press_keys(caller(), "enter"))
    assert result["error"] == "no_control_session" and "Do not ask for control again" in result["message"]
    assert not watcher.running and listeners[0].stopped  # nothing listens once control is over


def test_other_keys_and_the_agents_own_escape_do_not_interrupt():
    service, _, listeners, _, clock, _ = make()
    run(service.request_control(caller(), "Tidy up", None, None))
    listeners[0].on_press("a")
    assert service.sessions.current is not None
    run(service.press_keys(caller(), "escape", observe="none"))  # the agent pressing Esc itself
    listeners[0].on_press("Key.esc")
    assert service.sessions.current is not None
    clock.now += 5  # a moment later a real press counts
    listeners[0].on_press("Key.esc")
    assert service.sessions.current is None


def test_control_is_not_offered_when_the_esc_key_cannot_be_watched():
    def broken(on_press):
        raise OSError("no keyboard access")

    service, toasts, _, watcher, _, _ = make(factory=broken)
    result = run(service.request_control(caller(), "Tidy up", None, None))
    assert result["ok"] is False and result["error"] == "unsupported" and "Esc" in result["message"]
    assert service.sessions.current is None and not watcher.running


def test_the_tray_offers_stop_only_while_something_is_in_control():
    service, _, _, _, _, notifier = make()
    notifier.tray = Mock()
    run(service.request_control(caller(), "Tidy up", None, None))
    stop = notifier.tray.set_control_stop.call_args[0][0]
    assert callable(stop)
    stop()
    assert service.sessions.current is None
    assert notifier.tray.set_control_stop.call_args[0][0] is None
