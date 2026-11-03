"""A content-addressed blob store: a file is kept once under the SHA-256 of its bytes."""

from __future__ import annotations

import hashlib
import logging
import os
import re
from collections.abc import AsyncIterable
from pathlib import Path
from uuid import uuid4

_LOG = logging.getLogger(__name__)
_SHA256 = re.compile(r"^[0-9a-f]{64}$")


class MediaTooLarge(Exception):
    """The upload went past its size limit before it ended."""


class MediaStore:
    def __init__(self, root: Path) -> None:
        self.root = root
        self._tmp = root / ".tmp"

    def path_for(self, sha256: str) -> Path:
        if not _SHA256.match(sha256):
            raise ValueError("Not a SHA-256 digest.")
        return self.root / sha256[:2] / sha256

    def exists(self, sha256: str) -> bool:
        return self.path_for(sha256).is_file()

    def read(self, sha256: str) -> bytes:
        return self.path_for(sha256).read_bytes()

    async def put_stream(self, chunks: AsyncIterable[bytes], limit: int) -> tuple[str, int]:
        """Write an upload to disk as it arrives. Returns ``(sha256, size)``.

        The size limit is enforced while reading, so an oversized upload never fills the disk.
        """
        self._tmp.mkdir(parents=True, exist_ok=True)
        scratch = self._tmp / uuid4().hex
        digest = hashlib.sha256()
        size = 0
        try:
            with scratch.open("wb") as handle:
                async for chunk in chunks:
                    size += len(chunk)
                    if size > limit:
                        raise MediaTooLarge(limit)
                    digest.update(chunk)
                    handle.write(chunk)
            sha256 = digest.hexdigest()
            self._adopt(scratch, sha256)
            return sha256, size
        finally:
            scratch.unlink(missing_ok=True)

    def put(self, data: bytes) -> str:
        sha256 = hashlib.sha256(data).hexdigest()
        target = self.path_for(sha256)
        if not target.is_file():
            target.parent.mkdir(parents=True, exist_ok=True)
            self._tmp.mkdir(parents=True, exist_ok=True)
            scratch = self._tmp / uuid4().hex
            try:
                scratch.write_bytes(data)
                self._adopt(scratch, sha256)
            finally:
                scratch.unlink(missing_ok=True)
        return sha256

    def _adopt(self, scratch: Path, sha256: str) -> None:
        target = self.path_for(sha256)
        if target.is_file():
            return  # the same bytes are already stored
        target.parent.mkdir(parents=True, exist_ok=True)
        os.replace(scratch, target)

    def delete(self, sha256: str) -> None:
        try:
            self.path_for(sha256).unlink(missing_ok=True)
        except OSError:
            _LOG.warning("media.store.delete: could not remove %s", sha256, exc_info=True)
