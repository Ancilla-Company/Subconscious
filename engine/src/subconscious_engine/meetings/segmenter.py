"""Cuts a continuous audio stream into spoken segments (a simple energy voice detector).

Pure and deterministic, so it is tested without a microphone. Each segment is a stretch of
speech with a little audio before it, ended by a pause or a length limit, ready to transcribe.
"""

from __future__ import annotations

from dataclasses import dataclass
import io
import wave

import numpy as np

RATE = 16_000


@dataclass(frozen=True, slots=True)
class Segment:
    start: float  # seconds from the start of the recording
    samples: np.ndarray  # int16 mono
    rate: int = RATE

    @property
    def seconds(self) -> float:
        return len(self.samples) / self.rate

    def to_wav(self) -> bytes:
        buffer = io.BytesIO()
        with wave.open(buffer, "wb") as stream:
            stream.setnchannels(1)
            stream.setsampwidth(2)
            stream.setframerate(self.rate)
            stream.writeframes(self.samples.tobytes())
        return buffer.getvalue()


class Segmenter:
    def __init__(self, rate: int = RATE, *, min_speech: float = 0.5, pause: float = 0.9,
                 max_segment: float = 25.0, preroll: float = 0.3, margin: float = 3.0,
                 floor: float = 0.006) -> None:
        self.rate = rate
        self.min_speech, self.pause, self.max_segment = min_speech, pause, max_segment
        self.preroll, self.margin, self.floor = preroll, margin, floor
        self._noise = 0.003
        self._recent: list[np.ndarray] = []  # the audio just before speech starts
        self._recent_seconds = 0.0
        self._chunks: list[np.ndarray] = []
        self._start = 0.0
        self._speech_seconds = 0.0
        self._quiet_seconds = 0.0
        self._active = False

    def feed(self, block: np.ndarray, at: float) -> list[Segment]:
        """Add a block of mono float audio that begins ``at`` seconds into the recording."""
        block = np.asarray(block, dtype=np.float32).reshape(-1)
        if block.size == 0:
            return []
        seconds = block.size / self.rate
        level = float(np.sqrt(np.mean(np.square(block))))
        speaking = level > max(self.floor, self._noise * self.margin)
        out: list[Segment] = []
        if not self._active:
            if speaking:
                self._active = True
                self._chunks = [*self._recent, block]
                self._start = max(0.0, at - self._recent_seconds)
                self._speech_seconds, self._quiet_seconds = seconds, 0.0
                self._recent, self._recent_seconds = [], 0.0
            else:
                self._noise = 0.95 * self._noise + 0.05 * level  # learn the room's background level
                self._recent.append(block)
                self._recent_seconds += seconds
                while self._recent_seconds - len(self._recent[0]) / self.rate >= self.preroll:
                    self._recent_seconds -= len(self._recent.pop(0)) / self.rate
            return out
        self._chunks.append(block)
        if speaking:
            self._speech_seconds += seconds
            self._quiet_seconds = 0.0
        else:
            self._quiet_seconds += seconds
        length = sum(len(chunk) for chunk in self._chunks) / self.rate
        if self._quiet_seconds >= self.pause or length >= self.max_segment:
            segment = self._close()
            if segment is not None:
                out.append(segment)
        return out

    def flush(self) -> list[Segment]:
        segment = self._close() if self._active else None
        return [segment] if segment is not None else []

    def _close(self) -> Segment | None:
        chunks, speech, start = self._chunks, self._speech_seconds, self._start
        self._chunks, self._active = [], False
        self._speech_seconds = self._quiet_seconds = 0.0
        if speech < self.min_speech or not chunks:
            return None
        audio = np.concatenate(chunks)
        return Segment(start, np.clip(audio * 32767.0, -32768, 32767).astype(np.int16), self.rate)
