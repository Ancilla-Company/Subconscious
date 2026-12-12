"""Run an agent unattended when a trigger fires.

A triggered run reuses the normal turn pipeline (``WebSocketSession._run_turn``) through a
headless session whose frames are published on the event bus (so an open chat watching the
agent's thread sees the run live) and whose approval is **unattended**: there is no human, so
the agent's own resolved ``ApprovalConfig`` is the whole authority — ``allow`` proceeds,
everything else is denied and recorded. A triggered run never blocks waiting for a person.
"""

from __future__ import annotations

import logging
from typing import Any
from uuid import uuid4

from sqlalchemy import select

from subconscious_engine.api.websocket import WebSocketSession
from subconscious_engine.approval import can_remember
from subconscious_engine.services.agent_runtime import load_agent, resolve_agent_run
from subconscious_engine.storage.models import ConversationThread, Workspace, utc_now

_LOG = logging.getLogger(__name__)


class _BusSocket:
    """A headless transport: every turn frame is published on the engine event bus."""

    def __init__(self, app: Any, thread_uuid: str) -> None:
        self.app = app
        self._thread_uuid = thread_uuid

    async def accept(self) -> None:
        return None

    async def receive_json(self) -> Any:  # pragma: no cover - a headless run never reads input
        raise RuntimeError("A triggered run does not receive frames.")

    async def send_json(self, data: Any) -> None:
        frame_type = data.get("type") if isinstance(data, dict) else None
        payload = data.get("data") if isinstance(data, dict) else None
        if not isinstance(frame_type, str):
            return
        bus = getattr(self.app.state, "event_bus", None)
        if bus is not None:
            await bus.publish(f"trigger.{frame_type}", payload if isinstance(payload, dict) else {})


class _HeadlessSession(WebSocketSession):
    """A headless ``WebSocketSession`` whose approvals follow the agent's config, never a human."""

    # Nobody is watching, so tools that need a person's consent (desktop control) are not offered.
    unattended = True

    def __init__(self, app: Any, thread_uuid: str, approval: Any) -> None:
        super().__init__(_BusSocket(app, thread_uuid))
        self._approval = approval

    async def _request_approval(self, turn_id: str, thread_uuid: str, call: Any) -> bool:
        # No human in the loop: the agent's resolved policy decides. Allow → run; anything
        # else (ask/off/unlisted) → deny. TurnLog records the denied call on the run.
        # Tools that change the app's own configuration (create_agent, the graph editors,
        # connecting tools, driving the UI...) always need a person, so an unattended run
        # can never use them, whatever the agent's approval config says.
        if not can_remember(call.tool_name):
            _LOG.info("trigger_runner: unattended run denied %s (needs a person)", call.tool_name)
            return False
        allowed = self._approval is not None and not self._approval.requires(call.tool_name)
        if not allowed:
            _LOG.info("trigger_runner: unattended run denied tool %s (not allow-listed)", call.tool_name)
        return allowed


async def run_agent_turn(app: Any, agent_uuid: str, thread_uuid: str, prompt: str,
                         approval: Any, *, client_msg_uuid: str | None = None
                         ) -> tuple[str, str | None]:
    """Run one headless turn for ``agent_uuid`` on an existing agent-bound thread.

    Shared by triggered runs and agent-to-agent messaging. The thread must already exist and be
    bound to the agent; approvals are unattended (the resolved ``approval`` decides).
    """
    turn_data: dict[str, Any] = {
        "content": prompt,
        "thread_uuid": thread_uuid,
        "agent_uuid": agent_uuid,
        "tools_enabled": True,
    }
    session_obj = _HeadlessSession(app, thread_uuid, approval)
    return await session_obj._run_turn(uuid4().hex, turn_data, client_msg_uuid=client_msg_uuid)


class TriggerRunner:
    """Fires a single trigger: resolves the agent, prepares the thread, runs a headless turn."""

    def __init__(self, app: Any) -> None:
        self.app = app

    async def run(self, trigger: Any) -> tuple[str, str | None]:
        """Run ``trigger`` once. Returns ``(outcome, error)`` (``outcome`` in done/failed/cancelled)."""
        async with self.app.state.database.session() as session:
            agent = await load_agent(session, trigger.agent_uuid)
            if agent is None:
                return "failed", "The trigger's agent no longer exists."
            if not agent.enabled:
                return "failed", "The trigger's agent is disabled."
            workspace = await self._workspace(session, agent, trigger)
            if workspace is None:
                return "failed", "No workspace is available for this agent."
            thread_uuid, is_new = await self._thread(session, agent, workspace, trigger)
            run = resolve_agent_run(
                agent,
                workspace_tools_config=workspace.tools_config,
                thread_tools_config=None,
                workspace_approval_config=workspace.approval_config,
                thread_approval_config=None,
            )

        # The thread (new or pinned) exists and is agent-bound; run headlessly against it.
        _ = is_new  # the thread is prepared either way
        return await run_agent_turn(self.app, agent.uuid, thread_uuid, trigger.prompt, run.approval)

    async def _workspace(self, session: Any, agent: Any, trigger: Any) -> Workspace | None:
        uuid = trigger.workspace_uuid or agent_workspace_uuid(agent)
        if uuid:
            found = await session.scalar(select(Workspace).where(
                Workspace.uuid == uuid, Workspace.deleted_at.is_(None)))
            if found is not None:
                return found
        # Fall back to the agent's own workspace by id, else the first workspace.
        if agent.workspace_id is not None:
            found = await session.scalar(select(Workspace).where(
                Workspace.id == agent.workspace_id, Workspace.deleted_at.is_(None)))
            if found is not None:
                return found
        return await session.scalar(select(Workspace).where(
            Workspace.deleted_at.is_(None)).order_by(Workspace.id))

    async def _thread(self, session: Any, agent: Any, workspace: Workspace,
                      trigger: Any) -> tuple[str, bool]:
        """A pinned thread appends; otherwise spin a fresh ``agent_run`` thread per firing."""
        if trigger.thread_uuid:
            existing = await session.scalar(select(ConversationThread).where(
                ConversationThread.uuid == trigger.thread_uuid,
                ConversationThread.deleted_at.is_(None)))
            if existing is not None:
                return existing.uuid, False
        now = utc_now()
        title = (trigger.name or agent.name or "Agent run").strip()[:60] or "Agent run"
        thread = ConversationThread(
            uuid=str(uuid4()), workspace_id=workspace.id, title=title,
            agent_uuid=agent.uuid, kind="agent_run", default_model_id=None,
            created_at=now, updated_at=now)
        session.add(thread)
        await session.commit()
        return thread.uuid, True


def agent_workspace_uuid(agent: Any) -> str | None:
    """Best-effort workspace uuid carried on the agent record, if the relationship is loaded."""
    workspace = getattr(agent, "workspace", None)
    return getattr(workspace, "uuid", None) if workspace is not None else None
