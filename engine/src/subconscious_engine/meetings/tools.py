"""Tools that let the assistant turn the meeting note taker on or off, like the Audio setting."""

from __future__ import annotations

from collections.abc import Collection
from typing import Any

from pydantic_ai import Tool

from subconscious_engine.approval import ApprovalConfig

from .service import MeetingService

STATUS, ENABLE, DISABLE = "get_meeting_notes_status", "enable_meeting_notes", "disable_meeting_notes"


class MeetingTools:
    def __init__(self, service: MeetingService) -> None:
        self.service = service

    def tools(self, approval: ApprovalConfig, reserved: Collection[str] = ()) -> list[Tool[Any]]:
        service = self.service

        async def get_meeting_notes_status() -> dict[str, Any]:
            """Whether the meeting note taker is on, and whether it can be turned on."""
            status = await service.status()
            return {"ok": True, **status}

        async def enable_meeting_notes() -> dict[str, Any]:
            """Turn the meeting note taker on."""
            problem = await service.configure(enabled=True)
            return {"ok": False, "error": problem} if problem else {"ok": True, "enabled": True}

        async def disable_meeting_notes() -> dict[str, Any]:
            """Turn the meeting note taker off. A recording in progress is saved and stopped."""
            problem = await service.configure(enabled=False)
            return {"ok": False, "error": problem} if problem else {"ok": True, "enabled": False}

        entries = (
            (get_meeting_notes_status, STATUS,
             "Check whether the meeting note taker (automatic meeting detection, recording and live "
             "transcription) is on, and whether it can be turned on: it needs a speech-to-text model."),
            (enable_meeting_notes, ENABLE,
             "Turn on the meeting note taker, which detects meetings and, when the user agrees, records "
             "and transcribes them. Refused until a speech-to-text model is configured in the Audio "
             "settings or the general models."),
            (disable_meeting_notes, DISABLE, "Turn off the meeting note taker."),
        )
        return [
            Tool(function, name=name, description=description,
                 # Turning the note taker on is the user's decision, so approval cannot be relaxed for it.
                 requires_approval=True if name == ENABLE else approval.requires(name))
            for function, name, description in entries if name not in reserved
        ]
