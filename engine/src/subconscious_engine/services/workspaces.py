"""Workspace persistence service."""

import json
import logging
from uuid import uuid4

from sqlalchemy import delete as sql_delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.api.schemas import CreateWorkspaceRequest, WorkspaceDto
from subconscious_engine.approval import ALLOW, ApprovalConfig
from subconscious_engine.storage.models import AgentRecord, ConversationThread, Network, Workspace, utc_now


_LOG = logging.getLogger(__name__)


class WorkspaceService:
    def __init__(self, session: AsyncSession) -> None:
        self.session = session

    async def list(self) -> list[WorkspaceDto]:
        rows = (await self.session.scalars(
            select(Workspace).where(Workspace.deleted_at.is_(None)).order_by(Workspace.name))).all()
        return [self._dto(row) for row in rows]

    async def get(self, uuid: str) -> Workspace | None:
        return await self.session.scalar(
            select(Workspace).where(Workspace.uuid == uuid, Workspace.deleted_at.is_(None)))

    async def create(self, request: CreateWorkspaceRequest) -> WorkspaceDto:
        network = await self.session.scalar(select(Network))
        if network is None:
            network = Network(uuid=str(uuid4()), name="default", description="Default network")
            self.session.add(network)
            await self.session.flush()
        now = utc_now()
        values = request.model_dump(by_alias=False)
        row = Workspace(uuid=str(uuid4()), network_id=network.id, created_at=now, updated_at=now, **values)
        self.session.add(row)
        await self.session.commit()
        return self._dto(row)

    async def update(self, row: Workspace, request: CreateWorkspaceRequest) -> WorkspaceDto:
        values = request.model_dump(by_alias=False)
        values["approval_config"] = keep_remembered(row.approval_config, values.get("approval_config"))
        if "rag_scopes" not in request.model_fields_set:
            # An older client saving the whole workspace must not silently lift a restriction.
            values.pop("rag_scopes")
        for key, value in values.items():
            setattr(row, key, value)
        row.updated_at = utc_now()
        await self.session.commit()
        return self._dto(row)

    async def delete(self, row: Workspace) -> None:
        """Soft delete: the tombstone syncs, and its threads are hidden with it."""
        now = utc_now()
        row.deleted_at = now
        await self.session.execute(
            update(ConversationThread)
            .where(ConversationThread.workspace_id == row.id, ConversationThread.deleted_at.is_(None))
            .values(deleted_at=now))
        # Agents are local (not synced), so those of this workspace are simply removed.
        await self.session.execute(sql_delete(AgentRecord).where(AgentRecord.workspace_id == row.id))
        await self.session.commit()

    @staticmethod
    def _dto(row: Workspace) -> WorkspaceDto:
        return WorkspaceDto.model_validate(row, from_attributes=True)


def keep_remembered(stored: str | None, sent: str | None) -> str | None:
    """The approval config to store when a client saves the workspace.

    A form saves the whole config it loaded. If the user chose "Always allow" after that form
    was opened, saving it would wipe the choice. So tools the user remembered stay unless the
    request names them. Taking a permission back goes through the revoke route.
    """
    remembered = ApprovalConfig.merged(stored).remembered()
    if not remembered:
        return sent
    if sent is None:
        return stored
    try:
        value = json.loads(sent)
    except ValueError:
        _LOG.warning("workspace approval config is not JSON; storing it as sent")
        return sent  # not ours to repair; the caller stores what it was given
    if not isinstance(value, dict):
        return sent
    tools = value.get("tools") if isinstance(value.get("tools"), dict) else {}
    for name in remembered:
        tools.setdefault(name, ALLOW)
    value["tools"] = tools
    return json.dumps(value)
