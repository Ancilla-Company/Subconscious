"""Plugins: folders of HTML/JS the user installs once and renders in sandboxed web views.

A plugin package is a directory containing a ``plugin.json`` manifest plus HTML/JS/CSS
assets. It is installed account-globally from one of three sources:

* ``folder`` -- a local directory, referenced in place (the user manages its contents);
* ``zip``    -- an uploaded ``.zip`` of the folder, extracted into the engine data dir;
* ``url``    -- an ``https://`` URL to a ``.zip``, downloaded then extracted.

Extraction is hardened against zip-slip (no ``..``/absolute/symlink members) and bounded by
entry-count, per-file and total-size caps. The manifest declares the views, icon and the
plugin's opt-in capabilities; everything a plugin may do is off until the manifest asks for
it. Only the manifest's view/icon files, resolved safely inside the package, are served to
the web view by :meth:`PluginService.read_file`.
"""

from __future__ import annotations

import json
import logging
import re
import shutil
import zipfile
from base64 import b64decode
from binascii import Error as BinasciiError
from dataclasses import dataclass
from io import BytesIO
from pathlib import Path, PurePosixPath
from typing import Any
from urllib.parse import urlsplit
from uuid import uuid4

import httpx
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.api.extra_schemas import PluginDto, UpsertPluginRequest
from subconscious_engine.storage.models import PluginDataRecord, PluginRecord, utc_now

_LOG = logging.getLogger(__name__)

MANIFEST_NAME = "plugin.json"
MAX_MANIFEST_BYTES = 32 * 1024
MAX_DESCRIPTION = 2000
MAX_ZIP_ENTRIES = 4096
MAX_FILE_BYTES = 16 * 1024 * 1024
MAX_TOTAL_BYTES = 64 * 1024 * 1024
DOWNLOAD_TIMEOUT_SECONDS = 30.0

# Harness key/value storage limits (per plugin).
MAX_STORAGE_KEY = 256
MAX_STORAGE_VALUE_BYTES = 256 * 1024
MAX_STORAGE_ENTRIES = 1000

MAX_DATA_KEY = 256
MAX_DATA_VALUE_BYTES = 256 * 1024
MAX_DATA_KEYS_PER_SCOPE = 1000

_SOURCE_TYPES = frozenset({"folder", "zip", "url"})
_PLUGIN_ID = re.compile(r"^[a-z0-9][a-z0-9._-]{2,63}$")
_SEMVER = re.compile(r"^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$")
_VIEW_SLOTS = frozenset({"context", "main"})


class PluginError(ValueError):
    """A plugin package or manifest is invalid, or a source could not be acquired."""


@dataclass(frozen=True, slots=True)
class PluginManifest:
    plugin_id: str
    name: str
    version: str | None
    description: str | None
    icon: str | None
    views: dict[str, str]
    capabilities: dict[str, Any]

    def to_json(self) -> str:
        return json.dumps(
            {
                "schema": 1,
                "id": self.plugin_id,
                "name": self.name,
                "version": self.version,
                "description": self.description,
                "icon": self.icon,
                "views": self.views,
                "capabilities": self.capabilities,
            }
        )


def _is_safe_relative(value: str) -> bool:
    """True when ``value`` is a relative POSIX path that stays inside its root."""
    if not value or "\\" in value or value.startswith("/"):
        return False
    path = PurePosixPath(value)
    return not path.is_absolute() and ".." not in path.parts and "" not in path.parts[:-1]


def _resolve_within(base: Path, relative: str) -> Path:
    """Resolve ``relative`` under ``base``; raise if it escapes or is a symlink out."""
    if not _is_safe_relative(relative):
        raise PluginError(f"Unsafe path in plugin: {relative!r}")
    resolved_base = base.resolve()
    resolved = (resolved_base / Path(*PurePosixPath(relative).parts)).resolve()
    try:
        resolved.relative_to(resolved_base)
    except ValueError as exc:
        raise PluginError(f"Path escapes the plugin folder: {relative!r}") from exc
    return resolved


