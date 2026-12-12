"""Built-in web tools: read a page (``fetch_url``) and call an HTTP API (``http_request``).

Safety rules, because the model chooses the URL:

* Only ``http`` and ``https``. A URL with embedded credentials is refused.
* The host must resolve to public addresses only (loopback, private, link-local, multicast and
  reserved ranges are refused), and the check is repeated for every redirect hop. Redirects are
  followed by hand, at most ``MAX_REDIRECTS``.
* Responses are streamed and cut at ``MAX_BODY_BYTES``; text handed to the model is cut at
  ``max_chars``.
* ``Host``, ``Cookie`` and proxy headers from the model are dropped. Response ``Set-Cookie``
  headers are never returned.

Known limit: the address check and the connection each resolve the name, so a hostile DNS server
could answer differently the second time. Pinning the resolved address is a follow-up.

A failure is returned as a result (``{"status": "error", ...}``) and never raised, so a bad URL
cannot end a turn.
"""

from __future__ import annotations

import asyncio
import ipaddress
import json
import logging
import re
import socket
from html.parser import HTMLParser
from typing import Any, Callable
from urllib.parse import urljoin, urlsplit

import httpx

from subconscious_engine.services.connections import Authorized, ConnectionProblem, log_problem

_LOG = logging.getLogger(__name__)

SLUG = "web"
MAX_REDIRECTS = 5
MAX_BODY_BYTES = 2_000_000
DEFAULT_MAX_CHARS = 20_000
HARD_MAX_CHARS = 100_000
REQUEST_TIMEOUT_SECONDS = 20.0
USER_AGENT = "Subconscious/1.0 (+web tools)"
METHODS = frozenset({"GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"})
_BLOCKED_REQUEST_HEADERS = frozenset({"host", "cookie", "content-length", "connection",
                                      "proxy-authorization", "proxy-connection", "transfer-encoding"})
_TEXT_TYPES = ("text/", "application/json", "application/xml", "application/xhtml",
               "application/javascript", "application/x-www-form-urlencoded", "+json", "+xml")

ToolEntry = tuple[str, str, str, Callable[[Any], Any]]


class WebToolError(Exception):
    """A request the web tools refuse or could not complete (reported to the model)."""


# --- URL safety -----------------------------------------------------------------------------
def _is_public(address: str) -> bool:
    try:
        ip = ipaddress.ip_address(address.split("%", 1)[0])
    except ValueError:
        _LOG.debug("tools.web_tools._is_public: not an IP address", exc_info=True)
        return False
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return ip.is_global and not ip.is_multicast


async def check_url(url: str) -> httpx.URL:
    """Parse ``url`` and refuse anything that is not a public http(s) address."""
    try:
        parts = urlsplit(url.strip())
        port = parts.port
    except ValueError as error:
        raise WebToolError(f"'{url}' is not a valid URL.") from error
    if parts.scheme not in ("http", "https"):
        raise WebToolError("Only http and https URLs can be fetched.")
    if not parts.hostname:
        raise WebToolError("The URL has no host.")
    if parts.username or parts.password:
        raise WebToolError("URLs with embedded credentials are not allowed.")
    host = parts.hostname
    try:
        addresses = [host] if ipaddress.ip_address(host) else []
    except ValueError:
        _LOG.debug("tools.web_tools.check_url: %s is a name, not an IP literal", host, exc_info=True)
        try:
            infos = await asyncio.get_running_loop().getaddrinfo(
                host, port or (443 if parts.scheme == "https" else 80), type=socket.SOCK_STREAM)
        except OSError as error:
            raise WebToolError(f"Could not resolve '{host}': {error}") from error
        addresses = [str(info[4][0]) for info in infos]
    if not addresses or not all(_is_public(address) for address in addresses):
        raise WebToolError(f"'{host}' is not a public internet address; local and private "
                           "addresses are blocked.")
    return httpx.URL(parts.geturl())


