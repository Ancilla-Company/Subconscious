"""Screenshot helpers: scaling for the model, set-of-marks overlays, change detection."""

from __future__ import annotations

from dataclasses import dataclass
import io
import time
from collections.abc import Callable
from typing import Any

from PIL import Image, ImageChops, ImageDraw

DEFAULT_MAX_EDGE = 1568
MIN_MAX_EDGE = 256
MAX_MAX_EDGE = 4096
_THUMB = (64, 36)


@dataclass(frozen=True, slots=True)
class EncodedImage:
    data: bytes
    mime: str
    width: int
    height: int
    scale: float  # source pixels per encoded pixel


def clamp_edge(value: Any, default: int = DEFAULT_MAX_EDGE) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        return default
    return max(MIN_MAX_EDGE, min(MAX_MAX_EDGE, value))


def downscale(image: Image.Image, max_edge: int) -> tuple[Image.Image, float]:
    """Fit ``image`` inside ``max_edge`` on its longest side. Returns the image and the scale."""
    longest = max(image.size)
    if longest <= max_edge:
        return image, 1.0
    ratio = max_edge / longest
    size = (max(1, round(image.width * ratio)), max(1, round(image.height * ratio)))
    return image.resize(size, Image.LANCZOS), longest / max_edge


def encode(image: Image.Image, max_edge: int = DEFAULT_MAX_EDGE, *, quality: int = 80) -> EncodedImage:
    """JPEG for photographs and large screens, PNG when the picture is small and flat."""
    scaled, scale = downscale(image.convert("RGB"), max_edge)
    buffer = io.BytesIO()
    scaled.save(buffer, "PNG", optimize=False)
    mime, data = "image/png", buffer.getvalue()
    if len(data) > 600 * 1024:
        buffer = io.BytesIO()
        scaled.save(buffer, "JPEG", quality=quality, optimize=True)
        mime, data = "image/jpeg", buffer.getvalue()
    return EncodedImage(data, mime, scaled.width, scaled.height, scale)


def draw_marks(image: Image.Image, boxes: list[tuple[str, tuple[int, int, int, int]]]) -> Image.Image:
    """Draw a numbered box for each ``(label, (l, t, r, b))`` so a vision model can name elements."""
    marked = image.convert("RGB").copy()
    painter = ImageDraw.Draw(marked)
    for label, (left, top, right, bottom) in boxes:
        painter.rectangle((left, top, right, bottom), outline=(255, 0, 80), width=2)
        width = 7 * len(label) + 6
        painter.rectangle((left, max(0, top - 14), left + width, max(14, top)), fill=(255, 0, 80))
        painter.text((left + 3, max(0, top - 13)), label, fill=(255, 255, 255))
    return marked


def _thumbnail(image: Image.Image) -> Image.Image:
    return image.convert("L").resize(_THUMB, Image.BILINEAR)


def changed(before: Image.Image, after: Image.Image, threshold: int = 12) -> bool:
    """True when two screens differ by more than sensor noise."""
    difference = ImageChops.difference(_thumbnail(before), _thumbnail(after))
    return max(difference.getdata()) > threshold if difference.getbbox() else False


def wait_until_settled(
    grab: Callable[[], Image.Image], *, timeout: float = 2.0, interval: float = 0.15,
    stable_samples: int = 2, sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
) -> bool:
    """Poll the screen until it stops changing. Returns ``True`` if it settled in time."""
    deadline = clock() + timeout
    previous = grab()
    stable = 0
    while clock() < deadline:
        sleep(interval)
        current = grab()
        if changed(previous, current):
            stable = 0
        else:
            stable += 1
            if stable >= stable_samples:
                return True
        previous = current
    return False