def parse_manifest(raw: str | bytes) -> PluginManifest:
    """Parse and validate a ``plugin.json`` document."""
    if isinstance(raw, bytes):
        if len(raw) > MAX_MANIFEST_BYTES:
            raise PluginError(f"{MANIFEST_NAME} exceeds {MAX_MANIFEST_BYTES} bytes.")
        try:
            raw = raw.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise PluginError(f"{MANIFEST_NAME} must be UTF-8 text.") from exc
    elif len(raw.encode("utf-8")) > MAX_MANIFEST_BYTES:
        raise PluginError(f"{MANIFEST_NAME} exceeds {MAX_MANIFEST_BYTES} bytes.")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise PluginError(f"{MANIFEST_NAME} is not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise PluginError(f"{MANIFEST_NAME} must be a JSON object.")
    if data.get("schema") != 1:
        raise PluginError("Plugin manifest schema must be 1.")

    plugin_id = str(data.get("id", "")).strip()
    if not _PLUGIN_ID.fullmatch(plugin_id):
        raise PluginError(
            "Plugin id must be 3-64 characters of lowercase letters, digits, '.', '_' or '-', "
            "starting with a letter or digit."
        )
    name = str(data.get("name", "")).strip()
    if not name or len(name) > 128:
        raise PluginError("Plugin name is required and limited to 128 characters.")

    version = data.get("version")
    if version is not None:
        version = str(version).strip()
        if not _SEMVER.fullmatch(version):
            raise PluginError("Plugin version must be semantic (e.g. 1.0.0).")

    description = data.get("description")
    if description is not None:
        description = str(description).strip() or None
        if description and len(description) > MAX_DESCRIPTION:
            raise PluginError(f"Plugin description is limited to {MAX_DESCRIPTION} characters.")

    icon = data.get("icon")
    if icon is not None:
        icon = str(icon).strip() or None
        if icon and not _is_safe_relative(icon):
            raise PluginError(f"Plugin icon path is unsafe: {icon!r}")

    views = _parse_views(data.get("views"))
    if not views:
        raise PluginError("A plugin must declare at least one view (context or main).")

    capabilities = _parse_capabilities(data.get("capabilities"))
    return PluginManifest(plugin_id, name, version, description, icon, views, capabilities)


def _parse_views(raw: Any) -> dict[str, str]:
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise PluginError("Plugin 'views' must be an object.")
    views: dict[str, str] = {}
    for slot, value in raw.items():
        if slot not in _VIEW_SLOTS:
            raise PluginError(f"Unknown plugin view slot: {slot!r} (expected context or main).")
        path = str(value).strip()
        if not _is_safe_relative(path):
            raise PluginError(f"Plugin view path is unsafe: {path!r}")
        views[slot] = path
    return views


def _parse_capabilities(raw: Any) -> dict[str, Any]:
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise PluginError("Plugin 'capabilities' must be an object.")
    capabilities: dict[str, Any] = {}
    if "tools" in raw:
        capabilities["tools"] = bool(raw["tools"])
    if "storage" in raw:
        capabilities["storage"] = bool(raw["storage"])
    if "oauth" in raw:
        oauth = raw["oauth"]
        if not isinstance(oauth, list):
            raise PluginError("Plugin capability 'oauth' must be a list.")
        providers: list[dict[str, str]] = []
        for entry in oauth:
            if not isinstance(entry, dict) or not str(entry.get("id", "")).strip():
                raise PluginError("Each oauth capability needs an 'id'.")
            providers.append(
                {"id": str(entry["id"]).strip(), "label": str(entry.get("label", entry["id"])).strip()}
            )
        capabilities["oauth"] = providers
    if "network" in raw:
        network = raw["network"]
        if not isinstance(network, list):
            raise PluginError("Plugin capability 'network' must be a list of https origins.")
        origins: list[str] = []
        for origin in network:
            text = str(origin).strip()
            if not text.lower().startswith("https://"):
                raise PluginError(f"Network origin must be https: {text!r}")
            origins.append(text)
        capabilities["network"] = origins
    return capabilities


@dataclass(frozen=True, slots=True)
class PluginInfo:
    valid: bool
    error: str | None
    manifest: PluginManifest | None


class PluginService:
    def __init__(self, session: AsyncSession, *, install_root: Path) -> None:
        self.session = session
        self.install_root = install_root

    # --- reads -----------------------------------------------------------------------------
    async def list(self) -> list[PluginDto]:
        return [self._dto(row) for row in await self._rows()]

    async def get(self, uuid: str) -> PluginDto | None:
        row = await self._row(uuid)
        return None if row is None else self._dto(row)

    def read_file(self, row: PluginRecord, relative: str) -> tuple[bytes, Path]:
        """Read a package file for the web view; only safe, in-package paths are served."""
        base = Path(row.install_dir)
        resolved = _resolve_within(base, relative)
        if not resolved.is_file():
            raise PluginError(f"Plugin file not found: {relative!r}")
        return resolved.read_bytes(), resolved

    # --- writes ----------------------------------------------------------------------------
    async def create(self, request: UpsertPluginRequest) -> PluginDto:
        source_type = (request.source_type or "folder").strip().casefold()
        if source_type not in _SOURCE_TYPES:
            raise PluginError("Plugin source type must be folder, zip or url.")
        uuid = str(uuid4())
        install_dir = self.install_root / uuid
        try:
            package_dir = await self._acquire(source_type, request, install_dir)
            manifest = self._load_manifest(package_dir)
            await self._reject_duplicate_id(manifest.plugin_id, exclude_uuid=None)
        except Exception:
            self._remove_dir(install_dir)
            raise
        now = utc_now()
        row = PluginRecord(
            uuid=uuid,
            plugin_id=manifest.plugin_id,
            name=manifest.name,
            source_type=source_type,
            source=request.source if source_type in {"folder", "url"} else None,
            install_dir=str(package_dir),
            manifest=manifest.to_json(),
            enabled=bool(request.enabled),
            created_at=now,
            updated_at=now,
        )
        self.session.add(row)
        await self.session.commit()
        return self._dto(row)

    async def update(self, uuid: str, request: UpsertPluginRequest) -> PluginDto | None:
        row = await self._row(uuid)
        if row is None:
            return None
        source_type = (request.source_type or row.source_type).strip().casefold()
        if source_type not in _SOURCE_TYPES:
            raise PluginError("Plugin source type must be folder, zip or url.")
        # A new package is supplied only when the caller sends source bytes/path/url.
        reinstall = request.source is not None or request.source_base64 is not None
        if reinstall:
            await self._reinstall(row, source_type, request)
        row.enabled = bool(request.enabled)
        row.updated_at = utc_now()
        await self.session.commit()
        return self._dto(row)

    async def _reinstall(
        self, row: PluginRecord, source_type: str, request: UpsertPluginRequest
    ) -> None:
        """Replace a plugin's package in place, keeping its uuid and its old copy until the
        new package validates."""
        old_managed = Path(row.install_dir) if row.source_type in {"zip", "url"} else None
        staging = self.install_root / f"{row.uuid}.staging"
        self._remove_dir(staging)
        try:
            package_dir = await self._acquire(source_type, request, staging)
            manifest = self._load_manifest(package_dir)
            await self._reject_duplicate_id(manifest.plugin_id, exclude_uuid=row.uuid)
        except Exception:
            self._remove_dir(staging)
            raise
        if source_type == "folder":
            target = package_dir  # referenced in place
            self._remove_dir(staging)
        else:
            final_dir = self.install_root / row.uuid
            self._remove_dir(final_dir)
            staging.rename(final_dir)
            target = final_dir
        if old_managed is not None and old_managed != target:
            self._remove_dir(old_managed)
        row.source_type = source_type
        row.source = request.source if source_type in {"folder", "url"} else None
        row.install_dir = str(target)
        row.plugin_id = manifest.plugin_id
        row.name = manifest.name
        row.manifest = manifest.to_json()

    async def delete(self, uuid: str) -> bool:
        row = await self._row(uuid)
        if row is None:
            return False
        source_type = row.source_type
        install_dir = Path(row.install_dir)
        await self.session.delete(row)
        await self.session.commit()
        # Only remove engine-managed copies; a referenced local folder stays untouched.
        if source_type in {"zip", "url"}:
            self._remove_dir(install_dir)
        return True

    # --- acquisition -----------------------------------------------------------------------
    async def _acquire(
        self, source_type: str, request: UpsertPluginRequest, install_dir: Path
    ) -> Path:
        if source_type == "folder":
            return self._acquire_folder(request.source)
        if source_type == "zip":
            return self._acquire_zip_bytes(request.source_base64, install_dir)
        return await self._acquire_url(request.source, install_dir)

    def _acquire_folder(self, source: str | None) -> Path:
        if not source or not source.strip():
            raise PluginError("A folder path is required.")
        folder = Path(source.strip()).expanduser()
        if not folder.is_dir():
            raise PluginError("The plugin folder was not found.")
        return folder.resolve()

    def _acquire_zip_bytes(self, source_base64: str | None, install_dir: Path) -> Path:
        if not source_base64 or not source_base64.strip():
            raise PluginError("Zip contents are required.")
        try:
            data = b64decode(source_base64, validate=True)
        except (BinasciiError, ValueError) as exc:
            raise PluginError("Zip contents are not valid base64.") from exc
        if len(data) > MAX_TOTAL_BYTES:
            raise PluginError("The plugin zip is too large.")
        self._extract_zip(BytesIO(data), install_dir)
        return install_dir

    async def _acquire_url(self, source: str | None, install_dir: Path) -> Path:
        if not source or not source.strip():
            raise PluginError("A zip URL is required.")
        url = source.strip()
        if urlsplit(url).scheme.lower() != "https":
            raise PluginError("The plugin URL must be https.")
        try:
            async with httpx.AsyncClient(timeout=DOWNLOAD_TIMEOUT_SECONDS, follow_redirects=True) as client:
                async with client.stream("GET", url) as response:
                    response.raise_for_status()
                    buffer = BytesIO()
                    total = 0
                    async for chunk in response.aiter_bytes():
                        total += len(chunk)
                        if total > MAX_TOTAL_BYTES:
                            raise PluginError("The downloaded plugin zip is too large.")
                        buffer.write(chunk)
        except httpx.HTTPError as exc:
            raise PluginError(f"Could not download the plugin: {exc}") from exc
        buffer.seek(0)
        self._extract_zip(buffer, install_dir)
        return install_dir

    def _extract_zip(self, data: BytesIO, install_dir: Path) -> None:
        """Extract a zip into ``install_dir`` with zip-slip and size protection."""
        try:
            archive = zipfile.ZipFile(data)
        except zipfile.BadZipFile as exc:
            raise PluginError("The plugin package is not a valid zip file.") from exc
        with archive:
            entries = archive.infolist()
            if len(entries) > MAX_ZIP_ENTRIES:
                raise PluginError(f"The plugin zip has more than {MAX_ZIP_ENTRIES} entries.")
            total = 0
            for info in entries:
                if info.file_size > MAX_FILE_BYTES:
                    raise PluginError(f"A file in the plugin zip exceeds {MAX_FILE_BYTES} bytes.")
                total += info.file_size
                if total > MAX_TOTAL_BYTES:
                    raise PluginError("The plugin zip is too large when extracted.")
                # Reject absolute paths, parent escapes and symlinks (zip-slip).
                if not _is_safe_relative(info.filename.rstrip("/")) and not info.is_dir():
                    raise PluginError(f"Unsafe path in plugin zip: {info.filename!r}")
                mode = (info.external_attr >> 16) & 0o170000
                if mode == 0o120000:
                    raise PluginError("The plugin zip contains a symlink.")
            root = _single_root_dir(entries)
            install_dir.mkdir(parents=True, exist_ok=True)
            for info in entries:
                name = info.filename
                if root is not None:
                    name = name[len(root):]
                name = name.lstrip("/")
                if not name:
                    continue
                destination = _resolve_within(install_dir, name)
                if info.is_dir():
                    destination.mkdir(parents=True, exist_ok=True)
                    continue
                destination.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(info) as source, destination.open("wb") as target:
                    shutil.copyfileobj(source, target)

    def _load_manifest(self, package_dir: Path) -> PluginManifest:
        manifest_path = package_dir / MANIFEST_NAME
        if not manifest_path.is_file():
            raise PluginError(f"The plugin is missing {MANIFEST_NAME}.")
        manifest = parse_manifest(manifest_path.read_bytes())
        # Every declared view/icon file must exist inside the package.
        for relative in (*manifest.views.values(), *( [manifest.icon] if manifest.icon else [])):
            if not _resolve_within(package_dir, relative).is_file():
                raise PluginError(f"The plugin manifest references a missing file: {relative!r}")
        return manifest

    # --- helpers ---------------------------------------------------------------------------
    async def _rows(self) -> list[PluginRecord]:
        return list((await self.session.scalars(select(PluginRecord).order_by(PluginRecord.name))).all())

    async def _row(self, uuid: str) -> PluginRecord | None:
        return await self.session.scalar(select(PluginRecord).where(PluginRecord.uuid == uuid))

    async def _reject_duplicate_id(self, plugin_id: str, *, exclude_uuid: str | None) -> None:
        query = select(PluginRecord.uuid).where(PluginRecord.plugin_id == plugin_id)
        if exclude_uuid is not None:
            query = query.where(PluginRecord.uuid != exclude_uuid)
        if await self.session.scalar(query) is not None:
            raise PluginError(f"A plugin with id '{plugin_id}' is already installed.")

    @staticmethod
    def _remove_dir(path: Path) -> None:
        shutil.rmtree(path, ignore_errors=True)

    def _info(self, row: PluginRecord) -> PluginInfo:
        try:
            manifest = self._load_manifest(Path(row.install_dir))
            return PluginInfo(True, None, manifest)
        except PluginError as error:
            # An installed plugin can become invalid (its folder was moved/deleted); that is an
            # expected, reported state rather than a failure, so log it quietly for diagnosis.
            _LOG.debug("services.plugins._info: plugin %s is invalid: %s", row.uuid, error)
            cached = None
            if row.manifest:
                try:
                    cached = parse_manifest(row.manifest)
                except PluginError:
                    _LOG.warning(
                        "services.plugins._info: cached manifest for %s is unparseable",
                        row.uuid, exc_info=True,
                    )
                    cached = None
            return PluginInfo(False, str(error), cached)

    def _dto(self, row: PluginRecord) -> PluginDto:
        info = self._info(row)
        manifest = info.manifest
        return PluginDto(
            uuid=row.uuid,
            plugin_id=row.plugin_id,
            name=manifest.name if manifest else row.name,
            version=manifest.version if manifest else None,
            description=manifest.description if manifest else None,
            source_type=row.source_type,
            source=row.source,
            icon=manifest.icon if manifest else None,
            views=dict(manifest.views) if manifest else {},
            capabilities=dict(manifest.capabilities) if manifest else {},
            enabled=row.enabled,
            valid=info.valid,
            error=info.error,
            created_at=row.created_at,
            updated_at=row.updated_at,
        )


def _single_root_dir(entries: list[zipfile.ZipInfo]) -> str | None:
    """If every entry lives under one top-level directory, return it (with trailing '/')."""
    roots: set[str] = set()
    for info in entries:
        name = info.filename.lstrip("/")
        if not name:
            continue
        first = name.split("/", 1)[0]
        roots.add(first)
        if len(roots) > 1:
            return None
    if len(roots) != 1:
        return None
    root = f"{next(iter(roots))}/"
    # Only treat it as a wrapper when at least one entry is actually nested under it.
    if any(info.filename.lstrip("/").startswith(root) and info.filename.lstrip("/") != root
           for info in entries):
        return root
    return None


class PluginDataService:
    """A plugin's key/value storage. Records are global (``workspace_uuid`` NULL) or scoped to
    one workspace. A read in a workspace sees that workspace's value, falling back to the
    global one; the "all workspaces" context sees every record for the plugin (decision 1 of
    the plugins plan)."""

    def __init__(self, session: AsyncSession) -> None:
        self.session = session

    @staticmethod
    def _check_key(key: str) -> str:
        key = (key or "").strip()
        if not key or len(key) > MAX_DATA_KEY:
            raise PluginError(f"A storage key must be 1-{MAX_DATA_KEY} characters.")
        return key

    async def _record(
        self, plugin_uuid: str, workspace_uuid: str | None, key: str
    ) -> PluginDataRecord | None:
        query = select(PluginDataRecord).where(
            PluginDataRecord.plugin_uuid == plugin_uuid,
            PluginDataRecord.key == key,
        )
        query = query.where(
            PluginDataRecord.workspace_uuid.is_(None)
            if workspace_uuid is None
            else PluginDataRecord.workspace_uuid == workspace_uuid
        )
        return await self.session.scalar(query)

    async def get(
        self, plugin_uuid: str, key: str, *, workspace_uuid: str | None
    ) -> str | None:
        """The workspace's value for ``key`` if set, else the global value."""
        key = self._check_key(key)
        if workspace_uuid is not None:
            scoped = await self._record(plugin_uuid, workspace_uuid, key)
            if scoped is not None:
                return scoped.value
        glob = await self._record(plugin_uuid, None, key)
        return glob.value if glob is not None else None

    async def set(
        self, plugin_uuid: str, key: str, value: str, *, workspace_uuid: str | None
    ) -> None:
        key = self._check_key(key)
        if len(value.encode("utf-8")) > MAX_DATA_VALUE_BYTES:
            raise PluginError(f"A stored value is limited to {MAX_DATA_VALUE_BYTES} bytes.")
        existing = await self._record(plugin_uuid, workspace_uuid, key)
        now = utc_now()
        if existing is not None:
            existing.value = value
            existing.updated_at = now
        else:
            await self._enforce_key_cap(plugin_uuid, workspace_uuid)
            self.session.add(
                PluginDataRecord(
                    plugin_uuid=plugin_uuid, workspace_uuid=workspace_uuid, key=key,
                    value=value, created_at=now, updated_at=now,
                )
            )
        await self.session.commit()

    async def remove(
        self, plugin_uuid: str, key: str, *, workspace_uuid: str | None
    ) -> bool:
        key = self._check_key(key)
        existing = await self._record(plugin_uuid, workspace_uuid, key)
        if existing is None:
            return False
        await self.session.delete(existing)
        await self.session.commit()
        return True

    async def keys(
        self, plugin_uuid: str, *, workspace_uuid: str | None, all_workspaces: bool = False
    ) -> list[str]:
        """Keys visible in a scope. In a workspace: global + that workspace. With
        ``all_workspaces``: every key stored for the plugin, across all workspaces."""
        query = select(PluginDataRecord.key).where(
            PluginDataRecord.plugin_uuid == plugin_uuid
        )
        if not all_workspaces:
            if workspace_uuid is None:
                query = query.where(PluginDataRecord.workspace_uuid.is_(None))
            else:
                # Global (NULL) keys are visible in every workspace, so union them
                # with the workspace's own (IN (...) never matches NULL in SQL).
                query = query.where(
                    PluginDataRecord.workspace_uuid.is_(None)
                    | (PluginDataRecord.workspace_uuid == workspace_uuid)
                )
        rows = (await self.session.scalars(query)).all()
        return sorted(set(rows))

    async def _enforce_key_cap(self, plugin_uuid: str, workspace_uuid: str | None) -> None:
        query = select(PluginDataRecord.id).where(
            PluginDataRecord.plugin_uuid == plugin_uuid
        )
        query = query.where(
            PluginDataRecord.workspace_uuid.is_(None)
            if workspace_uuid is None
            else PluginDataRecord.workspace_uuid == workspace_uuid
        )
        count = len((await self.session.scalars(query)).all())
        if count >= MAX_DATA_KEYS_PER_SCOPE:
            raise PluginError(
                f"A plugin may store at most {MAX_DATA_KEYS_PER_SCOPE} keys per scope."
            )
