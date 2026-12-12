"""Language pack endpoints: list, read, add and rescan. The engine owns the packs."""

from __future__ import annotations

import logging
from typing import Any

from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.services.locales import (
    ENGLISH, LANGUAGE_CHANGED, MAX_PACK_BYTES, LocaleError, LocaleService, valid_code)
from subconscious_engine.services.settings import read_language_setting

_LOG = logging.getLogger(__name__)


def _service(request: Request) -> LocaleService:
    return request.app.state.locales


async def language_state(request: Request) -> dict[str, Any]:
    """What a client needs to follow the engine: the setting, the pack in use and the list."""
    service = _service(request)
    service.ensure_template()
    setting = await read_language_setting(request.app.state.database)
    effective = service.resolve(setting)
    return {
        "folder": str(service.directory),
        "setting": setting,
        "effective": effective.code if effective else ENGLISH,
        "effectiveLocale": effective.locale if effective else ENGLISH,
        "hostLocale": service.host_locale(),
        "templateVersion": service.template_version(),
        "maxBytes": MAX_PACK_BYTES,
        "languages": [entry.to_json() for entry in service.list()],
    }


async def announce_language(app: Any) -> None:
    """Tell every connected client to fetch the language again. Never raises."""
    try:
        service: LocaleService = app.state.locales
        setting = await read_language_setting(app.state.database)
        effective = service.resolve(setting)
        await app.state.client_registry.broadcast(LANGUAGE_CHANGED, {
            "setting": setting,
            "effective": effective.code if effective else ENGLISH,
            "version": effective.version if effective else None,
        })
    except Exception:
        _LOG.warning("api.locale_routes.announce_language: could not tell the clients",
                     exc_info=True)


async def list_locales(request: Request) -> Response:
    return JSONResponse(await language_state(request))


async def rescan_locales(request: Request) -> Response:
    state = await language_state(request)
    await announce_language(request.app)
    return JSONResponse(state)


async def get_locale(request: Request) -> Response:
    code = request.path_params["code"]
    pack = _service(request).read(code) if valid_code(code) else None
    if pack is None:
        return JSONResponse({"error": "No such language."}, 404)
    return JSONResponse(pack)


async def put_locale(request: Request) -> Response:
    code = request.path_params["code"]
    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > MAX_PACK_BYTES:
        return JSONResponse({"error": "The language file is bigger than 2 MB."}, 413)
    body = bytearray()
    async for chunk in request.stream():
        body.extend(chunk)
        if len(body) > MAX_PACK_BYTES:
            return JSONResponse({"error": "The language file is bigger than 2 MB."}, 413)
    try:
        entry = _service(request).write(code, bytes(body))
    except LocaleError as error:
        return JSONResponse({"error": str(error)}, error.status)
    await announce_language(request.app)
    return JSONResponse(entry.to_json())


def locale_routes() -> list[Route]:
    return [
        Route("/api/v1/locales", list_locales, methods=["GET"]),
        Route("/api/v1/locales/rescan", rescan_locales, methods=["POST"]),
        Route("/api/v1/locales/{code}", get_locale, methods=["GET"]),
        Route("/api/v1/locales/{code}", put_locale, methods=["PUT"]),
    ]
