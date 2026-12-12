"""Approval-gated filesystem tools.

By default (no directory scope) they accept any path on the machine. When the turn carries a
directory scope (an agent limited to workspace sub-folders, see ``rag.scope``), every path must
resolve inside an allowed folder of one of the workspace roots, with ``..``, symlinks and
junctions followed first. The remote variant (``scoped_resolver``) has its own root list.
"""

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import shutil
from collections.abc import Sequence
from typing import Any, Callable

from sqlalchemy import select

from subconscious_engine.file_changes import record_change, snapshot_before
from subconscious_engine.rag.scope import WorkspaceAccessScope, ancestor_paths
from subconscious_engine.storage.models import Workspace
from subconscious_engine.tools.document_files import SUPPORTED, read_document, write_document
import logging
_LOG = logging.getLogger(__name__)

OUTSIDE_SCOPE = "That path is outside the folders this agent may use."

ToolFactory = Callable[[Any], Any]
ToolEntry = tuple[str, str, str, ToolFactory]


def _path(value: str) -> Path:
    if not value:
        raise ValueError("A filesystem path is required.")
    return Path(value).expanduser()


def _summary(path: Path) -> dict[str, Any]:
    return {
        "path": str(path),
        "name": path.name,
        "isDirectory": path.is_dir(),
        "isFile": path.is_file(),
        "isSymlink": path.is_symlink(),
    }


class OutsideRootsError(ValueError):
    """A path resolved outside the folders a remote caller may touch."""


async def workspace_root_paths(session: Any, workspace_uuid: str | None) -> list[str]:
    """The workspace's root folders, in root-index order (empty when none or unreadable)."""
    raw = await session.scalar(select(Workspace.directories).where(Workspace.uuid == workspace_uuid))
    try:
        values = json.loads(raw) if raw else []
    except json.JSONDecodeError:
        _LOG.warning("tools.filesystem_tools.workspace_root_paths: workspace directories are not JSON",
                     exc_info=True)
        return []
    if not isinstance(values, list):
        return []
    return [str(item.get("path") if isinstance(item, dict) else item) for item in values]


class ScopeView:
    """Where a path sits among the workspace roots, judged against a directory scope."""

    def __init__(self, roots: Sequence[str], scope: WorkspaceAccessScope) -> None:
        self.roots = [Path(root).expanduser().resolve() for root in roots]
        self.scope = scope

    def _split(self, real: Path) -> tuple[int, str] | None:
        for index, root in enumerate(self.roots):
            try:
                relative = real.relative_to(root)
            except ValueError:
                _LOG.debug("tools.filesystem_tools.ScopeView._split: not under root %s", index)
                continue
            text = relative.as_posix()
            return index, "" if text == "." else text
        return None

    def real(self, value: str) -> Path:
        if not isinstance(value, str) or not value.strip() or "\x00" in value:
            raise ValueError("A filesystem path is required.")
        if not self.roots:
            raise PermissionError("This workspace has no folders this agent may use.")
        candidate = Path(value).expanduser()
        if not candidate.is_absolute():
            candidate = self.roots[0] / candidate  # relative paths start at the first workspace folder
        return candidate.resolve()

    def check(self, value: str) -> Path:
        """The resolved path, or ``PermissionError`` without naming anything outside the scope."""
        real = self.real(value)
        placed = self._split(real)
        if placed is None or not self.scope.allows(*placed):
            raise PermissionError(OUTSIDE_SCOPE)
        return real

    def navigable(self, real: Path) -> bool:
        """A folder above an allowed one: it may be listed, but only its way down is visible."""
        placed = self._split(real)
        if placed is None:
            return False
        index, relative = placed
        prefixes = self.scope.allowed_prefixes(index)
        if prefixes is None:
            return True
        return bool(prefixes) and (relative == "" or relative in ancestor_paths(prefixes))

    def visible(self, real: Path) -> bool:
        placed = self._split(real)
        return placed is not None and (self.scope.allows(*placed) or self.navigable(real))


def scoped_resolver(roots: Callable[[], Sequence[str]]) -> Callable[[str], Path]:
    """Build a path resolver that only accepts paths inside ``roots``.

    The path is resolved to its real location first (``..`` collapsed, symlinks and
    junctions followed, drive/case normalised on Windows), then compared against
    the resolved roots. Relative paths are taken relative to the first root. Roots
    are re-read on every call so configuration changes apply immediately.
    """

    def resolve(value: str) -> Path:
        if not isinstance(value, str) or not value or "\x00" in value:
            raise ValueError("A filesystem path is required.")
        current = [Path(root).resolve() for root in roots()]
        if not current:
            raise OutsideRootsError("No folders are shared for remote filesystem access.")
        if os.name == "nt":
            # Device paths (\\?\, \\.\) and NTFS alternate data streams bypass naive prefix checks.
            if value.startswith(("\\\\?\\", "\\\\.\\", "//?/", "//./")):
                raise OutsideRootsError("Path is outside the shared folders.")
            if ":" in (value[2:] if len(value) > 1 and value[1] == ":" else value):
                raise OutsideRootsError("Path is outside the shared folders.")
        candidate = Path(value)
        if not candidate.is_absolute():
            candidate = current[0] / candidate
        real = candidate.resolve()
        folded = os.path.normcase(str(real))
        for root in current:
            base = os.path.normcase(str(root))
            if folded == base or folded.startswith(base.rstrip("\\/") + os.sep):
                return real
        raise OutsideRootsError("Path is outside the shared folders.")

    return resolve


