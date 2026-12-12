"""``/api/v1/meetings/settings``: the meeting note taker's switch for the Audio settings."""

from __future__ import annotations

import logging

from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

_LOG = logging.getLogger(__name__)


def _status(status: dict) -> dict:
    return {"enabled": status["enabled"], "available": status["available"],
            "reason": status["reason"], "model": status["model"], "state": status["state"]}


async def get_settings(request: Request) -> Response:
    """The switch, and whether it can be used (it needs a speech-to-text model)."""
    meetings = getattr(request.app.state, "meetings", None)
    if meetings is None:
        return JSONResponse({"error": "The meeting note taker is not available."}, status_code=501)
    return JSONResponse(_status(await meetings.status()))


async def put_settings(request: Request) -> Response:
    """Turn the note taker on or off. Turning it on is refused (409) without a speech-to-text model."""
    meetings = getattr(request.app.state, "meetings", None)
    if meetings is None:
        return JSONResponse({"error": "The meeting note taker is not available."}, status_code=501)
    try:
        body = await request.json()
    except ValueError:
        _LOG.warning("meetings.routes.put_settings: invalid JSON body", exc_info=True)
        return JSONResponse({"error": "Invalid request body."}, status_code=400)
    if not isinstance(body, dict):
        return JSONResponse({"error": "Invalid request body."}, status_code=400)
    enabled = body.get("enabled")
    if enabled is not None and not isinstance(enabled, bool):
        return JSONResponse({"error": "enabled must be true or false."}, status_code=400)
    problem = await meetings.configure(enabled=enabled)
    if problem:
        return JSONResponse({"error": problem, **_status(await meetings.status())}, status_code=409)
    return JSONResponse(_status(await meetings.status()))


def meeting_routes() -> list[Route]:
    return [
        Route("/api/v1/meetings/settings", get_settings, methods=["GET"]),
        Route("/api/v1/meetings/settings", put_settings, methods=["PUT"]),
    ]
