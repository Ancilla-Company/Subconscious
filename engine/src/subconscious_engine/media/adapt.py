"""Decides, for each attachment, whether the model reads it natively or through an adapter.

* **native**: sent to the model as a typed part.
* **transcribed**: audio the model cannot hear is turned into text by a speech-to-text model.
* **not readable**: the model is told, in the prompt, that the file exists but cannot be read,
  so it can say so instead of guessing.

A capability that is unknown (``None``) keeps the earlier behaviour and sends the file; only a
capability that is explicitly ``False`` (or missing for video) changes the route.
"""

from __future__ import annotations

import logging
from collections.abc import Collection, Sequence
from dataclasses import dataclass, field
from typing import Any

from subconscious_engine.audio.routes import capabilities_for
from subconscious_engine.audio.services import AudioServiceError, AudioServices
from subconscious_engine.tools import ContextAttachment

from .limits import kind_for

_LOG = logging.getLogger(__name__)
MAX_TRANSCRIPT_CHARS = 20_000


@dataclass(slots=True)
class AttachmentPlan:
    native: list[ContextAttachment] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    transcripts: dict[str, str] = field(default_factory=dict)


async def transcription_model(app: Any) -> Any | None:
    """The first configured model that can turn speech into text, or None."""
    store = getattr(app.state, "model_configuration_store", None)
    if store is not None:
        try:
            listed = await store.list()
        except Exception:
            _LOG.warning("media.adapt.transcription_model: could not list models", exc_info=True)
            listed = []
        for item in listed:
            config = await store.resolve(item.id)
            if config is not None and (await capabilities_for(app, config)).supports("speech_to_text"):
                return config
    # Nothing configured by the user: fall back to the on-device model, if one is ready.
    local = getattr(app.state, "local_speech", None)
    return local.virtual_config() if local is not None else None


def _quoted(name: str) -> str:
    return repr(name)


async def plan_attachments(
    app: Any,
    config: Any,
    attachments: Sequence[ContextAttachment],
    native_types: Collection[str],
    *,
    uploads: Sequence[Any] = (),
) -> AttachmentPlan:
    plan = AttachmentPlan()
    if not attachments:
        return plan
    caps = await capabilities_for(app, config)
    stt: Any | None = None
    stt_searched = False
    for item in attachments:
        kind = kind_for(item.media_type)
        label = f"Attachment {item.id} ({_quoted(item.name)})"
        if kind == "audio":
            hears = caps.audio_input is not False and item.media_type in native_types
            if hears:
                plan.native.append(item)
                continue
            if not stt_searched:
                stt, stt_searched = await transcription_model(app), True
            if stt is None:
                plan.notes.append(
                    f"{label} is audio. This model cannot listen to it and no speech-to-text "
                    "model is configured, so its contents are unavailable.")
                continue
            try:
                audio_services = getattr(app.state, "audio_services", None) or AudioServices()
                text = await audio_services.transcribe(
                    stt, item.content, item.media_type, filename=item.name)
            except AudioServiceError as error:
                _LOG.warning("media.adapt.plan_attachments: transcription failed: %s", error)
                plan.notes.append(f"{label} is audio, but it could not be transcribed ({error}).")
                continue
            plan.transcripts[item.id] = text
            plan.notes.append(
                f"{label} is audio. This model cannot listen to it, so this is its transcript: "
                f"{text[:MAX_TRANSCRIPT_CHARS]!r}")
            continue
        if kind == "video":
            if caps.video_input is True and item.media_type in native_types:
                plan.native.append(item)
            else:
                plan.notes.append(f"{label} is video, which this model cannot watch.")
            continue
        if kind == "image" and caps.vision is False:
            plan.notes.append(f"{label} is an image, which this model cannot see.")
            continue
        if kind == "document" and caps.file_input is False:
            plan.notes.append(f"{label} is a document this model cannot read directly.")
            continue
        if item.media_type in native_types:
            plan.native.append(item)
    return plan
