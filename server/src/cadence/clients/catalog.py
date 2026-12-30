"""Open external music catalog & lyrics clients (Deezer, LRCLIB) with SQLite TTL cache."""

import asyncio
import hashlib
import logging
import re
import time
import unicodedata
from collections import defaultdict, deque
from collections.abc import Iterable, Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from datetime import date
from typing import Any
from urllib.parse import urlsplit

import httpx

from cadence.db import Database
from cadence.models import (
    AlbumDetailResponse,
    ArtistCardDTO,
    LyricsLineDTO,
    LyricsResponse,
    ReleaseDTO,
    TrackDTO,
)

logger = logging.getLogger("cadence.catalog")

_HOUR = 3600
_DAY = 24 * _HOUR
_DEEZER_BURST = 45
_DEEZER_WINDOW_SEC = 5.0
_DEEZER_BUSY = {4, 700}  # Too many calls, service busy. Every other error is about the question

_NO_ANSWER = object()
_GIVE_UP_AFTER = 5  # unanswered lookups in a row
_GIVE_UP_SEC = 60


@dataclass
class Lookups:
    """How a piece of work fared with the catalog. "Nothing found" is an answer too."""

    asked: int = 0
    failed: int = 0

    @property
    def reliable(self) -> bool:
        """False when so many lookups failed that the result shouldn't be kept."""
        return self.failed * 10 <= self.asked


_lookups: ContextVar[Lookups | None] = ContextVar("catalog_lookups", default=None)


@contextmanager
def count_lookups() -> Iterator[Lookups]:
    """Count the catalog lookups made inside, also by tasks started there."""
    counted = Lookups()
    token = _lookups.set(counted)
    try:
        yield counted
    finally:
        _lookups.reset(token)


@dataclass
class Pace:
    """Whether lookups let everyone else go first. Clear it when someone starts to wait for them."""

    can_wait: bool = False


_pace: ContextVar[Pace] = ContextVar("catalog_pace")


def current_pace() -> Pace | None:
    return _pace.get(None)


def hurry(pace: Pace | None) -> None:
    """Call when joining work another caller started: if a page is waiting now, so is the work."""
    mine = _pace.get(None)
    if pace is not None and (mine is None or not mine.can_wait):
        pace.can_wait = False


@contextmanager
def without_hurry() -> Iterator[Pace]:
    """Lookups made inside, also by tasks started there, let everyone else go first."""
    pace = Pace(can_wait=True)
    token = _pace.set(pace)
    try:
        yield pace
    finally:
        _pace.reset(token)


@dataclass
class _Server:
    """How one catalog server has been answering lately."""

    unanswered: int = 0
    paused_until: float = 0.0

    @property
    def is_paused(self) -> bool:
        return time.monotonic() < self.paused_until

    def answered(self) -> None:
        self.unanswered = 0

    def failed(self) -> None:
        self.unanswered += 1
        if self.unanswered >= _GIVE_UP_AFTER:
            self.paused_until = time.monotonic() + _GIVE_UP_SEC


# Deezer's own genre ids, named the way listeners would say them.
DEEZER_GENRES: dict[int, str] = {
    2: "African",
    12: "Arabic",
    16: "Asian",
    52: "French Chanson",
    65: "Traditional Mexican",
    67: "Salsa",
    73: "Cumbia",
    75: "Brazilian",
    81: "Indian",
    84: "Country",
    85: "Alternative",
    95: "Kids",
    98: "Classical",
    106: "Electronic",
    113: "Dance",
    116: "Rap",
    122: "Reggaeton",
    129: "Jazz",
    132: "Pop",
    144: "Reggae",
    152: "Rock",
    153: "Blues",
    165: "R&B",
    169: "Soul & Funk",
    173: "Soundtrack",
    197: "Latin",
    464: "Metal",
    466: "Folk",
}

# Audio and artwork may only be fetched from these catalogs' own content servers.
_CATALOG_MEDIA_HOSTS = ("dzcdn.net", "deezer.com", "apple.com", "mzstatic.com")

