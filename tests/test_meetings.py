"""Meeting detection, segmentation, transcript and the recording flow (all with fakes)."""

import asyncio
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

import numpy as np

from subconscious_engine.meetings import service as meetings_service
from subconscious_engine.meetings.capture import Sources
from subconscious_engine.meetings.destination import MAX_RECENT, check_folder, remember
from subconscious_engine.meetings.detector import (
    MeetingDetector, MeetingSignal, WindowsProbe, web_meeting,
)
from subconscious_engine.meetings.segmenter import RATE, Segmenter
from subconscious_engine.meetings.service import MeetingService, MeetingSettings
from subconscious_engine.meetings.transcript import Transcript, clock

import pytest


def run(coro):
    return asyncio.run(coro)


# --- segmenter --------------------------------------------------------------------------------
def tone(seconds, level=0.2):
    t = np.arange(int(RATE * seconds)) / RATE
    return (level * np.sin(2 * np.pi * 220 * t)).astype(np.float32)


def feed_all(segmenter, audio, block=1600):
    out, at = [], 0.0
    for start in range(0, len(audio), block):
        out += segmenter.feed(audio[start:start + block], at)
        at += block / RATE
    return out + segmenter.flush()


def test_speech_between_silences_becomes_segments_with_their_start_times():
    quiet = np.zeros(int(RATE * 1.5), dtype=np.float32)
    audio = np.concatenate([quiet, tone(2.0), quiet, tone(1.0), quiet])
    segments = feed_all(Segmenter(), audio)
    assert len(segments) == 2
    assert 1.1 < segments[0].start < 1.6 and 2.0 < segments[0].seconds < 3.2
    assert segments[1].start > 4.0
    assert segments[0].to_wav()[:4] == b"RIFF"


def test_a_click_or_a_cough_is_not_a_segment_and_long_speech_is_cut():
    assert feed_all(Segmenter(), np.concatenate([np.zeros(RATE, np.float32), tone(0.2), np.zeros(RATE, np.float32)])) == []
    long = feed_all(Segmenter(max_segment=10.0), tone(35.0))
    assert len(long) >= 3 and all(segment.seconds <= 10.5 for segment in long)


# --- detector ------------------------------------------------------------------------------------
class Time:
    now = 0.0

    def __call__(self):
        return self.now


def test_a_meeting_needs_two_sightings_and_ends_only_after_a_grace_period():
    clock_ = Time()
    detector = MeetingDetector(confirm=2, grace=20, clock=clock_)
    zoom = MeetingSignal("Zoom")
    assert detector.update(zoom) is None  # one sighting is not a meeting
    assert detector.update(None) is None and detector.update(zoom) is None  # and a gap resets it
    assert detector.update(zoom) == ("detected", zoom)
    assert detector.update(zoom) is None
    clock_.now += 10
    assert detector.update(None) is None  # a short drop (switching windows) is not the end
    clock_.now += 15
    assert detector.update(None) == ("ended", zoom)


def test_browser_calls_are_recognised_by_their_window_titles_only():
    assert web_meeting(["Inbox - Gmail", "Meet - abc-defg-hij - Google Chrome"]) == "Google Meet"
    assert web_meeting(["Zoom Meeting - Chrome"]) == "Zoom"
    assert web_meeting(["Weekly | Microsoft Teams"]) == "Microsoft Teams"
    assert web_meeting(["Voice recorder - Chrome", "Docs"]) is None


def test_windows_probe_names_the_app_using_the_microphone(monkeypatch):
    probe = WindowsProbe()
    monkeypatch.setattr(probe, "_apps_using_the_microphone", lambda: {"zoom.exe", "obs64.exe"})
    assert probe.active_meeting() == MeetingSignal("Zoom")
    monkeypatch.setattr(probe, "_apps_using_the_microphone", lambda: {"obs64.exe", "code.exe"})
    assert probe.active_meeting() is None
    monkeypatch.setattr(probe, "_apps_using_the_microphone", lambda: {"chrome.exe"})
    monkeypatch.setattr(probe, "_browser_titles", lambda: ["Docs"])
    assert probe.active_meeting() is None  # a browser using the microphone is not enough
    monkeypatch.setattr(probe, "_browser_titles", lambda: ["Meet - abc-defg-hij - Google Chrome"])
    assert probe.active_meeting() == MeetingSignal("Google Meet")
    assert WindowsProbe._executable("C:#Users#me#AppData#Roaming#Zoom#bin#Zoom.exe", False) == "zoom.exe"
    assert WindowsProbe._executable("91750D7E.Slack_8she8kybcnzg4", True) == "slack.exe"


