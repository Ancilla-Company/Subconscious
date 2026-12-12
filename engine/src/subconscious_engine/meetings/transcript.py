"""The meeting transcript as a Markdown document."""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime


@dataclass(frozen=True, slots=True)
class Line:
    start: float
    speaker: str
    text: str


def clock(seconds: float) -> str:
    seconds = max(0, int(seconds))
    return f"{seconds // 3600:02d}:{seconds % 3600 // 60:02d}:{seconds % 60:02d}"


@dataclass(slots=True)
class Transcript:
    app: str
    started: datetime
    workspace: str
    lines: list[Line] = field(default_factory=list)
    ended: datetime | None = None
    note: str = ""
    summary: str = ""

    def plain(self) -> str:
        """The spoken lines as plain text, for the summary."""
        return "\n".join(f"[{clock(line.start)}] {line.speaker}: {line.text}" for line in self.lines)

    @property
    def title(self) -> str:
        return f"{self.app} meeting" if self.app else "Meeting"

    def add(self, start: float, speaker: str, text: str) -> None:
        text = " ".join(text.split())
        if text:
            self.lines.append(Line(start, speaker, text))
            self.lines.sort(key=lambda line: line.start)

    def render(self) -> str:
        parts = [
            f"# {self.title}, {self.started:%Y-%m-%d %H:%M}", "",
            f"- Started: {self.started:%Y-%m-%d %H:%M}",
        ]
        if self.ended is not None:
            parts.append(f"- Ended: {self.ended:%Y-%m-%d %H:%M} ({clock((self.ended - self.started).total_seconds())})")
        else:
            parts.append("- Status: recording, this file updates as the meeting goes on")
        parts += [f"- Folder: {self.workspace}", "- Transcribed by Subconscious", ""]
        if self.note:
            parts += [f"> {self.note}", ""]
        parts += ["## Transcript", ""]
        parts += [f"**[{clock(line.start)}] {line.speaker}:** {line.text}" for line in self.lines] \
            or ["_Nothing has been said yet._"]
        if self.summary:  # separate, at the bottom, after the whole transcript
            parts += ["", "---", "", "## Summary", "", self.summary.strip()]
        return "\n".join(parts) + "\n"