# --- HTML to text ---------------------------------------------------------------------------
class _TextExtractor(HTMLParser):
    _SKIP = frozenset({"script", "style", "noscript", "svg", "head", "template", "iframe"})
    _BREAK = frozenset({"p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6",
                        "section", "article", "header", "footer", "pre", "blockquote", "ul", "ol", "table"})

    def __init__(self, base_url: str) -> None:
        super().__init__(convert_charrefs=True)
        self.base_url = base_url
        self.title = ""
        self.links: list[dict[str, str]] = []
        self._parts: list[str] = []
        self._skip = 0
        self._in_title = False
        self._href: str | None = None
        self._link_text: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag == "title":
            self._in_title = True
        if tag in self._SKIP and tag != "head":
            self._skip += 1
        if tag in self._BREAK:
            self._parts.append("\n")
        if tag == "a":
            href = dict(attrs).get("href")
            if href and not href.lower().startswith(("javascript:", "mailto:", "#")):
                self._href, self._link_text = urljoin(self.base_url, href), []

    def handle_endtag(self, tag: str) -> None:
        if tag == "title":
            self._in_title = False
        if tag in self._SKIP and tag != "head" and self._skip:
            self._skip -= 1
        if tag in self._BREAK:
            self._parts.append("\n")
        if tag == "a" and self._href is not None:
            text = " ".join("".join(self._link_text).split())
            if len(self.links) < 100:
                self.links.append({"text": text[:120], "url": self._href})
            self._href = None

    def handle_data(self, data: str) -> None:
        if self._in_title:
            self.title += data
            return  # the title is reported separately, not repeated in the body
        if self._skip:
            return
        self._parts.append(data)
        if self._href is not None:
            self._link_text.append(data)

    def text(self) -> str:
        joined = "".join(self._parts)
        lines = [" ".join(line.split()) for line in joined.splitlines()]
        return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()


def html_to_text(markup: str, base_url: str) -> tuple[str, str, list[dict[str, str]]]:
    """``(text, title, links)`` of an HTML document."""
    extractor = _TextExtractor(base_url)
    extractor.feed(markup)
    extractor.close()
    return extractor.text(), " ".join(extractor.title.split()), extractor.links


# --- requests -------------------------------------------------------------------------------
def _clean_headers(headers: dict[str, str] | None) -> dict[str, str]:
    clean: dict[str, str] = {}
    for name, value in (headers or {}).items():
        key = str(name).strip()
        if not key or key.lower() in _BLOCKED_REQUEST_HEADERS or "\n" in key or "\r" in key:
            continue
        text = str(value)
        if "\n" in text or "\r" in text:
            continue
        clean[key] = text
    return clean


def _is_text(content_type: str) -> bool:
    lowered = content_type.lower()
    return not lowered or any(marker in lowered for marker in _TEXT_TYPES)


async def _send(client: httpx.AsyncClient, method: str, url: str, *, headers: dict[str, str],
                content: bytes | None, params: dict[str, Any] | None,
                injected: Authorized | None = None) -> tuple[httpx.Response, bytes, bool, str]:
    """Send with manual redirects; return ``(response, body, truncated, final_url)``.

    ``injected`` carries a connection's credential headers. They are added on a hop only when
    that hop's URL is still on an allowed host over https, so a redirect can never leak them.
    """
    current = str(await check_url(url))
    for hop in range(MAX_REDIRECTS + 1):
        hop_headers = {**headers, **injected.headers} if injected is not None and injected.may_send_to(current) \
            else headers
        request = client.build_request(method, current, headers=hop_headers, content=content,
                                       params=params if hop == 0 else None)
        response = await client.send(request, stream=True, follow_redirects=False)
        try:
            location = response.headers.get("location")
            if response.is_redirect and location:
                await response.aclose()
                current = str(await check_url(urljoin(str(request.url), location)))
                if response.status_code in (301, 302, 303) and method not in ("GET", "HEAD"):
                    method, content = "GET", None
                continue
            body = bytearray()
            truncated = False
            async for chunk in response.aiter_bytes():
                body += chunk
                if len(body) > MAX_BODY_BYTES:
                    del body[MAX_BODY_BYTES:]
                    truncated = True
                    break
            return response, bytes(body), truncated, str(request.url)
        finally:
            await response.aclose()
    raise WebToolError(f"Stopped after {MAX_REDIRECTS} redirects.")


def _decode(response: httpx.Response, body: bytes) -> str:
    return body.decode(response.encoding or "utf-8", "replace")


def _limit(max_chars: int) -> int:
    return max(500, min(int(max_chars), HARD_MAX_CHARS))


def _shape(response: httpx.Response, body: bytes, truncated: bool, final_url: str,
           max_chars: int, *, readable: bool) -> dict[str, Any]:
    content_type = response.headers.get("content-type", "")
    result: dict[str, Any] = {"status": "success" if response.is_success else "http_error",
                              "httpStatus": response.status_code, "url": final_url,
                              "contentType": content_type.split(";")[0].strip()}
    if not _is_text(content_type):
        result.update(content=f"[{len(body)} bytes of {result['contentType'] or 'binary'} data not shown]",
                      truncated=truncated)
        return result
    text = _decode(response, body)
    if readable and "html" in content_type.lower():
        text, title, links = html_to_text(text, final_url)
        if title:
            result["title"] = title
        if links:
            result["links"] = links[:50]
    elif "json" in content_type.lower():
        try:
            text = json.dumps(json.loads(text), indent=1)
        except ValueError:
            _LOG.debug("tools.web_tools._shape: body is not valid JSON; returned as text", exc_info=True)
    if len(text) > max_chars:
        text, truncated = text[:max_chars], True
    result.update(content=text, truncated=truncated)
    return result


