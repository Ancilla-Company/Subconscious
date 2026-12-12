"""The changes a tool made to text files, recorded so the chat can show them later.

A file tool calls :func:`record_change` with the text before and after. While a tool call
runs, the toolset (``agents.ResilientToolset``, the graph tool runner) holds a collector open
with :func:`capture_changes`; whatever the tool recorded is attached to that call's
``tool.call`` event as ``changes`` and stored in the thread's ``tool`` message. It is not part
of the result the model sees, so it costs no context.

A change is ``{"path", "op", "diff", "added", "removed", "truncated"}``:

* ``path``: the absolute path of the file, as the tool resolved it;
* ``op``: ``modified``, ``created`` or ``deleted``;
* ``diff``: a unified diff (``@@`` hunks with 3 lines of context, no file header), at most
  :data:`MAX_DIFF_CHARS` characters; ``truncated`` is true when it was cut at a line;
* ``added`` / ``removed``: line counts of the whole change, also when ``diff`` was cut.

Only text is recorded: a file that is not valid text, contains NUL bytes or is larger than
:data:`MAX_TEXT_BYTES` has no change record.
"""

from __future__ import annotations

import difflib
import logging
from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from pathlib import Path
from typing import Any

_LOG = logging.getLogger(__name__)

MAX_DIFF_CHARS = 256 * 1024
MAX_TEXT_BYTES = 2 * 1024 * 1024

_collector: ContextVar[list[dict[str, Any]] | None] = ContextVar("file_change_collector", default=None)


@contextmanager
def capture_changes() -> Iterator[list[dict[str, Any]]]:
    """Collect the changes recorded while the block runs (per task, so calls do not mix)."""
    collected: list[dict[str, Any]] = []
    token = _collector.set(collected)
    try:
        yield collected
    finally:
        _collector.reset(token)


def read_text_snapshot(path: Path, encoding: str = "utf-8") -> str | None:
    """The file's text, or None when it does not exist, is not text or is too large."""
    try:
        if not path.is_file() or path.stat().st_size > MAX_TEXT_BYTES:
            return None
        data = path.read_bytes()
        if b"\x00" in data:
            return None
        return data.decode(encoding)
    except (OSError, UnicodeError, LookupError):
        _LOG.debug("file_changes.read_text_snapshot: %s is not readable text; no diff", path,
                   exc_info=True)
        return None


def snapshot_before(path: Path, encoding: str = "utf-8") -> tuple[bool, str | None]:
    """``(recordable, text)`` for a file about to change.

    ``text`` is None for a file that does not exist yet. ``recordable`` is False for a file
    that exists but is binary, not in ``encoding`` or too large: no change is recorded for it.
    """
    try:
        if not path.exists():
            return True, None
    except OSError:
        _LOG.debug("file_changes.snapshot_before: cannot stat %s; no diff", path, exc_info=True)
        return False, None
    text = read_text_snapshot(path, encoding)
    return text is not None, text


def build_change(path: str, before: str | None, after: str | None) -> dict[str, Any] | None:
    """The change from ``before`` to ``after`` (None means the file did not / does not exist)."""
    if before is None and after is None:
        return None
    if before is None:
        op = "created"
    elif after is None:
        op = "deleted"
    else:
        op = "modified"
    old = (before or "").splitlines()
    new = (after or "").splitlines()
    lines = list(difflib.unified_diff(old, new, n=3, lineterm=""))
    # The first two lines are the ``---`` / ``+++`` file header, which the client does not need.
    body = lines[2:]
    added = sum(1 for line in body if line.startswith("+"))
    removed = sum(1 for line in body if line.startswith("-"))
    kept: list[str] = []
    size = 0
    truncated = False
    for line in body:
        size += len(line) + 1
        if size > MAX_DIFF_CHARS:
            truncated = True
            break
        kept.append(line)
    return {"path": path, "op": op, "diff": "\n".join(kept), "added": added,
            "removed": removed, "truncated": truncated}


def record_change(path: Path | str, before: str | None, after: str | None) -> None:
    """Report a text change to the tool call in progress; a no-op outside one."""
    collected = _collector.get()
    if collected is None:
        return
    try:
        change = build_change(str(path), before, after)
    except Exception:  # recording a change must never fail the tool that made it
        _LOG.warning("file_changes.record_change: could not build the change", exc_info=True)
        return
    if change is not None:
        collected.append(change)


def merge_changes(changes: list[dict[str, Any]]) -> dict[str, Any] | None:
    """What one tool call changed: the last change it made (a call edits one file)."""
    return changes[-1] if changes else None
