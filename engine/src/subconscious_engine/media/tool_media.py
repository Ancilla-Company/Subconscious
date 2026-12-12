"""Images and video returned by tools.

A tool (a built-in desktop tool, a client tool on a phone, a tool on a hive peer) returns an
ordinary JSON-shaped result. When it wants the model to *see* something it adds a ``media``
list next to its normal fields::

    {"ok": True, "media": [{"kind": "image", "mime": "image/png", "width": 800,
                            "height": 600, "data": "<base64>", "label": "screen"}]}

Where the result is consumed, :func:`shape_tool_result` decides what the model gets:

* a model that reads images gets them as a follow-up message part (``ToolReturn.content``),
* any other model gets the text fields only, plus a note saying what was withheld and why.

Nothing here ever fails a turn: a malformed part is dropped and the model is told.
"""

from __future__ import annotations

import base64
import binascii
from collections.abc import Sequence
from dataclasses import dataclass, replace
import logging
from typing import Any

from pydantic_ai import BinaryContent, ToolReturn
from pydantic_ai.messages import ModelMessage, ModelRequest, UserPromptPart

_LOG = logging.getLogger(__name__)

MEDIA_KEY = "media"
IMAGE, VIDEO = "image", "video"
IMAGE_TYPES = frozenset({"image/png", "image/jpeg", "image/webp", "image/gif"})
VIDEO_TYPES = frozenset({"video/mp4", "video/webm", "video/quicktime"})
MAX_PARTS = 6
MAX_PART_BYTES = 3 * 1024 * 1024
MAX_TOTAL_BYTES = 8 * 1024 * 1024
# Identifier prefix on every BinaryContent this module creates, so stale ones can be found.
IDENTIFIER_PREFIX = "tool-media:"


@dataclass(frozen=True, slots=True)
class MediaPart:
    kind: str
    mime: str
    data: bytes
    width: int | None = None
    height: int | None = None
    label: str = ""

    def to_json(self) -> dict[str, Any]:
        value: dict[str, Any] = {
            "kind": self.kind, "mime": self.mime,
            "data": base64.b64encode(self.data).decode("ascii"),
        }
        if self.width is not None:
            value["width"] = self.width
        if self.height is not None:
            value["height"] = self.height
        if self.label:
            value["label"] = self.label
        return value

    def summary(self, attached: bool) -> dict[str, Any]:
        value: dict[str, Any] = {"kind": self.kind, "mime": self.mime, "attached": attached}
        if self.width is not None and self.height is not None:
            value["size"] = f"{self.width}x{self.height}"
        if self.label:
            value["label"] = self.label
        return value


@dataclass(frozen=True, slots=True)
class MediaPolicy:
    """What the model that will read the tool result can take in."""

    vision: bool = False
    video: bool = False

    @classmethod
    def from_capabilities(cls, capabilities: Any) -> "MediaPolicy":
        """Only an explicit yes counts; an unknown model is treated as unable to see."""
        if capabilities is None:
            return cls()
        return cls(vision=capabilities.supports("vision"), video=capabilities.supports("video_input"))

    def accepts(self, part: MediaPart) -> bool:
        return self.video if part.kind == VIDEO else self.vision


def parse_part(raw: Any) -> MediaPart:
    """One wire-format media object as a :class:`MediaPart`; ``ValueError`` when unusable."""
    if not isinstance(raw, dict):
        raise ValueError("a media part must be an object")
    kind = raw.get("kind", IMAGE)
    mime = raw.get("mime")
    if kind == IMAGE and mime not in IMAGE_TYPES:
        raise ValueError(f"unsupported image type {mime!r}")
    if kind == VIDEO and mime not in VIDEO_TYPES:
        raise ValueError(f"unsupported video type {mime!r}")
    if kind not in (IMAGE, VIDEO):
        raise ValueError(f"unsupported media kind {kind!r}")
    data = raw.get("data")
    if not isinstance(data, str) or not data:
        raise ValueError("a media part needs base64 data")
    try:
        decoded = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError) as error:
        raise ValueError("media data is not valid base64") from error
    if not decoded:
        raise ValueError("media data is empty")
    if len(decoded) > MAX_PART_BYTES:
        raise ValueError(f"media part is larger than {MAX_PART_BYTES // 1024} KiB")

    def dimension(name: str) -> int | None:
        value = raw.get(name)
        return value if isinstance(value, int) and not isinstance(value, bool) and 0 < value < 100_000 else None

    label = raw.get("label")
    return MediaPart(kind, mime, decoded, dimension("width"), dimension("height"),
                     label.strip()[:200] if isinstance(label, str) else "")


