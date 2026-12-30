"""Asks the operator's own program which songs go together.

The public catalog only knows which *artists* are related. A program that knows songs makes
radio and new-music playlists far better, so a server owner can plug one in. Without one, or
when it fails, everything keeps working from the catalog alone.
"""

import asyncio
import contextlib
import hashlib
import json
import logging
import os
import signal
import time
from collections.abc import Iterable
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

from cadence.clients.catalog import ExternalCatalogClient, current_pace, normalize_key
from cadence.db import Database
from cadence.engine.cache import SingleFlight
from cadence.models import TrackDTO

logger = logging.getLogger("cadence.similar")

_DAY = 86400
_TIMEOUT_SEC = 15.0
_AT_ONCE = 4
_AT_ONCE_UNHURRIED = 2  # So that a page's question never queues behind them all
_SIMILAR_TTL_SEC = 5 * _DAY
_SONGS_TTL_SEC = _DAY
_NOTHING_TTL_SEC = 6 * 3600
_REST_AFTER = 3  # failures in a row
_REST_SEC = 300.0
_MAX_SONGS = 500


class SimilarSong(BaseModel):
    """One song as the program names it."""

    model_config = ConfigDict(extra="ignore", str_strip_whitespace=True)

    artist: str = Field(min_length=1, max_length=300)
    title: str = Field(min_length=1, max_length=300)
    album: str = ""
    duration_sec: int = Field(default=0, ge=0, le=36_000)
    artwork_url: str | None = None
    year: int | None = Field(default=None, ge=1000, le=9999)

    @field_validator("album", mode="before")
    @classmethod
    def _no_album(cls, value: Any) -> Any:
        return value or ""

    @field_validator("duration_sec", mode="before")
    @classmethod
    def _no_length(cls, value: Any) -> Any:
        return value or 0

    @field_validator("artwork_url")
    @classmethod
    def _only_https(cls, value: str | None) -> str | None:
        return value if value and value.startswith("https://") else None

    @property
    def key(self) -> str:
        return normalize_key(self.artist, self.title)

    def to_track(self) -> TrackDTO:
        """A song only the operator's audio program can play, so it has an id of its own."""
        digest = hashlib.sha256(self.key.encode()).hexdigest()[:24]
        return TrackDTO(
            id=f"ext:song:{digest}",
            title=self.title,
            artist=self.artist,
            album=self.album,
            duration_sec=self.duration_sec,
            artwork_url=self.artwork_url,
            year=self.year,
            source="discovery",
            in_library=False,
            is_preview=True,  # Like every catalog song until it is saved
        )


def _kill(proc: asyncio.subprocess.Process) -> None:
    with contextlib.suppress(ProcessLookupError, PermissionError):
        if hasattr(os, "killpg"):
            os.killpg(proc.pid, signal.SIGKILL)
        else:
            proc.kill()