def _locator(context: Any, resolve: Callable[[str], Path], scoped: bool) -> Callable[[str], Any]:
    """``await locate(path)``: the resolved path, limited to the turn's directory scope if it has one."""

    async def view() -> ScopeView | None:
        scope = getattr(context, "scope", None)
        if scoped or not isinstance(scope, WorkspaceAccessScope) or scope.is_unrestricted:
            return None
        async with context.database.session() as session:
            roots = await workspace_root_paths(session, context.workspace_uuid)
        return ScopeView(roots, scope)

    async def locate(value: str) -> Path:
        restricted = await view()
        return resolve(value) if restricted is None else restricted.check(value)

    locate.view = view  # type: ignore[attr-defined]
    return locate


def filesystem_tool_entries(resolve: Callable[[str], Path] = _path) -> list[ToolEntry]:
    """Tool definitions. ``resolve`` maps a user supplied path to a ``Path``.

    The default accepts any path (local use, approval gated) unless the turn has a directory
    scope, which then confines every path to the allowed workspace folders. The remote variant
    passes ``scoped_resolver`` and also stops directory copies from following links.
    """
    scoped = resolve is not _path

    def list_filesystem_directory(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def list_directory(path: str) -> dict[str, Any]:
            restricted = await locate.view()
            if restricted is None:
                directory = resolve(path)
            else:
                directory = restricted.real(path)
                if not restricted.visible(directory):
                    raise PermissionError(OUTSIDE_SCOPE)
            if not directory.is_dir():
                raise ValueError(f"Not a directory: {directory}")

            def read() -> list[dict[str, Any]]:
                found = list(directory.iterdir())
                if restricted is not None:
                    # Above an allowed folder only the way down is shown, never its siblings.
                    found = [item for item in found if restricted.visible(item.resolve())]
                return [_summary(item) for item in found]

            entries = await asyncio.to_thread(read)
            return {"path": str(directory), "entries": sorted(entries, key=lambda item: item["name"].casefold())}
        return list_directory

    def read_filesystem_file(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def read_file(path: str, encoding: str = "utf-8") -> dict[str, Any]:
            file = await locate(path)
            if not file.is_file():
                return {"status": "error", "path": str(file),
                        "error": "The requested path is not a file."}
            try:
                if file.suffix.casefold() in SUPPORTED:
                    return {"status": "success", **await asyncio.to_thread(read_document, file)}
                content = await asyncio.to_thread(file.read_text, encoding=encoding)
            except (UnicodeError, LookupError) as error:
                _LOG.warning("tools.filesystem_tools.filesystem_tool_entries.read_filesystem_file.read_file: handled (UnicodeError, LookupError); continuing with fallback", exc_info=True)
                return {
                    "status": "error",
                    "path": str(file),
                    "error": (
                        f"The file cannot be read as {encoding} text and may be binary. "
                        "Supported binary documents are PDF, DOCX, XLSX, and PPTX. "
                        f"Details: {error}"
                    ),
                }
            except Exception as error:
                _LOG.exception("tools.filesystem_tools.filesystem_tool_entries.read_filesystem_file.read_file: handled Exception; continuing with fallback")
                return {"status": "error", "path": str(file), "error": str(error)}
            return {"status": "success", "path": str(file), "format": "text",
                    "encoding": encoding, "content": content}
        return read_file

    def write_filesystem_file(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def write_file(path: str, content: Any, create_parents: bool = False,
                             encoding: str = "utf-8") -> dict[str, Any]:
            file = await locate(path)
            try:
                if file.suffix.casefold() in SUPPORTED:
                    return await asyncio.to_thread(
                        write_document, file, content, create_parents
                    )
                if not isinstance(content, str):
                    return {"status": "error", "path": str(file),
                            "error": "Text file content must be a string."}
                def write() -> tuple[bool, str | None]:
                    recordable, before = snapshot_before(file, encoding)
                    if create_parents:
                        file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_text(content, encoding=encoding)
                    return recordable, before
                recordable, before = await asyncio.to_thread(write)
                if recordable:
                    record_change(file, before, content)
            except Exception as error:
                _LOG.exception("tools.filesystem_tools.filesystem_tool_entries.write_filesystem_file.write_file: handled Exception; continuing with fallback")
                return {"status": "error", "path": str(file), "error": str(error)}
            return {"status": "written", "path": str(file), "format": "text",
                    "characters": len(content)}
        return write_file

    def create_filesystem_file(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def create_file(path: str, content: str = "", create_parents: bool = False,
                              encoding: str = "utf-8") -> dict[str, Any]:
            file = await locate(path)
            def create() -> None:
                if create_parents:
                    file.parent.mkdir(parents=True, exist_ok=True)
                with file.open("x", encoding=encoding) as stream:
                    stream.write(content)
            await asyncio.to_thread(create)
            record_change(file, None, content)
            return {"status": "created", "path": str(file), "characters": len(content)}
        return create_file

    def create_filesystem_directory(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def create_directory(path: str, create_parents: bool = False) -> dict[str, Any]:
            directory = await locate(path)
            await asyncio.to_thread(directory.mkdir, parents=create_parents, exist_ok=False)
            return {"status": "created", **_summary(directory)}
        return create_directory

    def delete_filesystem_path(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def delete_path(path: str, recursive: bool = False) -> dict[str, str]:
            target = await locate(path)
            def delete() -> None:
                if target.is_symlink() or target.is_file():
                    if not target.is_symlink():
                        recordable, before = snapshot_before(target)
                        if recordable:
                            record_change(target, before, None)
                    target.unlink()
                elif target.is_dir():
                    shutil.rmtree(target) if recursive else target.rmdir()
                else:
                    raise FileNotFoundError(target)
            await asyncio.to_thread(delete)
            return {"status": "deleted", "path": str(target)}
        return delete_path

    def move_filesystem_path(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def move_path(source: str, destination: str, create_parents: bool = False) -> dict[str, str]:
            origin, target = await locate(source), await locate(destination)
            def move() -> None:
                if create_parents:
                    target.parent.mkdir(parents=True, exist_ok=True)
                shutil.move(str(origin), str(target))
            await asyncio.to_thread(move)
            return {"status": "moved", "source": str(origin), "destination": str(target)}
        return move_path

    def copy_filesystem_path(context: Any) -> Any:
        locate = _locator(context, resolve, scoped)

        async def copy_path(source: str, destination: str, create_parents: bool = False) -> dict[str, str]:
            origin, target = await locate(source), await locate(destination)
            confined = scoped or (await locate.view()) is not None

            def copy() -> None:
                if create_parents:
                    target.parent.mkdir(parents=True, exist_ok=True)
                if origin.is_dir():
                    # Confined copies keep links as links so a link inside an allowed folder
                    # cannot pull outside content into it.
                    shutil.copytree(origin, target, symlinks=confined)
                else:
                    shutil.copy2(origin, target)
            await asyncio.to_thread(copy)
            return {"status": "copied", "source": str(origin), "destination": str(target)}
        return copy_path

    scope_note = " An agent limited to some workspace folders can only reach those."
    return [
        ("filesystem", "list_filesystem_directory", "List a directory (any path unless the agent is limited to workspace folders; relative paths start at the first workspace folder)." + scope_note, list_filesystem_directory),
        ("filesystem", "read_filesystem_file", "Read a file at any path. Supports UTF-8 text files with any extension, plus PDF (.pdf), Word (.docx), Excel (.xlsx), and PowerPoint (.pptx). PDF/Office files return structured extracted text, pages, paragraphs, tables, sheets, cells, or slides; scanned PDFs require OCR and may contain no extractable text. Other binary formats are unsupported." + scope_note, read_filesystem_file),
        ("filesystem", "write_filesystem_file", "Create or overwrite a file at any path. Supports UTF-8 text files with any extension, plus generated PDF (.pdf), Word (.docx), Excel (.xlsx), and PowerPoint (.pptx) documents. Document content may be plain text or the structured result from read_filesystem_file; advanced source formatting and embedded media are not preserved." + scope_note, write_filesystem_file),
        ("filesystem", "create_filesystem_file", "Create a new text file at any path." + scope_note, create_filesystem_file),
        ("filesystem", "create_filesystem_directory", "Create a directory at any path." + scope_note, create_filesystem_directory),
        ("filesystem", "delete_filesystem_path", "Delete a file, link, or directory at any path." + scope_note, delete_filesystem_path),
        ("filesystem", "move_filesystem_path", "Move a file or directory between any paths." + scope_note, move_filesystem_path),
        ("filesystem", "copy_filesystem_path", "Copy a file or directory between any paths." + scope_note, copy_filesystem_path),
    ]
