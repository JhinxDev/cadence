"""Every song by one artist, from every place that knows some.

The catalog's top list, the songs on each release and the operator's own source are read once per
artist in the background, and what they found is kept for a day, or for a few minutes when
the operator's source failed. What the listener owns and likes
is laid over that each time it is shown.
"""

import asyncio
import logging
import re
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass, field
from typing import Any

from cadence.clients.catalog import (
    ExternalCatalogClient,
    Pace,
    artist_key,
    artist_keys,
    count_lookups,
    normalize_key,
    without_hurry,
)
from cadence.clients.similar import SimilarSongs
from cadence.db import Database
from cadence.engine.cache import SingleFlight
from cadence.models import TrackDTO

logger = logging.getLogger("cadence.engine")

_WAIT_SEC = 2.5
_KEEP_SEC = 86400
_KEEP_SHORT_SEC = 600  # For a list the operator's source is missing from
_TOP_SONGS = 100
_RELEASES = 300
_FROM_SOURCE = 500
_ALBUMS_AT_ONCE = 8
_TITLES = 5  # Songs that tell apart artists who share a name

_FEATURED_RE = re.compile(r"[(\[]\s*(?:feat\.?|ft\.?|featuring|with)\s+([^()\[\]]+)[)\]]", re.I)
_REMASTER_RE = re.compile(
    r"\s*(?:[(\[][^()\[\]]*\bremaster(?:ed)?\b[^()\[\]]*[)\]]|\s-\s[^-]*\bremaster(?:ed)?\b[^-]*$)",
    re.I,
)
_COPY = r"\b(?:slowed|sped[ -]?up|speed(?:ed)?[ -]up|nightcore|karaoke)\b"
_COPY_TAG_RE = re.compile(rf"\s*(?:[(\[][^()\[\]]*{_COPY}[^()\[\]]*[)\]]|\s-\s.*{_COPY}.*$)", re.I)


@dataclass(frozen=True, slots=True)
class Song:
    track: TrackDTO
    rank: int | None = None
    """Place in the catalog's top list."""
    released: str = ""
    """YYYY-MM-DD, only the year when that is all anyone knows, or empty."""


@dataclass
class Discography:
    name: str | None
    """The catalog's spelling of the artist, when it knows them."""
    songs: list[Song]
    complete: bool


def credits(artist: str, title: str, wanted: str) -> bool:
    """True when the artist is named in the credit, or as a guest in the title."""
    return any(wanted in artist_keys(name) for name in (artist, *_FEATURED_RE.findall(title)))


def song_key(track: TrackDTO) -> str:
    """One entry in the list. A remaster is the same song."""
    return normalize_key(track.artist, _REMASTER_RE.sub("", track.title))


def _standing(song: Song) -> tuple[int, bool, int, str, str]:
    """Which version of a song is listed: the owned one, then the catalog's own."""
    track = song.track
    source = 0 if track.in_library else 1 if track.id.startswith("ext:deezer:") else 2
    return source, song.rank is None, song.rank or 0, song.released or "9999", track.id


def _keep(songs: dict[str, Song], new: Song) -> None:
    """Add a song, or join it with the version that is there already."""
    key = song_key(new.track)
    known = songs.get(key)
    if known is None:
        songs[key] = new
        return
    ranks = [s.rank for s in (known, new) if s.rank is not None]
    dates = [s.released for s in (known, new) if s.released]
    full_dates = [d for d in dates if len(d) > 4]
    songs[key] = Song(
        min(known, new, key=_standing).track,
        min(ranks, default=None),
        min(full_dates or dates, default=""),  # The first time it came out
    )


def _is_copy(track: TrackDTO, songs: dict[str, Song]) -> bool:
    """A slowed, sped up or karaoke version of a song that is in the list anyway."""
    plain = _COPY_TAG_RE.sub("", track.title)
    if track.in_library or plain == track.title:
        return False
    return normalize_key(track.artist, _REMASTER_RE.sub("", plain)) in songs


def arrange(
    own: Iterable[TrackDTO], found: Iterable[Song], present: Callable[[TrackDTO], TrackDTO]
) -> list[TrackDTO]:
    """The list to show: the most popular first, then the rest by release date, newest first."""
    songs: dict[str, Song] = {}
    for track in own:
        _keep(songs, Song(present(track), released=str(track.year or "")))
    for song in found:
        _keep(songs, Song(present(song.track), song.rank, song.released))
    kept = [s for s in songs.values() if not _is_copy(s.track, songs)]
    popular = sorted((s for s in kept if s.rank is not None), key=lambda s: s.rank or 0)
    rest = sorted(
        (s for s in kept if s.rank is None),
        key=lambda s: (
            s.track.album,
            s.track.disc_number or 1,
            s.track.track_number or 999,
            s.track.title,
        ),
    )
    rest.sort(key=lambda s: s.released, reverse=True)  # Stable, so albums stay in order
    return [s.track for s in (*popular, *rest)]


@dataclass
class _Reading:
    """One discography being read, with what has arrived so far."""

    pace: Pace
    name: str | None = None
    songs: dict[str, Song] = field(default_factory=dict)
    waiting: int = 0
    task: asyncio.Task[None] | None = None
    short: bool = False  # The operator's source failed or is resting