class SimilarSongs:
    """Questions to ``CADENCE_SIMILAR_SCRIPT``. Every answer is kept, so most cost nothing."""

    def __init__(
        self,
        db: Database,
        catalog: ExternalCatalogClient,
        script: str = "",
        *,
        plays_anything: bool = False,
    ) -> None:
        self.db = db
        self.catalog = catalog
        self.script = script.strip()
        # Whether the audio provider finds a song by its name, or only knows catalog songs
        self.plays_anything = plays_anything
        self._running = SingleFlight()
        self._slots = asyncio.Semaphore(_AT_ONCE)
        self._unhurried = asyncio.Semaphore(_AT_ONCE_UNHURRIED)
        self._failed_in_a_row = 0
        self._resting_until = 0.0

    @property
    def is_enabled(self) -> bool:
        return bool(self.script)

    async def similar(
        self, artist: str, title: str, *, album: str = "", duration_sec: int = 0, limit: int = 50
    ) -> list[SimilarSong] | None:
        """Songs that go with this one, the closest first, without the song itself.

        None when the program failed or is resting, which says nothing about the song.
        """
        question = {
            "action": "similar",
            "artist": artist,
            "title": title,
            "album": album,
            "duration_sec": duration_sec,
            "limit": limit,
        }
        own = normalize_key(artist, title)
        songs = await self._ask(f"similar:{own}:{limit}", question, _SIMILAR_TTL_SEC)
        return None if songs is None else [s for s in songs if s.key != own]

    async def kept_similar(
        self, artist: str, title: str, *, limit: int = 50
    ) -> list[SimilarSong] | None:
        """What it said before, without asking. None when there is no such answer."""
        own = normalize_key(artist, title)
        songs = await self._kept(f"similar:{own}:{limit}")
        return None if songs is None else [s for s in songs if s.key != own]

    async def artist_songs(
        self, artist: str, titles: Iterable[str] = (), *, limit: int = 300
    ) -> list[SimilarSong] | None:
        """Every song by an artist. ``titles`` tells apart artists who share a name.

        None when the program failed or is resting.
        """
        known = list(titles)[:5]
        question = {"action": "artist_songs", "artist": artist, "titles": known, "limit": limit}
        # Listeners may mean different artists by one name, and the titles say which
        whose = hashlib.sha256("\n".join(sorted(known)).encode()).hexdigest()[:12] if known else ""
        key = f"artist_songs:{normalize_key(artist, '')}:{whose}:{limit}"
        return await self._ask(key, question, _SONGS_TTL_SEC)

    async def to_tracks(self, songs: Iterable[SimilarSong], limit: int = 60) -> list[TrackDTO]:
        """The same songs as tracks this server can play, in the same order.

        They are stored too, so a stream request finds them again.
        """
        unique: dict[str, SimilarSong] = {}
        for song in songs:
            if song.key:
                unique.setdefault(song.key, song)
        wanted = list(unique.values())[:limit]
        if self.plays_anything:
            tracks = [song.to_track() for song in wanted]
        else:
            found = await asyncio.gather(*(self._in_catalog(song) for song in wanted))
            tracks = [t for t in found if t is not None]
        await self.db.upsert_discovery_tracks(tracks)
        return tracks

    async def _in_catalog(self, song: SimilarSong) -> TrackDTO | None:
        rows = await self.catalog.search_tracks(f"{song.artist} {song.title}", limit=5)
        return next((t for t in rows if normalize_key(t.artist, t.title) == song.key), None)

    async def _kept(self, key: str) -> list[SimilarSong] | None:
        cached = await self.db.get_cache(f"song-source:{key}")
        return None if cached is None else self._read({"songs": cached})

    async def _ask(self, key: str, question: dict[str, Any], ttl: int) -> list[SimilarSong] | None:
        if not self.is_enabled:
            return []
        cache_key = f"song-source:{key}"
        if (kept := await self._kept(key)) is not None:
            return kept
        if time.monotonic() < self._resting_until:
            return None

        async def _run() -> list[SimilarSong] | None:
            pace = current_pace()
            behind = pace is not None and pace.can_wait
            async with self._unhurried if behind else contextlib.nullcontext(), self._slots:
                answer = await self._run_program(question)
            if answer is None:
                self._failed_in_a_row += 1
                if self._failed_in_a_row >= _REST_AFTER:
                    self._resting_until = time.monotonic() + _REST_SEC
                    self._failed_in_a_row = 0
                return None
            self._failed_in_a_row = 0
            songs = self._read(answer)
            payload = [s.model_dump(exclude_none=True) for s in songs]
            await self.db.set_cache(cache_key, payload, ttl if songs else _NOTHING_TTL_SEC)
            return songs

        return await self._running.run(cache_key, _run)

    @staticmethod
    def _read(answer: dict[str, Any]) -> list[SimilarSong]:
        rows = answer.get("songs")
        songs: list[SimilarSong] = []
        for row in rows[:_MAX_SONGS] if isinstance(rows, list) else []:
            with contextlib.suppress(ValidationError):  # One odd row mustn't cost the others
                songs.append(SimilarSong.model_validate(row))
        return songs

    async def _run_program(self, question: dict[str, Any]) -> dict[str, Any] | None:
        """The program's answer, or None when it failed."""
        try:
            proc = await asyncio.create_subprocess_exec(
                str(Path(self.script)),
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                start_new_session=True,
            )
        except OSError as exc:
            logger.warning("The similar songs program could not be started: %s", exc)
            return None
        try:
            stdout, stderr = await asyncio.wait_for(
                proc.communicate(json.dumps(question).encode()), _TIMEOUT_SEC
            )
        except BaseException as exc:
            if proc.returncode is None:
                _kill(proc)
                await proc.wait()
            if isinstance(exc, TimeoutError):
                logger.warning("The similar songs program took longer than %.0f s", _TIMEOUT_SEC)
                return None
            raise
        if proc.returncode != 0:
            error = stderr.decode("utf-8", errors="replace").strip()
            logger.warning("The similar songs program failed: %s", error[-400:])
            return None
        try:
            answer = json.loads(stdout)
        except ValueError:
            logger.warning("The similar songs program answered with something unreadable")
            return None
        return answer if isinstance(answer, dict) else None

    async def aclose(self) -> None:
        await self._running.aclose()
