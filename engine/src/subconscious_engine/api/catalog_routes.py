"""Routes that proxy the model catalogue to engine clients and probe custom endpoints.

Clients never talk to the subconscious server for model data and never send it a key. The
engine adds the API type each provider needs, so the settings editor can show the same
provider list, model picker and input-mode badges on every platform.
"""

from __future__ import annotations

import logging
from typing import Any
from urllib.parse import urlsplit

import httpx
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.capabilities.models import AUDIO, DOCUMENT, IMAGE, TEXT, VIDEO
from subconscious_engine.catalog import (
    GENERIC_SLUG,
    CatalogClient,
    CatalogNotFound,
    CatalogUnavailable,
)
from subconscious_engine.model_providers import (
    ANTHROPIC,
    API_TYPES,
    BUILTIN_PROVIDERS,
    CUSTOM_API_TYPES,
    CUSTOM_DISPLAY_NAME,
    OPENAI,
    BuiltinProvider,
    known_provider,
    normalize,
)

_LOG = logging.getLogger(__name__)

PROBE_TIMEOUT_SECONDS = 8.0
PROBE_MAX_BYTES = 2 * 1024 * 1024
PROBE_MAX_MODELS = 1000
ANTHROPIC_VERSION = "2023-06-01"
ANTHROPIC_DEFAULT_URL = "https://api.anthropic.com"

_MODE_FOR_MODALITY = {"image": IMAGE, "audio": AUDIO, "video": VIDEO, "file": DOCUMENT}


def input_modes(modalities: Any) -> list[str]:
    """Catalogue modalities as the app's input modes. Text is always first."""
    modes = [TEXT]
    if isinstance(modalities, list):
        names = {str(item).casefold() for item in modalities}
        modes += [mode for key, mode in _MODE_FOR_MODALITY.items() if key in names]
    return modes


def api_type_for(slug: str, protocol: str | None) -> str | None:
    """The engine API type that serves a catalogue provider (``None``: not supported)."""
    known = known_provider(slug)
    if known is not None:
        return known.api_type
    if protocol == "openai_compat":
        return OPENAI
    return None


def provider_dto(item: dict[str, Any]) -> dict[str, Any]:
    slug = str(item.get("slug", ""))
    return {
        "slug": slug,
        "displayName": item.get("display_name") or slug,
        "kind": item.get("kind"),
        "apiType": api_type_for(slug, item.get("protocol")),
        "baseUrl": item.get("base_url"),
        "requiresKey": bool(item.get("requires_key", True)),
        "docsUrl": item.get("docs_url"),
        "modelCount": int(item.get("model_count") or 0),
    }


def model_dto(item: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": item.get("provider_model_id") or item.get("id"),
        "catalogId": item.get("model_id") or item.get("id"),
        "displayName": item.get("display_name"),
        "modelType": item.get("model_type"),
        "inputModes": input_modes(item.get("input_modalities")),
        "outputModes": input_modes(item.get("output_modalities")),
        "contextWindow": item.get("context_window"),
        "maxOutputTokens": item.get("max_output_tokens"),
        "toolCalling": (item.get("capabilities") or {}).get("tool_calling"),
        "tags": list(item.get("tags") or []),
    }


def _problem(status: int, message: str) -> JSONResponse:
    return JSONResponse({"error": message}, status_code=status)


def _catalog(request: Request) -> CatalogClient | None:
    return getattr(request.app.state, "catalog_client", None)


async def _guard(request: Request, work: Any) -> Response:
    client = _catalog(request)
    if client is None:
        return _problem(503, "The model catalogue is not configured.")
    try:
        return JSONResponse(await work(client))
    except CatalogNotFound:
        _LOG.info("api.catalog_routes._guard: %s is not in the catalogue", request.url.path)
        return _problem(404, "The catalogue does not list that provider.")
    except CatalogUnavailable as error:
        _LOG.info("api.catalog_routes._guard: catalogue unavailable: %s", error)
        return _problem(503, f"The model catalogue is unavailable: {error}")


def builtin_provider_dto(entry: BuiltinProvider) -> dict[str, Any]:
    spec = entry.spec
    return {
        "slug": entry.key,
        "displayName": entry.display_name,
        "aliases": [*entry.aliases],
        "kind": "local" if spec.requires_key is False else "builtin",
        "apiType": spec.api_type,
        "baseUrl": spec.base_url,
        "requiresKey": spec.requires_key,
        "docsUrl": None,
        "modelCount": 0,
        "inCatalog": False,
    }


