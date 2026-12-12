"""Linked-account endpoints (``/api/v1/connections``, ``/api/v1/credentials``).

This is the only way a credential enters the engine besides the chat's credential form, which also
ends here: ``PUT /api/v1/connections/{id}/secret`` and ``POST /api/v1/credentials/{id}/submit`` store
the value in the encrypted store and answer with a status, never the value. Model tools can create
and remove connections and ask the user for a credential, but cannot set or read a secret.
"""

import logging
from typing import Any

from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.api.oauth_routes import start_sign_in
from subconscious_engine.configuration import ModelConfigurationStoreError
from subconscious_engine.services.connection_presets import PRESETS, preset_for, search_presets
from subconscious_engine.services.connections import ConnectionProblem, ConnectionService
from subconscious_engine.services.credential_requests import CredentialBroker, CredentialRequestError

_LOG = logging.getLogger(__name__)
LOGO_CACHE = "private, max-age=86400"


def _service(request: Request) -> ConnectionService:
    return request.app.state.connections


def _broker(request: Request) -> CredentialBroker | None:
    broker = getattr(request.app.state, "credential_broker", None)
    return broker if isinstance(broker, CredentialBroker) else None


async def _body(request: Request) -> dict[str, Any] | Response:
    try:
        value = await request.json()
    except ValueError:
        _LOG.warning("api.connection_routes._body: invalid JSON", exc_info=True)
        return JSONResponse({"error": "Invalid request body."}, 400)
    if not isinstance(value, dict):
        return JSONResponse({"error": "The body must be a JSON object."}, 400)
    return value


def log_rejected(error: Exception, status: int = 400) -> Response:
    _LOG.info("api.connection_routes: rejected: %s", error)
    return JSONResponse({"error": str(error)}, status)


async def list_connections(request: Request) -> Response:
    try:
        return JSONResponse(await _service(request).list())
    except ModelConfigurationStoreError as error:
        _LOG.warning("api.connection_routes.list_connections: credential store unavailable", exc_info=True)
        return JSONResponse({"error": str(error)}, 503)


async def create_connection(request: Request) -> Response:
    """Create a connection. ``authKind: "oauth_mcp"`` also creates the MCP server it signs in through
    (``mcpUrl``, or the preset's); ``provider`` may name a preset that fills in URLs and hosts."""
    body = await _body(request)
    if isinstance(body, Response):
        return body
    preset = preset_for(body.get("provider"))
    kind = str(body.get("authKind") or "none")
    base = body.get("apiBaseUrl") or (preset.api_base_url if preset else None)
    hosts = list(body.get("allowedHosts") or [])
    if preset is not None:
        hosts.extend(host for host in preset.allowed_hosts if host not in hosts)
    provider = preset.key if preset else str(body.get("provider") or "custom")
    website = body.get("website") or (preset.website if preset else None)
    try:
        if kind == "oauth_mcp":
            created = await _service(request).create_oauth_mcp(
                label=str(body.get("label") or ""), provider=provider,
                mcp_url=body.get("mcpUrl") or (preset.mcp_url if preset else None), api_base_url=base,
                allowed_hosts=hosts, client_id=body.get("oauthClientId"), scopes=body.get("scopes"),
                website=website)
        else:
            created = await _service(request).create(
                label=str(body.get("label") or ""), provider=provider, auth_kind=kind, api_base_url=base,
                allowed_hosts=hosts, header_name=body.get("headerName"), scopes=body.get("scopes"),
                identity=body.get("identity"), website=website)
    except ConnectionProblem as error:
        return log_rejected(error)
    except ModelConfigurationStoreError as error:
        _LOG.warning("api.connection_routes.create_connection: credential store unavailable", exc_info=True)
        return JSONResponse({"error": str(error)}, 503)
    return JSONResponse(created, 201)


async def delete_connection(request: Request) -> Response:
    try:
        await _service(request).remove(request.path_params["ident"])
    except ConnectionProblem as error:
        return log_rejected(error, 404)
    return Response(status_code=204)


