"""Generic external subprocess provider hook for self-hosted deployments."""

import asyncio
import contextlib
import json
import os
import re
import secrets
import shutil
import signal
import time
from dataclasses import replace
from pathlib import Path

from cadence.engine.cache import SingleFlight
from cadence.models import TrackDTO
from cadence.providers.base import ProviderBroken, ResolvedAudio, TrackUnavailable
from cadence.providers.cache import enforce_cache_limit, touch_cache_file

_UNSAFE_ID_CHARS = re.compile(r"[^a-zA-Z0-9_-]")
_MIME_TYPES = {
    ".m4a": "audio/mp4",
    ".flac": "audio/flac",
    ".mp3": "audio/mpeg",
    ".opus": "audio/ogg",
    ".ogg": "audio/ogg",
}
_TIMEOUT_SEC = 90.0
_UNFINISHED = ".unfinished"  # Folder inside the cache where a script works on its file
_ABANDONED_SEC = 3600  # Far longer than a script may run


def _kill(proc: asyncio.subprocess.Process) -> None:
    """Stop the script and whatever it started."""
    with contextlib.suppress(ProcessLookupError, PermissionError):
        if hasattr(os, "killpg"):
            os.killpg(proc.pid, signal.SIGKILL)
        else:
            proc.kill()


class CommandAudioProvider:
    """Invokes an operator-configured script via JSON stdin/stdout for full track resolution."""

    name = "command"
    supports_full_save = True

    def __init__(self, script_path: str, cache_dir: Path, max_cache_mb: int = 2048) -> None:
        self.script_path = Path(script_path)
        self.cache_dir = cache_dir
        self.max_cache_mb = max_cache_mb
        self._running = SingleFlight()
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        # What a stopped server left behind. Another Cadence may be working on the newer ones.
        for folder in (self.cache_dir / _UNFINISHED).glob("*"):
            with contextlib.suppress(OSError):
                if time.time() - folder.stat().st_mtime > _ABANDONED_SEC:
                    shutil.rmtree(folder, ignore_errors=True)

    @staticmethod
    def _safe_stem(ext_id: str) -> str:
        cleaned = _UNSAFE_ID_CHARS.sub("_", ext_id).strip(".")
        return cleaned or "track"

    def is_ready(self, track: TrackDTO) -> bool:
        return self._cached(track.id) is not None

    def _cached(self, ext_id: str) -> ResolvedAudio | None:
        stem = self._safe_stem(ext_id)
        for suffix, mime in _MIME_TYPES.items():
            path = self.cache_dir / f"{stem}{suffix}"
            if path.is_file() and path.stat().st_size > 4096:
                return ResolvedAudio(
                    file_path=path, mime_type=mime, is_preview=False, source_label="cache"
                )
        return None

    async def _invoke(self, action: str, track: TrackDTO, output_stem: Path) -> ResolvedAudio:
        if not self.script_path.exists():
            raise ProviderBroken(f"Provider script not found: {self.script_path}")

        payload = json.dumps(
            {
                "action": action,
                "track_id": track.id,
                "artist": track.artist,
                "title": track.title,
                "album": track.album,
                "duration_sec": track.duration_sec,
                "isrc": track.isrc,
                "output_stem": str(output_stem),
            }
        ).encode("utf-8")

        try:
            proc = await asyncio.create_subprocess_exec(
                str(self.script_path),
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                start_new_session=True,
            )
        except OSError as exc:
            raise ProviderBroken(f"Provider script could not be started: {exc}") from exc
        try:
            stdout, stderr = await asyncio.wait_for(proc.communicate(payload), _TIMEOUT_SEC)
        except BaseException as exc:
            if proc.returncode is None:
                _kill(proc)
                await proc.wait()
            if isinstance(exc, TimeoutError):
                raise TrackUnavailable(f"Provider took longer than {_TIMEOUT_SEC:.0f} s") from exc
            raise

        if proc.returncode != 0:
            error = stderr.decode("utf-8", errors="replace").strip()
            raise TrackUnavailable(f"Provider hook exited {proc.returncode}: {error[-400:]}")

        try:
            data = json.loads(stdout.decode("utf-8"))
            file_path = Path(data["file_path"])
        except (ValueError, KeyError, TypeError) as exc:
            raise TrackUnavailable("Provider answered with something unreadable") from exc
        if not file_path.is_file() or file_path.stat().st_size == 0:
            raise TrackUnavailable(f"Provider returned missing audio file: {file_path}")

        return ResolvedAudio(
            file_path=file_path,
            mime_type=data.get("mime_type") or "audio/mp4",
            is_preview=bool(data.get("is_preview", False)),
            source_label=data.get("source_label") or "command",
        )

    async def _fetch(self, action: str, track: TrackDTO, target_dir: Path) -> ResolvedAudio:
        """Run the script. Its file gets the real name once it is finished, never earlier."""
        stem = self._safe_stem(track.id)
        folder = target_dir / _UNFINISHED / secrets.token_hex(6)
        folder.mkdir(parents=True)
        try:
            found = await self._invoke(action, track, folder / stem)
            assert found.file_path is not None
            if found.file_path.resolve().is_relative_to(folder.resolve()):
                # A preview must not be taken for the full song later
                name = f"{stem}.preview" if found.is_preview else stem
                finished = target_dir / f"{name}{found.file_path.suffix}"
                found.file_path.replace(finished)
                touch_cache_file(finished)  # Downloaders date a file by its publication
                found = replace(found, file_path=finished)
        finally:
            await asyncio.to_thread(shutil.rmtree, folder, ignore_errors=True)
        await asyncio.to_thread(enforce_cache_limit, self.cache_dir, self.max_cache_mb)
        return found

    async def _get(self, action: str, track: TrackDTO, target_dir: Path) -> ResolvedAudio:
        """From the cache or the script. Callers wanting the same song share one run."""
        cached = self._cached(track.id)
        if cached is not None and cached.file_path is not None:
            touch_cache_file(cached.file_path)
            return cached
        return await self._running.run(track.id, lambda: self._fetch(action, track, target_dir))

    async def resolve_stream(self, track: TrackDTO) -> ResolvedAudio:
        return await self._get("resolve", track, self.cache_dir)

    async def acquire_for_library(self, track: TrackDTO, target_dir: Path) -> ResolvedAudio:
        found = await self._get("acquire", track, target_dir)
        if found.is_preview:
            raise TrackUnavailable("The provider only has a preview")
        return found

    async def aclose(self) -> None:
        await self._running.aclose()
