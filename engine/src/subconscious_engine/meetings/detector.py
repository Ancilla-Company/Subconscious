"""Notices that a meeting is happening, the way Notion does: a meeting app is using the microphone.

``MeetingDetector`` holds the debounce rules and is pure. The probes read the operating system:

* Windows: the apps the microphone privacy store says are using the microphone right now,
  together with the open window titles to tell a web meeting from any other use of the
  microphone in a browser. Verified on Windows.
* macOS and Linux: written but not run. Linux asks PulseAudio which programs record audio;
  macOS can only recognise Zoom (its meeting helper process runs only during a meeting).
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
import logging
import os
import re
import subprocess
import sys
import time
from typing import Protocol

_LOG = logging.getLogger(__name__)


@dataclass(frozen=True, slots=True)
class MeetingSignal:
    app: str  # "Zoom", "Microsoft Teams", "Google Meet" ...


class MeetingProbe(Protocol):
    notes: tuple[str, ...]

    def active_meeting(self) -> MeetingSignal | None: ...


# Programs that are meeting apps by themselves: executable name (lower case) -> name shown.
MEETING_APPS = {
    "zoom.exe": "Zoom", "zoom.us": "Zoom", "zoom": "Zoom",
    "teams.exe": "Microsoft Teams", "ms-teams.exe": "Microsoft Teams", "msteams": "Microsoft Teams",
    "webexmta.exe": "Webex", "atmgr.exe": "Webex", "ciscocollabhost.exe": "Webex", "webex": "Webex",
    "slack.exe": "Slack", "slack": "Slack", "discord.exe": "Discord", "discord": "Discord",
    "skype.exe": "Skype", "goto.exe": "GoTo", "gotomeeting.exe": "GoTo",
    "voovmeetingapp.exe": "Tencent Meeting", "whatsapp.exe": "WhatsApp",
    "lark.exe": "Lark", "feishu.exe": "Lark", "dingtalk.exe": "DingTalk",
}
BROWSERS = ("chrome.exe", "msedge.exe", "firefox.exe", "opera.exe", "brave.exe", "vivaldi.exe",
            "google-chrome", "chromium", "firefox", "microsoft-edge", "brave", "opera")
# Web meetings are recognised by the title of a browser window.
WEB_MEETINGS = (
    (re.compile(r"\bmeet\b.*\b[a-z]{3}-[a-z]{4}-[a-z]{3}\b|^meet\s[-–]|google meet", re.I), "Google Meet"),
    (re.compile(r"zoom (meeting|webinar)", re.I), "Zoom"),
    (re.compile(r"microsoft teams|\| teams", re.I), "Microsoft Teams"),
    (re.compile(r"webex", re.I), "Webex"),
    (re.compile(r"\bwhereby\b|\bjitsi\b|gotomeeting", re.I), "Video call"),
)


def web_meeting(titles: list[str]) -> str | None:
    for title in titles:
        for pattern, name in WEB_MEETINGS:
            if pattern.search(title):
                return name
    return None


class MeetingDetector:
    """Turns raw probe results into ``detected`` and ``ended`` events.

    A meeting must be seen ``confirm`` polls in a row (a pop of the microphone is not a
    meeting) and must be gone for ``grace`` seconds before it has ended.
    """

    def __init__(self, *, confirm: int = 2, grace: float = 20.0,
                 clock: Callable[[], float] = time.monotonic) -> None:
        self.confirm, self.grace, self._clock = confirm, grace, clock
        self.current: MeetingSignal | None = None
        self._seen = 0
        self._last_seen = 0.0

    def update(self, signal: MeetingSignal | None) -> tuple[str, MeetingSignal] | None:
        now = self._clock()
        if signal is not None:
            self._last_seen = now
            if self.current is not None:
                return None
            self._seen += 1
            if self._seen >= self.confirm:
                self.current = signal
                return "detected", signal
            return None
        self._seen = 0
        if self.current is not None and now - self._last_seen >= self.grace:
            ended, self.current = self.current, None
            return "ended", ended
        return None


# --- Windows --------------------------------------------------------------------------------
class WindowsProbe:
    notes: tuple[str, ...] = ()
    _STORE = r"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone"

    def active_meeting(self) -> MeetingSignal | None:
        using = self._apps_using_the_microphone()
        for name in using:
            if name in MEETING_APPS:
                return MeetingSignal(MEETING_APPS[name])
        if any(name in BROWSERS for name in using):
            found = web_meeting(self._browser_titles())
            if found:
                return MeetingSignal(found)
        return None

    def _apps_using_the_microphone(self) -> set[str]:
        import winreg

        names: set[str] = set()

        def scan(path: str, packaged: bool) -> None:
            try:
                key = winreg.OpenKey(winreg.HKEY_CURRENT_USER, path)
            except OSError:
                return
            with key:
                index = 0
                while True:
                    try:
                        sub = winreg.EnumKey(key, index)
                    except OSError:
                        return
                    index += 1
                    if sub == "NonPackaged":
                        scan(path + "\\NonPackaged", False)
                        continue
                    try:
                        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path + "\\" + sub) as app:
                            start = winreg.QueryValueEx(app, "LastUsedTimeStart")[0]
                            stop = winreg.QueryValueEx(app, "LastUsedTimeStop")[0]
                    except OSError:
                        continue
                    if start and not stop:  # started and not yet stopped: in use right now
                        names.add(self._executable(sub, packaged))

        scan(self._STORE, True)
        names.discard(os.path.basename(sys.executable).lower())  # never this engine itself
        return names

    @staticmethod
    def _executable(entry: str, packaged: bool) -> str:
        if not packaged:  # a path with "\" written as "#"
            return entry.replace("#", "\\").rsplit("\\", 1)[-1].lower()
        family = entry.split("_")[0].lower()  # e.g. "91750d7e.slack"
        for needle, exe in (("slack", "slack.exe"), ("teams", "ms-teams.exe"), ("whatsapp", "whatsapp.exe"),
                            ("skype", "skype.exe"), ("zoom", "zoom.exe"), ("discord", "discord.exe")):
            if needle in family:
                return exe
        return family

    @staticmethod
    def _browser_titles() -> list[str]:
        import ctypes
        from ctypes import wintypes as wt

        user32 = ctypes.WinDLL("user32", use_last_error=True)
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        titles: list[str] = []
        callback = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)

        def visit(hwnd: int, _: int) -> bool:
            if not user32.IsWindowVisible(hwnd):
                return True
            length = user32.GetWindowTextLengthW(hwnd)
            if length <= 0:
                return True
            pid = wt.DWORD()
            user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
            handle = kernel32.OpenProcess(0x1000, False, pid.value)
            if not handle:
                return True
            try:
                size = wt.DWORD(1024)
                path = ctypes.create_unicode_buffer(1024)
                if not kernel32.QueryFullProcessImageNameW(handle, 0, path, ctypes.byref(size)):
                    return True
                if os.path.basename(path.value).lower() not in BROWSERS:
                    return True
            finally:
                kernel32.CloseHandle(handle)
            buffer = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, buffer, length + 1)
            titles.append(buffer.value)
            return True

        user32.EnumWindows(callback(visit), 0)
        return titles


# --- Linux and macOS (not run) -----------------------------------------------------------------
class LinuxProbe:
    notes = ("Detection asks PulseAudio which programs are recording audio.",)

    def active_meeting(self) -> MeetingSignal | None:
        try:
            output = subprocess.run(["pactl", "list", "source-outputs"], capture_output=True, text=True,
                                    timeout=4, check=False).stdout
        except (OSError, subprocess.SubprocessError):
            return None
        binaries = {match.lower() for match in re.findall(r'application\.process\.binary = "([^"]+)"', output)}
        for name in binaries:
            if name in MEETING_APPS:
                return MeetingSignal(MEETING_APPS[name])
        return None


class MacProbe:
    notes = ("Only Zoom is recognised on macOS: its meeting helper process runs only during a meeting.",)

    def active_meeting(self) -> MeetingSignal | None:
        try:
            output = subprocess.run(["ps", "-axo", "comm"], capture_output=True, text=True,
                                    timeout=4, check=False).stdout
        except (OSError, subprocess.SubprocessError):
            return None
        return MeetingSignal("Zoom") if "CptHost" in output else None


def default_probe(platform: str | None = None) -> MeetingProbe:
    platform = platform or sys.platform
    if platform == "win32":
        return WindowsProbe()
    return MacProbe() if platform == "darwin" else LinuxProbe()
