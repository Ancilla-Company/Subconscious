"""Local, search-first workspace knowledge: a file-tree catalog with BM25 search.

The catalog records the directory tree cheaply; file content is read and indexed only on
demand. Every query can be limited to a directory scope (see ``scope``).
"""

from .catalog import CatalogEntry
from .indexing import CatalogSummary, WorkspaceIndexer
from .scope import ScopeError, WorkspaceAccessScope, resolve_effective_scope, validate_scope_json
from .sidecar import SIDECAR_DIRNAME, SidecarStore

__all__ = [
    "CatalogEntry",
    "CatalogSummary",
    "SIDECAR_DIRNAME",
    "ScopeError",
    "SidecarStore",
    "WorkspaceAccessScope",
    "WorkspaceIndexer",
    "resolve_effective_scope",
    "validate_scope_json",
]
