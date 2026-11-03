"""What may be attached to a message: kinds, size limits and the kind of a media type.

One definition. Clients read it from ``GET /api/v1/media/limits`` instead of keeping their own
copies of the numbers.
"""

from __future__ import annotations

from typing import Final

MB: Final = 1024 * 1024

MAX_ATTACHMENTS: Final = 5

# Largest single upload per kind, in bytes.
KIND_LIMITS: Final[dict[str, int]] = {
    "text": 10 * MB,
    "document": 20 * MB,
    "image": 20 * MB,
    "audio": 25 * MB,
    "video": 100 * MB,
}

_TEXT_APPLICATION_TYPES: Final = frozenset(
    {"application/json", "application/xml", "application/yaml", "application/toml"}
)


def kind_for(media_type: str) -> str:
    """``text``, ``document``, ``image``, ``audio`` or ``video`` for a media type.

    Anything unknown is a ``document``: stored and offered to tools, never sent to a model as a
    typed part unless the model adapter knows the type.
    """
    base = media_type.split(";", 1)[0].strip().lower()
    if base.startswith("image/"):
        return "image"
    if base.startswith("audio/"):
        return "audio"
    if base.startswith("video/"):
        return "video"
    if base.startswith("text/") or base in _TEXT_APPLICATION_TYPES:
        return "text"
    return "document"


def limit_for(media_type: str) -> int:
    return KIND_LIMITS[kind_for(media_type)]


def limits_payload() -> dict[str, object]:
    return {"maxAttachments": MAX_ATTACHMENTS, "kinds": dict(KIND_LIMITS)}
