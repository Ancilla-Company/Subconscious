"""Searchable file-tree catalog stored in the sidecar SQLite database.

``tree_nodes`` is the canonical record of the workspace tree. ``search_fts`` is an FTS5
(BM25) index over path, name, keywords, summary and, for demand-indexed files, content.
The sidecar knowledge graph carries a projection of the tree (``fs:<path>`` nodes joined by
``CONTAINS`` edges). Every read takes an optional directory-prefix allowlist that is applied
in SQL before ranking, so a scoped caller never sees paths outside its scope.
"""

from __future__ import annotations

import json
import logging
import re
import sqlite3
import time
from dataclasses import dataclass
from typing import Any

from .scope import ancestor_paths, path_in_prefixes, path_predicate
from .summaries import SUMMARY_VERSION, kind_for, language_for, path_terms

_LOG = logging.getLogger(__name__)

CATALOG_SCHEMA_VERSION = 3
KG_PREFIX = "fs:"
STATES = ("none", "unindexed", "queued", "indexed", "stale", "skipped", "metadata_only", "error")
_MAX_FTS_CONTENT = 400_000
_BM25_WEIGHTS = "3.0, 5.0, 2.0, 2.0, 1.0"  # path, name, keywords, summary, content

_CATALOG_SCHEMA = """
CREATE TABLE IF NOT EXISTS tree_nodes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    path TEXT NOT NULL UNIQUE,
    parent_path TEXT NOT NULL,
    name TEXT NOT NULL,
    node_type TEXT NOT NULL,
    extension TEXT,
    size INTEGER,
    mtime_ns INTEGER,
    content_hash TEXT,
    sensitivity TEXT NOT NULL DEFAULT 'normal',
    index_state TEXT NOT NULL DEFAULT 'unindexed',
    language TEXT,
    kind TEXT,
    summary TEXT,
    keywords TEXT,
    summary_source TEXT,
    summary_version INTEGER,
    discovered_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL,
    last_content_indexed_at INTEGER,
    error TEXT
);
CREATE INDEX IF NOT EXISTS idx_tree_nodes_parent ON tree_nodes(parent_path, name);
CREATE INDEX IF NOT EXISTS idx_tree_nodes_type_ext ON tree_nodes(node_type, extension);
CREATE INDEX IF NOT EXISTS idx_tree_nodes_state ON tree_nodes(index_state);

CREATE TABLE IF NOT EXISTS file_usage (
    node_id INTEGER PRIMARY KEY,
    search_impressions INTEGER NOT NULL DEFAULT 0,
    search_hits INTEGER NOT NULL DEFAULT 0,
    explicit_reads INTEGER NOT NULL DEFAULT 0,
    deep_index_requests INTEGER NOT NULL DEFAULT 0,
    last_searched_at INTEGER,
    last_hit_at INTEGER,
    last_read_at INTEGER,
    priority_score REAL NOT NULL DEFAULT 0,
    FOREIGN KEY(node_id) REFERENCES tree_nodes(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_file_usage_priority ON file_usage(priority_score);
"""

_FTS_SCHEMA = (
    "CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5("
    "path, name, keywords, summary, content, tokenize='unicode61')"
)
_FTS_FALLBACK_SCHEMA = (
    "CREATE TABLE IF NOT EXISTS search_fts "
    "(path TEXT, name TEXT, keywords TEXT, summary TEXT, content TEXT)"
)


@dataclass(frozen=True, slots=True)
class CatalogEntry:
    """One filesystem entry discovered by a catalog scan. No file content is involved."""

    path: str
    is_dir: bool
    size: int = 0
    mtime_ns: int = 0
    sensitive: bool = False

    @property
    def parent(self) -> str:
        head, _, _ = self.path.rpartition("/")
        return head

    @property
    def name(self) -> str:
        return self.path.rpartition("/")[2]

    @property
    def extension(self) -> str:
        name = self.name
        return name[name.rfind("."):].casefold() if "." in name.lstrip(".") else ""


def _fts_query(query: str) -> str | None:
    tokens = [token for token in re.findall(r"\w+", query, re.UNICODE) if token]
    if not tokens:
        return None
    return " OR ".join(f'"{token}"*' for token in dict.fromkeys(tokens))


def _kg_id(path: str) -> str:
    return KG_PREFIX + path