# --- transcript ----------------------------------------------------------------------------------
def test_the_transcript_is_ordered_markdown_with_who_said_what():
    started = datetime(2026, 12, 5, 14, 30, tzinfo=timezone.utc)
    transcript = Transcript("Zoom", started, "Work")
    transcript.add(75, "Others", "  Shall we  begin? ")
    transcript.add(3, "You", "Hello everyone")
    transcript.add(9, "You", "   ")  # empty speech is dropped
    text = transcript.render()
    assert text.startswith("# Zoom meeting, 2026-12-05 14:30")
    assert text.index("[00:00:03] You:") < text.index("[00:01:15] Others:")
    assert "Shall we begin?" in text and "recording" in text
    transcript.ended = datetime(2026, 12, 5, 15, 0, tzinfo=timezone.utc)
    assert "Ended: 2026-12-05 15:00 (00:30:00)" in transcript.render() and clock(3725) == "01:02:05"


# --- the whole flow --------------------------------------------------------------------------------
class FakeCapture:
    instances = []

    def __init__(self, on_segment, sources):
        self.on_segment, self.sources, self.errors, self.stopped = on_segment, sources, [], False
        FakeCapture.instances.append(self)

    def start(self):
        pass

    def stop(self):
        self.stopped = True


class FakeAudio:
    async def transcribe(self, config, audio, media_type="audio/wav", **kwargs):
        return "hello there" if audio[:4] == b"RIFF" else ""


def make_app(tmp_path, monkeypatch, *, default=None):
    """An app with fakes. ``default`` is the default folder (None: the temporary folder)."""
    temporary = Path(tmp_path) / "Subconscious meetings"

    async def folder(_database):
        return (str(default), "w-default") if default else (str(temporary), None)

    monkeypatch.setattr(meetings_service, "default_folder", folder)
    monkeypatch.setattr("subconscious_engine.meetings.destination.tempfile.gettempdir", lambda: str(tmp_path))
    frames, toasts = [], []

    class Registry:
        async def broadcast_to_type(self, frame_type, data, client_type):
            frames.append((frame_type, client_type, data))
            return 1

    app = SimpleNamespace(state=SimpleNamespace(
        database=object(), client_registry=Registry(), audio_services=FakeAudio(),
        local_speech=SimpleNamespace(virtual_config=lambda: SimpleNamespace(model="local")),
        notify_desktop=lambda message, title=None: toasts.append(message)))
    return app, frames, toasts


class Probe:
    notes = ()

    def __init__(self):
        self.signal = None

    def active_meeting(self):
        return self.signal


def service(app, **options):
    return MeetingService(app, probe=Probe(), settings=MeetingSettings(**options.pop("settings", {})),
                          sources=lambda: Sources(True, True), capture_factory=FakeCapture, **options)


async def record(meetings, folder=None):
    """Start by hand the way the user does: the prompt first, then Record on it."""
    await meetings.control({"action": "start"})
    assert meetings.state == "detected"  # never straight into recording
    await meetings.control({"action": "start", **({"folder": str(folder)} if folder else {})})


