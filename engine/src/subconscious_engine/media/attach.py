"""Turns the uploads a ``chat.send`` refers to into attachments for the turn."""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any

from sqlalchemy import select

from subconscious_engine.storage.models import MessageMedia
from subconscious_engine.tools import ContextAttachment

from .limits import MAX_ATTACHMENTS
from .store import MediaStore


def media_ids(file_context: Any) -> list[str]:
    """The ``media_id`` of every attachment entry that refers to an upload, in order."""
    if not isinstance(file_context, dict):
        return []
    entries = file_context.get("attachments")
    if not isinstance(entries, list):
        return []
    return [
        entry["media_id"] for entry in entries
        if isinstance(entry, dict) and isinstance(entry.get("media_id"), str)
    ]


async def resolve_media(
    session: Any, store: MediaStore, identifiers: Sequence[str], *, already: int = 0
) -> list[tuple[MessageMedia, ContextAttachment]]:
    """Loads the uploads. Raises ``ValueError`` with a message for the user if one cannot be used."""
    if already + len(identifiers) > MAX_ATTACHMENTS:
        raise ValueError(f"A message can contain at most {MAX_ATTACHMENTS} attachments.")
    if len(set(identifiers)) != len(identifiers):
        raise ValueError("The same file is attached twice.")
    resolved: list[tuple[MessageMedia, ContextAttachment]] = []
    for index, identifier in enumerate(identifiers, start=already + 1):
        row = await session.scalar(select(MessageMedia).where(MessageMedia.uuid == identifier))
        if row is None or not store.exists(row.sha256):
            raise ValueError("An attached file is no longer available. Attach it again.")
        if row.message_id is not None:
            raise ValueError(f"'{row.name}' was already sent with another message.")
        resolved.append((row, ContextAttachment(
            f"attachment-{index}", row.name, row.media_type, store.read(row.sha256)
        )))
    return resolved
