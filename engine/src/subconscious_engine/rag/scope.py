"""Directory-scope authorization for workspace RAG and knowledge-graph access.

A scope is an allowlist of root-relative directory prefixes per workspace root. It is an
authorization boundary: every query, traversal and index/inspect operation must be limited
to it before ranking or reading. Scopes only ever narrow (see ``intersect``).
"""

from __future__ import annotations

import json
import logging
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from typing import Any

_LOG = logging.getLogger(__name__)


class ScopeError(ValueError):
    """A scope policy or requested path is malformed."""


def normalize_prefix(path: str | None) -> str:
    """Return a canonical root-relative POSIX prefix; ``""`` means the whole root."""
    if path is None:
        return ""
    if not isinstance(path, str):
        raise ScopeError("A scope path must be a string.")
    normalized = path.replace("\\", "/").strip()
    if normalized in {"", "/"}:
        return ""
    if normalized.startswith("/") or ":" in normalized:
        raise ScopeError("A scope path must be root-relative.")
    parts = normalized.rstrip("/").split("/")
    if any(part in {"", ".", ".."} for part in parts):
        raise ScopeError("A scope path must not contain empty, '.' or '..' segments.")
    return "/".join(parts)


def _contains(prefix: str, candidate: str) -> bool:
    """Component-aware containment: ``a/b`` contains ``a/b`` and ``a/b/c`` but not ``a/bc``."""
    return prefix == "" or candidate == prefix or candidate.startswith(prefix + "/")


@dataclass(frozen=True, slots=True)
class WorkspaceAccessScope:
    """Immutable per-root directory allowlist. ``roots is None`` means unrestricted."""

    roots: Mapping[int, tuple[str, ...]] | None = None

    @classmethod
    def unrestricted(cls) -> WorkspaceAccessScope:
        return cls(None)

    @classmethod
    def denied(cls) -> WorkspaceAccessScope:
        return cls({})

    @classmethod
    def of(cls, roots: Mapping[int, Iterable[str]]) -> WorkspaceAccessScope:
        built: dict[int, tuple[str, ...]] = {}
        for index, prefixes in roots.items():
            if isinstance(index, bool) or not isinstance(index, int) or index < 0:
                raise ScopeError("A scope root index must be a non-negative integer.")
            built[index] = _reduce(normalize_prefix(item) for item in prefixes)
        return cls(built)

    @classmethod
    def from_json(cls, raw: str | None) -> WorkspaceAccessScope | None:
        """Parse a stored policy. ``None`` (no policy at this layer) means "inherit"."""
        if raw is None or not str(raw).strip():
            return None
        try:
            value: Any = json.loads(raw)
        except json.JSONDecodeError as error:
            raise ScopeError("The stored RAG scope is not valid JSON.") from error
        if not isinstance(value, dict):
            raise ScopeError("The stored RAG scope must be a JSON object.")
        roots = value.get("roots")
        if roots is None:
            return None
        if not isinstance(roots, dict):
            raise ScopeError("RAG scope 'roots' must be an object keyed by root index.")
        parsed: dict[int, list[str]] = {}
        for key, prefixes in roots.items():
            try:
                index = int(key)
            except (TypeError, ValueError) as error:
                raise ScopeError("A scope root key must be an integer.") from error
            if not isinstance(prefixes, list):
                raise ScopeError("Scope prefixes must be a list of strings.")
            parsed[index] = prefixes
        return cls.of(parsed)

    def to_json(self) -> str:
        if self.roots is None:
            return json.dumps({})
        return json.dumps({"roots": {str(i): list(p) for i, p in sorted(self.roots.items())}})

    @property
    def is_unrestricted(self) -> bool:
        return self.roots is None

    def allowed_prefixes(self, root_index: int) -> tuple[str, ...] | None:
        """``None`` = whole root allowed; ``()`` = nothing allowed; else the prefixes."""
        if self.roots is None:
            return None
        prefixes = self.roots.get(root_index, ())
        return None if "" in prefixes else prefixes

    def root_allowed(self, root_index: int) -> bool:
        prefixes = self.allowed_prefixes(root_index)
        return prefixes is None or bool(prefixes)

    def allows(self, root_index: int, relative_path: str | None) -> bool:
        try:
            candidate = normalize_prefix(relative_path)
        except ScopeError:
            _LOG.debug("rag.scope.allows: malformed path denied", exc_info=True)
            return False
        prefixes = self.allowed_prefixes(root_index)
        if prefixes is None:
            return True
        return any(_contains(prefix, candidate) for prefix in prefixes)

    def assert_allowed(self, root_index: int, relative_path: str | None) -> str:
        """Return the canonical path, or raise ``PermissionError`` without naming other paths."""
        try:
            candidate = normalize_prefix(relative_path)
        except ScopeError as error:
            raise PermissionError("The requested path is not available in this scope.") from error
        if not self.allows(root_index, candidate):
            raise PermissionError("The requested path is not available in this scope.")
        return candidate

    def narrow(self, root_index: int, directory: str | None) -> tuple[str, ...] | None:
        """Allowed prefixes for a request that asks to narrow to ``directory`` (never widens).

        Returns the effective prefixes, ``None`` for the whole root, or ``()`` for nothing.
        """
        allowed = self.allowed_prefixes(root_index)
        requested = normalize_prefix(directory)
        if requested == "":
            return allowed
        if allowed is None:
            return (requested,)
        return _reduce(_meet(prefix, requested) for prefix in allowed)

    def intersect(self, other: WorkspaceAccessScope | None) -> WorkspaceAccessScope:
        """Only ever narrows. ``None`` (no policy) leaves this scope unchanged."""
        if other is None or other.roots is None:
            return self
        if self.roots is None:
            return other
        merged: dict[int, tuple[str, ...]] = {}
        for index in self.roots.keys() & other.roots.keys():
            merged[index] = _reduce(
                _meet(a, b) for a in self.roots[index] for b in other.roots[index]
            )
        return WorkspaceAccessScope(merged)

    def sql_predicate(self, column: str, prefixes: tuple[str, ...] | None) -> tuple[str, list[Any]]:
        return path_predicate(column, prefixes)


