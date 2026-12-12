"""``/api/v1/audio/shortcut``: the system-wide dictation shortcut setting (Settings, Audio)."""

from __future__ import annotations

import logging

from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

_LOG = logging.getLogger(__name__)


def _service(request: Request):
    return getattr(request.app.state, "dictation_shortcut", None)


async def get_shortcut(request: Request) -> Response:
    shortcut = _service(request)
    if shortcut is None:
        return JSONResponse({"error": "The system-wide shortcut is not available."}, status_code=501)
    return JSONResponse(shortcut.status())


async def put_shortcut(request: Request) -> Response:
    """Turn it on or off. Turning it on where it cannot work is refused (409) with the reason."""
    shortcut = _service(request)
    if shortcut is None:
        return JSONResponse({"error": "The system-wide shortcut is not available."}, status_code=501)
    try:
        body = await request.json()
    except ValueError:
        _LOG.warning("dictation_routes.put_shortcut: invalid JSON body", exc_info=True)
        return JSONResponse({"error": "Invalid request body."}, status_code=400)
    enabled = body.get("enabled") if isinstance(body, dict) else None
    if not isinstance(enabled, bool):
        return JSONResponse({"error": "enabled must be true or false."}, status_code=400)
    problem = await shortcut.configure(enabled)
    if problem:
        return JSONResponse({"error": problem, **shortcut.status()}, status_code=409)
    return JSONResponse(shortcut.status())


def dictation_routes() -> list[Route]:
    return [
        Route("/api/v1/audio/shortcut", get_shortcut, methods=["GET"]),
        Route("/api/v1/audio/shortcut", put_shortcut, methods=["PUT"]),
    ]
