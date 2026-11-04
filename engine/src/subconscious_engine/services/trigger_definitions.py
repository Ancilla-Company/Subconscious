"""Trigger CRUD: automations that run an agent unattended (local, never synced).

A trigger belongs to one agent (``agent_uuid``). ``kind`` is:

* ``schedule`` — ``spec`` is a schedule (see ``trigger_schedule``); ``next_fire_at`` is kept
  current so the scheduler knows when it is due.
* ``loop`` — ``spec`` is ``{"max_iterations": N|null, "stop_when": "...", "cooldown_seconds": M}``;
  there is no clock, the scheduler re-fires it after each run finishes.
* ``external`` — fired by an internal event; no ``next_fire_at``.
"""

from __future__ import annotations

import json
from uuid import uuid4

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.api.extra_schemas import TriggerDto, UpsertTriggerRequest
from subconscious_engine.services.trigger_schedule import next_fire
from subconscious_engine.storage.models import AgentRecord, TriggerRecord, utc_now

KINDS = frozenset({"schedule", "loop", "external"})
MAX_NAME = 120
MAX_PROMPT = 20000


def _json_object(raw: str | None, label: str) -> str:
    if raw is None or not raw.strip():
        return "{}"
    try:
        value = json.loads(raw)
    except json.JSONDecodeError as problem:
        raise ValueError(f"{label} must be a JSON object.") from problem
    if not isinstance(value, dict):
        raise ValueError(f"{label} must be a JSON object.")
    return raw


class TriggerDefinitionService:
    def __init__(self, session: AsyncSession) -> None:
        self.session = session

    async def list_for_agent(self, agent_uuid: str) -> list[TriggerDto]:
        rows = (await self.session.scalars(select(TriggerRecord).where(
            TriggerRecord.agent_uuid == agent_uuid).order_by(TriggerRecord.created_at))).all()
        return [self._dto(row) for row in rows]

    async def get(self, uuid: str) -> TriggerDto | None:
        row = await self.session.scalar(select(TriggerRecord).where(TriggerRecord.uuid == uuid))
        return None if row is None else self._dto(row)

    async def create(self, agent_uuid: str, request: UpsertTriggerRequest) -> TriggerDto:
        agent = await self.session.scalar(select(AgentRecord).where(AgentRecord.uuid == agent_uuid))
        if agent is None:
            raise ValueError("Agent not found.")
        now = utc_now()
        row = TriggerRecord(uuid=str(uuid4()), agent_uuid=agent_uuid, kind="schedule",
                            spec="{}", prompt="", enabled=True, created_at=now, updated_at=now)
        self._apply(row, request, creating=True)
        self.session.add(row)
        await self.session.commit()
        return self._dto(row)

    async def update(self, uuid: str, request: UpsertTriggerRequest) -> TriggerDto | None:
        row = await self.session.scalar(select(TriggerRecord).where(TriggerRecord.uuid == uuid))
        if row is None:
            return None
        self._apply(row, request, creating=False)
        row.updated_at = utc_now()
        await self.session.commit()
        return self._dto(row)

    async def delete(self, uuid: str) -> bool:
        row = await self.session.scalar(select(TriggerRecord).where(TriggerRecord.uuid == uuid))
        if row is None:
            return False
        await self.session.delete(row)
        await self.session.commit()
        return True

    def _apply(self, row: TriggerRecord, request: UpsertTriggerRequest, *, creating: bool) -> None:
        sent = request.model_fields_set
        if creating or "kind" in sent:
            kind = (request.kind or "").strip().casefold()
            if creating and not kind:
                raise ValueError("A trigger needs a kind.")
            if kind and kind not in KINDS:
                raise ValueError(f"Unknown trigger kind '{kind}'.")
            if kind:
                row.kind = kind
        if creating or "name" in sent:
            name = (request.name or "").strip() or None
            if name is not None and len(name) > MAX_NAME:
                raise ValueError(f"Trigger names are limited to {MAX_NAME} characters.")
            row.name = name
        if creating or "spec" in sent:
            row.spec = _json_object(request.spec, "Trigger spec")
        if creating or "prompt" in sent:
            prompt = (request.prompt or "").strip()
            if creating and not prompt:
                raise ValueError("A trigger needs a prompt for the agent to act on.")
            if len(prompt) > MAX_PROMPT:
                raise ValueError(f"Trigger prompts are limited to {MAX_PROMPT} characters.")
            if prompt or "prompt" in sent:
                row.prompt = prompt
        if creating or "workspace_uuid" in sent:
            row.workspace_uuid = (request.workspace_uuid or "").strip() or None
        if creating or "thread_uuid" in sent:
            row.thread_uuid = (request.thread_uuid or "").strip() or None
        if "enabled" in sent and request.enabled is not None:
            row.enabled = request.enabled
        # Recompute the due time whenever the schedule or enabled state could have changed.
        row.next_fire_at = self._compute_next(row)

    @staticmethod
    def _compute_next(row: TriggerRecord):
        if not row.enabled or row.kind != "schedule":
            return None
        return next_fire(row.spec)

    @staticmethod
    def _dto(row: TriggerRecord) -> TriggerDto:
        return TriggerDto(
            uuid=row.uuid, agent_uuid=row.agent_uuid, workspace_uuid=row.workspace_uuid,
            thread_uuid=row.thread_uuid, name=row.name, kind=row.kind, spec=row.spec,
            prompt=row.prompt, enabled=row.enabled, next_fire_at=row.next_fire_at,
            last_fired_at=row.last_fired_at, last_status=row.last_status,
            created_at=row.created_at, updated_at=row.updated_at)
