"""Linked accounts ("connections"): what an agent may use, and credential injection.

The model never sees a credential. It names a connection (``http_request(connection="Jira")``)
and the engine adds the secret to the outgoing request. Three rules keep that safe:

* A credential is only ever sent to the connection's ``allowed_hosts``, over https. Redirects to
  another host are followed without it (see ``tools.web_tools``).
* An agent whose tools config sets ``"connections": "granted"`` can only use the connections it
  was granted, at the granted access (``read``: GET/HEAD and read-only MCP tools; ``write``).
  Everything else (a plain chat, an agent without the flag) may use any active connection, and the
  usual approval policy still applies to the call.
* Secrets live in the encrypted store. They are added through the REST API / Settings, never
  through a model tool, and anything echoed back by a server is redacted from results.
"""

from __future__ import annotations

import base64
import ipaddress
import json
import logging
import re
import time
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlsplit

import httpx
from sqlalchemy import delete, select

from subconscious_engine.storage.models import AgentConnectionGrant, ConnectionRecord, ToolRegistryRecord, utc_now

_LOG = logging.getLogger(__name__)

AUTH_KINDS = ("oauth_mcp", "api_key", "bearer", "basic", "none")
ACCESS_LEVELS = ("read", "write")
READ_METHODS = frozenset({"GET", "HEAD"})
MAX_LABEL = 60
MAX_HOSTS = 20
REFRESH_MARGIN_SECONDS = 60
_HOST_PATTERN = re.compile(r"^(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$")
_HEADER_NAME = re.compile(r"^[A-Za-z0-9-]{1,64}$")
_MIN_REDACTED = 6


class ConnectionProblem(ValueError):
    """A request about a connection that cannot be done; the message is for the model/user."""


def log_problem(problem: BaseException) -> str:
    """Log a refused request and return its message for the model/user."""
    _LOG.info("services.connections: refused: %s", problem)
    return str(problem)


def host_allowed(host: str, patterns: list[str] | tuple[str, ...]) -> bool:
    """``host`` matches an exact name or a ``*.domain`` pattern (subdomains only)."""
    host = host.lower().rstrip(".")
    for pattern in patterns:
        pattern = pattern.lower()
        if pattern.startswith("*."):
            if host.endswith(pattern[1:]) and host != pattern[2:]:
                return True
        elif host == pattern:
            return True
    return False


def normalize_hosts(hosts: list[str] | None, api_base_url: str | None) -> list[str]:
    """Validated, de-duplicated host patterns (the API base URL's host is always included)."""
    found: list[str] = []
    candidates = list(hosts or [])
    if api_base_url:
        base_host = urlsplit(api_base_url).hostname
        if base_host:
            candidates.insert(0, base_host)
    for candidate in candidates:
        value = str(candidate).strip().lower().rstrip(".")
        if not value:
            continue
        try:
            ipaddress.ip_address(value)
        except ValueError:
            _LOG.debug("services.connections.normalize_hosts: %s is a name, not an IP", value, exc_info=True)
        else:
            raise ConnectionProblem("Allowed hosts must be names, not IP addresses.")
        if value == "localhost" or not _HOST_PATTERN.match(value):
            raise ConnectionProblem(f"'{candidate}' is not a valid public host name (use example.com or *.example.com).")
        if value not in found:
            found.append(value)
    if len(found) > MAX_HOSTS:
        raise ConnectionProblem(f"At most {MAX_HOSTS} allowed hosts.")
    return found


@dataclass(slots=True)
class Authorized:
    """A request cleared to carry a credential."""

    url: str
    headers: dict[str, str]
    hosts: list[str]
    redact: list[str] = field(default_factory=list)

    def may_send_to(self, url: str) -> bool:
        parts = urlsplit(url)
        return parts.scheme == "https" and bool(parts.hostname) and host_allowed(parts.hostname, self.hosts)

    def scrub(self, text: str) -> str:
        for secret in self.redact:
            if len(secret) >= _MIN_REDACTED:
                text = text.replace(secret, "[redacted]")
        return text


