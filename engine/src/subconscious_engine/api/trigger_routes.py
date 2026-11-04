"""Trigger endpoints (``/api/v1/agents/{uuid}/triggers``): agent automations.

A trigger runs its agent unattended on a schedule, in a loop, or from an internal event.
Mutations publish ``trigger.created`` / ``trigger.updated`` / ``trigger.deleted`` and nudge the
scheduler so a new due time takes effect immediately.
"""

import logging
from typing import Any

from pydantic import ValidationError
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.api.common import json_response
from subconscious_engine.api.extra_schemas import TriggerDto, UpsertTriggerRequest
from subconscious_engine.services.trigger_definitions import TriggerDefinitionService

_LOG = logging.getLogger(__name__)


def _event(trigger: TriggerDto) -> dict[str, Any]:
    return {"triggerId": trigger.uuid, "agentId": trigger.agent_uuid, "kind": trigger.kind,
            "enabled": trigger.enabled}


async def _publish(request: Request, event_type: str, trigger: TriggerDto) -> None:
    publish = getattr(request.app.state, "publish_agent_event", None)
    if publish is not None:
        await publish(event_type, _event(trigger))
    worker = getattr(request.app.state, "trigger_worker", None)
    if worker is not None:
        worker.notify_changed()


async def _body(request: Request) -> UpsertTriggerRequest | Response:
    try:
        return UpsertTriggerRequest.model_validate(await request.json())
    except (ValidationError, ValueError):
        _LOG.warning("api.trigger_routes._body: invalid request body", exc_info=True)
        return JSONResponse({"error": "Invalid request body."}, 400)


async def list_triggers(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        return json_response(
            await TriggerDefinitionService(session).list_for_agent(request.path_params["uuid"]))


async def create_trigger(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    try:
        async with request.app.state.database.session() as session:
            result = await TriggerDefinitionService(session).create(request.path_params["uuid"], body)
    except ValueError as error:
        _LOG.warning("api.trigger_routes.create_trigger: rejected: %s", error)
        return JSONResponse({"error": str(error)}, 400)
    await _publish(request, "trigger.created", result)
    return json_response(result, 201,
                         {"Location": f"/api/v1/agents/{result.agent_uuid}/triggers/{result.uuid}"})


async def update_trigger(request: Request) -> Response:
    body = await _body(request)
    if isinstance(body, Response):
        return body
    try:
        async with request.app.state.database.session() as session:
            result = await TriggerDefinitionService(session).update(request.path_params["tid"], body)
    except ValueError as error:
        _LOG.warning("api.trigger_routes.update_trigger: rejected: %s", error)
        return JSONResponse({"error": str(error)}, 400)
    if result is None:
        return Response(status_code=404)
    await _publish(request, "trigger.updated", result)
    return json_response(result)


async def delete_trigger(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        service = TriggerDefinitionService(session)
        existing = await service.get(request.path_params["tid"])
        deleted = await service.delete(request.path_params["tid"])
    if deleted and existing is not None:
        await _publish(request, "trigger.deleted", existing)
    return Response(status_code=204 if deleted else 404)


async def fire_trigger(request: Request) -> Response:
    """Fire a trigger now (useful for testing and manual runs)."""
    worker = getattr(request.app.state, "trigger_worker", None)
    if worker is None:
        return JSONResponse({"error": "The trigger scheduler is not running."}, 503)
    outcome, error = await worker.fire(request.path_params["tid"])
    status = 200 if outcome == "done" else 202 if outcome == "cancelled" else 400
    return JSONResponse({"outcome": outcome, "error": error}, status)


def trigger_routes() -> list[Route]:
    base = "/api/v1/agents/{uuid}/triggers"
    return [
        Route(base, list_triggers, methods=["GET"]),
        Route(base, create_trigger, methods=["POST"]),
        Route(base + "/{tid}", update_trigger, methods=["PUT"]),
        Route(base + "/{tid}", delete_trigger, methods=["DELETE"]),
        Route(base + "/{tid}/fire", fire_trigger, methods=["POST"]),
    ]
