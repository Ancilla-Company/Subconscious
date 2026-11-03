"""The model catalogue: providers and models known to the subconscious server."""

from .client import (
    GENERIC_SLUG,
    CatalogClient,
    CatalogNotFound,
    CatalogUnavailable,
    capabilities_from_catalog,
)

__all__ = [
    "GENERIC_SLUG",
    "CatalogClient",
    "CatalogNotFound",
    "CatalogUnavailable",
    "capabilities_from_catalog",
]
