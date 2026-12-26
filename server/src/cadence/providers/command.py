"""Generic external subprocess provider hook for self-hosted deployments."""

import asyncio
import json
import re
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
            )
        except OSError as exc:
            raise ProviderBroken(f"Provider script could not be started: {exc}") from exc
        try:
            stdout, stderr = await asyncio.wait_for(proc.communicate(payload), _TIMEOUT_SEC)
        except BaseException as exc:
            if proc.returncode is None:
                proc.kill()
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

    async def resolve_stream(self, track: TrackDTO) -> ResolvedAudio:
        """The full track from the cache or the script. Callers asking together share one run."""
        cached = self._cached(track.id)
        if cached is not None and cached.file_path is not None:
            touch_cache_file(cached.file_path)
            return cached

        async def _fetch() -> ResolvedAudio:
            resolved = await self._invoke(
                "resolve", track, self.cache_dir / self._safe_stem(track.id)
            )
            await asyncio.to_thread(enforce_cache_limit, self.cache_dir, self.max_cache_mb)
            return resolved

        return await self._running.run(track.id, _fetch)

    async def acquire_for_library(self, track: TrackDTO, target_dir: Path) -> ResolvedAudio:
        cached = self._cached(track.id)
        if cached is not None:
            return cached
        target_dir.mkdir(parents=True, exist_ok=True)
        return await self._invoke("acquire", track, target_dir / self._safe_stem(track.id))

    async def aclose(self) -> None:
        await self._running.aclose()
