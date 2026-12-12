"""Remove tool-call markup some models leak into their visible text.

DeepSeek-style models mark tool calls with special tokens such as ``<｜DSML｜function_calls>``
(the bars are U+FF5C, the full-width vertical line), ``<｜tool▁calls▁begin｜>`` or
``<|tool_call_begin|>``. The provider turns the call itself into a real tool call, but the
marker (and sometimes the whole block) also arrives as text, so the user saw
``<｜DSML｜function_calls`` at the end of every message that called a tool.

``clean_model_text`` strips it from a finished text. ``ModelTextFilter`` does the same for a
stream: it holds back a short tail that could still become a marker, so a marker split across
chunks is never shown, and drops a whole ``function_calls`` / ``tool_calls`` block up to its
closing marker (or the end of the text).
"""

from __future__ import annotations

import re

# One special token: "<｜...｜...>" (full-width bars) or an ASCII "<|...|>" naming a tool-call token.
_FULL = r"</?\uff5c[^<>\n\uff5c]{0,80}(?:\uff5c[^<>\n\uff5c]{0,80}){0,3}(?:>|$)"
_ASCII = r"</?\|\s*(?:DSML|tool[_\u2581]|function[_\u2581]|end[_\u2581]of|begin[_\u2581]of)[^<>\n|]{0,80}(?:\|[^<>\n|]{0,80}){0,3}(?:>|$)"
_TOKEN = re.compile(f"(?:{_FULL})|(?:{_ASCII})", re.IGNORECASE)

# A block opener whose content is the call itself (XML-ish invoke/parameter lines), and its closer.
_BLOCK_OPEN = re.compile(
    r"<[\uff5c|]\s*(?:DSML[\uff5c|]\s*)?(?:function[_\u2581]calls|tool[_\u2581]calls(?:[_\u2581]begin)?)"
    r"[^<>\n]{0,40}>?", re.IGNORECASE)
_BLOCK_CLOSE = re.compile(
    r"</?[\uff5c|]\s*(?:DSML[\uff5c|]\s*)?(?:function[_\u2581]calls|tool[_\u2581]calls[_\u2581]end)"
    r"[^<>\n]{0,40}>", re.IGNORECASE)

# Longest tail held back while it might still grow into a marker.
_MAX_HOLD = 120


def clean_model_text(text: str) -> str:
    """``text`` without leaked tool-call blocks and special tokens (trailing space trimmed)."""
    if not text or ("\uff5c" not in text and "<|" not in text):
        return text
    out: list[str] = []
    rest = text
    while True:
        opened = _BLOCK_OPEN.search(rest)
        if opened is None:
            out.append(rest)
            break
        out.append(rest[:opened.start()])
        closed = _BLOCK_CLOSE.search(rest, opened.end())
        if closed is None:
            break  # the block runs to the end of the text
        rest = rest[closed.end():]
    cleaned = _TOKEN.sub("", "".join(out))
    return cleaned.rstrip() if cleaned != text else text


def _could_be_marker(tail: str) -> bool:
    """True when ``tail`` (starting at a ``<``) may still become a marker as more text arrives."""
    if len(tail) > _MAX_HOLD or "\n" in tail or ">" in tail:
        return False
    if len(tail) == 1:
        return True
    second = tail[1:2]
    if second == "/":
        return len(tail) == 2 or tail[2:3] in ("\uff5c", "|")
    return second in ("\uff5c", "|")


class ModelTextFilter:
    """Streaming version of ``clean_model_text``: ``feed`` deltas, ``flush`` at the end."""

    def __init__(self) -> None:
        self._held = ""
        self._in_block = False

    def feed(self, delta: str) -> str:
        if not delta:
            return ""
        text = self._held + delta
        self._held = ""
        out: list[str] = []
        while text:
            if self._in_block:
                closed = _BLOCK_CLOSE.search(text)
                if closed is None:
                    # Keep only what could be the start of the closer.
                    cut = text.rfind("<")
                    self._held = text[cut:] if cut >= 0 and _could_be_marker(text[cut:]) else ""
                    return "".join(out)
                text = text[closed.end():]
                self._in_block = False
                continue
            opened = _BLOCK_OPEN.search(text)
            if opened is not None:
                out.append(_TOKEN.sub("", text[:opened.start()]))
                text = text[opened.end():]
                self._in_block = True
                continue
            cut = text.rfind("<")
            if cut >= 0 and _could_be_marker(text[cut:]):
                out.append(_TOKEN.sub("", text[:cut]))
                self._held = text[cut:]
            else:
                out.append(_TOKEN.sub("", text))
            break
        return "".join(out)

    def flush(self) -> str:
        """The held tail, cleaned; resets the filter for the next text."""
        held, in_block = self._held, self._in_block
        self._held, self._in_block = "", False
        if in_block or not held:
            return ""
        return clean_model_text(held)
