import pytest

from subconscious_engine.desktop.keys import KeyCombo, parse_combo
from subconscious_engine.desktop.models import (
    BUDGET_EXHAUSTED, BUSY, INVALID, NO_SESSION, NOT_YOUR_SESSION, PAUSED, SESSION_EXPIRED, DesktopError,
)
from subconscious_engine.desktop.session import SessionManager


class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


def manager(**kwargs):
    clock = Clock()
    frames = []
    return SessionManager(clock=clock, on_change=frames.append, **kwargs), clock, frames


def code_of(call):
    with pytest.raises(DesktopError) as error:
        call()
    return error.value.code


def test_nothing_works_without_a_session():
    sessions, _, _ = manager()
    assert code_of(lambda: sessions.authorize("thread:a")) == NO_SESSION
    assert code_of(lambda: sessions.begin_action("thread:a", "Clicking")) == NO_SESSION


def test_a_session_belongs_to_one_caller():
    sessions, _, _ = manager()
    sessions.start("thread:a", "Assistant", "Fill the form")
    sessions.authorize("thread:a")
    assert code_of(lambda: sessions.authorize("thread:b")) == NOT_YOUR_SESSION
    assert code_of(lambda: sessions.start("thread:b", "Other", "Mine now")) == BUSY
    assert sessions.end_for("thread:b", "x") is False
    assert sessions.end_for("thread:a", "done") is True
    assert code_of(lambda: sessions.authorize("thread:a")) in (NO_SESSION, SESSION_EXPIRED)


def test_limits_are_clamped_and_validated():
    sessions, _, _ = manager()
    session = sessions.start("p", "A", "r", minutes=9999, max_actions=99999)
    assert session.max_actions == 1000 and session.expires - session.started == 60 * 60
    sessions.stop()
    assert code_of(lambda: sessions.start("p", "A", "r", minutes="soon")) == INVALID
    assert sessions.start("p", "A", "r", minutes=0).expires - 1000 == 60  # at least a minute


def test_the_action_budget_ends_the_session():
    sessions, _, _ = manager()
    sessions.start("p", "A", "r", max_actions=2)
    for _ in range(2):
        session = sessions.begin_action("p", "Clicking")
        sessions.end_action(session)
    assert code_of(lambda: sessions.begin_action("p", "Clicking")) == BUDGET_EXHAUSTED
    assert sessions.current is None


def test_time_limit_and_inactivity_end_the_session():
    sessions, clock, _ = manager(idle_seconds=120)
    sessions.start("p", "A", "r", minutes=10)
    clock.now += 130
    assert code_of(lambda: sessions.authorize("p")) == SESSION_EXPIRED
    sessions.start("p", "A", "r", minutes=10)
    for _ in range(4):
        clock.now += 100
        sessions.touch("p")  # activity keeps it alive
    clock.now += 600
    assert code_of(lambda: sessions.authorize("p")) == SESSION_EXPIRED


def test_pause_and_resume_by_the_user():
    sessions, _, frames = manager()
    started = sessions.start("p", "A", "r")
    assert sessions.pause("paused by the user", session_id="wrong") is False
    assert sessions.pause(session_id=started.id) is True
    assert code_of(lambda: sessions.begin_action("p", "Clicking")) == PAUSED
    assert sessions.resume(session_id=started.id) is True
    sessions.begin_action("p", "Clicking")
    assert [frame["state"] for frame in frames][:3] == ["active", "paused", "active"]


def test_every_change_is_published_for_the_island_and_never_includes_secrets():
    sessions, _, frames = manager()
    started = sessions.start("thread:a", "The assistant", "Tidy files", scope="all screens")
    session = sessions.begin_action("thread:a", "Clicking Save")
    assert frames[-1]["activity"] == "working" and frames[-1]["action"] == "Clicking Save"
    sessions.end_action(session)
    assert frames[-1]["activity"] == "thinking" and frames[-1]["actions_used"] == 1
    sessions.stop("stopped by the user", session_id=started.id)
    last = frames[-1]
    assert last["state"] == "ended" and last["end_reason"] == "stopped by the user"
    assert set(last) >= {"session_id", "state", "activity", "action", "scope", "principal", "reason",
                         "expires_at", "actions_used", "actions_max", "end_reason"}
    assert last["expires_at"].endswith("Z")
    assert "thread:a" not in str(last)  # the principal id is internal; only the label is shown


def test_a_failing_listener_never_breaks_a_session():
    def boom(frame):
        raise RuntimeError("listener")

    sessions = SessionManager(on_change=boom)
    sessions.start("p", "A", "r")
    sessions.authorize("p")


@pytest.mark.parametrize("text,expected", [
    ("enter", KeyCombo((), "enter")), ("Ctrl+S", KeyCombo(("ctrl",), "s")),
    ("shift+ctrl+alt+Delete", KeyCombo(("ctrl", "alt", "shift"), "delete")),
    ("cmd+q", KeyCombo(("meta",), "q")), ("F5", KeyCombo((), "f5")), ("ctrl++", KeyCombo(("ctrl",), "+")),
    ("Esc", KeyCombo((), "escape")), ("a", KeyCombo((), "a")), ("A", KeyCombo(("shift",), "a")),
])
def test_key_combinations_parse(text, expected):
    assert parse_combo(text) == expected


@pytest.mark.parametrize("text", ["", "ctrl+", "ctrl+shift", "banana", "ctrl+enter+x", "a+b", "x" * 3])
def test_bad_key_combinations_are_rejected(text):
    with pytest.raises(DesktopError):
        parse_combo(text)