class CatalogMixin:
    """Catalog operations for ``SidecarStore`` (uses its ``_connection`` and ``_lock``)."""

    _connection: sqlite3.Connection
    _lock: Any

    # ------------------------------------------------------------------ schema

    def _apply_catalog_migrations(self) -> None:
        """Bring an existing sidecar to ``CATALOG_SCHEMA_VERSION`` (idempotent)."""
        version = int(self._connection.execute("PRAGMA user_version").fetchone()[0])
        if version >= CATALOG_SCHEMA_VERSION:
            return
        if version < 2:  # v2: file-tree catalog, usage counters and the FTS5 index
            self._connection.executescript(_CATALOG_SCHEMA)
            try:
                self._connection.execute(_FTS_SCHEMA)
            except sqlite3.OperationalError:
                _LOG.warning("rag.catalog: FTS5 is unavailable; falling back to LIKE matching",
                             exc_info=True)
                self._connection.execute(_FTS_FALLBACK_SCHEMA)
        if version < 3:  # v3: the embedding/full-index pipeline was removed; drop its leftovers
            self._connection.executescript(
                "DROP TABLE IF EXISTS chunk_vectors;"
                "UPDATE chunks SET embedding=NULL WHERE embedding IS NOT NULL;"
                "UPDATE kg_nodes SET embedding=NULL WHERE embedding IS NOT NULL;"
                "DELETE FROM metadata WHERE key IN "
                "('embedding_signature', 'last_indexed_at');")
        self._connection.execute(f"PRAGMA user_version={CATALOG_SCHEMA_VERSION}")
        self._connection.commit()

    def has_catalog(self) -> bool:
        with self._lock:
            row = self._connection.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name IN "
                "('tree_nodes','search_fts') GROUP BY 1 HAVING COUNT(*)=2"
            ).fetchone()
        return row is not None

    def _fts_enabled(self) -> bool:
        row = self._connection.execute(
            "SELECT sql FROM sqlite_master WHERE name='search_fts'").fetchone()
        return bool(row and row[0] and "VIRTUAL" in str(row[0]).upper())

    # ------------------------------------------------------------- fts + graph

    def _fts_put(self, node_id: int, path: str, name: str, keywords: str,
                 summary: str, content: str) -> None:
        self._connection.execute("DELETE FROM search_fts WHERE rowid=?", (node_id,))
        self._connection.execute(
            "INSERT INTO search_fts(rowid, path, name, keywords, summary, content) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (node_id, path.replace("/", " "), name, keywords, summary,
             content[:_MAX_FTS_CONTENT]),
        )

    def _kg_put(self, path: str, is_dir: bool, properties: dict[str, Any]) -> None:
        node = _kg_id(path)
        now = int(time.time())
        self._connection.execute(
            "INSERT INTO kg_nodes (node_id, label, properties, created_at) VALUES (?, ?, ?, ?) "
            "ON CONFLICT(node_id) DO UPDATE SET label=excluded.label, "
            "properties=excluded.properties",
            (node, "directory" if is_dir else "file", json.dumps(properties), now),
        )
        if path:
            parent = _kg_id(path.rpartition("/")[0])
            self._connection.execute(
                "INSERT OR IGNORE INTO kg_nodes (node_id, label, properties, created_at) "
                "VALUES (?, 'directory', '{}', ?)", (parent, now))
            exists = self._connection.execute(
                "SELECT 1 FROM kg_edges WHERE from_node_id=? AND to_node_id=? "
                "AND relationship='CONTAINS' AND document_id IS NULL", (parent, node)).fetchone()
            if not exists:
                self._connection.execute(
                    "INSERT INTO kg_edges (from_node_id, to_node_id, relationship, properties, "
                    "created_at) VALUES (?, ?, 'CONTAINS', '{}', ?)", (parent, node, now))

    @staticmethod
    def _kg_properties(row: sqlite3.Row | dict[str, Any]) -> dict[str, Any]:
        return {
            "path": row["path"], "name": row["name"], "extension": row["extension"],
            "language": row["language"], "kind": row["kind"], "size": row["size"],
            "indexState": row["index_state"], "summary": row["summary"],
            "sensitive": row["sensitivity"] != "normal",
        }

    def _project(self, node_id: int) -> None:
        row = self._connection.execute(
            "SELECT * FROM tree_nodes WHERE id=?", (node_id,)).fetchone()
        if row is not None:
            self._kg_put(row["path"], row["node_type"] == "directory", self._kg_properties(row))

    # ------------------------------------------------------------------- sync

    def catalog_sync(self, entries: list[CatalogEntry],
                     prefixes: tuple[str, ...] | None = None) -> dict[str, Any]:
        """Reconcile ``tree_nodes`` with a scan. Reads no file content.

        New files start ``unindexed`` (sensitive ones ``metadata_only``). An ``indexed`` file
        whose size or mtime changed becomes ``stale`` and is returned for re-indexing. Nodes
        inside ``prefixes`` that were not seen are removed with their FTS, document and graph
        rows; nodes outside the scanned scope are never touched.
        """
        now = int(time.time())
        added = updated = removed = 0
        stale: list[str] = []
        ordered = sorted(entries, key=lambda item: (item.path.count("/"), item.path))
        with self._lock, self._connection:
            existing = {
                row["path"]: row
                for row in self._connection.execute(
                    "SELECT id, path, node_type, size, mtime_ns, index_state, sensitivity "
                    "FROM tree_nodes")
            }
            self._connection.execute(
                "INSERT OR IGNORE INTO kg_nodes (node_id, label, properties, created_at) "
                "VALUES (?, 'directory', '{}', ?)", (_kg_id(""), now))
            seen: set[str] = set()
            for entry in ordered:
                seen.add(entry.path)
                row = existing.get(entry.path)
                sensitivity = "metadata_only" if entry.sensitive else "normal"
                if row is None:
                    state = "none" if entry.is_dir else (
                        "metadata_only" if entry.sensitive else "unindexed")
                    terms = path_terms(entry.path)
                    cursor = self._connection.execute(
                        "INSERT INTO tree_nodes (path, parent_path, name, node_type, extension, "
                        "size, mtime_ns, sensitivity, index_state, language, kind, keywords, "
                        "discovered_at, last_seen_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (entry.path, entry.parent, entry.name,
                         "directory" if entry.is_dir else "file", entry.extension or None,
                         entry.size, entry.mtime_ns, sensitivity, state,
                         None if entry.is_dir else language_for(entry.path),
                         "directory" if entry.is_dir else kind_for(entry.path), terms,
                         now, now))
                    node_id = int(cursor.lastrowid)
                    self._fts_put(node_id, entry.path, entry.name, terms, "", "")
                    self._project(node_id)
                    added += 1
                    continue
                node_id = int(row["id"])
                changed = (row["size"] != entry.size or row["mtime_ns"] != entry.mtime_ns)
                state = row["index_state"]
                if not entry.is_dir and changed and state == "indexed":
                    state = "stale"
                    stale.append(entry.path)
                if not entry.is_dir and row["sensitivity"] != sensitivity:
                    state = "metadata_only" if entry.sensitive else "unindexed"
                self._connection.execute(
                    "UPDATE tree_nodes SET size=?, mtime_ns=?, sensitivity=?, index_state=?, "
                    "last_seen_at=? WHERE id=?",
                    (entry.size, entry.mtime_ns, sensitivity, state, now, node_id))
                if state != row["index_state"]:
                    self._project(node_id)
                    updated += 1
            for path, row in existing.items():
                if path in seen or not path_in_prefixes(path, prefixes):
                    continue
                self._connection.execute("DELETE FROM search_fts WHERE rowid=?", (row["id"],))
                self._connection.execute("DELETE FROM tree_nodes WHERE id=?", (row["id"],))
                self._connection.execute("DELETE FROM documents WHERE path=?", (path,))
                self._connection.execute("DELETE FROM kg_nodes WHERE node_id=?", (_kg_id(path),))
                removed += 1
        return {"added": added, "updated": updated, "removed": removed,
                "stale": stale, "total": len(entries)}

    # ----------------------------------------------------------- state changes

    def catalog_set_state(self, path: str, state: str, error: str | None = None) -> None:
        if state not in STATES:
            raise ValueError(f"unknown index state: {state}")
        with self._lock, self._connection:
            self._connection.execute(
                "UPDATE tree_nodes SET index_state=?, error=? WHERE path=?",
                (state, error[:2000] if error else None, path))
            row = self._connection.execute(
                "SELECT id FROM tree_nodes WHERE path=?", (path,)).fetchone()
            if row is not None:
                self._project(int(row["id"]))

    def catalog_set_content(self, path: str, content: str, summary: str, keywords: str,
                            content_hash: str | None, *, summary_source: str = "deterministic",
                            size: int | None = None, mtime_ns: int | None = None) -> None:
        """Mark a file ``indexed`` and make its summary, keywords and content searchable."""
        now = int(time.time())
        with self._lock, self._connection:
            row = self._connection.execute(
                "SELECT id, name FROM tree_nodes WHERE path=? AND node_type='file'",
                (path,)).fetchone()
            if row is None:
                raise KeyError(path)
            node_id = int(row["id"])
            self._connection.execute(
                "UPDATE tree_nodes SET index_state='indexed', content_hash=?, summary=?, "
                "keywords=?, summary_source=?, summary_version=?, last_content_indexed_at=?, "
                "error=NULL, size=COALESCE(?, size), mtime_ns=COALESCE(?, mtime_ns) WHERE id=?",
                (content_hash, summary, keywords, summary_source, SUMMARY_VERSION, now,
                 size, mtime_ns, node_id))
            self._fts_put(node_id, path, row["name"], keywords, summary, content)
            self._project(node_id)

    def get_node(self, path: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._connection.execute(
                "SELECT * FROM tree_nodes WHERE path=?", (path,)).fetchone()
        return dict(row) if row is not None else None

    def list_nodes(self, *, state: str | None = None, node_type: str | None = None,
                   prefixes: tuple[str, ...] | None = None,
                   limit: int = 10_000) -> list[dict[str, Any]]:
        scope_sql, params = path_predicate("path", prefixes)
        clauses = [scope_sql]
        if state is not None:
            clauses.append("index_state=?")
            params.append(state)
        if node_type is not None:
            clauses.append("node_type=?")
            params.append(node_type)
        params.append(max(1, limit))
        with self._lock:
            rows = self._connection.execute(
                f"SELECT * FROM tree_nodes WHERE {' AND '.join(clauses)} ORDER BY path LIMIT ?",
                params).fetchall()
        return [dict(row) for row in rows]

    def list_children(self, directory: str, prefixes: tuple[str, ...] | None = None,
                      limit: int = 500) -> list[dict[str, Any]]:
        """Direct children of ``directory`` that the scope allows (directories first).

        Ancestors of an allowed prefix are listed too so a scoped caller can navigate down to
        its subtree; sibling directories outside the scope stay hidden.
        """
        scope_sql, params = path_predicate("path", prefixes)
        ancestors = ancestor_paths(prefixes)
        if ancestors:
            scope_sql = f"({scope_sql} OR path IN ({','.join('?' for _ in ancestors)}))"
            params = [*params, *ancestors]
        with self._lock:
            rows = self._connection.execute(
                "SELECT path, name, node_type, extension, size, index_state, language, kind, "
                f"summary FROM tree_nodes WHERE parent_path=? AND {scope_sql} "
                "ORDER BY node_type, name LIMIT ?",
                [directory, *params, max(1, limit)]).fetchall()
        return [dict(row) for row in rows]

    # ------------------------------------------------------------------ usage

    def record_usage(self, paths: list[str], *, hits: list[str] | None = None,
                     explicit_read: bool = False, deep_index: bool = False) -> None:
        """Bump demand counters; explicit intent outweighs mere search exposure."""
        now = int(time.time())
        hit_set = set(hits or [])
        with self._lock, self._connection:
            for path in dict.fromkeys(paths):
                row = self._connection.execute(
                    "SELECT id FROM tree_nodes WHERE path=? AND node_type='file'",
                    (path,)).fetchone()
                if row is None:
                    continue
                node_id = int(row["id"])
                self._connection.execute(
                    "INSERT OR IGNORE INTO file_usage (node_id) VALUES (?)", (node_id,))
                self._connection.execute(
                    "UPDATE file_usage SET search_impressions=search_impressions+?, "
                    "search_hits=search_hits+?, explicit_reads=explicit_reads+?, "
                    "deep_index_requests=deep_index_requests+?, "
                    "last_searched_at=COALESCE(?, last_searched_at), "
                    "last_hit_at=COALESCE(?, last_hit_at), last_read_at=COALESCE(?, last_read_at) "
                    "WHERE node_id=?",
                    (0 if explicit_read or deep_index else 1,
                     1 if path in hit_set else 0, 1 if explicit_read else 0,
                     1 if deep_index else 0,
                     None if explicit_read or deep_index else now,
                     now if path in hit_set else None, now if explicit_read else None,
                     node_id))
                self._connection.execute(
                    "UPDATE file_usage SET priority_score = 5.0*explicit_reads + "
                    "3.0*deep_index_requests + 2.0*search_hits + 1.0*search_impressions "
                    "WHERE node_id=?", (node_id,))

    def promotion_candidates(self, limit: int, max_size: int,
                             prefixes: tuple[str, ...] | None = None) -> list[dict[str, Any]]:
        """Highest-demand ``unindexed`` normal files; sensitive files are never candidates."""
        scope_sql, params = path_predicate("n.path", prefixes)
        with self._lock:
            rows = self._connection.execute(
                "SELECT n.path, n.size, u.priority_score FROM tree_nodes n "
                "JOIN file_usage u ON u.node_id=n.id WHERE n.node_type='file' "
                "AND n.index_state='unindexed' AND n.sensitivity='normal' "
                f"AND u.priority_score>0 AND COALESCE(n.size,0)<=? AND {scope_sql} "
                "ORDER BY u.priority_score DESC, n.path LIMIT ?",
                [max_size, *params, max(1, limit)]).fetchall()
        return [dict(row) for row in rows]

    # ----------------------------------------------------------------- search

    def catalog_search(self, query: str, limit: int = 20,
                       prefixes: tuple[str, ...] | None = None,
                       extensions: list[str] | None = None,
                       include_unindexed: bool = True) -> list[dict[str, Any]]:
        """BM25 search over the catalog, restricted to ``prefixes`` before ranking."""
        match = _fts_query(query)
        if match is None or limit <= 0:
            return []
        scope_sql, scope_params = path_predicate("n.path", prefixes)
        clauses = [scope_sql]
        params: list[Any] = list(scope_params)
        if extensions:
            normalized = [e.casefold() if e.startswith(".") else "." + e.casefold()
                          for e in extensions]
            clauses.append(f"n.extension IN ({','.join('?' for _ in normalized)})")
            params.extend(normalized)
        if not include_unindexed:
            clauses.append("n.index_state IN ('indexed','stale')")
        where = " AND ".join(clauses)
        with self._lock:
            if self._fts_enabled():
                rows = self._connection.execute(
                    "SELECT n.*, -bm25(search_fts, " + _BM25_WEIGHTS + ") AS score, "
                    "snippet(search_fts, 4, '[', ']', '…', 24) AS snippet "
                    "FROM search_fts JOIN tree_nodes n ON n.id = search_fts.rowid "
                    f"WHERE search_fts MATCH ? AND {where} ORDER BY score DESC, n.path LIMIT ?",
                    [match, *params, limit]).fetchall()
            else:
                rows = self._like_search(query, where, params, limit)
        return [self._catalog_result(row) for row in rows]

    def _like_search(self, query: str, where: str, params: list[Any],
                     limit: int) -> list[sqlite3.Row]:
        tokens = [t.casefold() for t in re.findall(r"\w+", query, re.UNICODE)]
        if not tokens:
            return []
        like = " OR ".join(
            "LOWER(f.path || ' ' || f.name || ' ' || f.keywords || ' ' || f.summary || ' ' "
            "|| f.content) LIKE ?" for _ in tokens)
        return self._connection.execute(
            "SELECT n.*, 1.0 AS score, '' AS snippet FROM search_fts f "
            f"JOIN tree_nodes n ON n.id=f.rowid WHERE ({like}) AND {where} "
            "ORDER BY n.path LIMIT ?",
            [*[f"%{t}%" for t in tokens], *params, limit]).fetchall()

    @staticmethod
    def _catalog_result(row: sqlite3.Row) -> dict[str, Any]:
        state = row["index_state"]
        sensitive = row["sensitivity"] != "normal"
        has_content = state in {"indexed", "stale"} and not sensitive
        is_dir = row["node_type"] == "directory"
        if sensitive:
            content = (f"Sensitive file exists at {row['path']}; "
                       "its content was deliberately excluded.")
        elif has_content:
            content = row["snippet"] or row["summary"] or ""
        else:
            content = ""
        result: dict[str, Any] = {
            "path": row["path"], "document_path": row["path"], "name": row["name"],
            "result_type": "directory" if is_dir else ("summary" if has_content else "file"),
            "index_state": state, "status": "metadata_only" if sensitive else state,
            "source": "bm25", "score": float(row["score"]), "content": content,
            "summary": None if sensitive else row["summary"], "language": row["language"],
            "kind": row["kind"], "size": row["size"], "start_line": None, "end_line": None,
            "needs_indexing": not is_dir and not sensitive and state in {"unindexed", "stale"},
        }
        if sensitive:
            result["sensitive"] = True
            result["metadata_only"] = True
        return result