def path_predicate(column: str, prefixes: tuple[str, ...] | None) -> tuple[str, list[Any]]:
    """Parameterized predicate limiting ``column`` to ``prefixes`` (component-safe).

    Uses exact, case-sensitive ``substr`` comparison rather than ``LIKE``: SQLite's
    ``LIKE`` is case-insensitive for ASCII, which would let ``business/marketing``
    match a distinct ``Business/Marketing`` directory on case-sensitive filesystems.
    It also needs no wildcard escaping. ``None`` = whole root, ``()`` = nothing.
    """
    if prefixes is None:
        return "1=1", []
    if not prefixes:
        return "0=1", []
    clauses: list[str] = []
    params: list[Any] = []
    for prefix in prefixes:
        child = prefix + "/"
        clauses.append(f"({column} = ? OR substr({column}, 1, ?) = ?)")
        params.extend([prefix, len(child), child])
    return "(" + " OR ".join(clauses) + ")", params


def ancestor_paths(prefixes: tuple[str, ...] | None) -> tuple[str, ...]:
    """Proper ancestor directories of the allowed prefixes (``""`` excluded).

    A scoped caller may navigate *through* these to reach its subtree. They expose only their
    own names; their other children stay hidden by the path predicate.
    """
    if not prefixes:
        return ()
    found: set[str] = set()
    for prefix in prefixes:
        parts = prefix.split("/") if prefix else []
        for end in range(1, len(parts)):
            found.add("/".join(parts[:end]))
    return tuple(sorted(found))


def path_in_prefixes(path: str, prefixes: tuple[str, ...] | None) -> bool:
    """Python twin of ``path_predicate`` for an already-canonical path."""
    if prefixes is None:
        return True
    return any(_contains(prefix, path) for prefix in prefixes)


def _meet(a: str, b: str) -> str | None:
    if _contains(a, b):
        return b
    if _contains(b, a):
        return a
    return None


def _reduce(prefixes: Iterable[str | None]) -> tuple[str, ...]:
    """Drop ``None`` and prefixes already covered by a broader one; stable and de-duplicated."""
    unique = sorted({item for item in prefixes if item is not None})
    if "" in unique:
        return ("",)
    kept: list[str] = []
    for item in unique:
        if not any(_contains(existing, item) for existing in kept):
            kept.append(item)
    return tuple(kept)


def validate_scope_json(raw: str | None) -> str | None:
    """Canonical stored form of a scope policy, or ``None`` for "no policy at this layer".

    Raises ``ScopeError`` (a ``ValueError``) when the policy is malformed, so a bad scope is
    rejected when it is saved instead of being discovered at query time. An explicit
    ``{"roots": {}}`` is kept: it means "deny everything", which differs from no policy.
    """
    scope = WorkspaceAccessScope.from_json(raw)
    return None if scope is None else scope.to_json()


def resolve_effective_scope(*layers: str | None) -> WorkspaceAccessScope:
    """Intersect stored workspace -> agent -> thread policies. Absent layers inherit."""
    effective = WorkspaceAccessScope.unrestricted()
    for raw in layers:
        effective = effective.intersect(WorkspaceAccessScope.from_json(raw))
    return effective
