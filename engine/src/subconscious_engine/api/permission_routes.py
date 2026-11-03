"""Remembered permissions: the tools a user chose to "always allow" in a workspace.

They live in the workspace's ``approval_config`` under ``tools``, so there is one place a
policy is read from. These routes list them and let the user take one back.
"""

from __future__ import annotations

import logging
from typing import Any

from sqlalchemy import select
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.api.common import not_found
from subconscious_engine.approval import ApprovalConfig, classify_operation
from subconscious_engine.storage.models import Workspace, utc_now

_LOG = logging.getLogger(__name__)


async def _workspace(session: Any, uuid: str) -> Workspace | None:
    return await session.scalar(
        select(Workspace).where(Workspace.uuid == uuid, Workspace.deleted_at.is_(None))
    )


def remembered_dto(config: ApprovalConfig) -> list[dict[str, str]]:
    return [
        {"tool": name, "policy": policy, "operation": classify_operation(name)}
        for name, policy in sorted(config.remembered().items())
    ]


async def list_permissions(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        workspace = await _workspace(session, request.path_params["uuid"])
        if workspace is None:
            return not_found("Workspace")
        return JSONResponse(remembered_dto(ApprovalConfig.merged(workspace.approval_config)))


async def revoke_permission(request: Request) -> Response:
    tool = request.path_params["tool"]
    async with request.app.state.database.session() as session:
        workspace = await _workspace(session, request.path_params["uuid"])
        if workspace is None:
            return not_found("Workspace")
        config = ApprovalConfig.merged(workspace.approval_config)
        if tool not in config.remembered():
            return not_found("Remembered permission")
        workspace.approval_config = config.without_tool(tool).to_json()
        workspace.updated_at = utc_now()
        await session.commit()
        _LOG.info("api.permission_routes.revoke_permission: %s revoked in %s", tool, workspace.uuid)
        return Response(status_code=204)


def permission_routes() -> list[Route]:
    return [
        Route("/api/v1/workspaces/{uuid}/permissions", list_permissions, methods=["GET"]),
        Route("/api/v1/workspaces/{uuid}/permissions/{tool}", revoke_permission, methods=["DELETE"]),
    ]
