"""Message persistence service."""

from collections.abc import Sequence
from typing import Literal, cast
from uuid import uuid4

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.api.schemas import AttachmentDto, MessageDto, SendMessageRequest
from subconscious_engine.storage.models import ConversationThread, Message, MessageMedia, utc_now


def attachment_dto(row: MessageMedia) -> AttachmentDto:
    return AttachmentDto(id=row.uuid, name=row.name, media_type=row.media_type, kind=row.kind,
                         size=row.size, duration_ms=row.duration_ms, transcript=row.transcript)


def message_order() -> tuple[object, ...]:
    """Thread order is (hlc, origin_node_id, uuid): identical on every node (webrtc.md 7.3)."""
    return (Message.hlc, func.coalesce(Message.origin_node_id, ""), Message.uuid)


class MessageService:
    def __init__(self, session: AsyncSession) -> None:
        self.session = session

    async def _thread(self, thread_uuid: str) -> ConversationThread | None:
        return await self.session.scalar(select(ConversationThread).where(
            ConversationThread.uuid == thread_uuid, ConversationThread.deleted_at.is_(None)))

    async def list(self, thread_uuid: str, *, limit: int | None = None, before: str | None = None,
                   around: str | None = None, context: int = 15) -> list[MessageDto]:
        """A thread's messages in thread order.

        With no options this is the whole thread. `limit` keeps only the newest `limit`
        messages; `before` (a message uuid) returns the `limit` messages just older than that
        one; `around` returns the message with `context` older ones before it and everything
        after it, so a search hit can be shown in place. Positions are taken from the ordered
        uuids, not compared on (hlc, origin, uuid), because hlc may be null on old rows.
        """
        thread = await self._thread(thread_uuid)
        if thread is None:
            return []
        uuids = (await self.session.scalars(
            select(Message.uuid).where(Message.thread_id == thread.id, Message.deleted_at.is_(None))
            .order_by(*message_order()))).all()
        start, end = 0, len(uuids)
        if around is not None and around in uuids:
            start = max(0, uuids.index(around) - max(0, context))
        elif before is not None:
            if before not in uuids:
                return []
            end = uuids.index(before)
            start = max(0, end - limit) if limit else 0
        elif limit:
            start = max(0, end - limit)
        if start >= end:
            return []
        query = select(Message).where(Message.thread_id == thread.id, Message.deleted_at.is_(None)).order_by(
            *message_order())
        if (start, end) != (0, len(uuids)):
            query = query.offset(start).limit(end - start)
        return await self._dtos(thread_uuid, (await self.session.scalars(query)).all())

    async def search(self, thread_uuid: str, text: str, limit: int = 50) -> "list[MessageDto]":
        """User and assistant messages containing `text` (case-insensitive), newest first."""
        needle = text.strip()
        thread = await self._thread(thread_uuid)
        if thread is None or not needle:
            return []
        escaped = needle.lower().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        rows = (await self.session.scalars(
            select(Message).where(
                Message.thread_id == thread.id, Message.deleted_at.is_(None),
                Message.role.in_(("user", "assistant")),
                func.lower(Message.content).like(f"%{escaped}%", escape="\\"))
            .order_by(*[column.desc() for column in message_order()]).limit(max(1, min(limit, 200))))).all()
        return await self._dtos(thread_uuid, rows)

    async def _dtos(self, thread_uuid: str, rows: "Sequence[Message]") -> "list[MessageDto]":
        media: dict[int, list[AttachmentDto]] = {}
        if rows:
            for item in (await self.session.scalars(select(MessageMedia).where(
                    MessageMedia.message_id.in_([row.id for row in rows])).order_by(MessageMedia.id))).all():
                media.setdefault(item.message_id, []).append(attachment_dto(item))
        return [self._dto(row, thread_uuid, media.get(row.id, [])) for row in rows]
    async def create(self, request: SendMessageRequest) -> MessageDto | None:
        thread = await self.session.scalar(select(ConversationThread).where(
            ConversationThread.uuid == request.thread_uuid, ConversationThread.deleted_at.is_(None)))
        if thread is None:
            return None
        row = Message(uuid=str(uuid4()), thread_id=thread.id, role=request.role, content=request.content)
        thread.updated_at = utc_now()
        self.session.add(row)
        await self.session.commit()
        return self._dto(row, thread.uuid)

    @staticmethod
    def _dto(row: Message, thread_uuid: str, attachments: "list[AttachmentDto] | None" = None) -> MessageDto:
        role = cast(Literal["user", "assistant", "system", "tool"], row.role)
        return MessageDto(uuid=row.uuid, thread_uuid=thread_uuid, role=role,
                          content=row.content, created_at=row.created_at, attachments=attachments or [],
                          elapsed_ms=row.elapsed_ms, input_tokens=row.input_tokens,
                          output_tokens=row.output_tokens, total_tokens=row.total_tokens)
