"""``/api/v1/media``: upload a file once, then refer to it from ``chat.send`` by id.

Uploads are the raw request body (``Content-Type`` is the media type), like the audio routes.
"""

from __future__ import annotations

import logging
import re
from typing import Any
from urllib.parse import quote

from sqlalchemy import func, select
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route

from subconscious_engine.storage.models import MessageMedia

from .limits import MAX_ATTACHMENTS, kind_for, limit_for, limits_payload
from .store import MediaStore, MediaTooLarge

_LOG = logging.getLogger(__name__)
_MEDIA_TYPE = re.compile(r"^[a-z0-9][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$")
# Shown inline only when a browser cannot run them. Everything else downloads.
_INLINE_KINDS = frozenset({"image", "audio", "video"})
_NEVER_INLINE = frozenset({"image/svg+xml"})


def _error(message: str, status: int) -> JSONResponse:
    return JSONResponse({"error": message}, status_code=status)


def store_for(app: Any) -> MediaStore:
    existing = getattr(app.state, "media_store", None)
    if existing is None:
        existing = MediaStore(app.state.database.path.parent / "media")
        app.state.media_store = existing
    return existing


def media_dto(row: MessageMedia) -> dict[str, Any]:
    return {
        "id": row.uuid,
        "name": row.name,
        "mediaType": row.media_type,
        "kind": row.kind,
        "size": row.size,
        "sha256": row.sha256,
        "durationMs": row.duration_ms,
        "transcript": row.transcript,
    }


def _clean_name(value: str | None) -> str | None:
    name = (value or "").strip()
    if not name or len(name) > 255 or any(c in name for c in '/\\\x00'):
        return None
    return name


def _clean_media_type(value: str | None) -> str | None:
    base = (value or "").split(";", 1)[0].strip().lower()
    if not base:
        return "application/octet-stream"
    return base if len(base) <= 255 and _MEDIA_TYPE.match(base) else None


async def media_limits(request: Request) -> Response:
    return JSONResponse(limits_payload())


async def upload(request: Request) -> Response:
    name = _clean_name(request.query_params.get("name"))
    if name is None:
        return _error("name must be a plain file name.", 400)
    media_type = _clean_media_type(request.headers.get("content-type"))
    if media_type is None:
        return _error("Content-Type is not a valid media type.", 400)
    duration = request.query_params.get("durationMs")
    if duration is not None and not (duration.isdigit() and int(duration) < 86_400_000):
        return _error("durationMs must be a whole number of milliseconds.", 400)
    limit = limit_for(media_type)
    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > limit:
        return _error(f"{kind_for(media_type).capitalize()} files are limited to {limit // (1024 * 1024)} MB.", 413)
    store = store_for(request.app)
    try:
        sha256, size = await store.put_stream(request.stream(), limit)
    except MediaTooLarge:
        _LOG.info("media.routes.upload: %s over its limit", name)
        return _error(f"{kind_for(media_type).capitalize()} files are limited to {limit // (1024 * 1024)} MB.", 413)
    if size == 0:
        store.delete(sha256)
        return _error("The file is empty.", 400)
    row = MessageMedia(
        kind=kind_for(media_type), media_type=media_type, name=name, size=size, sha256=sha256,
        duration_ms=int(duration) if duration else None,
    )
    async with request.app.state.database.session() as session:
        session.add(row)
        await session.commit()
        return JSONResponse(media_dto(row), status_code=201)


async def _row(session: Any, uuid: str) -> MessageMedia | None:
    return await session.scalar(select(MessageMedia).where(MessageMedia.uuid == uuid))


async def download(request: Request) -> Response:
    async with request.app.state.database.session() as session:
        row = await _row(session, request.path_params["uuid"])
    if row is None or not store_for(request.app).exists(row.sha256):
        return _error("Media not found.", 404)
    inline = row.kind in _INLINE_KINDS and row.media_type not in _NEVER_INLINE
    disposition = "inline" if inline else "attachment"
    return Response(
        store_for(request.app).read(row.sha256),
        media_type=row.media_type,
        headers={
            "Content-Disposition": f"{disposition}; filename*=UTF-8''{quote(row.name)}",
            "X-Content-Type-Options": "nosniff",
            "Content-Security-Policy": "sandbox",
            "Cache-Control": "private, max-age=31536000, immutable",
        },
    )


async def remove(request: Request) -> Response:
    """Drops an upload that was never sent (the user removed it from the composer)."""
    async with request.app.state.database.session() as session:
        row = await _row(session, request.path_params["uuid"])
        if row is None:
            return _error("Media not found.", 404)
        if row.message_id is not None:
            return _error("The file belongs to a message.", 409)
        sha256 = row.sha256
        await session.delete(row)
        await session.commit()
        shared = await session.scalar(
            select(func.count()).select_from(MessageMedia).where(MessageMedia.sha256 == sha256))
    if not shared:
        store_for(request.app).delete(sha256)
    return Response(status_code=204)


def media_routes() -> list[Route]:
    return [
        Route("/api/v1/media/limits", media_limits, methods=["GET"]),
        Route("/api/v1/media", upload, methods=["POST"]),
        Route("/api/v1/media/{uuid}", download, methods=["GET"]),
        Route("/api/v1/media/{uuid}", remove, methods=["DELETE"]),
    ]


__all__ = ["MAX_ATTACHMENTS", "media_dto", "media_routes", "store_for"]
