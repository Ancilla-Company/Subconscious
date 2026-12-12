"""Asynchronous-facing workspace file indexing."""

from __future__ import annotations

import asyncio
import hashlib
import logging
import os
import re
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Final

from .catalog import CatalogEntry
from .scope import normalize_prefix, path_in_prefixes
from .sidecar import SIDECAR_DIRNAME, SidecarStore
from .summaries import summarize

_LOGGER = logging.getLogger(__name__)
_MAX_CHARACTERS: Final = 500_000
_CHUNK_CHARACTERS: Final = 880
_CHUNK_TOKENS: Final = 220
_SENSITIVE_EXTENSIONS: Final = frozenset({
    ".pem", ".key", ".p12", ".pfx", ".jks", ".keystore", ".kdbx",
})
_SENSITIVE_FILENAMES: Final = frozenset({
    ".env", ".git-credentials", ".netrc", "_netrc", ".npmrc", ".pypirc",
    "auth.json", "credentials", "credentials.json", "service-account.json",
})
_SENSITIVE_NAME: Final = re.compile(
    r"(?:secret|credential|private[-_. ]?key|api[-_. ]?key|service[-_. ]?account)",
    re.IGNORECASE,
)
_SSH_PRIVATE_NAME: Final = re.compile(
    r"^(?:id_(?:rsa|dsa|ecdsa|ed25519)(?:_sk)?|identity|"
    r"ssh_host_(?:rsa|dsa|ecdsa|ed25519)_key)$", re.IGNORECASE,
)
_DEFAULT_SKIPS: Final = frozenset(
    {
        SIDECAR_DIRNAME,
        ".git",
        ".hg",
        ".svn",
        ".idea",
        ".vscode",
        ".venv",
        "venv",
        "__pycache__",
        "node_modules",
        ".mypy_cache",
        ".pytest_cache",
        ".hypothesis",
        "bin",
        "obj",
        "build",
        "dist",
    }
)


@dataclass(frozen=True, slots=True)
class CatalogSummary:
    """Outcome of a catalog pass: tree changes plus demand-driven content refreshes."""

    discovered: int
    updated: int
    removed: int
    total: int
    reindexed: int = 0
    promoted: int = 0
    errors: int = 0


# Per scheduled pass: demand promotion is bounded in files and bytes read.
PROMOTION_MAX_FILES = 10
PROMOTION_MAX_BYTES = 2_000_000


