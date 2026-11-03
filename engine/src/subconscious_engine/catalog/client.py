"""Client for the subconscious-server model catalogue (``/llm/*``).

The catalogue says which models a provider offers and which inputs each reads. The engine
proxies it for three reasons: every client (desktop, mobile, browser extension) shares one
cache, the app keeps working from the last known catalogue when the server is unreachable,
and API keys never leave the engine.

Nothing here may break chat. A failed lookup returns ``None``; after a failure all requests
are skipped for ``failure_ttl`` seconds so a down server costs one timeout, not one per model.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urlencode

import httpx

from subconscious_engine.capabilities import ModelCapabilities
from subconscious_engine.model_providers import normalize

logger = logging.getLogger(__name__)

# Provider names users (and older saved configurations) type, to the server's slugs.
_SLUG_ALIASES: dict[str, str] = {
    "gemini": "google",
    "google-gemini": "google",
    "together-ai": "together",
    "fireworks-ai": "fireworks",
    "lm-studio": "lmstudio",
    "mistral-ai": "mistral",
    "amazon-bedrock": "bedrock",
    "custom": "openai-compatible",
}
# Where unknown hosts are resolved: the catalogue matches model ids across providers.
GENERIC_SLUG = "openai-compatible"
_PERSISTED_LIMIT = 100


class CatalogUnavailable(Exception):
    """The catalogue server cannot be reached and nothing is cached."""


class CatalogNotFound(Exception):
    """The catalogue has no such provider or model."""


@dataclass(slots=True)
class _Entry:
    body: Any
    etag: str | None
    expires: float


def capabilities_from_catalog(entry: Mapping[str, Any]) -> ModelCapabilities | None:
    """Map one catalogue model (``ModelOut`` or ``ProviderModelOut``) to capability flags.

    Only input and output modalities and tool calling are taken from the catalogue. Whether
    a model is a chat model, a transcription model or a realtime model stays with the
    heuristics and the user's override, because the catalogue does not describe those.
    """
    if entry.get("model_type") not in (None, "chat"):
        return None
    inputs = entry.get("input_modalities")
    if not isinstance(inputs, list):
        return None
    names = {str(item).casefold() for item in inputs}
    flags: dict[str, bool] = {
        "vision": "image" in names,
        "audio_input": "audio" in names,
        "video_input": "video" in names,
        "file_input": "file" in names,
    }
    outputs = entry.get("output_modalities")
    if isinstance(outputs, list):
        flags["audio_output"] = "audio" in {str(item).casefold() for item in outputs}
    detail = entry.get("capabilities")
    if isinstance(detail, Mapping) and isinstance(detail.get("tool_calling"), bool):
        flags["tool_calling"] = detail["tool_calling"]
    return ModelCapabilities(**flags, sources=["catalogue"])


class CatalogClient:
    def __init__(
        self,
        base_url: str,
        *,
        client: httpx.AsyncClient | None = None,
        cache_file: Path | None = None,
        ttl_seconds: float = 300.0,
        lookup_ttl_seconds: float = 6 * 3600.0,
        miss_ttl_seconds: float = 600.0,
        failure_ttl_seconds: float = 60.0,
        timeout_seconds: float = 3.0,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._base = base_url.rstrip("/") + "/llm"
        self._client = client
        self._cache_file = cache_file
        self.ttl, self.lookup_ttl, self.miss_ttl = ttl_seconds, lookup_ttl_seconds, miss_ttl_seconds
        self.failure_ttl, self.timeout = failure_ttl_seconds, timeout_seconds
        self._clock = clock
        self._cache: dict[str, _Entry] = {}
        self._locks: dict[str, asyncio.Lock] = {}
        self._lookups: dict[tuple[str, str], tuple[float, ModelCapabilities | None]] = {}
        self._down_until = 0.0
        self._load_disk()

    # --- transport -------------------------------------------------------------------------

    def _load_disk(self) -> None:
        if self._cache_file is None or not self._cache_file.is_file():
            return
        try:
            stored = json.loads(self._cache_file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            logger.warning("catalog cache unreadable; starting empty", exc_info=True)
            return
        if not isinstance(stored, dict):
            return
        for key, item in stored.items():
            if isinstance(item, dict) and "body" in item:
                # Expired on purpose: usable offline, revalidated by ETag when online.
                self._cache[key] = _Entry(item["body"], item.get("etag"), 0.0)

    def _persist(self) -> None:
        if self._cache_file is None:
            return
        keep = {
            key: {"etag": entry.etag, "body": entry.body}
            for key, entry in list(self._cache.items())[-_PERSISTED_LIMIT:]
            if "q=" not in key  # search results are not worth keeping
        }
        try:
            self._cache_file.parent.mkdir(parents=True, exist_ok=True)
            temporary = self._cache_file.with_suffix(".tmp")
            temporary.write_text(json.dumps(keep), encoding="utf-8")
            os.replace(temporary, self._cache_file)
        except OSError:
            logger.warning("catalog cache could not be written", exc_info=True)

    async def _send(self, method: str, url: str, **kwargs: Any) -> httpx.Response:
        owned = self._client is None
        client = self._client or httpx.AsyncClient(timeout=self.timeout)
        try:
            return await client.request(method, url, timeout=self.timeout, **kwargs)
        finally:
            if owned:
                await client.aclose()

    async def _get(self, path: str, params: Sequence[tuple[str, str]] = ()) -> Any:
        key = path + (f"?{urlencode(sorted(params))}" if params else "")
        lock = self._locks.setdefault(key, asyncio.Lock())
        async with lock:
            now = self._clock()
            entry = self._cache.get(key)
            if entry is not None and entry.expires > now:
                return entry.body
            if self._down_until > now:
                if entry is not None:
                    return entry.body
                raise CatalogUnavailable("The model catalogue is unreachable.")
            headers = {"Accept": "application/json"}
            if entry is not None and entry.etag:
                headers["If-None-Match"] = entry.etag
            try:
                response = await self._send("GET", self._base + path, params=list(params), headers=headers)
            except httpx.HTTPError as error:
                self._down_until = now + self.failure_ttl
                logger.info("catalog request failed: %s", error)
                if entry is not None:
                    return entry.body
                raise CatalogUnavailable(str(error) or error.__class__.__name__) from error
            if response.status_code == 304 and entry is not None:
                entry.expires = now + self.ttl
                return entry.body
            if response.status_code == 404:
                raise CatalogNotFound(path)
            if response.status_code >= 400:
                self._down_until = now + self.failure_ttl
                if entry is not None:
                    return entry.body
                raise CatalogUnavailable(f"The catalogue answered {response.status_code}.")
            self._down_until = 0.0
            self._cache[key] = _Entry(response.json(), response.headers.get("etag"), now + self.ttl)
            await asyncio.to_thread(self._persist)
            return self._cache[key].body

    # --- catalogue -------------------------------------------------------------------------

    async def providers(self) -> dict[str, Any]:
        return await self._get("/providers")

    async def provider_models(
        self,
        slug: str,
        *,
        q: str | None = None,
        input_modes: Sequence[str] = (),
        limit: int = 500,
        offset: int = 0,
    ) -> dict[str, Any]:
        params: list[tuple[str, str]] = [("limit", str(limit)), ("offset", str(offset))]
        if q:
            params.append(("q", q))
        params.extend(("input", mode) for mode in input_modes)
        return await self._get(f"/providers/{slug}/models", params)

    async def resolve(self, slug: str, model_ids: Sequence[str]) -> dict[str, Any]:
        """Enrich model ids read from a provider's own ``/models`` endpoint."""
        ids = list(dict.fromkeys(model_ids))[:500]
        if not ids:
            return {"results": []}
        if self._down_until > self._clock():
            raise CatalogUnavailable("The model catalogue is unreachable.")
        try:
            response = await self._send(
                "POST", self._base + "/resolve", json={"provider": slug, "model_ids": ids}
            )
        except httpx.HTTPError as error:
            self._down_until = self._clock() + self.failure_ttl
            raise CatalogUnavailable(str(error) or error.__class__.__name__) from error
        if response.status_code == 404:
            raise CatalogNotFound(slug)
        if response.status_code >= 400:
            raise CatalogUnavailable(f"The catalogue answered {response.status_code}.")
        return response.json()

    async def slug_for(self, provider: str) -> str | None:
        """The server's slug for a provider name, or ``None`` when it does not list it."""
        wanted = _SLUG_ALIASES.get(normalize(provider), normalize(provider))
        listed = (await self.providers()).get("providers") or []
        for item in listed:
            if item.get("slug") == wanted:
                return wanted
        for item in listed:
            if normalize(str(item.get("display_name", ""))) == wanted:
                return str(item["slug"])
        return None

    # --- capability source -----------------------------------------------------------------

    async def lookup(self, provider: str, model: str) -> ModelCapabilities | None:
        """What the catalogue knows about a configured model. Never raises."""
        key = (normalize(provider), model.casefold())
        now = self._clock()
        cached = self._lookups.get(key)
        if cached is not None and cached[0] > now:
            return cached[1]
        found: ModelCapabilities | None = None
        ttl = self.miss_ttl
        try:
            found = await self._find(provider, model)
            ttl = self.lookup_ttl if found is not None else self.miss_ttl
        except (CatalogUnavailable, CatalogNotFound):
            logger.info("catalog has no answer for %s/%s right now", provider, model)
            ttl = self.failure_ttl
        except Exception:  # a catalogue problem must never reach chat
            logger.warning("catalog lookup failed for %s/%s", provider, model, exc_info=True)
            ttl = self.failure_ttl
        self._lookups[key] = (now + ttl, found)
        return found

    async def _find(self, provider: str, model: str) -> ModelCapabilities | None:
        slug = await self.slug_for(provider)
        if slug is not None:
            listing = await self.provider_models(slug, q=model, limit=50)
            for entry in listing.get("models") or []:
                if str(entry.get("provider_model_id", "")).casefold() == model.casefold():
                    return capabilities_from_catalog(entry)
        answer = await self.resolve(slug or GENERIC_SLUG, [model])
        for result in answer.get("results") or []:
            matched = result.get("model")
            if isinstance(matched, Mapping):
                return capabilities_from_catalog(matched)
        return None
