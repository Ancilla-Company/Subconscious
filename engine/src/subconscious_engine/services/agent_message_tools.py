"""The ``message_agent`` tool: one agent (or the user) messages another agent's thread.

This is internal agent-to-agent messaging, NOT the ACP ``ask_<agent>`` path (that crosses an
external process boundary and shows up only as tool steps in the caller's turn). Here the
message becomes a real ``user`` message in the *target* agent's standing thread, authored by the
caller, and the target's reply is a normal ``assistant`` message there. The call is synchronous:
it runs the target agent to completion and returns the reply text, so the caller can use it.

A hop chain (``agent_hop_chain``) guards against A->B->A loops.
"""

from __future__ import annotations

import logging
from collections.abc import Awaitable, Callable, Collection
from typing import Any
from uuid import uuid4

from pydantic_ai import Tool
from sqlalchemy import select

from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.services.agent_runtime import (
    MAX_AGENT_HOPS, agent_hop_chain, load_agent_by_name, resolve_agent_run,
)
from subconscious_engine.storage.models import ConversationThread, Message, Workspace, utc_now

_LOG = logging.getLogger(__name__)


def _error(message: str) -> dict[str, Any]:
    return {"ok": False, "error": message}


class AgentMessageTools:
    """Builds the ``message_agent`` tool for a turn running in a given workspace.

    ``caller_agent_uuid`` is the agent sending the message (None when it is the human user);
    it is recorded as the inbound message's author and used in the cycle guard.
    """

    def __init__(self, app: Any) -> None:
        self.app = app

    def tools(self, approval: ApprovalConfig, *, workspace_uuid: str | None,
              caller_agent_uuid: str | None, reserved: Collection[str] = ()) -> list[Tool[Any]]:
        if "message_agent" in reserved:
            return []

        async def message_agent(agent: str, content: str) -> dict[str, Any]:
            return await self._message_agent(workspace_uuid, caller_agent_uuid, agent, content)

        description = (
            "Send a message to another agent and get its reply. `agent` is the target agent's "
            "name or id; `content` is what to ask or tell it. The message appears in that agent's "
            "own conversation (authored by you), the agent runs, and its reply is returned. Use "
            "this to delegate to or collaborate with another agent.")
        return [Tool(message_agent, name="message_agent", description=description,
                     requires_approval=approval.requires("message_agent"))]

    async def _message_agent(self, workspace_uuid: str | None, caller_agent_uuid: str | None,
                             agent_name: str, content: str) -> dict[str, Any]:
        content = (content or "").strip()
        if not content:
            return _error("message_agent needs non-empty content.")

        async with self.app.state.database.session() as session:
            workspace = await self._workspace(session, workspace_uuid)
            if workspace is None:
                return _error("No workspace is available to message an agent in.")
            target = await load_agent_by_name(session, agent_name, workspace_id=workspace.id)
            if target is None:
                return _error(f"No agent named '{agent_name}'.")
            if not target.enabled:
                return _error(f"Agent '{target.name}' is disabled.")

            # Cycle guard: refuse if this agent is already in the active hand-off chain, or the
            # chain is too deep.
            chain = agent_hop_chain.get()
            if target.uuid in chain:
                return _error(f"Refusing to message '{target.name}': it is already in this chain.")
            if len(chain) >= MAX_AGENT_HOPS:
                return _error("Agent-to-agent hand-off is too deep; stopping to avoid a loop.")

            thread = await self._standing_thread(session, target, workspace)
            thread_uuid = thread.uuid
            # Post the inbound message as a user message authored by the caller, so the target's
            # history (and any viewer) shows who asked. _run_turn reuses it by client_msg_uuid.
            client_msg_uuid = str(uuid4())
            session.add(Message(uuid=client_msg_uuid, thread_id=thread.id, role="user",
                                content=content, author_agent_uuid=caller_agent_uuid))
            thread.updated_at = utc_now()
            await session.commit()
            run = resolve_agent_run(
                target,
                workspace_tools_config=workspace.tools_config, thread_tools_config=None,
                workspace_approval_config=workspace.approval_config, thread_approval_config=None)

        # Run the target agent headlessly. Its own _run_turn seeds the hop chain with the target
        # uuid, so a message_agent call it makes is checked against the full chain (caller included).
        from subconscious_engine.services.trigger_runner import run_agent_turn

        outcome, error = await run_agent_turn(
            self.app, target.uuid, thread_uuid, content, run.approval,
            client_msg_uuid=client_msg_uuid)
        if outcome != "done":
            return _error(error or f"Agent '{target.name}' did not finish.")
        reply = await self._last_assistant(thread_uuid)
        return {"ok": True, "agent": target.name, "threadId": thread_uuid, "reply": reply}

    async def _workspace(self, session: Any, workspace_uuid: str | None) -> Workspace | None:
        if workspace_uuid:
            found = await session.scalar(select(Workspace).where(
                Workspace.uuid == workspace_uuid, Workspace.deleted_at.is_(None)))
            if found is not None:
                return found
        return await session.scalar(select(Workspace).where(
            Workspace.deleted_at.is_(None)).order_by(Workspace.id))

    async def _standing_thread(self, session: Any, agent: Any, workspace: Workspace) -> ConversationThread:
        """The one 'chat' thread for this agent in this workspace; created on first contact."""
        existing = await session.scalar(select(ConversationThread).where(
            ConversationThread.agent_uuid == agent.uuid,
            ConversationThread.workspace_id == workspace.id,
            ConversationThread.kind == "chat",
            ConversationThread.deleted_at.is_(None)).order_by(ConversationThread.id))
        if existing is not None:
            return existing
        now = utc_now()
        thread = ConversationThread(
            uuid=str(uuid4()), workspace_id=workspace.id, title=agent.name or "Agent",
            agent_uuid=agent.uuid, kind="chat", default_model_id=None,
            created_at=now, updated_at=now)
        session.add(thread)
        await session.commit()
        return thread

    async def _last_assistant(self, thread_uuid: str) -> str:
        async with self.app.state.database.session() as session:
            thread = await session.scalar(select(ConversationThread).where(
                ConversationThread.uuid == thread_uuid))
            if thread is None:
                return ""
            message = await session.scalar(select(Message).where(
                Message.thread_id == thread.id, Message.role == "assistant",
                Message.deleted_at.is_(None)).order_by(Message.id.desc()).limit(1))
            return message.content if message is not None else ""
