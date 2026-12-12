"""Workspace-scoped composition over the local, search-first knowledge catalog.

Each workspace root keeps a SQLite sidecar holding its file tree, deterministic summaries,
BM25 full-text index and a knowledge-graph projection. Nothing here needs a model: the tree is
cataloged cheaply and file content is read only on demand.

Every operation honours a directory scope. The effective scope is the workspace's own policy
(``Workspace.rag_scopes``) intersected with whatever the caller carries (agent and thread
layers), so no caller can see more than the workspace allows.
"""

from __future__ import annotations

import asyncio
from dataclasses import asdict, dataclass
import json
import logging
import os
from pathlib import Path
import sqlite3
import time
from typing import Any

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.rag import SIDECAR_DIRNAME, SidecarStore, WorkspaceIndexer
from subconscious_engine.rag.scope import (
    ScopeError, WorkspaceAccessScope, ancestor_paths, normalize_prefix,
)
from subconscious_engine.services.workspace_files import WorkspaceFileError, WorkspaceFileService
from subconscious_engine.storage.models import Workspace

_LOG = logging.getLogger(__name__)
_DAY_SECONDS = 24 * 60 * 60
# A pass is "due" slightly early so a loop that wakes every 24 hours never skips a day.
_DUE_SECONDS = 23 * 60 * 60

# Every search mode is served from the catalog. The older names are kept as aliases so
# existing clients and stored prompts keep working; there is no vector or hybrid search.
SEARCH_MODES = frozenset({"bm25", "search", "keyword", "vector", "hybrid"})
_SCOPE_DENIED = "The requested path is not available in this scope."
DEFAULT_INSPECT_CHARS = 40_000
MAX_INSPECT_CHARS = 200_000


class RagServiceError(RuntimeError):
    def __init__(self, status_code: int, message: str) -> None:
        super().__init__(message)
        self.status_code = status_code


@dataclass(frozen=True, slots=True)
class _Root:
    index: int
    original_path: str
    path: Path
    enabled: bool