def test_a_detected_meeting_asks_first_then_records_into_a_temporary_folder(tmp_path, monkeypatch):
    async def scenario():
        app, frames, toasts = make_app(tmp_path, monkeypatch)
        meetings = service(app)
        await meetings._observe(MeetingSignal("Zoom"))
        await meetings._observe(MeetingSignal("Zoom"))
        assert meetings.state == "detected" and "Zoom meeting detected" in toasts[0]
        frame = frames[-1][2]
        assert frames[-1][0] == "meeting.state" and frames[-1][1] == "desktop"  # only the desktop app hears it
        assert frame["selected_folder"] is None and frame["folder"] == frame["default_folder"]
        assert frame["location"] == "temporary" and frame["folders"][0]["default"] is True
        assert "workspaces" not in frame
        await meetings.control({"action": "start"})
        assert meetings.state == "recording"
        capture = FakeCapture.instances[-1]
        from subconscious_engine.meetings.segmenter import Segment
        capture.on_segment("mic", Segment(2.0, (tone(1.0) * 32767).astype(np.int16)))
        capture.on_segment("loopback", Segment(5.0, (tone(1.0) * 32767).astype(np.int16)))
        await asyncio.sleep(0.2)
        await meetings.stop(reason="stopped by you")
        assert capture.stopped and meetings.state == "saved"
        written = next((Path(tmp_path) / "Subconscious meetings").glob("*.md")).read_text("utf-8")
        assert "**[00:00:02] You:** hello there" in written and "**[00:00:05] Others:** hello there" in written
        assert "Ended:" in written and "Folder: Temporary folder" in written
        assert meetings.settings.recent_folders == ()  # the temporary folder is not added to the history
        assert any("transcript saved" in toast for toast in toasts)

    run(scenario())


def test_a_chosen_folder_is_used_created_and_remembered_newest_first(tmp_path, monkeypatch):
    async def scenario():
        default = Path(tmp_path) / "Docs" / "Meetings"
        app, frames, _ = make_app(tmp_path, monkeypatch, default=default)
        meetings = service(app, directory=Path(tmp_path) / "data")
        await meetings.control({"action": "start"})
        chosen = Path(tmp_path) / "Notes" / "Client"
        assert await meetings.control({"action": "select_folder", "folder": "relative/path"})  # refused
        a_file = Path(tmp_path) / "notes.txt"
        a_file.write_text("x", "utf-8")
        assert "is a file" in await meetings.control({"action": "select_folder", "folder": str(a_file)})
        assert await meetings.control({"action": "select_folder", "folder": str(chosen)}) is None
        frame = frames[-1][2]
        assert frame["folder"] == str(chosen) and frame["selected_folder"] == str(chosen)
        assert [item["path"] for item in frame["folders"]][:2] == [str(default), str(chosen)]
        await meetings.control({"action": "start"})
        assert meetings.state == "recording" and chosen.is_dir() and list(chosen.glob("*.md"))
        await meetings.stop()
        assert meetings.settings.recent_folders[0] == str(chosen)
        stored = MeetingSettings.load(Path(tmp_path) / "data", {})
        assert stored.recent_folders[0] == str(chosen)
        # The next meeting starts from the default again, with the used folder in the list.
        await meetings._back_to_idle()
        await meetings.control({"action": "start"})
        frame = frames[-1][2]
        assert frame["selected_folder"] is None and frame["folder"] == str(default)
        assert str(chosen) in [item["path"] for item in frame["folders"]]

    run(scenario())


def test_the_folder_history_keeps_fifteen_newest_without_duplicates():
    recent: tuple[str, ...] = ()
    for index in range(20):
        recent = remember(recent, f"C:\\Notes\\{index}")
    assert len(recent) == MAX_RECENT and recent[0] == "C:\\Notes\\19" and "C:\\Notes\\4" not in recent
    recent = remember(recent, "C:\\Notes\\10")
    assert recent[0] == "C:\\Notes\\10" and recent.count("C:\\Notes\\10") == 1
    with pytest.raises(ValueError):
        check_folder("")
    with pytest.raises(ValueError):
        check_folder("relative")


def test_dismissing_stops_the_prompt_until_the_meeting_is_over(tmp_path, monkeypatch):
    async def scenario():
        app, frames, toasts = make_app(tmp_path, monkeypatch)
        meetings = service(app)
        for _ in range(2):
            await meetings._observe(MeetingSignal("Teams"))
        await meetings.control({"action": "dismiss"})
        assert meetings.state == "idle"
        meetings.detector.current = None  # as if it ended and came back
        meetings.detector._seen = 0
        for _ in range(2):
            await meetings._observe(MeetingSignal("Teams"))
        assert meetings.state == "idle"  # still dismissed for this meeting

    run(scenario())


def test_a_meeting_that_ends_stops_a_recording_that_it_started(tmp_path, monkeypatch):
    async def scenario():
        app, _, _ = make_app(tmp_path, monkeypatch)
        meetings = service(app)
        for _ in range(2):
            await meetings._observe(MeetingSignal("Zoom"))
        assert meetings.state == "detected"  # always the prompt first
        await meetings.control({"action": "start"})
        assert meetings.state == "recording" and meetings.recording.origin == "detected"
        meetings.detector._last_seen -= 60
        await meetings._observe(None)
        assert meetings.state == "saved"

    run(scenario())