LRC_LINE_RE = re.compile(r"^\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]\s*(.*)$")
NOISY_TITLE_SUFFIX_RE = re.compile(
    r"\s*(?:"
    r"\((?:from\s+(?:the\s+)?(?:documentary|motion\s+picture|netflix|original|film|series|movie|soundtrack|score)|from\s+[\"']|"
    r"original\s+(?:motion\s+picture\s+)?soundtrack|"
    r"official\s+(?:music\s+)?(?:video|audio)|lyric\s+video|visualizer|"
    r"explicit|clean|album\s+version|single\s+version|radio\s+edit)[^)]*\)"
    r"|"
    r"\[(?:from\s+(?:the\s+)?(?:documentary|motion\s+picture|netflix|original|film|series|movie|soundtrack|score)|from\s+[\"']|"
    r"original\s+(?:motion\s+picture\s+)?soundtrack|"
    r"official\s+(?:music\s+)?(?:video|audio)|lyric\s+video|visualizer|"
    r"explicit|clean|album\s+version|single\s+version|radio\s+edit)[^\]]*\]"
    r")",
    re.IGNORECASE,
)


def clean_display_title(raw_title: str) -> str:
    """Strip soundtrack/video promo tags while keeping Remix/Live/feat descriptors."""
    cleaned = NOISY_TITLE_SUFFIX_RE.sub("", raw_title or "").strip()
    cleaned = " ".join(cleaned.split()).strip(" -|:")
    return cleaned or (raw_title or "").strip()


def make_ext_id(provider: str, raw_id: str | int) -> str:
    return f"ext:{provider}:{raw_id}"


def _fold(value: str) -> str:
    """Lower-case and drop accents, keeping every script (Arabic, Japanese, Cyrillic)."""
    decomposed = unicodedata.normalize("NFKD", value)
    return "".join(ch for ch in decomposed if not unicodedata.combining(ch)).casefold()


def _words(value: str) -> str:
    return " ".join(re.sub(r"[\W_]+", " ", value).split())


def artist_key(name: str) -> str:
    """Stable key for one artist name."""
    return _words(_fold(name))


_ARTIST_SEPARATOR_RE = re.compile(r",\s+|\s+(?:feat\.?|ft\.?|&|x)\s+", re.IGNORECASE)
_LEAD_SEPARATOR_RE = re.compile(r",\s+(?!the\b)|\s+(?:feat\.?|ft\.?)\s+", re.IGNORECASE)


def split_artists(credit: str) -> list[str]:
    """Every artist named in a credit such as "Gazo, Tiakola feat. Ninho"."""
    return [part.strip() for part in _ARTIST_SEPARATOR_RE.split(credit) if part.strip()]


def lead_artist(credit: str) -> str:
    """The first artist of a credit. Duos ("Bigflo & Oli") and "Tyler, The Creator" stay whole."""
    return _LEAD_SEPARATOR_RE.split(credit.strip())[0].strip()


def artist_keys(credit: str) -> set[str]:
    """Keys for the whole credit and for each artist in it."""
    return {k for k in (artist_key(credit), *map(artist_key, split_artists(credit))) if k}


# "[Live]" and "[Remix]" name another recording. "[Remastered]" and "[Bonus Track]" don't.
_OTHER_RECORDING_RE = re.compile(
    r"\b(?:live|en vivo|en direct|unplugged|acoustic|acoustique|instrumental|karaoke|demo|remix|"
    r"mix|edit|version|cover|reprise|session|sped up|slowed|nightcore|orchestral|a ?cappella)\b"
)
_SAME_RECORDING_RE = re.compile(r"\b(?:remaster(?:ed)?|original|album|single|radio)\b")


def _bracket_words(match: re.Match[str]) -> str:
    inside = match.group(1)
    if _OTHER_RECORDING_RE.search(inside) and not _SAME_RECORDING_RE.search(inside):
        return f" {inside} "
    return " "


