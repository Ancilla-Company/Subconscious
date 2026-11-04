"""Resolve an agent profile into the pieces a turn needs.

An ``AgentRecord`` is "a special kind of thread configuration": instructions, a default model,
and tool/approval settings. Nothing applied it to a turn until this helper. A thread bound to
an agent (``ConversationThread.agent_uuid``) resolves that agent here; the resulting
``AgentRun`` layers the agent's config *between* the workspace (widest) and the thread
(narrowest), so an explicit thread setting still wins and the workspace remains the backstop.

Both the interactive turn path and the headless/triggered path use this, so an agent behaves
the same whether you chat with it or a trigger runs it.
"""

from __future__ import annotations

from contextvars import ContextVar
from dataclasses import dataclass
from typing import Any

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.graphs import GraphCompiler
from subconscious_engine.services.agent_graphs import validate_agent_graph
from subconscious_engine.storage.models import AgentRecord
from subconscious_engine.tools.registry import merge_tool_config

# The chain of agent uuids currently invoking one another, so A->B->A can't loop forever.
# Set at the start of an agent-to-agent hand-off and read by ``message_agent``.
agent_hop_chain: ContextVar[tuple[str, ...]] = ContextVar("agent_hop_chain", default=())
MAX_AGENT_HOPS = 4


@dataclass(frozen=True, slots=True)
class AgentRun:
    """The agent config a turn should apply, already folded in workspace→agent→thread order."""

    agent_uuid: str
    name: str
    instructions: str | None
    default_model_id: str | None
    tools_config: str | None
    approval: ApprovalConfig
    enabled: bool
    graph_config: str | None = None
    skills_config: str | None = None


async def load_agent(session: AsyncSession, agent_uuid: str | None) -> AgentRecord | None:
    if not agent_uuid:
        return None
    return await session.scalar(select(AgentRecord).where(AgentRecord.uuid == agent_uuid))


async def load_agent_by_name(
    session: AsyncSession, name: str, *, workspace_id: int | None = None
) -> AgentRecord | None:
    """Resolve an agent by uuid first, then by (case-insensitive) name.

    When ``workspace_id`` is given, an account-wide agent or one in that workspace matches;
    otherwise any agent with the name matches. The first match by id wins.
    """
    wanted = (name or "").strip()
    if not wanted:
        return None
    by_uuid = await session.scalar(select(AgentRecord).where(AgentRecord.uuid == wanted))
    if by_uuid is not None:
        return by_uuid
    query = select(AgentRecord)
    rows = (await session.scalars(query)).all()
    folded = wanted.casefold()
    candidates = [r for r in rows if r.name.casefold() == folded]
    if workspace_id is not None:
        scoped = [r for r in candidates if r.workspace_id in (None, workspace_id)]
        candidates = scoped or candidates
    return candidates[0] if candidates else None


def resolve_agent_run(
    agent: AgentRecord,
    *,
    workspace_tools_config: str | None,
    thread_tools_config: str | None,
    workspace_approval_config: str | None,
    thread_approval_config: str | None,
) -> AgentRun:
    """Fold the agent's config between the workspace and the thread.

    Tools: workspace → agent → thread (deep-merged left to right; a later scope overrides).
    Approval: the same order through ``ApprovalConfig.merged`` (each scope only changes what
    it sets). Model and instructions are taken straight from the agent; the caller decides
    precedence against any per-turn override.
    """
    tools_config = merge_tool_config(
        merge_tool_config(workspace_tools_config, agent.tools_config),
        thread_tools_config,
    )
    approval = ApprovalConfig.merged(
        workspace_approval_config, agent.approval_config, thread_approval_config
    )
    return AgentRun(
        agent_uuid=agent.uuid,
        name=agent.name,
        instructions=agent.instructions,
        default_model_id=agent.default_model_id,
        tools_config=tools_config,
        approval=approval,
        enabled=agent.enabled,
        graph_config=agent.graph_config,
        skills_config=agent.skills_config,
    )


# Compiled agent graphs, keyed by the exact stored JSON, so an edit takes effect on the next
# turn while an unchanged graph is compiled once.
_COMPILED: dict[str, Any] = {}
_COMPILED_LIMIT = 64


def compiled_agent_graph(agent_uuid: str, graph_config: str) -> Any:
    """The compiled graph for ``graph_config`` (validated again; stored data can be hand-edited)."""
    key = f"{agent_uuid}\0{graph_config}"
    found = _COMPILED.get(key)
    if found is None:
        schema = validate_agent_graph(graph_config)
        found = GraphCompiler().compile(schema)
        if len(_COMPILED) >= _COMPILED_LIMIT:
            _COMPILED.pop(next(iter(_COMPILED)))
        _COMPILED[key] = found
    return found