def split_media(result: Any) -> tuple[Any, list[MediaPart], list[str]]:
    """Separate ``media`` from a result. Returns ``(result without media, parts, problems)``."""
    if not isinstance(result, dict) or MEDIA_KEY not in result:
        return result, [], []
    rest = {key: value for key, value in result.items() if key != MEDIA_KEY}
    raw_parts = result[MEDIA_KEY]
    if not isinstance(raw_parts, list):
        return rest, [], ["media was not a list and was dropped"]
    parts: list[MediaPart] = []
    problems: list[str] = []
    total = 0
    for index, raw in enumerate(raw_parts):
        if len(parts) >= MAX_PARTS:
            problems.append(f"only the first {MAX_PARTS} media parts are used")
            break
        try:
            part = parse_part(raw)
        except ValueError as error:
            problems.append(f"media[{index}] dropped: {error}")
            continue
        if total + len(part.data) > MAX_TOTAL_BYTES:
            problems.append(f"media[{index}] dropped: the combined size limit was reached")
            continue
        total += len(part.data)
        parts.append(part)
    return rest, parts, problems


def attach_media(result: Any, parts: Sequence[MediaPart]) -> Any:
    """Put parts back on a result in wire format (used to forward them to another node)."""
    if not parts:
        return result
    base = dict(result) if isinstance(result, dict) else {"result": result}
    base[MEDIA_KEY] = [part.to_json() for part in parts]
    return base


def shape_tool_result(result: Any, policy: MediaPolicy) -> Any:
    """What the model receives for a tool result that may carry media."""
    rest, parts, problems = split_media(result)
    if not parts and not problems:
        return result
    body: dict[str, Any] = dict(rest) if isinstance(rest, dict) else {"result": rest}
    usable = [part for part in parts if policy.accepts(part)]
    withheld = [part for part in parts if not policy.accepts(part)]
    if parts:
        body["media"] = [part.summary(part in usable) for part in parts]
    notes = list(problems)
    if withheld:
        kinds = sorted({part.kind for part in withheld})
        notes.append(
            f"{len(withheld)} {'/'.join(kinds)} part(s) were withheld because the selected model "
            "cannot take that input. Use the text fields of this result instead.")
    if notes:
        body["media_notes"] = notes
    if not usable:
        return body
    content: list[Any] = [
        "Media returned by the tool call above:"
        + "".join(f"\n- {index}: {part.label or part.kind}" for index, part in enumerate(usable, 1))
    ]
    for index, part in enumerate(usable, 1):
        content.append(BinaryContent(
            data=part.data, media_type=part.mime, identifier=f"{IDENTIFIER_PREFIX}{index}"))
    return ToolReturn(return_value=body, content=content)


def shape_text_result(text: str, parts: Sequence[MediaPart], policy: MediaPolicy,
                      problems: Sequence[str] = ()) -> str | ToolReturn:
    """Like :func:`shape_tool_result`, for a tool whose result is already text (remote tools)."""
    if not parts and not problems:
        return text
    usable = [part for part in parts if policy.accepts(part)]
    notes = list(problems)
    withheld = len(parts) - len(usable)
    if withheld:
        notes.append(f"{withheld} image/video part(s) were withheld because the selected model "
                     "cannot take that input; rely on the text.")
    body = text + ("\n[media notes: " + "; ".join(notes) + "]" if notes else "")
    if not usable:
        return body
    content: list[Any] = [
        "Media returned by the tool call above:"
        + "".join(f"\n- {index}: {part.label or part.kind}" for index, part in enumerate(usable, 1))
    ]
    content.extend(BinaryContent(data=part.data, media_type=part.mime,
                                 identifier=f"{IDENTIFIER_PREFIX}{index}")
                   for index, part in enumerate(usable, 1))
    return ToolReturn(return_value=body, content=content)


def prune_stale_media(keep: int = 1):
    """History processor: keep only the newest ``keep`` tool images in the model's context.

    Screens go stale after the next action, and every image is re-sent on every request, so
    older ones are replaced by a short note.
    """

    def is_tool_media(item: Any) -> bool:
        return isinstance(item, BinaryContent) and (item.identifier or "").startswith(IDENTIFIER_PREFIX)

    def process(messages: list[ModelMessage]) -> list[ModelMessage]:
        seen = 0
        out = list(messages)
        for position in range(len(out) - 1, -1, -1):
            message = out[position]
            if not isinstance(message, ModelRequest):
                continue
            changed = False
            parts = list(message.parts)
            for part_index in range(len(parts) - 1, -1, -1):
                part = parts[part_index]
                if not isinstance(part, UserPromptPart) or isinstance(part.content, str):
                    continue
                items = list(part.content)
                for item_index in range(len(items) - 1, -1, -1):
                    if not is_tool_media(items[item_index]):
                        continue
                    seen += 1
                    if seen > keep:
                        items[item_index] = "[an earlier tool image was removed to save context]"
                        changed = True
                if changed:
                    parts[part_index] = replace(part, content=items)
            if changed:
                out[position] = replace(message, parts=parts)
        return out

    return process