def merged_providers(catalogue: list[dict[str, Any]] | None) -> list[dict[str, Any]]:
    """The editor's provider list: the engine's own providers first, enriched by the catalogue.

    The engine can run providers the catalogue does not list (Cohere, Cerebras ...), and the
    catalogue may list ones the engine has no entry for. The result always has every
    provider the engine can run, so an unreachable catalogue never empties the picker.
    """
    listed = {str(item.get("slug")): item for item in catalogue or [] if item.get("slug")}
    used: set[str] = set()
    result: list[dict[str, Any]] = []
    for entry in BUILTIN_PROVIDERS:
        dto = builtin_provider_dto(entry)
        known = listed.get(entry.key)
        if known is not None:
            used.add(entry.key)
            enriched = provider_dto(known)
            dto.update({
                "kind": enriched["kind"],
                "baseUrl": enriched["baseUrl"] or dto["baseUrl"],
                "requiresKey": enriched["requiresKey"],
                "docsUrl": enriched["docsUrl"],
                "modelCount": enriched["modelCount"],
                "inCatalog": True,
            })
            # Keep the engine's API type: it is the one the engine can actually serve.
        result.append(dto)
    for slug, item in listed.items():
        dto = provider_dto(item)
        if slug in used or slug == GENERIC_SLUG or dto["apiType"] is None:
            continue
        dto.update({"aliases": [], "inCatalog": True})
        result.append(dto)
    result.append({
        "slug": "custom",
        "displayName": CUSTOM_DISPLAY_NAME,
        "aliases": ["openai-compatible"],
        "kind": "custom",
        "apiType": None,  # chosen by the user: OpenAI or Anthropic compatible
        "baseUrl": None,
        "requiresKey": True,
        "docsUrl": None,
        "modelCount": 0,
        "inCatalog": False,
    })
    return result


async def list_providers(request: Request) -> Response:
    client = _catalog(request)
    body: dict[str, Any] = {}
    available = False
    if client is not None:
        try:
            body = await client.providers()
            available = True
        except CatalogUnavailable as error:
            _LOG.info("api.catalog_routes.list_providers: catalogue unavailable: %s", error)
    return JSONResponse({
        "version": body.get("catalog_version"),
        "catalogAvailable": available,
        "providers": merged_providers(body.get("providers") if available else None),
    })


async def list_provider_models(request: Request) -> Response:
    # The path may hold a server slug or the provider name a configuration stores
    # ("Gemini", "Together AI"); the catalogue client maps either to the slug.
    name = request.path_params["slug"]
    query = request.query_params.get("q")
    modes = [mode for mode in request.query_params.getlist("input") if mode]

    async def work(client: CatalogClient) -> dict[str, Any]:
        slug = await client.slug_for(name)
        if slug is None:
            raise CatalogNotFound(name)
        body = await client.provider_models(slug, q=query, input_modes=modes)
        return {
            "version": body.get("catalog_version"),
            "provider": slug,
            "total": body.get("total", 0),
            "models": [model_dto(item) for item in body.get("models") or []],
        }

    return await _guard(request, work)


async def resolve_models(request: Request) -> Response:
    try:
        body = await request.json()
    except ValueError:
        _LOG.info("api.catalog_routes: %s received an invalid JSON body", request.url.path)
        return _problem(400, "Invalid request body.")
    provider = body.get("provider") if isinstance(body, dict) else None
    ids = body.get("modelIds") if isinstance(body, dict) else None
    if not isinstance(provider, str) or not isinstance(ids, list) or not all(isinstance(i, str) for i in ids):
        return _problem(400, "resolve needs a provider and a list of modelIds.")

    async def work(client: CatalogClient) -> dict[str, Any]:
        slug = await client.slug_for(provider)
        answer = await client.resolve(slug or "openai-compatible", ids)
        results = []
        for result in answer.get("results") or []:
            matched = result.get("model")
            entry = model_dto({**matched, "provider_model_id": result.get("provider_model_id")}) if matched else None
            results.append({"id": result.get("provider_model_id"), "match": result.get("match"), "model": entry})
        return {"results": results}

    return await _guard(request, work)


# --- probing a custom endpoint -------------------------------------------------------------


def _probe_target(api_type: str, base_url: str | None) -> tuple[str, dict[str, str]] | str:
    """The URL of the endpoint's model list and its auth headers, or an error message."""
    base = (base_url or "").strip()
    if not base and api_type == ANTHROPIC:
        base = ANTHROPIC_DEFAULT_URL
    parts = urlsplit(base)
    if parts.scheme not in {"http", "https"} or not parts.netloc:
        return "Enter a base URL that starts with http:// or https://."
    if parts.username or parts.password:
        return "Put credentials in the API key field, not in the URL."
    root = base.rstrip("/")
    if api_type == ANTHROPIC:
        suffix = "/models" if root.endswith("/v1") else "/v1/models"
        return root + suffix, {"anthropic-version": ANTHROPIC_VERSION}
    return root + "/models", {}


