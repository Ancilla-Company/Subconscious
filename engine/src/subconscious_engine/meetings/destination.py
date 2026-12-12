"""Where a meeting transcript goes: a folder on this computer.

The island offers a folder picker. Unless the user picks another one, the transcript goes to the
default folder: ``Meetings`` inside the default workspace's first folder, or a temporary folder
when that workspace has no folder (or there is no workspace). Every folder a recording used is
remembered, newest first, so the picker can offer it again.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
from pathlib import Path
import tempfile
from typing import Any

from sqlalchemy import select

from subconscious_engine.storage.models import Network, Workspace

_LOG = logging.getLogger(__name__)

FOLDER = "Meetings"
TEMP_FOLDER = "Subconscious meetings"
MAX_RECENT = 15
MAX_PATH = 1024


def temporary_folder() -> str:
    return str(Path(tempfile.gettempdir()) / TEMP_FOLDER)


def _first_root(raw: str | None) -> str | None:
    try:
        roots = json.loads(raw) if raw else []
    except json.JSONDecodeError:
        return None
    if not isinstance(roots, list):
        return None
    return next((item.strip() for item in roots if isinstance(item, str) and item.strip()), None)


async def default_folder(database: Any) -> tuple[str, str | None]:
    """The default folder and the workspace it belongs to (None for the temporary folder).

    The default workspace is the one the network names, else the oldest workspace.
    """
    async with database.session() as session:
        rows = (await session.execute(select(Workspace.uuid, Workspace.directories)
                                      .where(Workspace.deleted_at.is_(None)).order_by(Workspace.id))).all()
        named = await session.scalar(select(Network.default_workspace_uuid).where(
            Network.default_workspace_uuid.is_not(None)).order_by(Network.id))
    if not rows:
        return temporary_folder(), None
    uuid, directories = next((row for row in rows if row[0] == named), rows[0])
    root = _first_root(directories)
    return (str(Path(root) / FOLDER), uuid) if root else (temporary_folder(), uuid)


def same_folder(first: str, second: str) -> bool:
    return os.path.normcase(os.path.normpath(first)) == os.path.normcase(os.path.normpath(second))


def remember(recent: tuple[str, ...], folder: str) -> tuple[str, ...]:
    """``folder`` first, then the others, without duplicates, at most ``MAX_RECENT``."""
    rest = [item for item in recent if not same_folder(item, folder)]
    return tuple([folder, *rest][:MAX_RECENT])


def check_folder(raw: Any) -> str:
    """A folder the user chose, as an absolute path. ``ValueError`` with a reason when unusable."""
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError("Choose a folder.")
    text = raw.strip()
    if len(text) > MAX_PATH or "\x00" in text:
        raise ValueError("That is not a folder path.")
    path = Path(text).expanduser()
    if not path.is_absolute():
        raise ValueError("Choose a full folder path, such as C:\\Users\\me\\Documents\\Meetings.")
    if path.exists() and not path.is_dir():
        raise ValueError(f"{path} is a file, not a folder.")
    return str(path)


class TranscriptFile:
    """The transcript file, created when recording starts and rewritten as it grows.

    Rewrites open the same file and replace its content, so the file stays the same file.
    """

    def __init__(self, folder: str, workspace_uuid: str | None = None) -> None:
        self.folder = folder
        self.workspace_uuid = workspace_uuid  # the default workspace, for choosing the summary model
        self.temporary = same_folder(folder, temporary_folder())
        self.name = ""
        self._path: Path | None = None

    @property
    def location(self) -> str:
        return "a temporary folder" if self.temporary else self.folder

    @property
    def path(self) -> str:
        return str(self._path) if self._path else ""

    async def create(self, name: str, content: str) -> None:
        folder = Path(self.folder)
        await asyncio.to_thread(folder.mkdir, parents=True, exist_ok=True)
        stem, suffix = name.rsplit(".", 1)
        for attempt in range(1, 50):
            candidate = name if attempt == 1 else f"{stem} ({attempt}).{suffix}"
            path = folder / candidate

            def make() -> None:
                with path.open("x", encoding="utf-8") as stream:
                    stream.write(content)

            try:
                await asyncio.to_thread(make)
            except FileExistsError:
                continue
            self.name, self._path = candidate, path
            return
        raise OSError("Could not find a free file name for the transcript.")

    async def rewrite(self, content: str) -> None:
        if self._path is not None:
            await asyncio.to_thread(self._path.write_text, content, "utf-8")
