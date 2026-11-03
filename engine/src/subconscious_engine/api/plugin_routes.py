"""Plugin library endpoints (``/api/v1/plugins``)."""

from __future__ import annotations

import logging
import mimetypes
from pathlib import Path

from pydantic import ValidationError
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from sqlalchemy import select

from subconscious_engine.api.common import json_response
from subconscious_engine.api.extra_schemas import UpsertPluginRequest
from subconscious_engine.services.plugins import (
    PluginDataService,
    PluginError,
    PluginService,
    parse_manifest,
)
from subconscious_engine.storage.models import PluginRecord

_LOG = logging.getLogger(__name__)


def _install_root(request: Request) -> Path:
    return request.app.state.database.path.parent / "plugins"


def _service(request: Request, session) -> PluginService:
    return PluginService(session, install_root=_install_root(request))


async def _body(request: Request) -> UpsertPluginRequest | Response:
    try:
        return UpsertPluginRequest.model_validate(await request.json())
    except (ValidationError, ValueError):
        _LOG.warning("api.plugin_routes._body: invalid request body", exc_info=True)
        return JSONResponse({"error": "Invalid request body."}, 400)


async def list_plugins(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        return json_response(await _service(request, session).list())


async def get_plugin(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        result = await _service(request, session).get(request.path_params["uuid"])
    return Response(status_code=404) if result is None else json_response(result)


async def create_plugin(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    try:
        async with request.app.state.database.session() as session:
            result = await _service(request, session).create(body)
    except PluginError as error:
        _LOG.warning("api.plugin_routes.create_plugin: rejected: %s", error)
        return JSONResponse({"error": str(error)}, 400)
    return json_response(result, 201, {"Location": f"/api/v1/plugins/{result.uuid}"})


async def update_plugin(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    try:
        async with request.app.state.database.session() as session:
            result = await _service(request, session).update(request.path_params["uuid"], body)
    except PluginError as error:
        _LOG.warning("api.plugin_routes.update_plugin: rejected: %s", error)
        return JSONResponse({"error": str(error)}, 400)
    return Response(status_code=404) if result is None else json_response(result)


async def delete_plugin(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        deleted = await _service(request, session).delete(request.path_params["uuid"])
    return Response(status_code=204 if deleted else 404)


async def plugin_file(request: Request) -> Response:
    """Serve a package file to the sandboxed web view. Local, bearer-gated like every route."""
    relative = request.path_params["path"]
    async with request.app.state.database.session() as session:
        service = _service(request, session)
        row = await session.scalar(
            select(PluginRecord).where(PluginRecord.uuid == request.path_params["uuid"])
        )
        if row is None:
            return Response(status_code=404)
        try:
            data, resolved = service.read_file(row, relative)
        except PluginError as error:
            _LOG.warning("api.plugin_routes.plugin_file: rejected: %s", error)
            return Response(status_code=404)
    media_type = mimetypes.guess_type(resolved.name)[0] or "application/octet-stream"
    return Response(data, media_type=media_type)


async def _storage_plugin(request: Request, session) -> PluginRecord | Response:
    """Load the plugin for a storage call and confirm it may use storage."""
    row = await session.scalar(
        select(PluginRecord).where(PluginRecord.uuid == request.path_params["uuid"])
    )
    if row is None:
        return Response(status_code=404)
    try:
        manifest = parse_manifest(row.manifest) if row.manifest else None
    except PluginError:
        manifest = None
    if manifest is None or manifest.capabilities.get("storage") is not True:
        return JSONResponse({"error": "This plugin cannot use storage."}, 403)
    return row


def _workspace_param(request: Request) -> str | None:
    """The workspace a storage call is scoped to; blank/'global' means global."""
    value = (request.query_params.get("workspace") or "").strip()
    if not value or value.lower() == "global":
        return None
    return value


async def get_plugin_data(request: Request) -> Response:
    key = request.query_params.get("key", "")
    async with request.app.state.database.session() as session:
        row = await _storage_plugin(request, session)
        if isinstance(row, Response):
            return row
        try:
            value = await PluginDataService(session).get(
                row.uuid, key, workspace_uuid=_workspace_param(request)
            )
        except PluginError as error:
            return JSONResponse({"error": str(error)}, 400)
    return json_response({"key": key, "value": value})


async def set_plugin_data(request: Request) -> Response:
    try:
        body = await request.json()
    except ValueError:
        return JSONResponse({"error": "Invalid request body."}, 400)
    if not isinstance(body, dict) or not isinstance(body.get("value"), str):
        return JSONResponse({"error": "A string 'value' is required."}, 400)
    key = request.query_params.get("key", "")
    async with request.app.state.database.session() as session:
        row = await _storage_plugin(request, session)
        if isinstance(row, Response):
            return row
        try:
            await PluginDataService(session).set(
                row.uuid, key, body["value"], workspace_uuid=_workspace_param(request)
            )
        except PluginError as error:
            return JSONResponse({"error": str(error)}, 400)
    return Response(status_code=204)


async def delete_plugin_data(request: Request) -> Response:
    key = request.query_params.get("key", "")
    async with request.app.state.database.session() as session:
        row = await _storage_plugin(request, session)
        if isinstance(row, Response):
            return row
        try:
            removed = await PluginDataService(session).remove(
                row.uuid, key, workspace_uuid=_workspace_param(request)
            )
        except PluginError as error:
            return JSONResponse({"error": str(error)}, 400)
    return Response(status_code=204 if removed else 404)


async def list_plugin_data_keys(request: Request) -> Response:
    all_workspaces = (request.query_params.get("all") or "").strip().lower() in {
        "1", "true", "yes",
    }
    async with request.app.state.database.session() as session:
        row = await _storage_plugin(request, session)
        if isinstance(row, Response):
            return row
        keys = await PluginDataService(session).keys(
            row.uuid,
            workspace_uuid=_workspace_param(request),
            all_workspaces=all_workspaces,
        )
    return json_response({"keys": keys})


def plugin_routes() -> list[Route]:
    return [
        Route("/api/v1/plugins", list_plugins, methods=["GET"]),
        Route("/api/v1/plugins", create_plugin, methods=["POST"]),
        Route("/api/v1/plugins/{uuid}", get_plugin, methods=["GET"]),
        Route("/api/v1/plugins/{uuid}", update_plugin, methods=["PUT"]),
        Route("/api/v1/plugins/{uuid}", delete_plugin, methods=["DELETE"]),
        Route("/api/v1/plugins/{uuid}/file/{path:path}", plugin_file, methods=["GET"]),
        Route("/api/v1/plugins/{uuid}/data", get_plugin_data, methods=["GET"]),
        Route("/api/v1/plugins/{uuid}/data", set_plugin_data, methods=["PUT"]),
        Route("/api/v1/plugins/{uuid}/data", delete_plugin_data, methods=["DELETE"]),
        Route("/api/v1/plugins/{uuid}/data/keys", list_plugin_data_keys, methods=["GET"]),
    ]
