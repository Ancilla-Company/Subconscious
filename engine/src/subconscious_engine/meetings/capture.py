"""Records the microphone and what the computer is playing, one stream each.

Two sources give a free "who is speaking": the microphone is you, the audio the computer plays
is everyone else. Windows and Linux can capture both; macOS can only capture the microphone
(there is no loopback without a virtual audio driver), and reports that rather than hiding it.
The audio is cut into spoken segments as it arrives; nothing is kept but those segments.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
import logging
import sys
import threading
import time

import numpy as np

from .segmenter import RATE, Segment, Segmenter

_LOG = logging.getLogger(__name__)

BLOCK = 1600  # 0.1 s


@dataclass(frozen=True, slots=True)
class Sources:
    microphone: bool
    loopback: bool
    notes: tuple[str, ...] = ()

    @property
    def usable(self) -> bool:
        return self.microphone or self.loopback


def available_sources(platform: str | None = None) -> Sources:
    """What this computer can record. Imports the audio library only to ask."""
    platform = platform or sys.platform
    try:
        import soundcard
    except Exception as error:
        _LOG.info("meetings: the audio library is not available", exc_info=True)
        return Sources(False, False, (f"Install the 'meetings' extra to capture audio ({error}).",))
    notes: list[str] = []
    try:
        microphone = soundcard.default_microphone() is not None
    except Exception:
        _LOG.info("meetings: no microphone", exc_info=True)
        microphone = False
    if not microphone:
        notes.append("No microphone was found.")
    loopback = platform in ("win32", "linux")
    if loopback:
        try:
            loopback = soundcard.default_speaker() is not None
        except Exception:
            _LOG.info("meetings: no speaker to record from", exc_info=True)
            loopback = False
    if not loopback:
        notes.append("Only your microphone is transcribed: this system cannot capture what the computer plays.")
    return Sources(microphone, loopback, tuple(notes))


class AudioCapture:
    """Reads the sources on worker threads and reports each spoken segment."""

    def __init__(self, on_segment: Callable[[str, Segment], None], sources: Sources) -> None:
        self._on_segment = on_segment
        self._sources = sources
        self._stop = threading.Event()
        self._threads: list[threading.Thread] = []
        self._started = 0.0
        self.errors: list[str] = []

    def start(self) -> None:
        self._started = time.monotonic()
        self._stop.clear()
        wanted = [("mic", self._sources.microphone), ("loopback", self._sources.loopback)]
        for name, enabled in wanted:
            if not enabled:
                continue
            thread = threading.Thread(target=self._run, args=(name,), name=f"meeting-{name}", daemon=True)
            thread.start()
            self._threads.append(thread)

    def stop(self) -> None:
        self._stop.set()
        for thread in self._threads:
            thread.join(timeout=3)
        self._threads = []

    def _run(self, name: str) -> None:
        import soundcard

        segmenter = Segmenter()
        try:
            if name == "mic":
                device = soundcard.default_microphone()
            else:
                device = soundcard.get_microphone(id=str(soundcard.default_speaker().name), include_loopback=True)
            with device.recorder(samplerate=RATE, channels=1, blocksize=BLOCK) as recorder:
                while not self._stop.is_set():
                    block = recorder.record(numframes=BLOCK)
                    at = time.monotonic() - self._started
                    for segment in segmenter.feed(np.asarray(block).reshape(-1), at - BLOCK / RATE):
                        self._on_segment(name, segment)
        except Exception as error:
            _LOG.warning("meetings: recording the %s failed", name, exc_info=True)
            self.errors.append(f"Recording the {'microphone' if name == 'mic' else 'computer audio'} stopped: {error}")
        for segment in segmenter.flush():
            self._on_segment(name, segment)
