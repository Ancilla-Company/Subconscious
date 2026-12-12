"""Tools that let the assistant give an agent exactly the access it needs, and nothing else.

``create_agent`` makes the profile; these tools set what it may reach:

* ``set_agent_directories``: the workspace sub-directories its knowledge/RAG and filesystem tools may reach.
* ``set_agent_tool_groups``: which built-in tool groups it has (and, by default, that it may only
  use the connections it is granted).
* ``grant_agent_connection`` / ``revoke_agent_connection``: which linked accounts it may use, read or write.
* ``create_agent_trigger`` & co: when it runs on its own (every N minutes, a cron time, or once).
* ``get_agent_access``: one read-only summary of all of the above.

Every tool that changes access forces human approval and can never run unattended
(``NEVER_REMEMBER``); an agent restricted to granted connections is never offered these tools,
so an agent cannot widen its own access. An unattended run can only use a tool the agent's
approval config sets to ``allow`` (tools that always need a person are denied), so tell the user
which operations the agent will need approved in advance.

Failures are returned as ``{"ok": False, "error": ...}`` so the model can react.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable, Collection
from pathlib import Path
from typing import Any

from pydantic_ai import Tool
from sqlalchemy import select

from subconscious_engine.api.extra_schemas import UpsertAgentRequest, UpsertTriggerRequest
from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.rag.scope import ScopeError, WorkspaceAccessScope, normalize_prefix
from subconscious_engine.services.agent_definitions import AgentDefinitionService
from subconscious_engine.services.agent_tools import find_agent
from subconscious_engine.services.connections import (
    ACCESS_LEVELS, ConnectionProblem, ConnectionService, log_problem)
from subconscious_engine.services.trigger_definitions import TriggerDefinitionService
from subconscious_engine.services.trigger_schedule import MIN_INTERVAL_SECONDS, next_fire
from subconscious_engine.tools.filesystem_tools import workspace_root_paths

_LOG = logging.getLogger(__name__)

FORCED_APPROVAL = frozenset({
    "set_agent_directories", "set_agent_tool_groups", "grant_agent_connection", "revoke_agent_connection",
    "create_agent_trigger", "update_agent_trigger", "delete_agent_trigger"})
READ_ONLY = frozenset({"get_agent_access", "list_agent_triggers"})
CONNECTIONS_KEY = "connections"
GRANTED = "granted"


def _error(message: str, **extra: Any) -> dict[str, Any]:
    return {"ok": False, "error": message, **extra}


def _object(raw: str | None) -> dict[str, Any]:
    if not raw:
        return {}
    try:
        value = json.loads(raw)
    except json.JSONDecodeError:
        _LOG.warning("services.agent_access_tools._object: stored configuration is not JSON", exc_info=True)
        return {}
    return value if isinstance(value, dict) else {}


def restricts_connections(tools_config: str | None) -> bool:
    """True when the agent may only use the connections it was granted."""
    return _object(tools_config).get(CONNECTIONS_KEY) == GRANTED


def build_schedule(every_minutes: int | None, cron: str | None, at: str | None, repeat: str | None) -> dict[str, Any]:
    """The trigger ``spec`` for exactly one of the three schedule styles."""
    given = [item for item in (every_minutes, cron, at) if item not in (None, "")]
    if len(given) != 1:
        raise ValueError("Give exactly one of every_minutes, cron or at.")
    if every_minutes is not None:
        if every_minutes * 60 < MIN_INTERVAL_SECONDS:
            raise ValueError("every_minutes must be at least 1.")
        return {"mode": "interval", "seconds": int(every_minutes) * 60}
    if cron:
        return {"mode": "cron", "expr": cron.strip()}
    return {"mode": "at", "iso": str(at), "repeat": (repeat or "none").casefold()}


class AccessTools:
    """Per-engine collaborators; :meth:`tools` builds one turn's set."""

    def __init__(self, app: Any) -> None:
        self.app = app

    @property
    def database(self) -> Any:
        return self.app.state.database

    @property
    def connections(self) -> ConnectionService:
        return self.app.state.connections

    def tools(self, approval: ApprovalConfig, *, workspace_uuid: str | None,
              reserved: Collection[str] = ()) -> list[Tool[Any]]:
        async def agent_row(session: Any, name: str) -> tuple[Any, str | None]:
            found, problem = await find_agent(session, name, workspace_uuid)
            return found, problem

        async def get_agent_access(name: str) -> dict[str, Any]:
            async with self.database.session() as session:
                agent, problem = await agent_row(session, name)
                if agent is None:
                    return _error(problem or f"No agent named '{name}'.")
                triggers = await TriggerDefinitionService(session).list_for_agent(agent.uuid)
                roots = await self._roots(session, workspace_uuid)
            tools_config = _object(agent.tools_config)
            catalog = self.app.state.tool_registry.catalog()
            builtin = tools_config.get("builtin") if isinstance(tools_config.get("builtin"), dict) else {}
            enabled = tools_config.get("builtin_enabled", True) is not False
            groups = {slug: enabled and (builtin.get(slug) or {}).get("enabled", True) is not False
                      for slug in catalog}
            scope = _object(agent.rag_scopes).get("roots")
            return {
                "agent": agent.name, "id": agent.uuid, "enabled": agent.enabled,
                "workspaceRoots": roots,
                "directories": scope if scope is not None else "inherits the workspace's access",
                "toolGroups": groups,
                "connections": {"restrictedToGranted": restricts_connections(agent.tools_config),
                                "granted": await self.connections.grants_for_agent(agent.uuid)},
                "triggers": [self._trigger(item) for item in triggers],
                "approval": _object(agent.approval_config) or "inherits the workspace's",
                "unattendedNote": ("Scheduled runs have no person to approve: a tool only runs there when its "
                                   "operation (or the tool) is set to allow in the agent's approval config. "
                                   "Tools that change app settings never run unattended."),
            }

        async def set_agent_directories(name: str, directories: list[str] | None = None, root: int = 0,
                                        clear: bool = False) -> dict[str, Any]:
            if clear == bool(directories):
                return _error("Pass `directories` (workspace-relative folders) or clear=True, not both and not neither.")
            try:
                async with self.database.session() as session:
                    agent, problem = await agent_row(session, name)
                    if agent is None:
                        return _error(problem or f"No agent named '{name}'.")
                    if clear:
                        rag_scopes = None
                    else:
                        roots = await self._root_paths(session, workspace_uuid)
                        if not 0 <= root < len(roots):
                            return _error(f"root must be between 0 and {len(roots) - 1}." if roots
                                          else "This workspace has no directories.")
                        checked = [self._check_directory(roots[root], item) for item in directories or []]
                        rag_scopes = WorkspaceAccessScope.of({root: checked}).to_json()
                    updated = await AgentDefinitionService(session).update(
                        agent.uuid, UpsertAgentRequest(rag_scopes=rag_scopes))
            except (ValueError, ScopeError) as problem:
                _LOG.info("services.agent_access_tools.set_agent_directories: rejected: %s", problem)
                return _error(log_problem(problem))
            if updated is None:
                return _error(f"No agent named '{name}'.")
            await self._announce("agent.updated", updated)
            return {"ok": True, "agent": updated.name,
                    "directories": None if clear else {"root": root, "folders": checked},
                    "note": "The agent's knowledge search, file context tools and filesystem tools are all "
                            "limited to these folders (relative paths start at the first workspace folder)."}

        async def set_agent_tool_groups(name: str, groups: list[str],
                                        only_granted_connections: bool = True) -> dict[str, Any]:
            catalog = set(self.app.state.tool_registry.catalog())
            unknown = sorted(set(groups) - catalog)
            if unknown:
                return _error(f"Unknown tool groups: {', '.join(unknown)}.", available=sorted(catalog))
            try:
                async with self.database.session() as session:
                    agent, problem = await agent_row(session, name)
                    if agent is None:
                        return _error(problem or f"No agent named '{name}'.")
                    config = _object(agent.tools_config)
                    config["builtin_enabled"] = True
                    builtin = dict(config.get("builtin") or {})
                    for slug in catalog:
                        entry = dict(builtin.get(slug) or {})
                        entry["enabled"] = slug in groups
                        builtin[slug] = entry
                    config["builtin"] = builtin
                    if only_granted_connections:
                        config[CONNECTIONS_KEY] = GRANTED
                    else:
                        config.pop(CONNECTIONS_KEY, None)
                    updated = await AgentDefinitionService(session).update(
                        agent.uuid, UpsertAgentRequest(tools_config=json.dumps(config)))
            except ValueError as problem:
                return _error(log_problem(problem))
            if updated is None:
                return _error(f"No agent named '{name}'.")
            await self._announce("agent.updated", updated)
            return {"ok": True, "agent": updated.name, "enabledGroups": sorted(groups),
                    "restrictedToGrantedConnections": only_granted_connections}

        async def grant_agent_connection(name: str, connection: str, access: str = "read") -> dict[str, Any]:
            if access not in ACCESS_LEVELS:
                return _error("access must be 'read' or 'write'.")
            try:
                async with self.database.session() as session:
                    agent, problem = await agent_row(session, name)
                    if agent is None:
                        return _error(problem or f"No agent named '{name}'.")
                    granted = await self.connections.grant(agent.uuid, connection, access)
                    config = _object(agent.tools_config)
                    if config.get(CONNECTIONS_KEY) != GRANTED:
                        # Least privilege: from now on the agent can only use what it was granted.
                        config[CONNECTIONS_KEY] = GRANTED
                        await AgentDefinitionService(session).update(
                            agent.uuid, UpsertAgentRequest(tools_config=json.dumps(config)))
            except (ConnectionProblem, ValueError) as problem:
                return _error(log_problem(problem))
            return {"ok": True, "agent": agent.name, **granted, "restrictedToGrantedConnections": True}

        async def revoke_agent_connection(name: str, connection: str) -> dict[str, Any]:
            try:
                async with self.database.session() as session:
                    agent, problem = await agent_row(session, name)
                    if agent is None:
                        return _error(problem or f"No agent named '{name}'.")
                label = await self.connections.revoke(agent.uuid, connection)
            except ConnectionProblem as problem:
                return _error(log_problem(problem))
            return {"ok": True, "agent": agent.name, "revoked": label}

        async def list_agent_triggers(name: str) -> list[dict[str, Any]] | dict[str, Any]:
            async with self.database.session() as session:
                agent, problem = await agent_row(session, name)
                if agent is None:
                    return _error(problem or f"No agent named '{name}'.")
                return [self._trigger(item) for item in await TriggerDefinitionService(session).list_for_agent(agent.uuid)]

        async def create_agent_trigger(name: str, prompt: str, trigger_name: str | None = None,
                                       every_minutes: int | None = None, cron: str | None = None,
                                       at: str | None = None, repeat: str | None = None) -> dict[str, Any]:
            try:
                spec = build_schedule(every_minutes, cron, at, repeat)
                if next_fire(spec) is None:
                    return _error("That schedule never fires (check the cron expression or the time).")
                async with self.database.session() as session:
                    agent, problem = await agent_row(session, name)
                    if agent is None:
                        return _error(problem or f"No agent named '{name}'.")
                    created = await TriggerDefinitionService(session).create(agent.uuid, UpsertTriggerRequest(
                        name=trigger_name, kind="schedule", spec=json.dumps(spec), prompt=prompt,
                        workspace_uuid=workspace_uuid))
            except ValueError as problem:
                return _error(log_problem(problem))
            await self._changed("trigger.created", created)
            return {"ok": True, **self._trigger(created), "note": (
                "Times are UTC. Each run is unattended: only tools set to allow run, others are denied.")}

        async def update_agent_trigger(trigger: str, trigger_name: str | None = None, prompt: str | None = None,
                                       every_minutes: int | None = None, cron: str | None = None,
                                       at: str | None = None, repeat: str | None = None,
                                       enabled: bool | None = None) -> dict[str, Any]:
            fields: dict[str, Any] = {}
            try:
                if any(item not in (None, "") for item in (every_minutes, cron, at)):
                    spec = build_schedule(every_minutes, cron, at, repeat)
                    if next_fire(spec) is None:
                        return _error("That schedule never fires (check the cron expression or the time).")
                    fields["spec"] = json.dumps(spec)
                for key, value in (("name", trigger_name), ("prompt", prompt), ("enabled", enabled)):
                    if value is not None:
                        fields[key] = value
                if not fields:
                    return _error("Nothing to change.")
                async with self.database.session() as session:
                    updated = await TriggerDefinitionService(session).update(
                        await self._trigger_id(session, trigger), UpsertTriggerRequest(**fields))
            except ValueError as problem:
                return _error(log_problem(problem))
            if updated is None:
                return _error(f"No trigger '{trigger}'.")
            await self._changed("trigger.updated", updated)
            return {"ok": True, **self._trigger(updated)}

        async def delete_agent_trigger(trigger: str) -> dict[str, Any]:
            try:
                async with self.database.session() as session:
                    service = TriggerDefinitionService(session)
                    identifier = await self._trigger_id(session, trigger)
                    existing = await service.get(identifier)
                    if existing is None or not await service.delete(identifier):
                        return _error(f"No trigger '{trigger}'.")
            except ValueError as problem:
                return _error(log_problem(problem))
            await self._changed("trigger.deleted", existing)
            return {"ok": True, "removed": existing.name or existing.uuid}

        handlers: dict[str, tuple[Callable[..., Awaitable[Any]], str]] = {
            "get_agent_access": (get_agent_access, (
                "Show everything one agent can reach: folders, tool groups, linked accounts (with read/write "
                "access) and triggers, plus how its approvals work when it runs alone. `name` is its name or id.")),
            "set_agent_directories": (set_agent_directories, (
                "Limit an agent's knowledge search and file tools to workspace sub-directories, e.g. "
                "directories=['business/policies'] "
                "(relative to the workspace folder `root`, default 0). clear=True removes the limit. It can only "
                "narrow what the workspace allows. Requires user approval.")),
            "set_agent_tool_groups": (set_agent_tool_groups, (
                "Choose the built-in tool groups an agent has: only the groups listed are enabled (see "
                "get_agent_access for names; e.g. leave out 'filesystem' and 'web' unless needed). By default it "
                "also limits the agent to the connections granted to it. Requires user approval.")),
            "grant_agent_connection": (grant_agent_connection, (
                "Let an agent use a linked account. access='read' allows GET/HEAD requests and read-only MCP tools; "
                "'write' allows everything. Grant the least it needs. The agent is then limited to granted "
                "connections. Requires user approval.")),
            "revoke_agent_connection": (revoke_agent_connection, "Take a linked account away from an agent. Requires user approval."),
            "list_agent_triggers": (list_agent_triggers, "List when an agent runs on its own."),
            "create_agent_trigger": (create_agent_trigger, (
                "Make an agent run by itself with `prompt` as its task. Give exactly one schedule: "
                "every_minutes (e.g. 15), cron ('m h dom mon dow', UTC, e.g. '0 9 * * 1-5') or at (ISO time, "
                "optionally repeat='daily'|'weekly'). Runs are unattended: tools only run if allowed in the agent's "
                "approval config. Requires user approval.")),
            "update_agent_trigger": (update_agent_trigger, (
                "Change a trigger (by id from list_agent_triggers): its name, prompt, schedule or enabled flag. "
                "Requires user approval.")),
            "delete_agent_trigger": (delete_agent_trigger, "Delete a trigger. Requires user approval."),
        }
        built: list[Tool[Any]] = []
        for tool_name, (function, description) in handlers.items():
            if tool_name in reserved:
                _LOG.warning("services.agent_access_tools.AccessTools.tools: %s skipped, name already in use", tool_name)
                continue
            built.append(Tool(function, name=tool_name, description=description,
                              requires_approval=True if tool_name in FORCED_APPROVAL else approval.requires(tool_name)))
        return built

    # --- helpers -----------------------------------------------------------------------------
    @staticmethod
    def _trigger(trigger: Any) -> dict[str, Any]:
        return {"id": trigger.uuid, "name": trigger.name, "kind": trigger.kind, "schedule": _object(trigger.spec),
                "prompt": trigger.prompt, "enabled": trigger.enabled,
                "nextRunUtc": trigger.next_fire_at.isoformat() if trigger.next_fire_at else None,
                "lastStatus": trigger.last_status}

    @staticmethod
    async def _trigger_id(session: Any, wanted: str) -> str:
        """Accept a trigger id or an unambiguous trigger name."""
        key = (wanted or "").strip().casefold()
        if not key:
            raise ValueError("A trigger id is required.")
        from subconscious_engine.storage.models import TriggerRecord
        rows = (await session.scalars(select(TriggerRecord))).all()
        matches = [r for r in rows if r.uuid.casefold() == key] or [r for r in rows if (r.name or "").casefold() == key]
        if len(matches) != 1:
            raise ValueError(f"No single trigger matches '{wanted}'; use its id from list_agent_triggers.")
        return matches[0].uuid

    @staticmethod
    async def _root_paths(session: Any, workspace_uuid: str | None) -> list[str]:
        return await workspace_root_paths(session, workspace_uuid)

    async def _roots(self, session: Any, workspace_uuid: str | None) -> list[dict[str, Any]]:
        return [{"root": index, "path": path}
                for index, path in enumerate(await self._root_paths(session, workspace_uuid))]

    @staticmethod
    def _check_directory(root: str, relative: str) -> str:
        """The canonical workspace-relative folder, which must exist under ``root``."""
        clean = normalize_prefix(relative)
        if clean == "":
            raise ValueError("Give a sub-directory; the whole workspace is already the default.")
        base = Path(root).resolve()
        target = (base / clean).resolve()
        if base not in target.parents or not target.is_dir():
            raise ValueError(f"'{relative}' is not an existing folder inside the workspace.")
        return clean

    async def _announce(self, event: str, agent: Any) -> None:
        publish = getattr(self.app.state, "publish_agent_event", None)
        if publish is not None:
            await publish(event, {"agentId": agent.uuid, "name": agent.name})

    async def _changed(self, event: str, trigger: Any) -> None:
        publish = getattr(self.app.state, "publish_agent_event", None)
        if publish is not None:
            await publish(event, {"triggerId": trigger.uuid, "agentId": trigger.agent_uuid, "kind": trigger.kind,
                                  "enabled": trigger.enabled})
        worker = getattr(self.app.state, "trigger_worker", None)
        if worker is not None:
            worker.notify_changed()