async def set_secret(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    try:
        described = await _service(request).set_secret(
            request.path_params["ident"], str(body.get("secret") or ""), body.get("username"))
    except ConnectionProblem as error:
        return log_rejected(error)
    except ModelConfigurationStoreError as error:
        _LOG.warning("api.connection_routes.set_secret: credential store unavailable", exc_info=True)
        return JSONResponse({"error": str(error)}, 503)
    return JSONResponse(described)


async def set_enabled(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    if not isinstance(body.get("enabled"), bool):
        return JSONResponse({"error": "enabled must be true or false."}, 400)
    try:
        return JSONResponse(await _service(request).set_enabled(request.path_params["ident"], body["enabled"]))
    except ConnectionProblem as error:
        return log_rejected(error)


async def _oauth_tool_row(request: Request) -> Any:
    """The MCP row behind an OAuth connection, or an error response."""
    service = _service(request)
    async with request.app.state.database.session() as session:
        record, problem = await service.find(session, request.path_params["ident"])
    if record is None:
        return JSONResponse({"error": problem or "Connection not found."}, 404)
    if record.auth_kind != "oauth_mcp" or not record.tool_uuid:
        return JSONResponse({"error": "This connection does not use a browser sign-in."}, 400)
    row = await request.app.state.configured_tools.get_row(record.tool_uuid)
    if row is None or not row.is_oauth:
        return JSONResponse({"error": "The MCP server of this connection is missing."}, 400)
    return row


async def sign_in(request: Request) -> Response:
    """Start the browser sign-in; the ``oauth.request`` frame then shows the card on every client."""
    row = await _oauth_tool_row(request)
    return row if isinstance(row, Response) else await start_sign_in(request, row)


async def sign_out(request: Request) -> Response:
    row = await _oauth_tool_row(request)
    if isinstance(row, Response):
        return row
    await request.app.state.configured_tools.forget_oauth(row.uuid)
    return Response(status_code=204)


async def logo(request: Request) -> Response:
    service = _service(request)
    async with request.app.state.database.session() as session:
        record, _ = await service.find(session, request.path_params["ident"])
    if record is None or not record.website:
        return Response(status_code=404)
    found = await request.app.state.connection_logos.logo(record.website)
    if found is None:
        return Response(status_code=404, headers={"Cache-Control": "private, max-age=3600"})
    return Response(found.data, media_type=found.media_type,
                    headers={"Cache-Control": LOGO_CACHE, "X-Content-Type-Options": "nosniff"})


async def list_grants(request: Request) -> Response:
    return JSONResponse(await _service(request).grants_for_agent(request.path_params["uuid"]))


async def put_grant(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    try:
        granted = await _service(request).grant(
            request.path_params["uuid"], request.path_params["ident"], str(body.get("access") or "read"))
    except ConnectionProblem as error:
        return log_rejected(error)
    return JSONResponse(granted)


async def delete_grant(request: Request) -> Response:
    try:
        await _service(request).revoke(request.path_params["uuid"], request.path_params["ident"])
    except ConnectionProblem as error:
        return log_rejected(error, 404)
    return Response(status_code=204)


async def providers(request: Request) -> Response:
    query = request.query_params.get("q", "")
    found = search_presets(query) if query.strip() else list(PRESETS)
    return JSONResponse([preset.to_json() for preset in found])


# --- credential requests started by the assistant (the chat form) ----------------------------
async def list_pending_credentials(request: Request) -> Response:
    broker = _broker(request)
    return JSONResponse(await broker.pending_json() if broker is not None else [])


async def submit_credential(request: Request) -> Response:
    """The user's form lands here. The value is stored encrypted and never returned or logged."""
    broker = _broker(request)
    if broker is None:
        return JSONResponse({"error": "Credential requests are unavailable."}, 404)
    body = await _body(request)
    if isinstance(body, Response):
        return body
    service = _service(request)

    async def store(connection_uuid: str, secret: str, username: str | None) -> None:
        await service.set_secret(connection_uuid, secret, username)

    try:
        pending = await broker.submit(
            request.path_params["request_id"], str(body.get("secret") or ""), body.get("username"), store)
    except KeyError:
        _LOG.info("api.connection_routes.submit_credential: unknown or expired request")
        return JSONResponse({"error": "This request is unknown, has expired, or was already answered."}, 404)
    except CredentialRequestError as error:
        return log_rejected(error)
    except ModelConfigurationStoreError as error:
        _LOG.warning("api.connection_routes.submit_credential: credential store unavailable", exc_info=True)
        return JSONResponse({"error": str(error)}, 503)
    return JSONResponse({"status": pending.status})


async def cancel_credential(request: Request) -> Response:
    broker = _broker(request)
    if broker is not None:
        await broker.cancel(request.path_params["request_id"])
    return Response(status_code=204)


def connection_routes() -> list[Route]:
    base = "/api/v1/connections"
    return [Route(base, list_connections, methods=["GET"]),
            Route(base, create_connection, methods=["POST"]),
            Route("/api/v1/connection-providers", providers, methods=["GET"]),
            Route(base + "/{ident}", delete_connection, methods=["DELETE"]),
            Route(base + "/{ident}/secret", set_secret, methods=["PUT"]),
            Route(base + "/{ident}/enabled", set_enabled, methods=["PUT"]),
            Route(base + "/{ident}/sign-in", sign_in, methods=["POST"]),
            Route(base + "/{ident}/sign-in", sign_out, methods=["DELETE"]),
            Route(base + "/{ident}/logo", logo, methods=["GET"]),
            Route("/api/v1/credentials/pending", list_pending_credentials, methods=["GET"]),
            Route("/api/v1/credentials/{request_id}/submit", submit_credential, methods=["POST"]),
            Route("/api/v1/credentials/{request_id}/cancel", cancel_credential, methods=["POST"]),
            Route("/api/v1/agents/{uuid}/connections", list_grants, methods=["GET"]),
            Route("/api/v1/agents/{uuid}/connections/{ident}", put_grant, methods=["PUT"]),
            Route("/api/v1/agents/{uuid}/connections/{ident}", delete_grant, methods=["DELETE"])]
