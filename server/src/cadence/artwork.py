"""Covers from Navidrome, kept on disk so scrolling doesn't resize them again and again."""

import asyncio
import contextlib
import hashlib
import time
from dataclasses import dataclass
from pathlib import Path

from cadence.providers.cache import enforce_cache_limit

_DAY = 86400
_SUFFIXES = {"image/jpeg": ".jpg", "image/png": ".png", "image/webp": ".webp", "image/gif": ".gif"}
_TYPES = {suffix: media_type for media_type, suffix in _SUFFIXES.items()}
_WRITES_PER_CLEANUP = 100


@dataclass(frozen=True, slots=True)
class Artwork:
    media_type: str
    max_age: int
    path: Path | None = None
    content: bytes | None = None


def keep_for(art_id: str) -> int:
    """Navidrome puts the change time into most cover ids, so those never go stale."""
    _, _, version = art_id.rpartition("_")
    return 30 * _DAY if len(version) >= 6 and version.isalnum() and version != art_id else _DAY


class ArtworkCache:
    def __init__(self, folder: Path, max_mb: int) -> None:
        self.folder = folder
        self.max_mb = max_mb
        self._writes = 0

    def _stem(self, art_id: str, size: int) -> str:
        return hashlib.sha256(f"{art_id}|{size}".encode()).hexdigest()[:40]

    def find(self, art_id: str, size: int) -> Artwork | None:
        stem, max_age = self._stem(art_id, size), keep_for(art_id)
        for suffix, media_type in _TYPES.items():
            path = self.folder / f"{stem}{suffix}"
            with contextlib.suppress(OSError):
                if time.time() - path.stat().st_mtime < max_age:
                    return Artwork(media_type, max_age, path=path)
        return None

    def _write(self, path: Path, content: bytes) -> None:
        self.folder.mkdir(parents=True, exist_ok=True)
        partial = path.with_suffix(".part")
        partial.write_bytes(content)
        partial.replace(path)
        if self._writes % _WRITES_PER_CLEANUP == 0:
            enforce_cache_limit(self.folder, self.max_mb)

    async def store(self, art_id: str, size: int, content: bytes, media_type: str) -> Artwork:
        max_age = keep_for(art_id)
        suffix = _SUFFIXES.get(media_type)
        if suffix and self.max_mb > 0:
            self._writes += 1
            path = self.folder / f"{self._stem(art_id, size)}{suffix}"
            with contextlib.suppress(OSError):  # A full disk must not cost the listener a cover
                await asyncio.to_thread(self._write, path, content)
        return Artwork(media_type, max_age, content=content)
