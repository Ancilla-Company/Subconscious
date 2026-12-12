"""App-state settings endpoints."""

from pydantic import TypeAdapter, ValidationError
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.agents import MAX_TOOL_RETRIES, TOOL_RETRY_SETTING
from subconscious_engine.api.common import json_response
from subconscious_engine.api.extra_schemas import AppStateSettingDto
from subconscious_engine.api.locale_routes import announce_language
from subconscious_engine.services.locales import LANGUAGE_SETTING, valid_setting
from subconscious_engine.services.settings import SettingsService
import logging
_LOG = logging.getLogger(__name__)


async def list_settings(request: Request) -> Response:
    query = request.query_params
    async with request.app.state.database.session() as session:
        values = await SettingsService(session).list(query.get("key"), query.get("tag"), query.get("client"))
    return json_response(values)


async def update_settings(request: Request) -> Response:
    try:
        values = TypeAdapter(list[AppStateSettingDto]).validate_python(await request.json())
    except (ValidationError, ValueError):
        _LOG.warning("api.settings_routes.update_settings: handled (ValidationError, ValueError); continuing with fallback", exc_info=True)
        return JSONResponse({"error": "Invalid request body."}, 400)
    scopes = [(item.key, item.tag, item.client) for item in values]
    if not values or any(not item.key.strip() for item in values) or len(scopes) != len(set(scopes)):
        return JSONResponse({"error": "Settings must have a key, value, and unique key/tag/client scope."}, 400)
    for item in values:
        # The engine reads this one itself, so it must be a whole number it can use.
        if item.key == TOOL_RETRY_SETTING and not (
                item.value.strip().isdigit() and 0 <= int(item.value) <= MAX_TOOL_RETRIES):
            return JSONResponse(
                {"error": f"{TOOL_RETRY_SETTING} must be a whole number from 0 to {MAX_TOOL_RETRIES}."}, 400)
    for item in values:
        # The engine-wide language (no client, no tag) is read by the engine and every client.
        if _is_language(item) and not valid_setting(item.value.strip()):
            return JSONResponse(
                {"error": f"{LANGUAGE_SETTING} must be system or a language code like fr or pt-BR."}, 400)
    async with request.app.state.database.session() as session:
        await SettingsService(session).upsert(values)
    if any(_is_language(item) for item in values):
        await announce_language(request.app)
    return json_response(values)


def _is_language(item: AppStateSettingDto) -> bool:
    return item.key == LANGUAGE_SETTING and item.client is None and item.tag is None


async def delete_settings(request: Request) -> Response:
    query = request.query_params
    key, tag, client = query.get("key"), query.get("tag"), query.get("client")
    # A bare client filter would wipe every setting a client owns, which is
    # never what a caller means, so a key or a tag scope is mandatory.
    if not key and not tag:
        return JSONResponse({"error": "A key or tag is required to delete settings."}, 400)
    async with request.app.state.database.session() as session:
        deleted = await SettingsService(session).delete(key, tag, client)
    return json_response({"deleted": deleted})


def settings_routes() -> list[Route]:
    return [Route("/api/v1/settings", list_settings, methods=["GET"]),
            Route("/api/v1/settings", update_settings, methods=["PUT"]),
            Route("/api/v1/settings", delete_settings, methods=["DELETE"])]
