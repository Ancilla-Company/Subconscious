"""A connection's logo: the icon of the service's own website, fetched and cached by the engine.

The engine fetches it (public hosts only, through the same checks as the web tools) so a client on
any platform can show it from one authenticated engine URL, and no third-party favicon service
learns which services the user links. Nothing is stored on disk; results are cached in memory and
a failure is remembered for a while so a site without an icon is not hammered.

Order of preference: ``apple-touch-icon`` (large PNG), then the largest ``<link rel=icon>`` PNG/JPEG/
WebP, then ``/favicon.ico``. SVG icons are skipped (clients decode raster images only).
"""

from __future__ import annotations

import logging
import time
from dataclasses import dataclass
from html.parser import HTMLParser
from urllib.parse import urljoin, urlsplit

import httpx

from subconscious_engine.tools.web_tools import USER_AGENT, WebToolError, _send

_LOG = logging.getLogger(__name__)

MAX_ICON_BYTES = 256_000
MAX_CANDIDATES = 4
FETCH_TIMEOUT_SECONDS = 8.0
HIT_TTL_SECONDS = 24 * 3600.0
MISS_TTL_SECONDS = 3600.0
MAX_CACHED = 128
_RASTER = ("image/png", "image/jpeg", "image/webp", "image/gif", "image/x-icon", "image/vnd.microsoft.icon")


@dataclass(frozen=True, slots=True)
class Logo:
    data: bytes
    media_type: str


class _IconLinks(HTMLParser):
    def __init__(self, base: str) -> None:
        super().__init__(convert_charrefs=True)
        self.base = base
        self.found: list[tuple[int, int, str]] = []  # (preference, -size, url)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag != "link":
            return
        values = {key.lower(): (value or "") for key, value in attrs}
        rel = values.get("rel", "").lower().split()
        href = values.get("href", "").strip()
        if not href or not ({"icon", "apple-touch-icon", "apple-touch-icon-precomposed"} & set(rel)):
            return
        if href.lower().split("?")[0].endswith(".svg"):
            return
        size = 0
        sizes = values.get("sizes", "").lower().split("x")
        if len(sizes) == 2 and sizes[0].isdigit():
            size = int(sizes[0])
        preference = 0 if any(item.startswith("apple-touch-icon") for item in rel) else 1
        self.found.append((preference, -size, urljoin(self.base, href)))


def site_root(website: str) -> str | None:
    parts = urlsplit((website or "").strip())
    if parts.scheme != "https" or not parts.hostname or parts.username or parts.password:
        return None
    return f"https://{parts.hostname}"


class LogoService:
    def __init__(self, *, clock=time.monotonic) -> None:
        self._clock = clock
        self._cache: dict[str, tuple[float, Logo | None]] = {}

    async def logo(self, website: str) -> Logo | None:
        """The site's icon, or None (then the client shows a placeholder)."""
        root = site_root(website)
        if root is None:
            return None
        now = self._clock()
        cached = self._cache.get(root)
        if cached is not None and cached[0] > now:
            return cached[1]
        found = await self._fetch(root)
        if len(self._cache) >= MAX_CACHED:
            self._cache.pop(next(iter(self._cache)))
        self._cache[root] = (now + (HIT_TTL_SECONDS if found else MISS_TTL_SECONDS), found)
        return found

    async def _fetch(self, root: str) -> Logo | None:
        async with httpx.AsyncClient(timeout=FETCH_TIMEOUT_SECONDS, headers={"User-Agent": USER_AGENT}) as client:
            candidates: list[str] = []
            try:
                response, body, _, final = await _send(
                    client, "GET", root + "/", headers={"Accept": "text/html"}, content=None, params=None)
                if response.is_success and "html" in response.headers.get("content-type", "").lower():
                    parser = _IconLinks(final)
                    parser.feed(body.decode(response.encoding or "utf-8", "replace"))
                    candidates = [url for _, _, url in sorted(parser.found)]
            except (WebToolError, httpx.HTTPError) as problem:
                _LOG.info("services.connection_logos._fetch: %s page not readable: %s", root, problem)
            candidates.append(root + "/favicon.ico")
            for url in candidates[:MAX_CANDIDATES]:
                try:
                    response, body, truncated, _ = await _send(
                        client, "GET", url, headers={"Accept": "image/*"}, content=None, params=None)
                except (WebToolError, httpx.HTTPError) as problem:
                    _LOG.info("services.connection_logos._fetch: icon %s not readable: %s", url, problem)
                    continue
                media = response.headers.get("content-type", "").split(";")[0].strip().lower()
                if response.is_success and body and not truncated and len(body) <= MAX_ICON_BYTES \
                        and media in _RASTER:
                    return Logo(body, media)
        return None
