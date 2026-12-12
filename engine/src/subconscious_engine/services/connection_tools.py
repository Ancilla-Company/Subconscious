"""Tools that let the assistant find, add and remove linked accounts ("connections").

Security model (mirrors ``tool_management``):

* Adding, removing and signing in always need a person (``FORCED_APPROVAL``), whatever the
  approval config says, and an unattended run can never use them (``NEVER_REMEMBER``).
* Secrets never pass through the model. ``add_connection`` creates the connection and, for API
  keys, tokens and passwords, leaves it in ``needs_credential``: the user types the secret in
  Settings > Connections (REST ``PUT /api/v1/connections/{id}/secret``). Listings show status, never values.
* A credential is only ever sent to the connection's allowed hosts (see ``services.connections``).
* An agent restricted to granted connections only gets ``list_connections`` (its own grants), so
  it cannot widen its own access.

Failures are returned as ``{"ok": False, "error": ...}`` so the model can react.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable, Collection
from typing import Any

import httpx
from pydantic_ai import Tool

from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.configuration import ModelConfigurationStoreError
from subconscious_engine.services.configured_tools import ConfiguredRow
from subconscious_engine.services.connection_presets import PRESETS, preset_for, search_presets
from subconscious_engine.services.connections import (
    AUTH_KINDS, ConnectionProblem, ConnectionService, log_problem)
from subconscious_engine.storage.models import ToolRegistryRecord

from sqlalchemy import select

_LOG = logging.getLogger(__name__)

FORCED_APPROVAL = frozenset({"add_connection", "remove_connection", "sign_in_connection",
                              "request_connection_credential"})
READ_ONLY = frozenset({"list_connections", "search_connection_providers"})
SECRET_NOTE = ("The credential is not set yet. Call request_connection_credential: the user types it into "
               "a private form (or Settings > Connections) that you never see. Never ask them to paste it "
               "into the chat.")
MAX_REGISTRY_RESULTS = 8
OAUTH_KIND = "oauth"


def _error(message: str, **extra: Any) -> dict[str, Any]:
    return {"ok": False, "error": message, **extra}


class ConnectionTools:
    """Per-engine collaborators; :meth:`tools` builds one turn's set."""

    def __init__(self, database: Any, credentials: Any, connections: ConnectionService, runtime: Any,
                 broker: Any, registry: Callable[[], Any] | None = None,
                 credential_broker: Any = None) -> None:
        self.database = database
        self.credentials = credentials
        self.connections = connections
        self.runtime = runtime
        self.broker = broker
        self._registry = registry
        self.credential_broker = credential_broker

    def tools(self, approval: ApprovalConfig, *, agent_uuid: str | None = None, restricted: bool = False,
              reserved: Collection[str] = ()) -> list[Tool[Any]]:
        async def list_connections() -> list[dict[str, Any]] | dict[str, Any]:
            try:
                listed = await self.connections.list()
                if not restricted:
                    return listed
                allowed = {item["id"]: item["access"] for item in await self.connections.grants_for_agent(agent_uuid or "")}
                return [{**item, "access": allowed[item["id"]]} for item in listed if item["id"] in allowed]
            except ModelConfigurationStoreError as problem:
                _LOG.warning("services.connection_tools.list_connections: credential store unavailable", exc_info=True)
                return _error(log_problem(problem))

        handlers: dict[str, tuple[Callable[..., Awaitable[Any]], str]] = {
            "list_connections": (list_connections, (
                "List the linked accounts you can use (name, provider, status, API base URL, allowed hosts). "
                "Status: ready, needs_sign_in, needs_credential or disabled. Credentials are never shown. "
                "Use a connection's name as `connection` in http_request, or call its MCP tools directly.")),
        }
        if not restricted:
            handlers.update({
                "search_connection_providers": (self.search_connection_providers, (
                    "Find a service to link: known providers (Jira, GitHub, Linear, Notion...) and the MCP "
                    "registries. Results say how to connect: an MCP server URL (best), an API base URL, or "
                    "neither (then the browser tools are the only way). Nothing is added by searching.")),
                "add_connection": (self.add_connection, (
                    "Link an account. Prefer an MCP server: pass `provider` (a preset key) or `mcp_url` with "
                    "auth='oauth', then call sign_in_connection. Otherwise use the service's REST API: give "
                    "`api_base_url` (https) and auth='api_key', 'bearer' or 'basic', then call "
                    "request_connection_credential so the user enters the credential in a private form. "
                    "`allowed_hosts` are the only hosts the credential may reach. Confirm the service and URLs "
                    "with the user first. Requires user approval.")),
                "request_connection_credential": (self.request_connection_credential, (
                    "Ask the user for the API key, token or password of a connection. A private form appears in "
                    "the chat and the value goes straight to the engine, never to you, and this call waits (up "
                    "to ten minutes) and reports only whether it was stored. Tell the user to use that form "
                    "and never to type the secret into the chat. Requires user approval.")),
                "remove_connection": (self.remove_connection, (
                    "Delete a linked account: its stored credential, its agent grants and its MCP server. "
                    "Requires user approval.")),
                "sign_in_connection": (self.sign_in_connection, (
                    "Sign in to an OAuth connection. The chat shows a 'Sign in' card and this call waits (up "
                    "to ten minutes) for the user to finish in their browser. Requires user approval.")),
            })
        built: list[Tool[Any]] = []
        for name, (function, description) in handlers.items():
            if name in reserved:
                _LOG.warning("services.connection_tools.ConnectionTools.tools: %s skipped, name already in use", name)
                continue
            built.append(Tool(function, name=name, description=description,
                              requires_approval=True if name in FORCED_APPROVAL else approval.requires(name)))
        return built

    # --- discovery ---------------------------------------------------------------------------
    async def search_connection_providers(self, query: str, include_registries: bool = True) -> dict[str, Any]:
        """Search known providers and the MCP registries for a service.

        Args:
            query: What to find, e.g. "jira" or "email".
            include_registries: Also search the configured MCP registries (needs the network).
        """
        presets = [preset.to_json() for preset in search_presets(query)]
        registries: list[dict[str, Any]] = []
        problems: list[str] = []
        registry = self._registry() if self._registry is not None else None
        if include_registries and registry is not None and query.strip():
            for endpoint in registry.config.registries:
                if not endpoint.enabled:
                    continue
                try:
                    found = await registry.search(query, endpoint.id, MAX_REGISTRY_RESULTS)
                except (httpx.HTTPError, KeyError, ValueError) as problem:
                    _LOG.info("services.connection_tools.search: registry %s failed: %s", endpoint.id, problem)
                    problems.append(f"{endpoint.id}: {problem or problem.__class__.__name__}")
                    continue
                registries.extend(found)
        result: dict[str, Any] = {"providers": presets, "registryServers": registries}
        if problems:
            result["registryErrors"] = problems
        if not presets and not registries:
            result["note"] = ("No MCP server found. Look for the service's REST API documentation and use "
                              "add_connection with api_base_url, or fall back to the browser tools.")
        return result

    # --- add / remove / sign in --------------------------------------------------------------
    async def add_connection(
        self, label: str, provider: str | None = None, mcp_url: str | None = None, auth: str = "oauth",
        api_base_url: str | None = None, allowed_hosts: list[str] | None = None,
        header_name: str | None = None, oauth_client_id: str | None = None,
        oauth_scopes: str | None = None, website: str | None = None,
    ) -> dict[str, Any]:
        """Link an account.

        Args:
            label: Short unique name, e.g. "Work Jira".
            provider: A preset key from search_connection_providers (atlassian, github, linear, notion).
            mcp_url: HTTPS endpoint of the provider's remote MCP server (overrides the preset's).
            auth: "oauth" (browser sign-in through the MCP server), "api_key", "bearer", "basic" or "none".
            api_base_url: HTTPS base of the REST API, used with http_request.
            allowed_hosts: Hosts the credential may be sent to (the API base URL's host is included).
            header_name: Header for auth="api_key" (default X-API-Key).
            oauth_client_id: Pre-registered OAuth client id, only if the provider requires one.
            oauth_scopes: Space separated OAuth scopes, only if the provider requires specific ones.
            website: The service's home page (https), whose icon is shown as its logo. Optional.
        """
        mode = (auth or "oauth").strip().casefold()
        if mode not in {OAUTH_KIND, *AUTH_KINDS}:
            return _error("auth must be one of: oauth, api_key, bearer, basic, none.")
        preset = preset_for(provider) if provider else None
        if provider and preset is None:
            known = ", ".join(item.key for item in PRESETS)
            return _error(f"Unknown provider '{provider}'. Known presets: {known}. Use mcp_url / api_base_url for others.")
        base = api_base_url or (preset.api_base_url if preset else None)
        hosts = list(allowed_hosts or [])
        if preset is not None:
            hosts.extend(host for host in preset.allowed_hosts if host not in hosts)
        key = preset.key if preset else "custom"
        site = website or (preset.website if preset else None)
        try:
            if mode in {OAUTH_KIND, "oauth_mcp"}:
                created = await self.connections.create_oauth_mcp(
                    label=label, provider=key, mcp_url=mcp_url or (preset.mcp_url if preset else None),
                    api_base_url=base, allowed_hosts=hosts, client_id=oauth_client_id, scopes=oauth_scopes,
                    website=site)
                created["next"] = "Call sign_in_connection so the user can sign in."
            else:
                created = await self.connections.create(
                    label=label, provider=key, auth_kind=mode, api_base_url=base, allowed_hosts=hosts,
                    header_name=header_name, website=site)
                if mode != "none":
                    created["next"] = SECRET_NOTE
        except ValueError as problem:  # ConnectionProblem and validation errors
            return _error(log_problem(problem))
        except ModelConfigurationStoreError as problem:
            _LOG.warning("services.connection_tools.add_connection: credential store unavailable", exc_info=True)
            return _error(log_problem(problem))
        created["ok"] = True
        return created

    async def remove_connection(self, name: str) -> dict[str, Any]:
        """Delete a linked account and everything stored for it.

        Args:
            name: The connection's name or id.
        """
        try:
            record = await self.connections.remove(name)
        except ConnectionProblem as problem:
            return _error(log_problem(problem))
        if self.credential_broker is not None:
            await self.credential_broker.cancel_for_connection(record.uuid)
        return {"ok": True, "removed": record.label}

    async def request_connection_credential(self, name: str) -> dict[str, Any]:
        """Show the user a private form for a connection's credential and wait for them to submit it.

        The value goes from the form to the engine; this tool only learns whether it was stored.

        Args:
            name: The connection's name or id.
        """
        if self.credential_broker is None:
            return _error("Credential requests are unavailable here.")
        async with self.database.session() as session:
            record, problem = await self.connections.find(session, name)
        if record is None:
            return _error(problem or "Connection not found.")
        if record.auth_kind not in ("api_key", "bearer", "basic"):
            return _error(f"'{record.label}' does not use a stored credential"
                          + (" (use sign_in_connection)." if record.auth_kind == "oauth_mcp" else "."))
        if record.status.casefold() != "active":
            return _error(f"'{record.label}' is disabled.")
        pending = await self.credential_broker.request(
            connection_uuid=record.uuid, label=record.label, auth_kind=record.auth_kind,
            website=record.website, logo_url=f"connections/{record.uuid}/logo" if record.website else None)
        outcome = await self.credential_broker.wait(pending)  # cancels the form if the turn is stopped
        if outcome == "stored":
            return {"ok": True, "stored": True,
                    "note": "The user entered the credential privately; you cannot read it. It is now used "
                            "automatically when you pass this connection."}
        return {"ok": False, "stored": False, "status": outcome,
                "error": "The user did not provide the credential in time." if outcome == "expired"
                else "The user cancelled the credential request."}
    async def sign_in_connection(self, name: str) -> dict[str, Any]:
        """Run the OAuth sign-in of a connection and wait until the user finishes it.

        Args:
            name: The connection's name or id.
        """
        async with self.database.session() as session:
            record, problem = await self.connections.find(session, name)
        if record is None:
            return _error(problem or "Connection not found.")
        if record.auth_kind != "oauth_mcp" or not record.tool_uuid:
            return _error(f"'{record.label}' does not use a browser sign-in.")
        async with self.database.session() as session:
            tool = await session.scalar(select(ToolRegistryRecord).where(ToolRegistryRecord.uuid == record.tool_uuid))
        if tool is None or not ConfiguredRow.from_record(tool).is_oauth:
            return _error(f"The MCP server of '{record.label}' is missing or no longer uses OAuth.")
        flow = self.runtime.start_authorization(record.tool_uuid)
        try:
            outcome = await asyncio.shield(flow)
        except asyncio.CancelledError:
            await self.broker.cancel_for_tool(record.tool_uuid)
            raise
        if outcome.get("ok"):
            return {"connected": True, "tools": (outcome.get("tools") or [])[:40],
                    "note": "These tools become available on the user's next message."}
        return {"connected": False, "error": outcome.get("error") or "Sign-in failed."}