class ArtistSongs:
    def __init__(self, db: Database, catalog: ExternalCatalogClient, similar: SimilarSongs) -> None:
        self.db = db
        self.catalog = catalog
        self.similar = similar
        self._running = SingleFlight()
        self._readings: dict[str, _Reading] = {}

    async def aclose(self) -> None:
        await self._running.aclose()

    async def read(self, name: str, titles: list[str], *, listener: str) -> Discography:
        """Every song known by now. A long discography is finished in the background.

        ``titles`` are songs the listener knows the artist for, which tell apart artists who share
        a name. That makes a list the listener's own: another may mean another artist.
        """
        key = f"{listener}:{artist_key(name)}"
        stored = await self.db.get_cache(f"artist-songs:{key}")
        if stored is not None:
            songs = [
                Song(TrackDTO.model_validate(s["track"]), s["rank"], s["released"])
                for s in stored["songs"]
            ]
            return Discography(stored["name"], songs, stored.get("complete", True))

        reading = self._readings.get(key) or self._start(key, name, titles)
        assert reading.task is not None
        reading.waiting += 1
        reading.pace.can_wait = False
        try:
            await asyncio.wait({reading.task}, timeout=_WAIT_SEC)
        finally:
            reading.waiting -= 1
            # Once nobody waits for it, other pages' lookups go first
            reading.pace.can_wait = reading.waiting == 0
        complete = reading.task.done() and not reading.short
        return Discography(reading.name, list(reading.songs.values()), complete)

    def _start(self, key: str, name: str, titles: list[str]) -> _Reading:
        with without_hurry() as pace:
            reading = _Reading(pace)
            reading.task = self._running.start(
                key, lambda: self._collect(key, name, titles, reading)
            )
        self._readings[key] = reading
        reading.task.add_done_callback(lambda _: self._readings.pop(key, None))
        return reading

    async def _identify(self, name: str, titles: list[str]) -> dict[str, Any] | None:
        """The catalog's artist of exactly this name. ``titles`` can tell namesakes apart."""
        return await self.catalog.find_exact_artist(name, titles=titles)

    async def _collect(self, key: str, name: str, titles: list[str], reading: _Reading) -> None:
        wanted = artist_key(name)
        whole = True

        async def _part(work: Awaitable[Any]) -> Any:
            """One source failing leaves the others, but the result isn't kept."""
            nonlocal whole
            try:
                return await work
            except Exception:
                logger.exception("Reading the songs of %s failed", name)
                whole = False
                return None

        with count_lookups() as lookups:
            artist = await _part(self._identify(name, titles))
            if artist is not None:
                reading.name = artist["name"]
                await _part(self._top_list(artist, wanted, reading))
            known = (titles or [s.track.title for s in reading.songs.values()])[:_TITLES]
            sources = [self._from_source(name, known, wanted, reading)]
            if artist is not None:
                sources.append(self._releases(artist, wanted, reading))
            await asyncio.gather(*(_part(source) for source in sources))

        if reading.short or (whole and lookups.reliable):
            songs = [
                {
                    "track": s.track.model_dump(mode="json", exclude_none=True),
                    "rank": s.rank,
                    "released": s.released,
                }
                for s in reading.songs.values()
            ]
            payload = {"name": reading.name, "songs": songs, "complete": not reading.short}
            keep = _KEEP_SHORT_SEC if reading.short else _KEEP_SEC
            await self.db.set_cache(f"artist-songs:{key}", payload, keep)

    async def _add(self, reading: _Reading, songs: list[Song]) -> None:
        # Stored first, so a song can be played as soon as it is listed
        await self.db.upsert_discovery_tracks([s.track for s in songs])
        for song in songs:
            _keep(reading.songs, song)

    async def _top_list(self, artist: dict[str, Any], wanted: str, reading: _Reading) -> None:
        rows = await self.catalog.get_artist_top_tracks(
            f"ext:deezer-artist:{artist['id']}", limit=_TOP_SONGS
        )
        await self._add(
            reading,
            [Song(t, rank=n) for n, t in enumerate(rows) if credits(t.artist, t.title, wanted)],
        )

    async def _releases(self, artist: dict[str, Any], wanted: str, reading: _Reading) -> None:
        slots = asyncio.Semaphore(_ALBUMS_AT_ONCE)

        async def _one(release_id: str) -> None:
            async with slots:
                album = await self.catalog.get_release(release_id)
            if album is None:
                return
            own = wanted in artist_keys(album.artist)  # A compilation belongs to nobody
            songs = [
                Song(
                    t.model_copy(update={"track_number": t.track_number or n}),
                    released=album.release_date or "",
                )
                for n, t in enumerate(album.tracks, start=1)
                if own or credits(t.artist, t.title, wanted)
            ]
            await self._add(reading, songs)

        releases = await self.catalog.get_discography(artist, limit=_RELEASES)
        done = await asyncio.gather(*(_one(r.id) for r in releases), return_exceptions=True)
        for result in done:
            if isinstance(result, BaseException):
                raise result

    async def _from_source(
        self, name: str, titles: list[str], wanted: str, reading: _Reading
    ) -> None:
        found = await self.similar.artist_songs(name, titles, limit=_FROM_SOURCE)
        reading.short = found is None
        credited = [s for s in found or [] if credits(s.artist, s.title, wanted)]
        tracks = await self.similar.to_tracks(credited, limit=_FROM_SOURCE)
        await self._add(reading, [Song(t, released=str(t.year or "")) for t in tracks])