def normalize_key(artist: str, title: str) -> str:
    """Normalize artist + title for accent-insensitive duplicate & library matching."""
    primary_artist = re.split(r",|&| feat\.| ft\.| x ", _fold(artist))[0]
    folded = _fold(clean_display_title(title))
    folded = re.sub(r"\s*\((?:feat\.|ft\.|with|official|audio|video)[^)]*\)", "", folded)
    folded = re.sub(r"\s*\[([^\]]*)\]", _bracket_words, folded)
    artist_part, title_part = _words(primary_artist), _words(folded)
    if not artist_part and not title_part:
        return ""
    return f"{artist_part}::{title_part}"


def is_catalog_media_url(url: str | None) -> bool:
    """True when a URL points at a known catalog content server over HTTPS."""
    if not url:
        return False
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    return parts.scheme in ("http", "https") and any(
        host == h or host.endswith(f".{h}") for h in _CATALOG_MEDIA_HOSTS
    )


class ExternalCatalogClient:
    """Async zero-API-key client for Deezer and LRCLIB."""

    DEEZER_BASE = "https://api.deezer.com"
    LRCLIB_GET = "https://lrclib.net/api/get"

    def __init__(self, db: Database, http_client: httpx.AsyncClient | None = None) -> None:
        self.db = db
        self._client = http_client
        self._slots = asyncio.Semaphore(8)
        self._recent_calls: deque[float] = deque(maxlen=_DEEZER_BURST)
        self._in_a_hurry = 0
        self._servers: defaultdict[str, _Server] = defaultdict(_Server)
        self._inflight: dict[str, tuple[asyncio.Task[Any], Pace | None]] = {}

    async def aclose(self) -> None:
        """Stop running lookups, so none of them writes to a closed database."""
        running = [task for task, _ in self._inflight.values()]
        for task in running:
            task.cancel()
        await asyncio.gather(*running, return_exceptions=True)

    async def _get_json(
        self, url: str, params: dict[str, Any] | None = None, ttl_seconds: int = 6 * _HOUR
    ) -> Any | None:
        """The answer, or None when there is nothing or nobody answered (see count_lookups)."""
        counted = _lookups.get()
        if counted is not None:
            counted.asked += 1
        cache_key = (
            "http:" + hashlib.sha256(f"{url}:{sorted((params or {}).items())}".encode()).hexdigest()
        )
        cached = await self.db.get_cache(cache_key)
        if cached is not None:
            return cached
        running = self._inflight.get(cache_key)
        if running is None:
            task = asyncio.create_task(self._fetch(cache_key, url, params, ttl_seconds))
            running = self._inflight[cache_key] = (task, current_pace())
            task.add_done_callback(lambda _: self._inflight.pop(cache_key, None))
        else:
            hurry(running[1])
        answer = await asyncio.shield(running[0])
        if answer is _NO_ANSWER:
            if counted is not None:
                counted.failed += 1
            return None
        return answer

    async def _wait_for_quota(self, url: str, server: _Server) -> None:
        """Deezer allows 50 calls in 5 seconds, so space out bursts instead of being refused.

        Background work gets half of that, and nothing while a listener's page is waiting.
        """
        if not url.startswith(self.DEEZER_BASE):
            return
        pace = _pace.get(None)
        hurries = False
        try:
            while not server.is_paused:
                can_wait = pace is not None and pace.can_wait
                if not can_wait and not hurries:
                    hurries = True
                    self._in_a_hurry += 1
                now = time.monotonic()
                recent = [t for t in self._recent_calls if now - t < _DEEZER_WINDOW_SEC]
                allowed = _DEEZER_BURST // 2 if can_wait else _DEEZER_BURST
                if len(recent) >= allowed:
                    pause = _DEEZER_WINDOW_SEC - (now - recent[-allowed])
                    # Background work looks again soon, in case someone now waits for it
                    await asyncio.sleep(min(pause, 0.5) if can_wait else pause)
                elif can_wait and self._in_a_hurry:
                    await asyncio.sleep(0.05)
                else:
                    self._recent_calls.append(now)
                    return
        finally:
            self._in_a_hurry -= hurries

    async def _fetch(
        self, cache_key: str, url: str, params: dict[str, Any] | None, ttl_seconds: int
    ) -> Any:
        # A server that hangs would cost every page the full timeout, lookup after lookup.
        # After a few of those, nobody asks it for a minute.
        server = self._servers[urlsplit(url).netloc]
        for attempt in range(3):
            try:
                await self._wait_for_quota(url, server)
                async with self._slots:
                    if server.is_paused:
                        return _NO_ANSWER
                    if self._client is not None:
                        resp = await self._client.get(url, params=params, timeout=6.0)
                    else:
                        async with httpx.AsyncClient(timeout=6.0) as client:
                            resp = await client.get(url, params=params)
                if resp.status_code == 404:
                    server.answered()
                    return None
                resp.raise_for_status()
                data = resp.json()
            except (httpx.HTTPError, ValueError):
                server.failed()
                return _NO_ANSWER
            server.answered()
            error = data.get("error") if isinstance(data, dict) else None
            if not error:
                await self.db.set_cache(cache_key, data, ttl_seconds=ttl_seconds)
                return data
            if not isinstance(error, dict) or error.get("code") not in _DEEZER_BUSY:
                logger.info("Catalog has nothing for %s: %s", urlsplit(url).path, error)
                return None
            if attempt < 2:
                await asyncio.sleep(1.5 * (attempt + 1))
        logger.warning("Catalog is too busy for %s", urlsplit(url).path)
        return _NO_ANSWER

    @staticmethod
    def _deezer_track_to_dto(
        item: dict[str, Any], reason: str | None = None, genre: str | None = None
    ) -> TrackDTO | None:
        tid = item.get("id")
        raw_title = (item.get("title") or "").strip()
        title = clean_display_title(raw_title)
        artist = ((item.get("artist") or {}).get("name") or "").strip()
        if not tid or not title or not artist:
            return None
        album_obj = item.get("album") or {}
        artwork = (
            album_obj.get("cover_xl")
            or album_obj.get("cover_big")
            or album_obj.get("cover_medium")
            or (item.get("artist") or {}).get("picture_xl")
        )
        return TrackDTO(
            id=make_ext_id("deezer", tid),
            title=title,
            artist=artist,
            album=(album_obj.get("title") or "").strip(),
            duration_sec=int(item.get("duration") or 0),
            artwork_url=artwork,
            source="discovery",
            in_library=False,
            is_preview=True,
            is_starred=False,
            reason=reason,
            genre=genre,
            bpm=item.get("bpm"),
            preview_url=item.get("preview") or None,
            deezer_id=str(tid),
            isrc=item.get("isrc"),
        )

    async def search_tracks(self, query: str, limit: int = 12) -> list[TrackDTO]:
        data = await self._get_json(f"{self.DEEZER_BASE}/search", {"q": query, "limit": limit})
        if not data:
            return []
        tracks: list[TrackDTO] = []
        for item in data.get("data", []):
            dto = self._deezer_track_to_dto(item, reason="Catalog discovery")
            if dto:
                tracks.append(dto)
        return tracks

    async def find_artist(self, name: str, titles: Iterable[str] = ()) -> dict[str, Any] | None:
        """The artist of exactly this name, never a different one.

        Several artists can share a name. ``titles``, songs the listener has by theirs, tell which.
        """
        target = artist_key(name)
        if not target:
            return None
        data = await self._get_json(
            f"{self.DEEZER_BASE}/search/artist",
            {"q": name, "limit": 25},
            ttl_seconds=14 * _DAY,
        )
        same_name = [
            row
            for row in (data or {}).get("data") or []
            if row.get("id") and artist_key(row.get("name") or "") == target
        ]
        known = list(titles)[:3]
        if known and len(same_name) != 1:
            artist_id = await self._artist_of_a_song(target, name, known)
            if artist_id is None:
                return None
            listed = next((row for row in same_name if row["id"] == artist_id), None)
            return listed or await self._artist_by_id(artist_id, name)
        # Without a song to go by, the listener almost always means the well-known one
        return max(same_name, key=lambda r: int(r.get("nb_fan") or 0), default=None)

    async def _artist_of_a_song(self, target: str, name: str, titles: list[str]) -> int | None:
        """Who made a song the listener has, for artists the name alone doesn't pin down."""
        for title in titles:
            wanted = normalize_key("", title)
            if not wanted:
                continue
            data = await self._get_json(
                f"{self.DEEZER_BASE}/search",
                {"q": f"{name} {title}", "limit": 25},
                ttl_seconds=14 * _DAY,
            )
            for row in (data or {}).get("data") or []:
                artist = row.get("artist") or {}
                if (
                    artist.get("id")
                    and artist_key(artist.get("name") or "") == target
                    and normalize_key("", row.get("title") or "") == wanted
                ):
                    return artist["id"]
        return None

    async def _artist_by_id(self, artist_id: int, name: str) -> dict[str, Any]:
        row = await self._get_json(f"{self.DEEZER_BASE}/artist/{artist_id}", ttl_seconds=14 * _DAY)
        return row if row and row.get("id") else {"id": artist_id, "name": name}

    async def find_exact_artist(
        self, name: str, *, titles: Iterable[str] = ()
    ) -> dict[str, Any] | None:
        """The same as ``find_artist``, which never returns a different artist either."""
        return await self.find_artist(name, titles)

    async def search_artists(self, query: str, limit: int = 4) -> list[ArtistCardDTO]:
        data = await self._get_json(
            f"{self.DEEZER_BASE}/search/artist",
            {"q": query, "limit": limit},
        )
        if not data or not data.get("data"):
            return []
        cards: list[ArtistCardDTO] = []
        for row in data["data"]:
            if not row.get("id") or not row.get("name"):
                continue
            cards.append(
                ArtistCardDTO(
                    id=make_ext_id("deezer-artist", row["id"]),
                    name=row["name"],
                    reason="Artist · Tap for radio",
                    artwork_url=row.get("picture_xl")
                    or row.get("picture_big")
                    or row.get("picture_medium"),
                    in_library=False,
                    seed_artist=row["name"],
                )
            )
        return cards

    async def get_related_artists(
        self, artist_name: str, limit: int = 8, *, titles: Iterable[str] = ()
    ) -> list[ArtistCardDTO]:
        artist = await self.find_artist(artist_name, titles)
        if not artist:
            return []
        data = await self._get_json(
            f"{self.DEEZER_BASE}/artist/{artist['id']}/related",
            {"limit": limit},
            ttl_seconds=7 * _DAY,
        )
        if not data:
            return []
        cards: list[ArtistCardDTO] = []
        for row in data.get("data", []):
            if not row.get("id") or not row.get("name"):
                continue
            cards.append(
                ArtistCardDTO(
                    id=make_ext_id("deezer-artist", row["id"]),
                    name=row["name"],
                    reason=f"Similar to {artist_name}",
                    artwork_url=row.get("picture_xl")
                    or row.get("picture_big")
                    or row.get("picture_medium"),
                    in_library=False,
                    seed_artist=artist_name,
                )
            )
        return cards

    async def get_artist_top_tracks(
        self,
        artist_id_or_name: str,
        limit: int = 10,
        reason: str | None = None,
        *,
        titles: Iterable[str] = (),
    ) -> list[TrackDTO]:
        # Only the prefix marks an id. "311" and "1975" are bands
        artist_id = artist_id_or_name.removeprefix("ext:deezer-artist:")
        if artist_id == artist_id_or_name:
            found = await self.find_artist(artist_id_or_name, titles)
            if not found:
                return []
            artist_id = str(found["id"])

        data = await self._get_json(
            f"{self.DEEZER_BASE}/artist/{artist_id}/top",
            {"limit": limit},
            ttl_seconds=2 * _DAY,
        )
        if not data:
            return []
        out: list[TrackDTO] = []
        for item in data.get("data", []):
            dto = self._deezer_track_to_dto(item, reason=reason)
            if dto:
                out.append(dto)
        return out

    async def get_artist_radio(
        self,
        artist_name: str,
        limit: int = 25,
        reason: str | None = None,
        *,
        titles: Iterable[str] = (),
    ) -> list[TrackDTO]:
        """Tracks by this artist and the artists around it, as the catalog would play them."""
        artist = await self.find_artist(artist_name, titles)
        if not artist:
            return []
        data = await self._get_json(
            f"{self.DEEZER_BASE}/artist/{artist['id']}/radio",
            {"limit": limit},
            ttl_seconds=12 * _HOUR,
        )
        if not data:
            return []
        tracks = [
            self._deezer_track_to_dto(item, reason=reason or f"Goes with {artist_name}")
            for item in data.get("data", [])
        ]
        return [t for t in tracks if t is not None]

    async def refresh_preview_url(self, deezer_id: str) -> str | None:
        """Preview links are signed and expire, so ask again right before one is needed."""
        if not deezer_id.isdigit():
            return None
        data = await self._get_json(f"{self.DEEZER_BASE}/track/{deezer_id}", ttl_seconds=600)
        url = (data or {}).get("preview")
        return url if is_catalog_media_url(url) else None

    async def _artist_albums(self, artist_id: str | int) -> list[dict[str, Any]]:
        data = await self._get_json(
            f"{self.DEEZER_BASE}/artist/{artist_id}/albums",
            {"limit": 60},
            ttl_seconds=8 * _HOUR,
        )
        return list((data or {}).get("data") or [])

    async def get_discography(self, artist: dict[str, Any], limit: int = 300) -> list[ReleaseDTO]:
        """Every release of an artist the caller has identified, newest first, page by page."""
        rows: list[dict[str, Any]] = []
        while len(rows) < limit:
            data = await self._get_json(
                f"{self.DEEZER_BASE}/artist/{artist['id']}/albums",
                {"limit": min(100, limit - len(rows)), "index": len(rows)},
                ttl_seconds=8 * _HOUR,
            )
            page = (data or {}).get("data") or []
            rows += page
            if not page or not data.get("next"):
                break
        found = (self._album_to_release(row, artist["name"]) for row in rows)
        return sorted(
            (r for r in found if r is not None), key=lambda r: r.release_date, reverse=True
        )

    async def get_artist_releases(
        self, artist_name: str, *, titles: Iterable[str] = ()
    ) -> list[ReleaseDTO]:
        """Full discography, newest first."""
        artist = await self.find_exact_artist(artist_name, titles=titles)
        if not artist:
            return []
        rows = await self._artist_albums(artist["id"])
        releases = [self._album_to_release(row, artist["name"]) for row in rows]
        seen: set[str] = set()
        out: list[ReleaseDTO] = []
        for release in sorted(
            (r for r in releases if r is not None), key=lambda r: r.release_date, reverse=True
        ):
            key = normalize_key(release.artist, release.title)
            if key not in seen:
                seen.add(key)
                out.append(release)
        return out

    @staticmethod
    def _album_to_release(row: dict[str, Any], artist_name: str) -> ReleaseDTO | None:
        title = (row.get("title") or "").strip()
        released = str(row.get("release_date") or "")
        try:
            date.fromisoformat(released)
        except ValueError:
            return None
        if not row.get("id") or not title:
            return None
        return ReleaseDTO(
            id=make_ext_id("deezer-album", row["id"]),
            title=title,
            artist=((row.get("artist") or {}).get("name") or artist_name).strip(),
            kind=str(row.get("record_type") or "album"),
            release_date=released,
            artwork_url=row.get("cover_xl") or row.get("cover_big") or row.get("cover_medium"),
            track_count=int(row.get("nb_tracks") or 0),
        )

    async def get_release(self, release_id: str) -> AlbumDetailResponse | None:
        """One catalog album with its tracks."""
        raw_id = release_id.removeprefix("ext:deezer-album:")
        if not raw_id.isdigit():
            return None
        data = await self._get_json(f"{self.DEEZER_BASE}/album/{raw_id}", ttl_seconds=2 * _DAY)
        if not data:
            return None
        artist_name = ((data.get("artist") or {}).get("name") or "").strip()
        release = self._album_to_release(data, artist_name)
        if release is None:
            return None
        genre = DEEZER_GENRES.get(int(data.get("genre_id") or 0))
        cover = {k: data.get(k) for k in ("cover_xl", "cover_big", "cover_medium")}
        tracks: list[TrackDTO] = []
        for item in (data.get("tracks") or {}).get("data") or []:
            dto = self._deezer_track_to_dto(
                {**item, "album": {**cover, "title": data.get("title")}}, genre=genre
            )
            if dto is not None:
                dto.year = int(release.release_date[:4])
                tracks.append(dto)
        return AlbumDetailResponse(
            id=release.id,
            title=release.title,
            artist=release.artist,
            kind=release.kind,
            release_date=release.release_date,
            year=int(release.release_date[:4]),
            artwork_url=release.artwork_url,
            genre=genre,
            in_library=False,
            tracks=tracks,
        )

    async def get_artist_facts(
        self, artist_name: str, *, titles: Iterable[str] = ()
    ) -> dict[str, Any] | None:
        """Genres (most common first), picture and reach, taken from the artist's own albums."""
        artist = await self.find_exact_artist(artist_name, titles=titles)
        if not artist:
            return None
        counts: dict[str, int] = {}
        for row in await self._artist_albums(artist["id"]):
            genre = DEEZER_GENRES.get(int(row.get("genre_id") or 0))
            if genre:
                counts[genre] = counts.get(genre, 0) + 1
        return {
            "name": artist["name"],
            "deezer_id": str(artist["id"]),
            "picture_url": artist.get("picture_xl") or artist.get("picture_big"),
            "genres": sorted(counts, key=lambda g: counts[g], reverse=True)[:3],
            "fans": int(artist.get("nb_fan") or 0),
        }

    async def get_lyrics(
        self, artist: str, title: str, duration_sec: int | None = None
    ) -> LyricsResponse:
        params: dict[str, Any] = {"artist_name": artist, "track_name": title}
        if duration_sec and duration_sec > 0:
            params["duration"] = duration_sec
        data = await self._get_json(self.LRCLIB_GET, params, ttl_seconds=30 * _DAY)
        if not data:
            return LyricsResponse(title=title, artist=artist, synced=False, source="none")

        synced_lrc = data.get("syncedLyrics")
        plain = data.get("plainLyrics")
        if isinstance(synced_lrc, str) and synced_lrc.strip():
            parsed = self.parse_lrc(synced_lrc)
            return LyricsResponse(
                title=title,
                artist=artist,
                synced=True,
                source="lrclib",
                lines=parsed,
                plain_text=plain,
            )
        if isinstance(plain, str) and plain.strip():
            lines = [LyricsLineDTO(text=line) for line in plain.splitlines()]
            return LyricsResponse(
                title=title,
                artist=artist,
                synced=False,
                source="lrclib",
                lines=lines,
                plain_text=plain,
            )
        return LyricsResponse(title=title, artist=artist, synced=False, source="none")

    @staticmethod
    def parse_lrc(lrc_text: str) -> list[LyricsLineDTO]:
        lines: list[LyricsLineDTO] = []
        for raw in lrc_text.splitlines():
            match = LRC_LINE_RE.match(raw.strip())
            if not match:
                continue
            minutes = int(match.group(1))
            seconds = int(match.group(2))
            frac_raw = match.group(3) or "0"
            millis = int(frac_raw.ljust(3, "0")[:3])
            text = match.group(4).strip()
            total_ms = (minutes * 60 + seconds) * 1000 + millis
            if text:
                lines.append(LyricsLineDTO(time_ms=total_ms, text=text))
        return lines