class WorkspaceRagService:
    def __init__(self) -> None:
        self._root_locks: dict[str, asyncio.Lock] = {}

    # ------------------------------------------------------------------ roots

    async def _workspace(self, session: AsyncSession, workspace_uuid: str) -> Workspace:
        workspace = await session.scalar(
            select(Workspace).where(Workspace.uuid == workspace_uuid)
        )
        if workspace is None:
            raise RagServiceError(404, "The requested workspace does not exist.")
        return workspace

    async def _root_specs(self, session: AsyncSession, workspace_uuid: str) -> tuple[Workspace, list[_Root]]:
        workspace = await self._workspace(session, workspace_uuid)
        try:
            values = json.loads(workspace.directories) if workspace.directories else []
        except (TypeError, json.JSONDecodeError) as error:
            raise RagServiceError(400, "Workspace directories must be valid JSON.") from error
        if not isinstance(values, list):
            raise RagServiceError(400, "Workspace directories must be a JSON array.")

        disabled_paths: set[str] = set()
        try:
            rag_config = json.loads(workspace.rag_config) if workspace.rag_config else {}
        except (TypeError, json.JSONDecodeError):
            _LOG.warning("services.rag_service.WorkspaceRagService._root_specs: handled (TypeError, json.JSONDecodeError); continuing with fallback", exc_info=True)
            rag_config = {}
        if isinstance(rag_config, dict):
            configured_roots = rag_config.get("roots")
            if isinstance(configured_roots, list):
                for configured in configured_roots:
                    if isinstance(configured, dict) and isinstance(configured.get("path"), str) \
                            and configured.get("enabled") is False:
                        disabled_paths.add(self._path_key(configured["path"]))

        roots: list[_Root] = []
        for index, value in enumerate(values):
            if not isinstance(value, str):
                raise RagServiceError(400, "Workspace roots must be absolute directory paths.")
            root = Path(value).expanduser()
            junction = getattr(root, "is_junction", lambda: False)
            if not root.is_absolute() or not root.is_dir() or root.is_symlink() or junction():
                raise RagServiceError(
                    400, "Workspace roots must be existing, non-reparse absolute directories."
                )
            resolved = root.resolve()
            roots.append(_Root(index, value, resolved, self._path_key(resolved) not in disabled_paths))
        return workspace, roots

    @staticmethod
    def _path_key(path: str | Path) -> str:
        try:
            resolved = Path(path).expanduser().resolve(strict=False)
        except (OSError, RuntimeError):
            _LOG.warning("services.rag_service.WorkspaceRagService._path_key: handled (OSError, RuntimeError); continuing with fallback", exc_info=True)
            resolved = Path(path).expanduser()
        return os.path.normcase(os.path.normpath(str(resolved)))

    async def roots(self, session: AsyncSession, workspace_uuid: str) -> list[Path]:
        _, roots = await self._root_specs(session, workspace_uuid)
        return [root.path for root in roots]

    def _lock(self, root: Path) -> asyncio.Lock:
        return self._root_locks.setdefault(os.path.normcase(str(root)), asyncio.Lock())

    # ------------------------------------------------------------------ scope

    @staticmethod
    def workspace_scope_of(workspace: Workspace) -> WorkspaceAccessScope:
        """The workspace's own policy. An unreadable policy denies access (fail closed)."""
        try:
            scope = WorkspaceAccessScope.from_json(workspace.rag_scopes)
        except ScopeError:
            _LOG.warning("services.rag_service: invalid workspace RAG scope; denying access",
                         exc_info=True)
            return WorkspaceAccessScope.denied()
        return scope if scope is not None else WorkspaceAccessScope.unrestricted()

    def _effective_scope(self, workspace: Workspace,
                         scope: WorkspaceAccessScope | None) -> WorkspaceAccessScope:
        """The caller's scope narrowed by the workspace's: a caller can never exceed it."""
        return self.workspace_scope_of(workspace).intersect(scope)

    @staticmethod
    def _prefixes(scope: WorkspaceAccessScope, root_index: int,
                  directory: str | None) -> tuple[str, ...] | None:
        """Effective prefixes for a root: the scope, narrowed (never widened) by ``directory``."""
        try:
            return scope.narrow(root_index, directory)
        except ScopeError as error:
            raise RagServiceError(400, "The directory filter is not a valid relative path.") from error

    @staticmethod
    def _select_roots(roots: list[_Root], scope: WorkspaceAccessScope,
                      root_index: int | None) -> list[_Root]:
        return [root for root in roots if root.enabled
                and (root_index is None or root.index == root_index)
                and scope.root_allowed(root.index)]

    # ---------------------------------------------------------------- catalog

    async def _catalog_root(self, root: _Root,
                            prefixes: tuple[str, ...] | None = None) -> dict[str, Any]:
        async with self._lock(root.path):
            async with WorkspaceIndexer(root.path) as indexer:
                summary = await indexer.run_catalog(prefixes)
        return {"rootIndex": root.index, **asdict(summary)}

    async def index(self, session: AsyncSession, workspace_uuid: str, *,
                    scope: WorkspaceAccessScope | None = None) -> dict[str, Any]:
        """Refresh the file tree of every enabled root. Reads no ordinary file content: only
        files already indexed are re-read if they changed, plus a small demand promotion."""
        workspace, roots = await self._root_specs(session, workspace_uuid)
        effective = self._effective_scope(workspace, scope)
        summaries = [
            await self._catalog_root(root, self._prefixes(effective, root.index, None))
            for root in self._select_roots(roots, effective, None)
        ]
        return {"roots": summaries}

    async def index_root(self, session: AsyncSession, workspace_uuid: str, root_index: int,
                         *, scope: WorkspaceAccessScope | None = None) -> dict[str, Any]:
        workspace, roots = await self._root_specs(session, workspace_uuid)
        if root_index < 0 or root_index >= len(roots):
            raise RagServiceError(404, "The requested workspace root does not exist.")
        if not roots[root_index].enabled:
            raise RagServiceError(409, "The requested workspace root is disabled for RAG.")
        effective = self._effective_scope(workspace, scope)
        if not effective.root_allowed(root_index):
            raise RagServiceError(403, _SCOPE_DENIED)
        return await self._catalog_root(
            roots[root_index], self._prefixes(effective, root_index, None))

    async def tree(self, session: AsyncSession, workspace_uuid: str, root_index: int,
                   directory: str = "", *, scope: WorkspaceAccessScope | None = None,
                   limit: int = 500) -> list[dict[str, Any]]:
        """Direct children of a directory from the catalog, limited to the caller's scope."""
        workspace, roots = await self._root_specs(session, workspace_uuid)
        effective = self._effective_scope(workspace, scope)
        matching = self._select_roots(roots, effective, root_index)
        if not matching:
            raise RagServiceError(403, _SCOPE_DENIED)
        root = matching[0]
        prefixes = self._prefixes(effective, root.index, None)
        try:
            parent = normalize_prefix(directory)
        except ScopeError as error:
            raise RagServiceError(400, "The directory is not a valid relative path.") from error
        if parent and not effective.allows(root.index, parent) \
                and parent not in ancestor_paths(prefixes):
            raise RagServiceError(403, _SCOPE_DENIED)
        if not (root.path / SIDECAR_DIRNAME / "sidecar.db").is_file():
            return []
        store = SidecarStore.open_readonly(root.path)
        if store is None:
            return []
        try:
            if not store.has_catalog():
                return []
            return [{**item, "rootIndex": root.index}
                    for item in store.list_children(parent, prefixes, max(1, min(limit, 2000)))]
        except sqlite3.Error:
            _LOG.warning("services.rag_service.tree: catalog unreadable", exc_info=True)
            return []
        finally:
            store.close()

    async def index_files(self, session: AsyncSession, workspace_uuid: str, root_index: int,
                          paths: list[str], *, scope: WorkspaceAccessScope | None = None
                          ) -> list[dict[str, Any]]:
        """Deep-index specific files on demand. Scope is asserted before any file is read."""
        workspace, roots = await self._root_specs(session, workspace_uuid)
        effective = self._effective_scope(workspace, scope)
        matching = self._select_roots(roots, effective, root_index)
        if not matching:
            raise RagServiceError(403, _SCOPE_DENIED)
        root = matching[0]
        canonical: list[str] = []
        for path in paths[:50]:
            try:
                canonical.append(effective.assert_allowed(root.index, path))
            except PermissionError as error:
                raise RagServiceError(403, _SCOPE_DENIED) from error
        outcomes: list[dict[str, Any]] = []
        if not canonical:
            return outcomes  # an empty list must never widen into a whole-root refresh
        async with self._lock(root.path):
            async with WorkspaceIndexer(root.path) as indexer:
                def work() -> None:
                    # Make sure the tree knows these files, then deep-index each one.
                    indexer.refresh_catalog_sync(tuple(canonical))
                    indexer.store.record_usage(canonical, deep_index=True)
                    for path in canonical:
                        try:
                            state = indexer.index_file_sync(path)
                        except (OSError, UnicodeError, ValueError) as error:
                            _LOG.warning("services.rag_service.index_files: could not index %s",
                                         path, exc_info=True)
                            indexer.store.catalog_set_state(path, "error", str(error))
                            state = "error"
                        outcomes.append({"rootIndex": root.index, "path": path, "state": state})
                await asyncio.to_thread(work)
        return outcomes

    async def inspect_file(self, session: AsyncSession, workspace_uuid: str, root_index: int,
                           path: str, *, scope: WorkspaceAccessScope | None = None,
                           offset: int = 0, max_chars: int = DEFAULT_INSPECT_CHARS
                           ) -> dict[str, Any]:
        """Read one workspace file's text, within scope. Counts as demand for indexing.

        Sensitive files are never read. The read goes through ``WorkspaceFileService`` so its
        containment, reparse-point and size protections apply. The call also bumps the file's
        usage counters, so files that are inspected often are promoted into the content index.
        """
        workspace, roots = await self._root_specs(session, workspace_uuid)
        effective = self._effective_scope(workspace, scope)
        root = next((item for item in roots if item.index == root_index), None)
        if root is None:
            raise RagServiceError(404, "The requested workspace root does not exist.")
        try:
            canonical = effective.assert_allowed(root.index, path)
        except PermissionError as error:
            raise RagServiceError(403, _SCOPE_DENIED) from error
        if not canonical:
            raise RagServiceError(400, "A workspace-relative file path is required.")
        if any(part.casefold() == SIDECAR_DIRNAME for part in canonical.split("/")):
            raise RagServiceError(403, _SCOPE_DENIED)
        if WorkspaceIndexer._is_sensitive(canonical):
            return {
                "rootIndex": root.index, "path": canonical, "sensitive": True,
                "metadata_only": True, "indexState": "metadata_only", "truncated": False,
                "content": (f"Sensitive file exists at {canonical}; "
                            "its content was deliberately excluded."),
            }
        try:
            result = await WorkspaceFileService(session).read(workspace_uuid, root.index, canonical)
        except WorkspaceFileError as error:
            raise RagServiceError(error.status_code, str(error)) from error
        state = await asyncio.to_thread(self._note_read, root.path, canonical)
        start = max(0, offset)
        size = max(1, min(max_chars, MAX_INSPECT_CHARS))
        text = result.content
        return {
            "rootIndex": root.index, "path": canonical, "content": text[start:start + size],
            "offset": start, "totalChars": len(text), "truncated": start + size < len(text),
            "version": result.version, "indexState": state,
        }

    @staticmethod
    def _note_read(root: Path, path: str) -> str | None:
        """Record an explicit read and return the file's index state (best effort)."""
        if not (root / SIDECAR_DIRNAME / "sidecar.db").is_file():
            return None
        try:
            with SidecarStore(root, create=True) as store:
                if not store.has_catalog():
                    return None
                store.record_usage([path], explicit_read=True)
                node = store.get_node(path)
                return None if node is None else str(node["index_state"])
        except sqlite3.Error:
            _LOG.warning("services.rag_service._note_read: usage not recorded", exc_info=True)
            return None

    # ----------------------------------------------------------------- search

    async def search(self, session: AsyncSession, workspace_uuid: str, query: str,
                     mode: str = "bm25", limit: int = 8, *,
                     scope: WorkspaceAccessScope | None = None, root_index: int | None = None,
                     directory: str | None = None, extensions: list[str] | None = None,
                     include_unindexed: bool = True) -> list[dict[str, Any]]:
        """BM25 search over the file tree and indexed content, limited to the caller's scope.

        ``mode`` is accepted for compatibility; ``keyword``, ``vector`` and ``hybrid`` are
        served by the same BM25 search.
        """
        if mode not in SEARCH_MODES:
            raise RagServiceError(400, "RAG mode must be bm25 (or the legacy keyword, vector, hybrid).")
        workspace, roots = await self._root_specs(session, workspace_uuid)
        effective = self._effective_scope(workspace, scope)
        combined: list[dict[str, Any]] = []
        for root in self._select_roots(roots, effective, root_index):
            prefixes = self._prefixes(effective, root.index, directory)
            if prefixes == () or not (root.path / SIDECAR_DIRNAME / "sidecar.db").is_file():
                continue
            try:
                store = SidecarStore(root.path, create=True)  # upgrades an older sidecar
            except sqlite3.Error:
                _LOG.warning("services.rag_service.search: sidecar unavailable", exc_info=True)
                continue
            try:
                if not store.has_catalog():
                    continue
                results = await asyncio.to_thread(
                    store.catalog_search, query, limit, prefixes, extensions, include_unindexed)
                if results:
                    paths = [str(item["path"]) for item in results]
                    await asyncio.to_thread(store.record_usage, paths, hits=paths[:3])
                combined.extend({**item, "rootIndex": root.index} for item in results)
            except sqlite3.Error:
                _LOG.warning("services.rag_service.search: query failed", exc_info=True)
            finally:
                store.close()
        combined.sort(key=lambda item: (-float(item.get("score", 0.0)),
                                        int(item.get("rootIndex", 0)), str(item.get("path", ""))))
        return combined[:limit]

    async def graph(self, session: AsyncSession, workspace_uuid: str, query: str, *,
                    scope: WorkspaceAccessScope | None = None, root_index: int | None = None,
                    directory: str | None = None, depth: int = 2,
                    limit: int = 20) -> list[dict[str, Any]]:
        """Knowledge-graph search over the stored tree, restricted to the authorized subgraph."""
        workspace, roots = await self._root_specs(session, workspace_uuid)
        effective = self._effective_scope(workspace, scope)
        combined: list[dict[str, Any]] = []
        for root in self._select_roots(roots, effective, root_index):
            prefixes = self._prefixes(effective, root.index, directory)
            if prefixes == () or not (root.path / SIDECAR_DIRNAME / "sidecar.db").is_file():
                continue
            store = SidecarStore.open_readonly(root.path)
            if store is None:
                continue
            try:
                found = await asyncio.to_thread(
                    store.graph_search, query, max(0, min(depth, 4)), limit, prefixes)
                combined.extend({**item, "rootIndex": root.index} for item in found)
            except sqlite3.Error:
                _LOG.warning("services.rag_service.graph: query failed", exc_info=True)
            finally:
                store.close()
        combined.sort(key=lambda item: (-float(item.get("score", 0.0)),
                                        int(item.get("rootIndex", 0)), str(item.get("node_id", ""))))
        return combined[:limit]

    # -------------------------------------------------------------- scheduler

    @staticmethod
    def _is_due(root: Path, now: float | None = None) -> bool:
        store = SidecarStore.open_readonly(root)
        if store is None:
            return True
        try:
            raw = store.get_metadata("last_cataloged_at")
        except (sqlite3.Error, ValueError):
            _LOG.warning("services.rag_service.WorkspaceRagService._is_due: handled (sqlite3.Error, ValueError); continuing with fallback", exc_info=True)
            return True
        finally:
            store.close()
        if raw is None:
            return True
        try:
            return (now if now is not None else time.time()) - float(raw) >= _DUE_SECONDS
        except ValueError:
            _LOG.warning("services.rag_service.WorkspaceRagService._is_due: handled ValueError; continuing with fallback", exc_info=True)
            return True

    async def index_due(self, database: Any) -> None:
        async with database.session() as session:
            workspace_ids = list(await session.scalars(select(Workspace.uuid)))
        for workspace_uuid in workspace_ids:
            try:
                async with database.session() as session:
                    _, roots = await self._root_specs(session, workspace_uuid)
                for root in roots:
                    if not root.enabled or not self._is_due(root.path):
                        continue
                    try:
                        await self._catalog_root(root)
                    except Exception as error:
                        _LOG.warning(
                            "Scheduled catalog refresh failed for workspace %s root %d: %s",
                            workspace_uuid, root.index, error,
                        )
            except Exception as error:
                _LOG.warning("Scheduled RAG scan failed for workspace %s: %s", workspace_uuid, error)

    async def run_daily_indexing(self, database: Any) -> None:
        while True:
            try:
                await self.index_due(database)
            except Exception as error:
                _LOG.warning("Scheduled RAG scan failed: %s", error)
            await asyncio.sleep(_DAY_SECONDS)
