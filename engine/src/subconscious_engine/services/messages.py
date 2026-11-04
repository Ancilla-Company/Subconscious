"""Message persistence service."""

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

    async def list(self, thread_uuid: str) -> list[MessageDto]:
        thread = await self.session.scalar(select(ConversationThread).where(
            ConversationThread.uuid == thread_uuid, ConversationThread.deleted_at.is_(None)))
        if thread is None:
            return []
        rows = (await self.session.scalars(
            select(Message).where(Message.thread_id == thread.id, Message.deleted_at.is_(None))
            .order_by(*message_order()))).all()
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