class WorkspaceIndexer:
    """Catalog one workspace root and index chosen files into its sidecar."""

    def __init__(
        self,
        root: str | Path,
        store: SidecarStore | None = None,
        skip_patterns: set[str] | None = None,
    ) -> None:
        self.root = Path(root).expanduser().resolve()
        self.store = store or SidecarStore(self.root)
        self._owns_store = store is None
        self.skip_patterns = {part.casefold() for part in _DEFAULT_SKIPS}
        if skip_patterns:
            self.skip_patterns.update(part.casefold() for part in skip_patterns)

    @staticmethod
    def _is_sensitive(rel_path: str) -> bool:
        path = Path(rel_path)
        folded_parts = [part.casefold() for part in path.parts]
        filename = folded_parts[-1] if folded_parts else ""
        if filename in _SENSITIVE_FILENAMES or filename.startswith(".env."):
            return True
        if path.suffix.casefold() in _SENSITIVE_EXTENSIONS:
            return True
        if _SSH_PRIVATE_NAME.fullmatch(filename):
            return True
        if len(folded_parts) >= 2 and folded_parts[-2:] == [".docker", "config.json"]:
            return True
        return any(_SENSITIVE_NAME.search(part) for part in folded_parts)

    @staticmethod
    def chunk_text(text: str) -> list[tuple[str, int, int, int]]:
        """Build chunks on line boundaries with inclusive, one-based line ranges."""
        if not text:
            return []
        lines = text.splitlines(keepends=True)
        if not lines:
            lines = [text]
        chunks: list[tuple[str, int, int, int]] = []
        current: list[str] = []
        start_line = 1
        characters = tokens = 0

        def flush(end_line: int) -> None:
            nonlocal current, characters, tokens
            if not current:
                return
            content = "".join(current).rstrip("\r\n")
            if content:
                chunks.append((content, start_line, end_line, max(1, tokens)))
            current = []
            characters = tokens = 0

        for line_number, line in enumerate(lines, start=1):
            line_tokens = max(1, (len(line) + 3) // 4)
            if current and (
                characters + len(line) > _CHUNK_CHARACTERS
                or tokens + line_tokens > _CHUNK_TOKENS
            ):
                flush(line_number - 1)
                start_line = line_number
            current.append(line)
            characters += len(line)
            tokens += line_tokens
        flush(len(lines))
        return chunks

    # ------------------------------------------------------------ search-first

    def _walk_entries(self, prefixes: tuple[str, ...] | None):
        """Yield ``CatalogEntry`` for every in-scope directory and file; reads no content.

        Directories that cannot contain an allowed path are never entered, so a scoped run
        does not even stat forbidden subtrees.
        """
        def can_contain(path: str) -> bool:
            if prefixes is None or path_in_prefixes(path, prefixes):
                return True
            return any(prefix.startswith(path + "/") for prefix in prefixes)

        for directory, dirnames, filenames in os.walk(self.root, followlinks=False):
            base = Path(directory)
            relative_base = base.relative_to(self.root).as_posix()
            relative_base = "" if relative_base == "." else relative_base
            kept: list[str] = []
            for name in sorted(dirnames):
                rel = f"{relative_base}/{name}" if relative_base else name
                if name.casefold() in self.skip_patterns or (base / name).is_symlink() \
                        or not can_contain(rel):
                    continue
                kept.append(name)
                if path_in_prefixes(rel, prefixes):
                    yield CatalogEntry(rel, True)
            dirnames[:] = kept
            for name in sorted(filenames):
                rel = f"{relative_base}/{name}" if relative_base else name
                path = base / name
                if name.casefold() in self.skip_patterns or path.is_symlink() \
                        or not path_in_prefixes(rel, prefixes):
                    continue
                try:
                    stat = path.stat()
                except OSError:
                    _LOGGER.debug("Could not stat %s", path, exc_info=True)
                    continue
                yield CatalogEntry(rel, False, stat.st_size, stat.st_mtime_ns,
                                   self._is_sensitive(rel))

    def refresh_catalog_sync(self, prefixes: tuple[str, ...] | None = None) -> dict:
        """Rebuild the directory tree. Reads no file content; new files stay ``unindexed``."""
        if not self.root.is_dir():
            raise NotADirectoryError(self.root)
        result = self.store.catalog_sync(list(self._walk_entries(prefixes)), prefixes)
        self.store.set_metadata("last_cataloged_at", str(int(time.time())))
        return result

    def index_file_sync(self, rel_path: str) -> str:
        """Deep-index one file: read it, chunk it, summarize it and make it searchable.

        Returns ``indexed``, ``metadata_only`` (sensitive; never read), ``skipped`` or
        ``missing``.
        """
        rel = normalize_prefix(rel_path)
        if not rel:
            raise ValueError("A file path is required.")
        parts = rel.split("/")
        if any(part.casefold() in self.skip_patterns for part in parts):
            raise ValueError("The requested path is not indexable.")
        current = self.root
        for part in parts:
            current = current / part
            if current.is_symlink():
                raise ValueError("The requested path contains a reparse point.")
        if self._is_sensitive(rel):
            self.store.catalog_set_state(rel, "metadata_only")
            return "metadata_only"  # content is never read
        if not current.is_file():
            self.store.catalog_set_state(rel, "error", "The file no longer exists.")
            return "missing"
        stat = current.stat()
        directory = "/".join(parts[:-1])
        raw = current.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        text = raw.decode("utf-8", errors="replace")
        if len(text) > _MAX_CHARACTERS:
            self.store.catalog_set_state(rel, "skipped", "More than 500000 characters")
            return "skipped"
        if text and text.count("\0") / len(text) > 0.10:
            self.store.catalog_set_state(rel, "skipped", "More than 10% NUL characters")
            return "skipped"
        chunks = self.chunk_text(text)
        self.store.replace_document(
            rel, directory, stat.st_size, int(stat.st_mtime), digest, chunks)
        summary, keywords = summarize(rel, text)
        self.store.catalog_set_content(
            rel, text, summary, keywords, digest, size=stat.st_size, mtime_ns=stat.st_mtime_ns)
        return "indexed"

    def refresh_stale_sync(self, prefixes: tuple[str, ...] | None = None) -> tuple[int, int]:
        """Re-index only files that were already indexed and have since changed."""
        done = errors = 0
        for node in self.store.list_nodes(state="stale", node_type="file", prefixes=prefixes):
            try:
                self.index_file_sync(node["path"])
                done += 1
            except (OSError, UnicodeError, ValueError) as exc:
                errors += 1
                self.store.catalog_set_state(node["path"], "error", str(exc))
                _LOGGER.warning("Could not re-index %s: %s", node["path"], exc)
        return done, errors

    def promote_sync(self, prefixes: tuple[str, ...] | None = None,
                     max_files: int = PROMOTION_MAX_FILES,
                     max_bytes: int = PROMOTION_MAX_BYTES) -> tuple[int, int]:
        """Deep-index the most-demanded unindexed files within a file and byte budget."""
        done = errors = used = 0
        for node in self.store.promotion_candidates(max_files, _MAX_CHARACTERS, prefixes):
            size = int(node["size"] or 0)
            if done and used + size > max_bytes:
                break
            try:
                if self.index_file_sync(node["path"]) == "indexed":
                    done += 1
                    used += size
            except (OSError, UnicodeError, ValueError) as exc:
                errors += 1
                self.store.catalog_set_state(node["path"], "error", str(exc))
                _LOGGER.warning("Could not promote %s: %s", node["path"], exc)
        return done, errors

    def run_catalog_sync(self, prefixes: tuple[str, ...] | None = None, *,
                         promote: bool = True) -> CatalogSummary:
        """The scheduled pass: refresh the tree, refresh changed indexed files, promote."""
        tree = self.refresh_catalog_sync(prefixes)
        reindexed, stale_errors = self.refresh_stale_sync(prefixes)
        promoted, promote_errors = self.promote_sync(prefixes) if promote else (0, 0)
        if promote:
            self.store.set_metadata("last_promotion_run_at", str(int(time.time())))
        return CatalogSummary(
            discovered=tree["added"], updated=tree["updated"], removed=tree["removed"],
            total=tree["total"], reindexed=reindexed, promoted=promoted,
            errors=stale_errors + promote_errors)

    async def run_catalog(self, prefixes: tuple[str, ...] | None = None, *,
                          promote: bool = True) -> CatalogSummary:
        return await asyncio.to_thread(self.run_catalog_sync, prefixes, promote=promote)

    def close(self) -> None:
        if self._owns_store:
            self.store.close()

    async def aclose(self) -> None:
        if self._owns_store:
            await self.store.aclose()

    async def __aenter__(self) -> WorkspaceIndexer:
        return self

    async def __aexit__(self, *_: object) -> None:
        await self.aclose()
