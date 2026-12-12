"""Workspace knowledge routes: file-tree catalog, BM25 search, graph, and on-demand indexing.

These routes are called by the user's own authenticated clients, so the only scope they obey is
the workspace's own ``rag_scopes`` policy, which the service applies to every call. Agents and
hive peers reach the same service through tools and carry their own narrower scope.
"""

import logging
from typing import Any

from pydantic import ValidationError
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.api.common import json_response
from subconscious_engine.api.extra_schemas import (
    RagGraphRequest, RagIndexFilesRequest, RagInspectRequest, RagSearchRequest,
)
from subconscious_engine.services.rag_service import RagServiceError

_LOG = logging.getLogger(__name__)
_BAD_BODY = "Invalid request body."


def _failure(error: RagServiceError) -> JSONResponse:
    return JSONResponse({"error": str(error)}, error.status_code)


async def _body(request: Request, model: Any) -> Any:
    """The validated request body, or ``None`` when it is malformed."""
    try:
        return model.model_validate(await request.json())
    except (ValidationError, ValueError):
        _LOG.warning("api.rag_routes: invalid request body", exc_info=True)
        return None


async def index_workspace(request: Request) -> Response:
    """Refresh the file tree of every enabled root (no ordinary file content is read)."""
    try:
        async with request.app.state.database.session() as session:
            return json_response(
                await request.app.state.rag_service.index(session, request.path_params["uuid"]))
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.index_workspace: handled RagServiceError", exc_info=True)
        return _failure(error)


async def index_workspace_root(request: Request) -> Response:
    try:
        root_index = int(request.path_params["root_index"])
    except (TypeError, ValueError):
        _LOG.warning("api.rag_routes.index_workspace_root: invalid root index", exc_info=True)
        return JSONResponse({"error": "root_index must be an integer."}, 400)
    try:
        async with request.app.state.database.session() as session:
            result = await request.app.state.rag_service.index_root(
                session, request.path_params["uuid"], root_index
            )
        return json_response(result)
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.index_workspace_root: handled RagServiceError", exc_info=True)
        return _failure(error)


async def search_workspace(request: Request) -> Response:
    body = await _body(request, RagSearchRequest)
    if body is None:
        return JSONResponse({"error": _BAD_BODY}, 400)
    try:
        async with request.app.state.database.session() as session:
            result = await request.app.state.rag_service.search(
                session, request.path_params["uuid"], body.query, body.mode, body.limit,
                root_index=body.root_index, directory=body.directory,
                extensions=body.extensions, include_unindexed=body.include_unindexed)
        return json_response(result)
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.search_workspace: handled RagServiceError", exc_info=True)
        return _failure(error)


async def graph_workspace(request: Request) -> Response:
    body = await _body(request, RagGraphRequest)
    if body is None:
        return JSONResponse({"error": _BAD_BODY}, 400)
    try:
        async with request.app.state.database.session() as session:
            result = await request.app.state.rag_service.graph(
                session, request.path_params["uuid"], body.query, root_index=body.root_index,
                directory=body.directory, depth=body.depth, limit=body.limit)
        return json_response(result)
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.graph_workspace: handled RagServiceError", exc_info=True)
        return _failure(error)


async def tree_workspace(request: Request) -> Response:
    """``GET .../rag/tree?rootIndex=0&path=business&limit=500``: one directory's children."""
    try:
        root_index = int(request.query_params.get("rootIndex", "0"))
        limit = int(request.query_params.get("limit", "500"))
    except ValueError:
        _LOG.warning("api.rag_routes.tree_workspace: invalid query parameters", exc_info=True)
        return JSONResponse({"error": "rootIndex and limit must be integers."}, 400)
    if root_index < 0 or limit < 1:
        return JSONResponse({"error": "rootIndex and limit must be positive."}, 400)
    try:
        async with request.app.state.database.session() as session:
            result = await request.app.state.rag_service.tree(
                session, request.path_params["uuid"], root_index,
                request.query_params.get("path", ""), limit=limit)
        return json_response(result)
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.tree_workspace: handled RagServiceError", exc_info=True)
        return _failure(error)


async def index_files(request: Request) -> Response:
    """Deep-index specific files now: read them, summarize them, make their text searchable."""
    body = await _body(request, RagIndexFilesRequest)
    if body is None:
        return JSONResponse({"error": _BAD_BODY}, 400)
    try:
        async with request.app.state.database.session() as session:
            result = await request.app.state.rag_service.index_files(
                session, request.path_params["uuid"], body.root_index, body.paths)
        return json_response({"files": result})
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.index_files: handled RagServiceError", exc_info=True)
        return _failure(error)


async def inspect_file(request: Request) -> Response:
    body = await _body(request, RagInspectRequest)
    if body is None:
        return JSONResponse({"error": _BAD_BODY}, 400)
    try:
        async with request.app.state.database.session() as session:
            result = await request.app.state.rag_service.inspect_file(
                session, request.path_params["uuid"], body.root_index, body.path,
                offset=body.offset, max_chars=body.max_chars)
        return json_response(result)
    except RagServiceError as error:
        _LOG.warning("api.rag_routes.inspect_file: handled RagServiceError", exc_info=True)
        return _failure(error)


def rag_routes() -> list[Route]:
    base = "/api/v1/workspaces/{uuid}/rag"
    return [
        Route(f"{base}/index", index_workspace, methods=["POST"]),
        Route(f"{base}/roots/{{root_index}}/index", index_workspace_root, methods=["POST"]),
        Route(f"{base}/index/files", index_files, methods=["POST"]),
        Route(f"{base}/search", search_workspace, methods=["POST"]),
        Route(f"{base}/graph", graph_workspace, methods=["POST"]),
        Route(f"{base}/tree", tree_workspace, methods=["GET"]),
        Route(f"{base}/inspect", inspect_file, methods=["POST"]),
    ]