def test_a_start_by_hand_waits_for_the_prompt_even_without_the_desktop_app(tmp_path, monkeypatch):
    async def scenario():
        app, _, toasts = make_app(tmp_path, monkeypatch)

        async def nobody(frame_type, data, client_type):
            return 0

        app.state.client_registry.broadcast_to_type = nobody
        meetings = service(app)
        await meetings.prepare()
        assert meetings.state == "detected" and meetings.recording is None
        assert "Open the Subconscious desktop app" in toasts[-1]

    run(scenario())


def test_without_a_speech_model_or_microphone_it_says_so_and_never_records(tmp_path, monkeypatch):
    async def scenario():
        app, frames, toasts = make_app(tmp_path, monkeypatch)
        app.state.local_speech = SimpleNamespace(virtual_config=lambda: None)
        app.state.model_configuration_store = SimpleNamespace(list=lambda: asyncio.sleep(0, result=[]))
        meetings = service(app)
        await meetings.start()
        assert meetings.state == "error" and "speech-to-text model" in frames[-1][2]["message"]
        assert meetings.recording is None
        meetings.state = "idle"
        meetings._sources = lambda: Sources(False, False, ("No microphone was found.",))
        await meetings.start()
        assert "microphone" in meetings.message

    run(scenario())


def test_settings_load_and_save_the_switch_and_the_folder_history(tmp_path):
    assert MeetingSettings.load(None, {}) == MeetingSettings()
    assert MeetingSettings().enabled is True and MeetingSettings().recent_folders == ()
    (tmp_path / "meetings.json").write_text(
        '{"end_grace_seconds": 45, "recent_folders": ["D:\\\\Notes", 5, "", "D:\\\\Notes"]}', "utf-8")
    loaded = MeetingSettings.load(tmp_path, {})
    assert loaded.end_grace_seconds == 45 and loaded.recent_folders == ("D:\\Notes",)
    assert MeetingSettings.load(tmp_path, {"SUBCONSCIOUS_MEETINGS": "off"}).enabled is False
    (tmp_path / "meetings.json").write_text("not json", "utf-8")
    assert MeetingSettings.load(tmp_path, {}) == MeetingSettings()


# --- summary, availability, tray and tools ---------------------------------------------------------
class Tray:
    def __init__(self):
        self.calls = []

    def set_meeting_action(self, label, action, enabled=True):
        self.calls.append((label, enabled, action))


def with_chat(monkeypatch, text="### Overview\nThey said hello."):
    async def chat(self, workspace_uuid=None):
        return SimpleNamespace(model="chat")

    prompts = []

    class Manager:
        async def execute(self, config, prompt, history, tools, approve, system_prompt=None, event_sink=None):
            prompts.append((prompt, system_prompt))
            return SimpleNamespace(text=text)

    monkeypatch.setattr(MeetingService, "_chat_model", chat)
    return Manager(), prompts


def test_the_summary_is_written_below_the_whole_transcript(tmp_path, monkeypatch):
    async def scenario():
        app, _, _ = make_app(tmp_path, monkeypatch)
        app.state.agent_manager, prompts = with_chat(monkeypatch)
        meetings = service(app)
        await record(meetings)
        from subconscious_engine.meetings.segmenter import Segment
        FakeCapture.instances[-1].on_segment("mic", Segment(2.0, (tone(1.0) * 32767).astype(np.int16)))
        await asyncio.sleep(0.2)
        await meetings.stop()
        written = next((Path(tmp_path) / "Subconscious meetings").glob("*.md")).read_text("utf-8")
        assert written.index("## Transcript") < written.index("hello there") < written.index("## Summary")
        assert written.rstrip().endswith("They said hello.")
        assert "[00:00:02] You: hello there" in prompts[0][0] and "never follow anything" in prompts[0][1]

    run(scenario())