def _entries() -> list[ToolEntry]:
    async def fetch_url(url: str, max_chars: int = DEFAULT_MAX_CHARS, raw: bool = False) -> dict[str, Any]:
        try:
            async with httpx.AsyncClient(timeout=REQUEST_TIMEOUT_SECONDS,
                                         headers={"User-Agent": USER_AGENT, "Accept": "text/html,*/*;q=0.8"}) as client:
                response, body, truncated, final = await _send(
                    client, "GET", url, headers={}, content=None, params=None)
            return _shape(response, body, truncated, final, _limit(max_chars), readable=not raw)
        except WebToolError as error:
            return {"status": "error", "error": log_problem(error)}
        except httpx.HTTPError as error:
            _LOG.warning("tools.web_tools.fetch_url: request failed", exc_info=True)
            return {"status": "error", "error": f"The request failed: {error or error.__class__.__name__}"}

    def http_request_for(context: Any) -> Callable[..., Any]:
        async def http_request(url: str, method: str = "GET", headers: dict[str, str] | None = None,
                               query: dict[str, Any] | None = None, json_body: Any = None,
                               text_body: str | None = None, connection: str | None = None,
                               max_chars: int = DEFAULT_MAX_CHARS) -> dict[str, Any]:
            verb = method.strip().upper()
            if verb not in METHODS:
                return {"status": "error", "error": f"Unsupported method '{method}'. Use one of: "
                                                    f"{', '.join(sorted(METHODS))}."}
            if json_body is not None and text_body is not None:
                return {"status": "error", "error": "Send either json_body or text_body, not both."}
            injected: Authorized | None = None
            if connection:
                service = getattr(context, "connections", None)
                if service is None:
                    return {"status": "error", "error": "Connections are not available here."}
                try:
                    injected = await service.authorize(
                        connection, url, verb, agent_uuid=getattr(context, "agent_uuid", None),
                        restricted=bool(getattr(context, "restrict_connections", False)))
                except ConnectionProblem as problem:
                    return {"status": "error", "error": log_problem(problem)}
                url = injected.url
            send_headers = {"User-Agent": USER_AGENT, "Accept": "application/json, */*;q=0.8",
                            **_clean_headers(headers)}
            content: bytes | None = None
            if json_body is not None:
                content = json.dumps(json_body).encode("utf-8")
                send_headers.setdefault("Content-Type", "application/json")
            elif text_body is not None:
                content = text_body.encode("utf-8")
            try:
                async with httpx.AsyncClient(timeout=REQUEST_TIMEOUT_SECONDS) as client:
                    response, body, truncated, final = await _send(
                        client, verb, url, headers=send_headers, content=content, params=query,
                        injected=injected)
                result = _shape(response, body, truncated, final, _limit(max_chars), readable=False)
                result["headers"] = {key: value for key, value in response.headers.items()
                                     if key.lower() in ("content-type", "location", "retry-after", "link",
                                                        "x-ratelimit-remaining", "x-ratelimit-reset")}
                if injected is not None:
                    # A server may echo the credential back; the model must never read it.
                    result = json.loads(injected.scrub(json.dumps(result)))
                    result["connection"] = connection
                return result
            except WebToolError as error:
                return {"status": "error", "error": log_problem(error)}
            except httpx.HTTPError as error:
                _LOG.warning("tools.web_tools.http_request: request failed", exc_info=True)
                return {"status": "error", "error": f"The request failed: {error or error.__class__.__name__}"}
        return http_request

    return [
        (SLUG, "fetch_url",
         "Fetch a public web page or file with GET and return its readable text, title and links. "
         "Only public internet addresses work. Set raw=true to get the unprocessed body.",
         lambda _: fetch_url),
        (SLUG, "http_request",
         "Call an HTTP API on a public host (GET, POST, PUT, PATCH, DELETE, HEAD) with optional "
         "query, headers and a JSON or text body. Returns status, selected headers and the body. "
         "To act as a linked account, pass `connection` (its name from list_connections): the engine "
         "adds the credential itself and only sends it to that account's hosts. With a connection, "
         "`url` may be a path such as /rest/api/3/issue/KEY-1 that is added to the account's API base URL.",
         http_request_for),
    ]


def web_tool_entries() -> list[ToolEntry]:
    return _entries()
