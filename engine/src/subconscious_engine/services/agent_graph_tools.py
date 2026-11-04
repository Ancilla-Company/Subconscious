"""Tools that let the assistant read and change an agent's workflow graph and skills.

Built per chat turn by :class:`AgentGraphTools`, next to :class:`AgentTools`. The security model
is the same: every tool that changes an agent's workflow or skills requires human approval
REGARDLESS of the user's ``ApprovalConfig`` (a graph holds prompts and tool access, so text
inside tool output must never be able to rewrite one silently), and they can never be
"always allowed". Triggered runs are unattended and always deny them. Reading follows the
normal read policy. Validation is :func:`validate_agent_graph`'s; failures come back as
``{"ok": False, "error": ...}`` so the model can fix the graph and retry.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable, Collection
from typing import Any

from pydantic_ai import Tool

from subconscious_engine.api.agent_routes import agent_event
from subconscious_engine.api.extra_schemas import AgentDto, UpsertAgentRequest
from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.services.agent_definitions import AgentDefinitionService
from subconscious_engine.services.agent_graphs import (
    apply_edits, describe, normalize, parse_graph, starter_graph, validate_agent_graph,
)
from subconscious_engine.services.agent_tools import find_agent
from subconscious_engine.services.skills import SkillService

_LOG = logging.getLogger(__name__)

FORCED_APPROVAL = frozenset({
    "set_agent_graph", "edit_agent_graph", "reset_agent_graph", "set_agent_skills"})
READ_ONLY = frozenset({"get_agent_graph", "check_agent_graph"})

GRAPH_GUIDE = (
    "A graph is a JSON object {graph_id, kind:'foreground', entry_node, description?, max_steps?, "
    "nodes:[...]}. Node types: "
    "'llm' {id, type:'llm', system_prompt, tools?:['builtin:*'|'builtin:<tool>'|'registry-search:<scope>'], "
    "output_state?:'<key>', stream?:true, transitions}: one model call. Set stream:true on the node that "
    "answers the user (the agent's own instructions are added to it automatically); stream:false for "
    "internal steps such as classifying. output_state saves the node's lowercase trimmed text under that "
    "state key. "
    "'tool' {id, type:'tool', tool:'<tool name>', arguments?:{...}, transitions}: calls one tool directly; "
    "an argument string '$state.<key>' is replaced by that state value; the tool's result becomes "
    "state.last_output. "
    "'condition' {id, type:'condition', transitions}: no work, only routes. "
    "'end' {id, type:'end', transitions:[]}: finishes; at least one is required. "
    "Edges are each node's ordered transitions [{target, when?:{path, operator:'equals'|'not_equals'|"
    "'exists'|'truthy', value?}}]; the first whose condition holds is taken, and one with no 'when' is the "
    "default (put it last). Loops are allowed but bounded by max_steps (default 50). "
    "Prompts may use {{ state.<key> }} with these keys: user_context, active_skills, agent_name, "
    "agent_instructions, last_output, and any node's output_state. "
    "A non-end node must have a transition, and every node must be reachable from entry_node.")


def _error(message: str, **extra: Any) -> dict[str, Any]:
    return {"ok": False, "error": message, **extra}


class AgentGraphTools:
    """Per-engine collaborators for the graph tools; :meth:`tools` builds one turn's set."""

    def __init__(self, database: Any,
                 publish: Callable[[str, dict[str, Any]], Awaitable[None]] | None = None) -> None:
        self.database = database
        self.publish = publish

    def tools(self, approval: ApprovalConfig, *, workspace_uuid: str | None,
              reserved: Collection[str] = ()) -> list[Tool[Any]]:
        """The workflow tools for a chat in ``workspace_uuid`` (where agent names resolve)."""

        async def get_agent_graph(agent: str) -> dict[str, Any]:
            async with self.database.session() as session:
                found, problem = await find_agent(session, agent, workspace_uuid)
            if found is None:
                return _error(problem or f"No agent named '{agent}'.")
            if not found.graph_config:
                graph = starter_graph()
                return {"ok": True, "agent": found.name, "isCustom": False, "graph": graph,
                        "outline": describe(validate_agent_graph(graph)),
                        "note": "This agent has no workflow of its own and runs the default graph. "
                                "This is the starter it would begin from if you edit it."}
            try:
                schema = validate_agent_graph(found.graph_config)
            except ValueError as problem:
                # Stored data can be edited by hand; say so, and show it so it can be fixed.
                return _error(f"The stored graph is invalid: {problem}", graph=parse_graph(found.graph_config))
            return {"ok": True, "agent": found.name, "isCustom": True,
                    "graph": json.loads(found.graph_config), "outline": describe(schema)}

        async def check_agent_graph(graph: dict[str, Any]) -> dict[str, Any]:
            try:
                schema = validate_agent_graph(graph)
            except ValueError as problem:
                return _error(str(problem))
            return {"ok": True, "outline": describe(schema)}

        async def set_agent_graph(agent: str, graph: dict[str, Any]) -> dict[str, Any]:
            return await self._save(workspace_uuid, agent, lambda current: graph)

        async def edit_agent_graph(agent: str, operations: list[dict[str, Any]]) -> dict[str, Any]:
            return await self._save(
                workspace_uuid, agent,
                lambda current: apply_edits(current or starter_graph(), operations))

        async def reset_agent_graph(agent: str) -> dict[str, Any]:
            return await self._save(workspace_uuid, agent, lambda current: None)

        async def set_agent_skills(agent: str, skills: list[str]) -> dict[str, Any]:
            names = [name.strip() for name in skills if isinstance(name, str) and name.strip()]
            try:
                async with self.database.session() as session:
                    found, problem = await find_agent(session, agent, workspace_uuid)
                    if found is None:
                        return _error(problem or f"No agent named '{agent}'.")
                    known = {s.name.casefold(): s.name for s in await SkillService(session).snapshots()}
                    unknown = [n for n in names if n.casefold() not in known]
                    if unknown:
                        return _error(
                            f"Unknown skills: {', '.join(unknown)}. Known: {', '.join(sorted(known.values())) or 'none'}.")
                    updated = await AgentDefinitionService(session).update(found.uuid, UpsertAgentRequest(
                        skills_config=json.dumps([known[n.casefold()] for n in names]) if names else None))
            except ValueError as rejected:
                return _error(str(rejected))
            if updated is None:
                return _error(f"No agent named '{agent}'.")
            await self._announce("agent.updated", updated)
            return {"ok": True, "agent": updated.name,
                    "skills": json.loads(updated.skills_config) if updated.skills_config else None}

        handlers: dict[str, tuple[Callable[..., Awaitable[Any]], str]] = {
            "get_agent_graph": (get_agent_graph, (
                "Show an agent's workflow graph (the steps that guide it through its job) as JSON "
                "plus a short outline. `agent` is its name or id. An agent without one runs the "
                "default graph; the starter it would begin from is shown.")),
            "check_agent_graph": (check_agent_graph, (
                "Check a graph for problems without saving it. Returns ok with an outline, or the "
                "reason it is invalid. Use it before set_agent_graph. " + GRAPH_GUIDE)),
            "set_agent_graph": (set_agent_graph, (
                "Replace an agent's whole workflow graph. It is checked first and rejected with the "
                "reason if invalid. Every turn of that agent (chats and triggered runs) then follows "
                "it. Requires user approval. " + GRAPH_GUIDE)),
            "edit_agent_graph": (edit_agent_graph, (
                "Change an agent's workflow graph with a list of operations, applied in order and "
                "all-or-nothing (nothing is saved if the result is invalid). An agent without a graph "
                "starts from the one-step starter. Operations (each has 'op'): "
                "add_node {node}; update_node {id, fields} (id and type cannot change); "
                "remove_node {id} (transitions into it are dropped; the entry node cannot be removed); "
                "set_transitions {id, transitions}; set_entry {id}; "
                "set_meta {description?, max_steps?, graph_id?}. Requires user approval. " + GRAPH_GUIDE)),
            "reset_agent_graph": (reset_agent_graph, (
                "Remove an agent's own workflow so it goes back to the default graph. "
                "Requires user approval.")),
            "set_agent_skills": (set_agent_skills, (
                "Choose which skills an agent works with (names from the skills list). An empty list "
                "makes it inherit the workspace's skills again. Requires user approval.")),
        }
        built: list[Tool[Any]] = []
        for name, (function, description) in handlers.items():
            if name in reserved:
                _LOG.warning("services.agent_graph_tools.AgentGraphTools.tools: %s skipped, name already in use", name)
                continue
            built.append(Tool(function, name=name, description=description,
                              requires_approval=True if name in FORCED_APPROVAL else approval.requires(name)))
        return built

    async def _save(self, workspace_uuid: str | None, agent: str,
                    produce: Callable[[dict[str, Any] | None], dict[str, Any] | None]) -> dict[str, Any]:
        """Load the agent's graph, let ``produce`` build the new one (None resets), validate, store."""
        try:
            async with self.database.session() as session:
                found, problem = await find_agent(session, agent, workspace_uuid)
                if found is None:
                    return _error(problem or f"No agent named '{agent}'.")
                current = parse_graph(found.graph_config) if found.graph_config else None
                new_graph = produce(current)
                if new_graph is None:
                    stored: str | None = None
                    outline = "Back to the default graph."
                else:
                    schema = validate_agent_graph(new_graph)
                    stored, outline = normalize(schema), describe(schema)
                updated = await AgentDefinitionService(session).update(
                    found.uuid, UpsertAgentRequest(graph_config=stored))
        except ValueError as rejected:
            _LOG.info("services.agent_graph_tools.AgentGraphTools._save: rejected: %s", rejected)
            return _error(str(rejected))
        if updated is None:
            return _error(f"No agent named '{agent}'.")
        await self._announce("agent.updated", updated)
        return {"ok": True, "agent": updated.name, "isCustom": stored is not None, "outline": outline}

    async def _announce(self, event: str, agent: AgentDto) -> None:
        if self.publish is not None:
            await self.publish(event, agent_event(agent))