def _ids_from(payload: Any) -> list[dict[str, str | None]]:
    items = payload.get("data") if isinstance(payload, dict) else payload
    if not isinstance(items, list):
        return []
    found: list[dict[str, str | None]] = []
    for item in items:
        if isinstance(item, str):
            found.append({"id": item, "displayName": None})
        elif isinstance(item, dict) and isinstance(item.get("id"), str):
            name = item.get("display_name")
            found.append({"id": item["id"], "displayName": name if isinstance(name, str) else None})
        if len(found) >= PROBE_MAX_MODELS:
            break
    return found


async def probe_endpoint(request: Request) -> Response:
    """List the models a custom endpoint serves. The key is used once and never echoed."""
    try:
        body = await request.json()
    except ValueError:
        _LOG.info("api.catalog_routes: %s received an invalid JSON body", request.url.path)
        return _problem(400, "Invalid request body.")
    if not isinstance(body, dict):
        return _problem(400, "Invalid request body.")
    api_type = normalize(str(body.get("apiType") or OPENAI))
    if api_type not in CUSTOM_API_TYPES:
        allowed = ", ".join(CUSTOM_API_TYPES)
        listed = ", ".join(API_TYPES)
        return _problem(400, f"Custom endpoints support the API types {allowed} (not {listed}).")
    api_key = body.get("apiKey")
    config_id = body.get("modelConfigId")
    if (not isinstance(api_key, str) or not api_key.strip()) and isinstance(config_id, str):
        stored = await getattr(request.app.state, "model_configuration_store").resolve(config_id)
        api_key = stored.api_key if stored is not None else None
    target = _probe_target(api_type, body.get("baseUrl") if isinstance(body.get("baseUrl"), str) else None)
    if isinstance(target, str):
        return _problem(400, target)
    url, headers = target
    headers = {"Accept": "application/json", **headers}
    key = api_key.strip() if isinstance(api_key, str) else ""
    if key:
        if api_type == ANTHROPIC:
            headers["x-api-key"] = key
        else:
            headers["Authorization"] = f"Bearer {key}"

    shared = getattr(request.app.state, "probe_client", None)
    client = shared or httpx.AsyncClient(timeout=PROBE_TIMEOUT_SECONDS, follow_redirects=False)
    try:
        async with client.stream("GET", url, headers=headers, timeout=PROBE_TIMEOUT_SECONDS) as response:
            if response.status_code in {401, 403}:
                return _problem(502, "The endpoint rejected the API key.")
            if response.status_code >= 400:
                return _problem(502, f"The endpoint answered {response.status_code}.")
            data = bytearray()
            async for chunk in response.aiter_bytes():
                data.extend(chunk)
                if len(data) > PROBE_MAX_BYTES:
                    return _problem(502, "The endpoint's model list is too large.")
    except httpx.HTTPError as error:
        _LOG.info("api.catalog_routes.probe_endpoint: %s", error.__class__.__name__)
        return _problem(502, "Could not reach the endpoint. Check the base URL.")
    finally:
        if shared is None:
            await client.aclose()
    try:
        import json

        listed = _ids_from(json.loads(bytes(data)))
    except ValueError:
        _LOG.info("api.catalog_routes.probe_endpoint: the endpoint did not return JSON")
        return _problem(502, "The endpoint did not return a model list.")

    enriched: dict[str, dict[str, Any]] = {}
    catalogue = _catalog(request)
    if catalogue is not None and listed:
        try:
            answer = await catalogue.resolve("openai-compatible", [item["id"] for item in listed if item["id"]])
            for result in answer.get("results") or []:
                if result.get("model"):
                    enriched[result["provider_model_id"]] = model_dto(
                        {**result["model"], "provider_model_id": result["provider_model_id"]}
                    )
        except (CatalogUnavailable, CatalogNotFound):
            _LOG.info("api.catalog_routes.probe_endpoint: catalogue unavailable; returning ids only")
    models = [
        {
            "id": item["id"],
            "displayName": item["displayName"] or (enriched.get(item["id"] or "", {}).get("displayName")),
            "inputModes": enriched.get(item["id"] or "", {}).get("inputModes"),
            "contextWindow": enriched.get(item["id"] or "", {}).get("contextWindow"),
            "matched": (item["id"] or "") in enriched,
        }
        for item in listed
    ]
    return JSONResponse({"source": "endpoint", "total": len(models), "models": models})


def catalog_routes() -> list[Route]:
    return [
        Route("/api/v1/catalog/providers", list_providers, methods=["GET"]),
        Route("/api/v1/catalog/providers/{slug}/models", list_provider_models, methods=["GET"]),
        Route("/api/v1/catalog/resolve", resolve_models, methods=["POST"]),
        Route("/api/v1/catalog/probe", probe_endpoint, methods=["POST"]),
    ]
