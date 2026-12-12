"""The system-wide dictation shortcut: the key logic, the setting and the frames (all with fakes)."""

import asyncio
from types import SimpleNamespace

from subconscious_engine.desktop.dictation_shortcut import DictationShortcut, ShortcutWatcher


class Key:
    """Stands in for pynput's keys: what matters is their text."""

    def __init__(self, name, char=None):
        self.name, self.char = name, char

    def __str__(self):
        return self.name


CTRL, SHIFT, ALT, CMD, SPACE, A = (Key("Key.ctrl_l"), Key("Key.shift"), Key("Key.alt_l"), Key("Key.cmd"),
                                   Key("Key.space"), Key("'a'", "a"))


def watcher(platform="win32"):
    events = []
    return ShortcutWatcher(events.append, platform=platform), events


def test_ctrl_shift_space_goes_down_once_and_up_when_space_is_released():
    keys, events = watcher()
    for key in (CTRL, SHIFT, SPACE, SPACE, SPACE):  # Space repeats while held
        keys.pressed(key)
    assert events == ["down"]
    keys.released(CTRL)  # letting go of a modifier first does not end it
    assert events == ["down"]
    keys.released(SPACE)
    assert events == ["down", "up"]


def test_other_combinations_are_ignored_and_nothing_is_kept():
    keys, events = watcher()
    keys.pressed(SPACE)
    keys.released(SPACE)
    for key in (CTRL, SPACE):
        keys.pressed(key)
    keys.released(SPACE)
    for key in (SHIFT, ALT, SPACE):  # Ctrl+Shift+Alt+Space is not the shortcut
        keys.pressed(key)
    keys.pressed(A)
    assert events == []
    assert not hasattr(keys, "typed")


def test_macos_uses_cmd():
    keys, events = watcher("darwin")
    for key in (CTRL, SHIFT, SPACE):
        keys.pressed(key)
    assert events == []
    keys.released(SPACE)
    keys.pressed(CMD)
    keys.pressed(SPACE)
    assert events == ["down"]


class Listener:
    instances = []

    def __init__(self, on_press, on_release):
        self.on_press, self.on_release, self.running = on_press, on_release, False
        Listener.instances.append(self)

    def start(self):
        self.running = True

    def stop(self):
        self.running = False


def make(tmp_path, ok=True):
    frames = []

    class Registry:
        async def broadcast_to_type(self, frame_type, data, client_type):
            frames.append((frame_type, client_type, data))
            return 1

    app = SimpleNamespace(state=SimpleNamespace(client_registry=Registry()))
    shortcut = DictationShortcut(app, tmp_path, listener_factory=Listener,
                                 check=lambda: (ok, "" if ok else "Wayland does not allow it."))
    return shortcut, frames


def test_it_is_off_until_turned_on_and_the_choice_is_remembered(tmp_path):
    async def scenario():
        shortcut, frames = make(tmp_path)
        shortcut.start()
        assert not shortcut.enabled and shortcut.status()["active"] is False and not Listener.instances
        assert await shortcut.configure(True) is None
        assert shortcut.status()["active"] is True and Listener.instances[-1].running
        assert frames[-1] == ("dictation.shortcut", "desktop", {"action": "state", "enabled": True})
        listener = Listener.instances[-1]
        listener.on_press(CTRL)
        listener.on_press(SHIFT)
        listener.on_press(SPACE)
        listener.on_release(SPACE)
        await asyncio.sleep(0.05)
        assert [f[2] for f in frames[-2:]] == [{"action": "down"}, {"action": "up"}]
        again, _ = make(tmp_path)  # a restarted engine reads the choice back
        assert again.enabled is True
        assert await shortcut.configure(False) is None
        assert not listener.running and frames[-1][2] == {"action": "state", "enabled": False}

    asyncio.run(scenario())


def test_it_cannot_be_turned_on_where_the_keyboard_cannot_be_watched(tmp_path):
    async def scenario():
        shortcut, _ = make(tmp_path, ok=False)
        assert "Wayland" in await shortcut.configure(True)
        assert shortcut.enabled is False
        status = shortcut.status()
        assert status["available"] is False and "Wayland" in status["reason"]

    asyncio.run(scenario())