_SERVICE_PREFIXES = ("api", "mcp", "rest", "www", "app", "gateway")


def derive_website(*urls_or_hosts: str | None) -> str | None:
    """A best-guess home page for a service from its API/MCP host (``api.acme.com`` -> acme.com).

    Used only when the provider is not a known preset; the user can set ``website`` explicitly.
    """
    for value in urls_or_hosts:
        if not value:
            continue
        host = (urlsplit(value).hostname or value).lower().strip(".")
        if host.startswith("*."):
            host = host[2:]
        labels = host.split(".")
        while len(labels) > 2 and labels[0] in _SERVICE_PREFIXES:
            labels = labels[1:]
        if len(labels) >= 2 and _HOST_PATTERN.match(".".join(labels)):
            return "https://" + ".".join(labels)
    return None


class ConnectionService:
    def __init__(self, database: Any, credentials: Any, *, runtime: Any = None,
                 client_factory: Any = None) -> None:
        self.database = database
        self.credentials = credentials
        # The MCP runtime, used to create/remove the MCP server behind an ``oauth_mcp`` connection.
        self.runtime = runtime
        self._client_factory = client_factory or (lambda: httpx.AsyncClient(timeout=20.0))

    # --- lookup ------------------------------------------------------------------------------
    @staticmethod
    async def find(session: Any, ident: str) -> tuple[ConnectionRecord | None, str | None]:
        """Resolve a label or id (case-insensitive); the error names the known connections."""
        wanted = (ident or "").strip().casefold()
        if not wanted:
            return None, "A connection name is required."
        records = list((await session.scalars(select(ConnectionRecord).order_by(ConnectionRecord.id))).all())
        matches = [r for r in records if r.uuid.casefold() == wanted] \
            or [r for r in records if r.label.casefold() == wanted]
        if len(matches) == 1:
            return matches[0], None
        if not matches:
            known = ", ".join(sorted(r.label for r in records)) or "none"
            return None, f"No connection named '{ident}'. Known connections: {known}."
        return None, f"'{ident}' is ambiguous; use the id."

    async def status_of(self, record: ConnectionRecord) -> str:
        if record.status.casefold() != "active":
            return "disabled"
        if record.auth_kind == "none":
            return "ready"
        if record.auth_kind == "oauth_mcp":
            has = bool(record.tool_uuid) and await self.credentials.has_tool_oauth_tokens(record.tool_uuid)
            return "ready" if has else "needs_sign_in"
        return "ready" if (await self.credentials.get_connection_secret(record.uuid)).get("secret") \
            else "needs_credential"

    async def describe(self, session: Any, record: ConnectionRecord) -> dict[str, Any]:
        tool = None
        if record.tool_uuid:
            tool = await session.scalar(select(ToolRegistryRecord).where(ToolRegistryRecord.uuid == record.tool_uuid))
        return {"id": record.uuid, "label": record.label, "provider": record.provider,
                "authKind": record.auth_kind, "status": await self.status_of(record),
                "apiBaseUrl": record.api_base_url, "allowedHosts": json.loads(record.allowed_hosts or "[]"),
                "mcpServer": (tool.alias or tool.name) if tool is not None else None,
                "toolId": record.tool_uuid, "website": record.website,
                # Relative to /api/v1/; the engine fetches and caches the site's icon (never a third party).
                "logoUrl": f"connections/{record.uuid}/logo" if record.website else None,
                "identity": record.identity, "scopes": record.scopes}

    async def list(self) -> list[dict[str, Any]]:
        async with self.database.session() as session:
            records = (await session.scalars(select(ConnectionRecord).order_by(ConnectionRecord.label))).all()
            return [await self.describe(session, record) for record in records]

    # --- create / change / delete ------------------------------------------------------------
    async def create(self, *, label: str, provider: str = "custom", auth_kind: str = "none",
                     api_base_url: str | None = None, allowed_hosts: list[str] | None = None,
                     header_name: str | None = None, tool_uuid: str | None = None,
                     scopes: str | None = None, identity: str | None = None,
                     website: str | None = None) -> dict[str, Any]:
        name = " ".join((label or "").split())
        if website:
            site = urlsplit(website.strip())
            if site.scheme != "https" or not site.hostname or site.username or site.password:
                raise ConnectionProblem("The website must be an https URL without credentials.")
            website = f"https://{site.hostname}"
        else:
            website = derive_website(api_base_url, *(allowed_hosts or []))
        if not name or len(name) > MAX_LABEL:
            raise ConnectionProblem(f"A connection needs a name of 1-{MAX_LABEL} characters.")
        if auth_kind not in AUTH_KINDS:
            raise ConnectionProblem(f"auth_kind must be one of: {', '.join(AUTH_KINDS)}.")
        if api_base_url:
            parts = urlsplit(api_base_url.strip())
            if parts.scheme != "https" or not parts.hostname or parts.username or parts.password:
                raise ConnectionProblem("The API base URL must be an https URL without credentials.")
            api_base_url = api_base_url.strip().rstrip("/")
        hosts = normalize_hosts(allowed_hosts, api_base_url)
        if header_name is not None and not _HEADER_NAME.match(header_name):
            raise ConnectionProblem("header_name may only contain letters, digits and '-'.")
        if auth_kind == "api_key":
            header_name = header_name or "X-API-Key"
        if auth_kind in ("api_key", "bearer", "basic") and not hosts:
            raise ConnectionProblem("Give an API base URL or allowed hosts: a credential is only sent to hosts "
                                    "you list.")
        if auth_kind == "oauth_mcp" and not tool_uuid:
            raise ConnectionProblem("An OAuth connection needs the MCP server it signs in through.")
        async with self.database.session() as session:
            existing, _ = await self.find(session, name)
            if existing is not None:
                raise ConnectionProblem(f"A connection named '{name}' already exists.")
            if tool_uuid and await session.scalar(
                    select(ToolRegistryRecord.id).where(ToolRegistryRecord.uuid == tool_uuid)) is None:
                raise ConnectionProblem("The linked MCP server does not exist.")
            now = utc_now()
            record = ConnectionRecord(
                label=name, provider=(provider or "custom").strip().casefold()[:40] or "custom",
                auth_kind=auth_kind, tool_uuid=tool_uuid, api_base_url=api_base_url, website=website,
                allowed_hosts=json.dumps(hosts), header_name=header_name, identity=identity,
                scopes=scopes, status="active", created_at=now, updated_at=now)
            session.add(record)
            await session.commit()
            return await self.describe(session, record)

    async def create_oauth_mcp(self, *, label: str, provider: str, mcp_url: str | None,
                               api_base_url: str | None = None, allowed_hosts: list[str] | None = None,
                               client_id: str | None = None, scopes: str | None = None,
                               website: str | None = None) -> dict[str, Any]:
        """A connection that signs in through a remote MCP server (OAuth), creating that server's row."""
        from subconscious_engine.api.extra_schemas import UpsertToolRegistryRequest
        from subconscious_engine.services.tool_registry import ToolRegistryService

        parts = urlsplit((mcp_url or "").strip())
        if parts.scheme != "https" or not parts.hostname:
            raise ConnectionProblem("OAuth needs an https MCP server URL (a preset or mcp_url).")
        hosts = list(allowed_hosts or [])
        if parts.hostname not in hosts:
            hosts.append(parts.hostname)
        name = " ".join((label or "").split())
        async with self.database.session() as session:
            existing, _ = await self.find(session, name)
            if existing is not None:
                raise ConnectionProblem(f"A connection named '{name}' already exists.")
            if await session.scalar(select(ToolRegistryRecord.id).where(ToolRegistryRecord.name == name)) is not None:
                raise ConnectionProblem(f"A tool named '{name}' already exists; choose another connection name.")
            dto = await ToolRegistryService(session, self.credentials, self.runtime).create(
                UpsertToolRegistryRequest(
                    name=name, alias=name, description=f"{name} (linked account)", tool_type="mcp",
                    endpoint_url=mcp_url.strip(), auth_type="oauth", oauth_client_id=client_id,
                    oauth_scopes=scopes, status="active"))
        try:
            return await self.create(
                label=name, provider=provider, auth_kind="oauth_mcp", api_base_url=api_base_url,
                allowed_hosts=hosts, tool_uuid=dto.uuid, scopes=scopes, website=website or derive_website(mcp_url))
        except ValueError:
            await self.drop_tool(dto.uuid)
            raise

    async def drop_tool(self, tool_uuid: str | None) -> None:
        """Delete the MCP server row behind a connection (and its stored sign-in)."""
        if not tool_uuid:
            return
        from subconscious_engine.services.tool_registry import ToolRegistryService
        try:
            async with self.database.session() as session:
                await ToolRegistryService(session, self.credentials, self.runtime).delete(tool_uuid)
        except Exception:
            _LOG.warning("services.connections.drop_tool: could not remove MCP server %s", tool_uuid, exc_info=True)

    async def remove(self, ident: str) -> ConnectionRecord:
        """Delete a connection together with its grants, stored credential and MCP server."""
        record = await self.delete(ident)
        await self.drop_tool(record.tool_uuid)
        return record

    async def set_enabled(self, ident: str, enabled: bool) -> dict[str, Any]:
        async with self.database.session() as session:
            record, problem = await self.find(session, ident)
            if record is None:
                raise ConnectionProblem(problem or "Connection not found.")
            record.status = "active" if enabled else "disabled"
            record.updated_at = utc_now()
            await session.commit()
            return await self.describe(session, record)

    async def set_secret(self, ident: str, secret: str, username: str | None = None) -> dict[str, Any]:
        """Store the credential. Called from the REST API / Settings, never from a model tool."""
        async with self.database.session() as session:
            record, problem = await self.find(session, ident)
            if record is None:
                raise ConnectionProblem(problem or "Connection not found.")
            if record.auth_kind not in ("api_key", "bearer", "basic"):
                raise ConnectionProblem("This connection does not use a stored credential.")
            value = (secret or "").strip()
            if not value:
                raise ConnectionProblem("The credential is empty.")
            if record.auth_kind == "basic" and not (username or "").strip():
                raise ConnectionProblem("Basic authentication needs a username.")
            await self.credentials.set_connection_secret(record.uuid, value, (username or "").strip() or None)
            record.updated_at = utc_now()
            await session.commit()
            return await self.describe(session, record)

    async def delete(self, ident: str) -> ConnectionRecord:
        """Remove the connection, its grants and its stored secret (the linked MCP row stays)."""
        async with self.database.session() as session:
            record, problem = await self.find(session, ident)
            if record is None:
                raise ConnectionProblem(problem or "Connection not found.")
            await session.execute(delete(AgentConnectionGrant).where(
                AgentConnectionGrant.connection_uuid == record.uuid))
            await session.delete(record)
            await session.commit()
        await self.credentials.clear_connection_secret(record.uuid)
        return record

    # --- grants ------------------------------------------------------------------------------
    async def grant(self, agent_uuid: str, ident: str, access: str = "read") -> dict[str, Any]:
        if access not in ACCESS_LEVELS:
            raise ConnectionProblem("access must be 'read' or 'write'.")
        async with self.database.session() as session:
            record, problem = await self.find(session, ident)
            if record is None:
                raise ConnectionProblem(problem or "Connection not found.")
            row = await session.scalar(select(AgentConnectionGrant).where(
                AgentConnectionGrant.agent_uuid == agent_uuid,
                AgentConnectionGrant.connection_uuid == record.uuid))
            if row is None:
                session.add(AgentConnectionGrant(agent_uuid=agent_uuid, connection_uuid=record.uuid, access=access))
            else:
                row.access = access
            await session.commit()
            return {"connection": record.label, "id": record.uuid, "access": access}

    async def revoke(self, agent_uuid: str, ident: str) -> str:
        async with self.database.session() as session:
            record, problem = await self.find(session, ident)
            if record is None:
                raise ConnectionProblem(problem or "Connection not found.")
            await session.execute(delete(AgentConnectionGrant).where(
                AgentConnectionGrant.agent_uuid == agent_uuid,
                AgentConnectionGrant.connection_uuid == record.uuid))
            await session.commit()
            return record.label

    async def grants_for_agent(self, agent_uuid: str) -> list[dict[str, Any]]:
        async with self.database.session() as session:
            rows = (await session.execute(
                select(AgentConnectionGrant, ConnectionRecord)
                .join(ConnectionRecord, ConnectionRecord.uuid == AgentConnectionGrant.connection_uuid)
                .where(AgentConnectionGrant.agent_uuid == agent_uuid)
                .order_by(ConnectionRecord.label))).all()
            return [{"connection": record.label, "id": record.uuid, "access": grant.access,
                     "status": await self.status_of(record)} for grant, record in rows]

    async def granted_tools(self, agent_uuid: str) -> dict[str, str]:
        """``{MCP server uuid: access}`` for the active connections an agent was granted."""
        async with self.database.session() as session:
            rows = (await session.execute(
                select(AgentConnectionGrant.access, ConnectionRecord.tool_uuid)
                .join(ConnectionRecord, ConnectionRecord.uuid == AgentConnectionGrant.connection_uuid)
                .where(AgentConnectionGrant.agent_uuid == agent_uuid, ConnectionRecord.status == "active",
                       ConnectionRecord.tool_uuid.is_not(None)))).all()
        granted: dict[str, str] = {}
        for access, tool_uuid in rows:
            if tool_uuid and (granted.get(tool_uuid) != "write"):
                granted[tool_uuid] = access
        return granted

    # --- credential injection ----------------------------------------------------------------
    async def authorize(self, ident: str, url: str, method: str, *, agent_uuid: str | None,
                        restricted: bool) -> Authorized:
        """Clear ``method url`` to carry the connection's credential, or raise ``ConnectionProblem``."""
        verb = (method or "GET").upper()
        async with self.database.session() as session:
            record, problem = await self.find(session, ident)
            if record is None:
                raise ConnectionProblem(problem or "Connection not found.")
            if record.status.casefold() != "active":
                raise ConnectionProblem(f"The connection '{record.label}' is disabled.")
            if restricted:
                grant = await session.scalar(select(AgentConnectionGrant).where(
                    AgentConnectionGrant.agent_uuid == (agent_uuid or ""),
                    AgentConnectionGrant.connection_uuid == record.uuid))
                if grant is None:
                    raise ConnectionProblem(f"This agent was not granted the connection '{record.label}'.")
                if verb not in READ_METHODS and grant.access != "write":
                    raise ConnectionProblem(
                        f"This agent has read-only access to '{record.label}'; {verb} needs write access.")
            snapshot = (record.uuid, record.label, record.auth_kind, record.tool_uuid, record.api_base_url,
                        record.header_name, json.loads(record.allowed_hosts or "[]"))
        uuid, label, kind, tool_uuid, base, header_name, hosts = snapshot
        target = url.strip()
        if target.startswith("/"):
            if not base:
                raise ConnectionProblem(f"'{label}' has no API base URL; pass a full https URL.")
            target = base + target
        parts = urlsplit(target)
        if parts.scheme != "https" or not parts.hostname:
            raise ConnectionProblem("Connections only send credentials over https.")
        if not host_allowed(parts.hostname, hosts):
            raise ConnectionProblem(
                f"'{label}' may only be used with: {', '.join(hosts) or 'no hosts'}. "
                f"'{parts.hostname}' is not one of them.")
        headers, redact = await self._credential_headers(uuid, label, kind, tool_uuid, header_name)
        return Authorized(target, headers, hosts, redact)

    async def _credential_headers(self, uuid: str, label: str, kind: str, tool_uuid: str | None,
                                  header_name: str | None) -> tuple[dict[str, str], list[str]]:
        if kind == "none":
            return {}, []
        if kind == "oauth_mcp":
            token = await self._oauth_access_token(label, tool_uuid)
            return {"Authorization": f"Bearer {token}"}, [token]
        stored = await self.credentials.get_connection_secret(uuid)
        secret = stored.get("secret")
        if not secret:
            raise ConnectionProblem(f"'{label}' has no credential yet. Ask the user to add it in Settings > Connections.")
        if kind == "api_key":
            return {header_name or "X-API-Key": secret}, [secret]
        if kind == "bearer":
            return {"Authorization": f"Bearer {secret}"}, [secret]
        encoded = base64.b64encode(f"{stored.get('username', '')}:{secret}".encode()).decode()
        return {"Authorization": f"Basic {encoded}"}, [secret, encoded]

    async def _oauth_access_token(self, label: str, tool_uuid: str | None) -> str:
        """The signed-in MCP server's access token, refreshed when it is about to expire."""
        if not tool_uuid:
            raise ConnectionProblem(f"'{label}' is not linked to an MCP server.")
        state = await self.credentials.get_tool_oauth(tool_uuid)
        tokens = state.get("tokens")
        if not isinstance(tokens, dict) or not tokens.get("access_token"):
            raise ConnectionProblem(f"'{label}' is not signed in. Ask the user to sign in (sign_in_connection).")
        expires_at = state.get("expires_at")
        if isinstance(expires_at, (int, float)) and expires_at - time.time() < REFRESH_MARGIN_SECONDS:
            tokens = await self._refresh(label, tool_uuid, state, tokens)
        return str(tokens["access_token"])

    async def _refresh(self, label: str, tool_uuid: str, state: dict[str, Any],
                       tokens: dict[str, Any]) -> dict[str, Any]:
        refresh_token = tokens.get("refresh_token")
        endpoint = (state.get("oauth_metadata") or {}).get("token_endpoint")
        client = state.get("client_info") or {}
        client_id = client.get("client_id")
        if not (refresh_token and endpoint and client_id):
            raise ConnectionProblem(f"The sign-in for '{label}' expired. Ask the user to sign in again.")
        form = {"grant_type": "refresh_token", "refresh_token": refresh_token, "client_id": client_id}
        secret = state.get("client_secret") or client.get("client_secret")
        if secret:
            form["client_secret"] = secret
        try:
            async with self._client_factory() as http:
                response = await http.post(str(endpoint), data=form, headers={"Accept": "application/json"})
            response.raise_for_status()
            fresh = response.json()
        except (httpx.HTTPError, ValueError) as error:
            _LOG.warning("services.connections._refresh: refresh for %s failed: %s", label, error)
            raise ConnectionProblem(f"Refreshing the sign-in for '{label}' failed. Ask the user to sign in again.") from error
        if not isinstance(fresh, dict) or not fresh.get("access_token"):
            raise ConnectionProblem(f"Refreshing the sign-in for '{label}' failed. Ask the user to sign in again.")
        merged = {**tokens, **fresh}
        merged.setdefault("refresh_token", refresh_token)
        lifetime = fresh.get("expires_in")
        await self.credentials.patch_tool_oauth(tool_uuid, {
            "tokens": merged,
            "expires_at": time.time() + float(lifetime) if isinstance(lifetime, (int, float)) else None})
        return merged