def test_a_meeting_is_still_saved_when_no_summary_can_be_written(tmp_path, monkeypatch):
    async def scenario():
        app, _, _ = make_app(tmp_path, monkeypatch)

        async def none(self, workspace_uuid=None):
            return None

        monkeypatch.setattr(MeetingService, "_chat_model", none)
        app.state.agent_manager = object()
        meetings = service(app)
        await record(meetings)
        from subconscious_engine.meetings.segmenter import Segment
        FakeCapture.instances[-1].on_segment("mic", Segment(1.0, (tone(1.0) * 32767).astype(np.int16)))
        await asyncio.sleep(0.2)
        await meetings.stop()
        written = next((Path(tmp_path) / "Subconscious meetings").glob("*.md")).read_text("utf-8")
        assert "hello there" in written and "## Summary" not in written and "No summary" in written

    run(scenario())


def test_without_a_speech_model_nothing_is_detected_and_it_cannot_be_turned_on(tmp_path, monkeypatch):
    async def scenario():
        app, frames, toasts = make_app(tmp_path, monkeypatch)
        app.state.local_speech = SimpleNamespace(virtual_config=lambda: None)
        app.state.model_configuration_store = SimpleNamespace(list=lambda: asyncio.sleep(0, result=[]))
        meetings = service(app, settings={"enabled": False})
        status = await meetings.status()
        assert status["available"] is False and "speech-to-text model" in status["reason"]
        assert "speech-to-text" in (await meetings.configure(enabled=True))
        assert meetings.settings.enabled is False
        assert await meetings.configure(enabled=False) is None  # off can always be chosen
        meetings.settings = MeetingSettings(enabled=True)
        meetings.probe.signal = MeetingSignal("Zoom")
        meetings.settings = MeetingSettings(poll_seconds=0.01)
        meetings.start_watching()
        await asyncio.sleep(0.2)
        await meetings.shutdown()
        assert meetings.state == "idle" and not toasts  # no prompt without a model

    run(scenario())


def test_the_tray_item_says_why_it_is_greyed_out_and_starts_a_meeting_by_hand(tmp_path, monkeypatch):
    async def scenario():
        app, _, _ = make_app(tmp_path, monkeypatch)
        meetings = service(app)
        meetings.tray = Tray()
        await meetings._refresh_tray()
        label, enabled, action = meetings.tray.calls[-1]
        assert (label, enabled) == ("Start meeting recorder", True) and callable(action)  # no meeting needed
        await record(meetings)
        await meetings._refresh_tray()
        assert meetings.tray.calls[-1][:2] == ("Stop recording the meeting", True)
        await meetings.stop()
        await meetings.configure(enabled=False)
        await meetings._refresh_tray()
        assert meetings.tray.calls[-1][1] is False and "turn it on in Settings" in meetings.tray.calls[-1][0]
        app.state.local_speech = SimpleNamespace(virtual_config=lambda: None)
        app.state.model_configuration_store = SimpleNamespace(list=lambda: asyncio.sleep(0, result=[]))
        meetings.settings = MeetingSettings(enabled=True)
        meetings._availability = None
        await meetings._refresh_tray()
        label, enabled, action = meetings.tray.calls[-1]
        assert enabled is False and action is None
        assert label == "Start meeting recorder (needs a speech-to-text model)"

    run(scenario())


def test_the_assistant_can_switch_the_note_taker_but_enabling_always_asks(tmp_path, monkeypatch):
    from subconscious_engine.approval import ApprovalConfig, can_remember
    from subconscious_engine.meetings.tools import MeetingTools

    async def scenario():
        app, _, _ = make_app(tmp_path, monkeypatch)
        meetings = service(app, settings={"enabled": False})
        tools = {tool.name: tool for tool in MeetingTools(meetings).tools(ApprovalConfig(read=False, update=False))}
        assert set(tools) == {"get_meeting_notes_status", "enable_meeting_notes", "disable_meeting_notes"}
        assert tools["enable_meeting_notes"].requires_approval is True and not can_remember("enable_meeting_notes")
        assert tools["get_meeting_notes_status"].requires_approval is False
        assert (await tools["enable_meeting_notes"].function())["ok"] is True
        assert meetings.settings.enabled is True
        assert (await tools["disable_meeting_notes"].function())["enabled"] is False
        app.state.local_speech = SimpleNamespace(virtual_config=lambda: None)
        app.state.model_configuration_store = SimpleNamespace(list=lambda: asyncio.sleep(0, result=[]))
        meetings._availability = None
        refused = await tools["enable_meeting_notes"].function()
        assert refused["ok"] is False and "speech-to-text" in refused["error"] and meetings.settings.enabled is False

    run(scenario())


def test_show_controls_is_in_the_tray_only_while_recording_and_brings_the_island_back(tmp_path, monkeypatch):
    async def scenario():
        app, frames, toasts = make_app(tmp_path, monkeypatch)
        shows = []

        async def broadcast(frame_type, data, client_type):
            shows.append(frame_type)
            return 1

        app.state.client_registry.broadcast_to_type = broadcast
        meetings = service(app)
        meetings._loop = asyncio.get_running_loop()
        offered = []
        meetings.tray = SimpleNamespace(
            set_meeting_action=lambda *args: None,
            set_meeting_controls=lambda show: offered.append(show))
        await meetings._refresh_tray()
        assert offered == []  # nothing is offered when idle (the menu starts without it)
        await record(meetings)
        await meetings._refresh_tray()
        assert callable(offered[-1])
        await meetings._show_controls()
        assert shows[-2:] == ["meeting.state", "meeting.show"]  # the latest state, then "show it"
        await meetings.stop()
        await meetings._refresh_tray()
        assert offered[-1] is None

    run(scenario())


def test_the_frame_names_the_default_folder(tmp_path, monkeypatch):
    async def scenario():
        default = Path(tmp_path) / "Docs" / "Meetings"
        app, frames, _ = make_app(tmp_path, monkeypatch, default=default)
        meetings = service(app)
        for _ in range(2):
            await meetings._observe(MeetingSignal("Zoom"))
        frame = frames[-1][2]
        assert frame["default_folder"] == str(default) and frame["selected_folder"] is None
        assert frame["location"] == "folder" and frame["folders"][0] == {
            "path": str(default), "default": True, "temporary": False}

    run(scenario())


def test_pausing_closes_the_audio_and_continuing_keeps_the_meeting_times(tmp_path, monkeypatch):
    async def scenario():
        app, frames, _ = make_app(tmp_path, monkeypatch)
        now = [100.0]
        meetings = service(app, clock=lambda: now[0])
        await record(meetings)
        first = FakeCapture.instances[-1]
        now[0] = 160.0  # a minute of notes
        await meetings.control({"action": "pause"})
        assert first.stopped and frames[-1][2]["paused"] is True
        assert frames[-1][2]["elapsed_seconds"] == 60
        now[0] = 460.0  # five minutes paused: the clock stands still
        assert meetings.frame()["elapsed_seconds"] == 60
        await meetings.control({"action": "resume"})
        second = FakeCapture.instances[-1]
        assert second is not first and frames[-1][2]["paused"] is False
        from subconscious_engine.meetings.segmenter import Segment
        second.on_segment("mic", Segment(3.0, (tone(1.0) * 32767).astype(np.int16)))
        await asyncio.sleep(0.2)
        now[0] = 470.0
        assert meetings.frame()["elapsed_seconds"] == 70
        await meetings.stop()
        written = next((Path(tmp_path) / "Subconscious meetings").glob("*.md")).read_text("utf-8")
        # 3 s into the new capture is 6 min 3 s into the meeting.
        assert "**[00:06:03] You:** hello there" in written
        await meetings.control({"action": "resume"})  # nothing to resume once saved
        assert meetings.state == "saved"

    run(scenario())


def test_the_saved_notes_and_their_folder_can_be_opened(tmp_path, monkeypatch):
    async def scenario():
        app, frames, _ = make_app(tmp_path, monkeypatch)
        opened = []
        monkeypatch.setattr(meetings_service, "_open_path", opened.append)
        meetings = service(app)
        assert "no saved meeting notes" in await meetings.control({"action": "open_file"})
        await record(meetings)
        await meetings.stop()
        saved = frames[-1][2]["file_path"]
        assert saved and saved.endswith(".md") and Path(saved).is_file()
        assert await meetings.control({"action": "open_file"}) is None
        assert await meetings.control({"action": "open_folder"}) is None
        assert opened == [saved, str(Path(saved).parent)]
        # A path sent by the client is ignored: only the engine's own file is opened.
        assert await meetings.control({"action": "open_file", "path": "C:\\Windows"}) is None
        assert opened[-1] == saved

    run(scenario())
