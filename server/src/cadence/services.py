"""Everything Cadence can do for a listener.

The REST routes, the agent tools and the command line all call this one class, so a feature or a
fix is written once and behaves the same everywhere.
"""

import asyncio
import logging
import time
from collections import Counter
from collections.abc import AsyncIterator, Awaitable, Iterable
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass
from datetime import timedelta
from pathlib import Path
from typing import Any, Protocol

import httpx
from pydantic import BaseModel

from cadence import __version__
from cadence.artwork import Artwork, ArtworkCache
from cadence.clients.catalog import (
    ExternalCatalogClient,
    artist_key,
    artist_keys,
    count_lookups,
    is_catalog_media_url,
    normalize_key,
)
from cadence.clients.navidrome import NavidromeClient, NavidromeError
from cadence.clients.similar import SimilarSongs
from cadence.config import Settings
from cadence.db import Database
from cadence.engine.artist_songs import ArtistSongs, arrange
from cadence.engine.cache import SingleFlight
from cadence.engine.discovery import DiscoveryEngine
from cadence.engine.library import (
    LibrarySnapshot,
    changed_at,
    last_changed_first,
    liked_album_card,
    newest_likes_first,
    same_record,
    timestamp,
)
from cadence.engine.saver import delete_library_track, save_discovery_track
from cadence.engine.taste import TasteProfile
from cadence.loudness import LoudnessMeter, SongUnreadable
from cadence.models import (
    AlbumCardDTO,
    AlbumDetailResponse,
    ArtistCardDTO,
    ArtistProfileResponse,
    ArtistSongsResponse,
    CapabilitiesResponse,
    DeleteTrackResponse,
    FeedbackItemDTO,
    FeedbackRequest,
    FeedbackResponse,
    HomeFeedResponse,
    LikesResponse,
    ListeningEventRequest,
    LyricsLineDTO,
    LyricsResponse,
    MixDetailResponse,
    MixStyle,
    PlaybackStateRequest,
    PlaybackStateResponse,
    PlaylistChangeResponse,
    RadioMode,
    RadioNextRequest,
    RadioResponse,
    RadioStartRequest,
    ReleaseDTO,
    ReleasesResponse,
    SaveTrackResponse,
    SearchHistoryRequest,
    SearchResponse,
    SearchSuggestResponse,
    StarAlbumResponse,
    StarTrackResponse,
    TrackDTO,
)
from cadence.providers.base import (
    AudioProvider,
    ProviderBroken,
    ResolvedAudio,
    TrackUnavailable,
)
from cadence.providers.command import CommandAudioProvider
from cadence.providers.preview import PreviewAudioProvider

logger = logging.getLogger("cadence")

FEATURES = (
    "events_batch",
    "stream_errors",
    "feedback",
    "releases",
    "artist_pages",
    "playback_state",
    "playlists",
    "stats",
    "daily_mixes",
    "discovery_playlists",
    "likes",
    "artist_songs",
)
_FAILURES_THAT_MEAN_AN_OUTAGE = 4
_REFUSED_SEC = 30 * 60  # Long enough for the song before it, short enough to try again later
_LONGEST_OFFLINE_SEC = 60 * 86400
_TEXT_TYPES = ("json", "xml", "text/")
_ARTIST_PAGE_KEEP_SEC = 600
_ARTIST_PAGE_WAIT_SEC = 4.0
_LIBRARY_ACTIONS = {
    "save": ("save",),
    "star": ("star", "unstar"),
    "unstar": ("star", "unstar"),
}


class Listener(Protocol):
    """Whoever is signed in. The password is the one Navidrome needs for each request."""

    @property
    def username(self) -> str: ...

    @property
    def password(self) -> str: ...


class ServiceError(Exception):
    """A problem the listener can be told about."""

    def __init__(self, status: int, message: str, code: str | None = None) -> None:
        super().__init__(message)
        self.status = status
        self.message = message
        self.code = code


def track_unavailable() -> ServiceError:
    return ServiceError(404, "This track isn't available right now.", "track_unavailable")


def library_offline() -> ServiceError:
    return ServiceError(503, "Your music library isn't answering right now.", "library_offline")


def explain_error(exc: Exception) -> ServiceError | None:
    """Turn known failures from below into something a listener can act on."""
    if isinstance(exc, ServiceError):
        return exc
    if isinstance(exc, httpx.HTTPError):
        return library_offline()
    if isinstance(exc, NavidromeError):
        if exc.code == NavidromeError.WRONG_LOGIN:
            return ServiceError(401, "Your Navidrome password changed. Please sign in again.")
        if exc.code == NavidromeError.NOT_FOUND:
            return ServiceError(404, str(exc))
        return ServiceError(502, str(exc), "library_error")
    return None


@dataclass(frozen=True, slots=True)
class StreamSource:
    """Where the audio comes from: a finished file, or an address to pass on."""

    file_path: Path | None = None
    url: str | None = None
    mime_type: str = "audio/mpeg"
    is_preview: bool = False
    from_library: bool = False


def is_discovery(track_id: str) -> bool:
    return track_id.startswith("ext:")


class ArtistCatalog(BaseModel):
    """What the catalog says about an artist, kept a while."""

    facts: dict[str, Any] | None = None
    top: list[TrackDTO] = []
    releases: list[ReleaseDTO] = []
    related: list[ArtistCardDTO] = []


async def _by[Answer](deadline: float, work: Awaitable[Answer]) -> Answer:
    """What ``work`` answers, or TimeoutError once the loop's clock passes ``deadline``."""
    async with asyncio.timeout_at(deadline):
        return await work


def owned_in(library: LibrarySnapshot, track: TrackDTO) -> TrackDTO | None:
    """The library version of a catalog song, when there is one."""
    if track.navidrome_id and track.navidrome_id in library.by_id:
        return library.by_id[track.navidrome_id]
    return library.by_key.get(normalize_key(track.artist, track.title))


def catalog_likes(events: Iterable[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    """Catalog songs that are liked, by song. ``events`` are every like and unlike, oldest first.

    The last one for a song decides. A like of a library song only counts when Navidrome says so.
    """
    last: dict[str, dict[str, Any]] = {}
    for row in events:
        last[normalize_key(row["artist"], row["title"]) or row["track_id"]] = row
    return {
        key: row
        for key, row in last.items()
        if row["event_type"] == "star" and is_discovery(row["track_id"])
    }


def library_albums_of(library: LibrarySnapshot, release: AlbumDetailResponse) -> list[str]:
    """Library albums that are this catalog record, the likeliest first."""
    name = normalize_key(release.artist, release.title)
    songs = {normalize_key(t.artist, t.title) for t in release.tracks}
    return library.albums_holding(name, len(release.tracks)) or library.editions_holding(
        name, songs
    )


def unliked_later(last: dict[str, dict[str, Any]], track_id: str, like: dict[str, Any]) -> bool:
    """Whether the library copy was unliked after its catalog song was liked.

    ``last`` has the newest like or unlike per track id. The copy's tags can differ from the
    catalog's, so going by name alone would leave a like nobody can remove.
    """
    row = last.get(track_id)
    if row is None or row["event_type"] != "unstar":
        return False
    return (row["created_at"], row["id"]) > (like["created_at"], like["id"])


def _is_twin(row: dict[str, Any], name: str, song_count: int) -> bool:
    """The same catalog record under another id, such as the clean copy of an explicit one."""
    return row["song_count"] == song_count and normalize_key(row["artist"], row["title"]) == name


def likes_of_album(rows: list[dict[str, Any]], songs: list[TrackDTO]) -> list[dict[str, Any]]:
    """The liked catalog albums that the library album with these songs is."""
    names = {normalize_key(t.artist, t.album) for t in songs}
    return [
        r
        for r in rows
        if normalize_key(r["artist"], r["title"]) in names
        and same_record(len(songs), r["song_count"])
    ]


class CadenceService:
    def __init__(
        self,
        *,
        settings: Settings,
        db: Database,
        navidrome: NavidromeClient,
        catalog: ExternalCatalogClient,
        provider: AudioProvider,
        http_client: httpx.AsyncClient,
        loudness: LoudnessMeter | None = None,
        engine: DiscoveryEngine | None = None,
        similar: SimilarSongs | None = None,
    ) -> None:
        self.settings = settings
        self.db = db
        self.navidrome = navidrome
        self.catalog = catalog
        self.provider = provider
        self.http = http_client
        self.loudness = loudness
        self.similar = similar or SimilarSongs(
            db,
            catalog,
            settings.cadence_similar_script,
            plays_anything=provider.supports_full_save,
        )
        self.engine = engine or DiscoveryEngine(
            db, navidrome, catalog, loudness.gain_for if loudness else None, self.similar
        )
        self.artwork_cache = ArtworkCache(
            settings.artwork_cache_dir, settings.cadence_artwork_cache_mb
        )
        self._prepare_slots = asyncio.Semaphore(3)
        self._preparing: dict[str, asyncio.Task[None]] = {}
        self._failed_in_a_row: list[str] = []
        self._refused: dict[str, float] = {}  # Songs the provider could not get, and since when
        self._saves = SingleFlight()
        self.discography = ArtistSongs(db, catalog, self.similar)

    async def aclose(self) -> None:
        tasks = list(self._preparing.values())
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        await self._saves.aclose()
        if self.loudness is not None:
            await self.loudness.aclose()
        await self.engine.aclose()
        await self.discography.aclose()
        await self.similar.aclose()
        await self.provider.aclose()
        await self.catalog.aclose()

    # About this server

    def capabilities(self) -> CapabilitiesResponse:
        full = self.provider.supports_full_save
        levels = self.loudness is not None and self.loudness.enabled
        return CapabilitiesResponse(
            provider=self.provider.name,
            full_discovery_streaming=full,
            save_to_library_enabled=full,
            library_delete_enabled=self.settings.cadence_music_dir.exists(),
            features=[*FEATURES, *(["loudness"] if levels else [])],
        )

    async def health(self) -> dict[str, Any]:
        return {
            "status": "ok",
            "service": "cadence",
            "version": __version__,
            "mode": "companion",
            "provider": self.provider.name,
            "discovery_enabled": True,
            "full_discovery_streaming": self.provider.supports_full_save,
            "navidrome_reachable": await self.navidrome.server_reachable(),
            "mcp_enabled": True,
        }

    # Home, mixes and radio

    async def home(
        self,
        who: Listener,
        *,
        mood: str = "All",
        refresh: bool = False,
        local_hour: int | None = None,
    ) -> HomeFeedResponse:
        feed = await self.engine.build_home(
            who.username, who.password, mood=mood, refresh=refresh, local_hour=local_hour
        )
        self.prepare(feed.quick_picks, limit=2)
        first = await self.engine.first_new_songs(who.username, who.password)
        self.prepare(first, limit=3)
        await self._measure_library(who)
        return feed

    async def mix(
        self,
        who: Listener,
        mix_id: str,
        *,
        mood: str = "All",
        mode: RadioMode | None = None,
        style: MixStyle = "natural",
        refresh: bool = False,
        seed: int | None = None,
        local_hour: int | None = None,
    ) -> MixDetailResponse:
        detail = await self.engine.build_mix(
            who.username,
            who.password,
            mix_id,
            mood=mood,
            mode=mode,
            style=style,
            refresh=refresh,
            seed=seed,
            local_hour=local_hour,
        )
        self.prepare(detail.tracks, limit=3)
        return detail

    async def start_radio(self, who: Listener, request: RadioStartRequest) -> RadioResponse:
        batch = await self.engine.start_radio(
            who.username,
            who.password,
            seed_track=request.seed_track,
            seed_artist=request.seed_artist,
            mood=request.mood,
            mode=request.mode,
            count=request.count,
        )
        self.prepare(batch.tracks, limit=3)
        return batch

    async def next_radio(self, who: Listener, request: RadioNextRequest) -> RadioResponse:
        batch = await self.engine.next_radio(
            who.username,
            who.password,
            session_id=request.session_id,
            mode=request.mode,
            count=request.count,
            replace=request.replace,
        )
        self.prepare(batch.tracks, limit=3)
        return batch

    async def sync_mixes(self, who: Listener) -> int:
        """Copy the owned songs of three mixes into Navidrome playlists for other players."""
        if not self.settings.cadence_sync_playlists:
            return 0
        synced = 0
        for mix_id in ("supermix", "replay-mix", "forgotten-favorites"):
            detail = await self.engine.build_mix(who.username, who.password, mix_id)
            ids = [t.navidrome_id for t in detail.tracks if t.navidrome_id]
            if ids:
                name = f"Cadence · {detail.mix.title}"
                await self.navidrome.sync_playlist(who.username, who.password, name, ids)
                synced += 1
        return synced

    # Listening events

    async def record_events(self, who: Listener, events: list[ListeningEventRequest]) -> list[int]:
        now = int(time.time())
        ids = [await self._record_event(who, event, now) for event in events]
        self.engine.note_activity(who.username)
        return ids

    async def _record_event(self, who: Listener, event: ListeningEventRequest, now: int) -> int:
        track = event.track
        if is_discovery(track.id):
            await self.db.remember_client_track(track)
        at = min(now, max(event.occurred_at or now, now - _LONGEST_OFFLINE_SEC))
        same_kind = _LIBRARY_ACTIONS.get(event.event_type)
        if same_kind and event.event_type == await self.db.last_event_type(
            who.username, track.id, same_kind, at - 600
        ):
            return 0  # The server noted it already when the listener pressed the button
        hour = event.local_hour
        if hour is None:
            # The listener's hour when it happened, which for an offline event isn't this one
            hour = (self.engine.local_now(who.username) - timedelta(seconds=now - at)).hour
        return await self.db.record_listening_event(
            username=who.username,
            track_id=track.id,
            navidrome_id=track.navidrome_id if not is_discovery(track.id) else None,
            title=track.title,
            artist=track.artist,
            album=track.album,
            genre=track.genre,
            artwork_url=track.artwork_url,
            # The id says where the song is from. A client may leave ``source`` out
            source="discovery" if is_discovery(track.id) else "library",
            event_type=event.event_type,
            listened_sec=event.listened_sec,
            duration_sec=event.duration_sec or track.duration_sec,
            hour_of_day=hour,
            mood=event.mood,
            created_at=at,
            event_uid=event.event_id,
            device=event.device,
        )

    async def _note(self, who: Listener, track: TrackDTO, event_type: str) -> None:
        """Remember something the listener did through the server itself."""
        await self.record_events(
            who,
            [ListeningEventRequest(track=track, event_type=event_type)],  # type: ignore[arg-type]
        )

    async def history(
        self,
        who: Listener,
        *,
        limit: int = 50,
        since_hours: int | None = None,
        event_type: str | None = None,
    ) -> list[dict[str, Any]]:
        since = int(time.time()) - since_hours * 3600 if since_hours else None
        rows = await self.db.get_listening_events(
            who.username, since_ts=since, limit=5000 if event_type else limit
        )
        return [r for r in rows if event_type in (None, r["event_type"])][:limit]

    # Search and lyrics

    async def _profile_or_none(self, who: Listener) -> TasteProfile | None:
        try:
            return await self.engine.profile(who.username, who.password)
        except Exception as exc:
            logger.warning("Searching without the library: %r", exc)
            return None

    async def _search_catalog(
        self, who: Listener, query: str, songs: int, albums: int, artists: int
    ) -> tuple[dict[str, Any], list[TrackDTO], list[ArtistCardDTO], TasteProfile | None]:
        library, tracks, cards, profile = await asyncio.gather(
            self.navidrome.search(
                who.username, who.password, query, song_count=songs, album_count=albums
            ),
            self.catalog.search_tracks(query, limit=songs),
            self.catalog.search_artists(query, limit=artists),
            self._profile_or_none(who),
            return_exceptions=True,
        )
        if isinstance(library, Exception) and isinstance(tracks, Exception):
            raise library
        found = [] if isinstance(tracks, BaseException) else tracks
        known = None if isinstance(profile, BaseException) else profile
        if known is not None:
            found = [
                t for t in found if normalize_key(t.artist, t.title) not in known.library.by_key
            ]
            found = [known.present(t) for t in found]
        await self.db.upsert_discovery_tracks(found)
        return (
            {} if isinstance(library, BaseException) else library,
            found,
            [] if isinstance(cards, BaseException) else cards,
            known,
        )

    def _own_songs(self, result: dict[str, Any], profile: TasteProfile | None) -> list[TrackDTO]:
        songs = [self.navidrome.song_to_dto(s) for s in result.get("song", [])]
        return [profile.present(t) for t in songs] if profile else songs

    async def search(self, who: Listener, query: str, limit: int = 15) -> SearchResponse:
        (result, found, cards, profile), related = await asyncio.gather(
            self._search_catalog(who, query, limit, 8, 4),
            self._related(query, 6),
        )
        songs = self._own_songs(result, profile)
        albums = [self.navidrome.album_to_dto(a) for a in result.get("album", [])]
        artists: dict[str, ArtistCardDTO] = {}
        for card in [*cards, *related]:
            if profile is not None:
                card = card.model_copy(
                    update={"in_library": profile.library.owns_artist(card.name)}
                )
            artists.setdefault(artist_key(card.name), card)

        if songs or found or albums or artists:
            first = next(iter(artists.values()), None)
            exact = first is not None and artist_key(first.name) == artist_key(query)
            pictures = [
                first.artwork_url if first and (exact or not songs) else None,
                *(t.artwork_url for t in [*songs, *found][:1]),
            ]
            await self.db.record_search_history(
                username=who.username,
                query=query,
                kind="artist" if exact else "recent",
                artwork_url=next((p for p in pictures if p), None),
                subtitle="Artist" if exact else "Search",
            )
        return SearchResponse(
            query=query,
            library_tracks=songs,
            discovery_tracks=found,
            library_albums=albums,
            artists=list(artists.values())[:8],
        )

    async def _related(self, artist: str, limit: int) -> list[ArtistCardDTO]:
        try:
            return await self.catalog.get_related_artists(artist, limit=limit)
        except Exception as exc:
            logger.warning("No related artists for a search: %r", exc)
            return []

    async def suggest(self, who: Listener, query: str) -> SearchSuggestResponse:
        result, found, cards, profile = await self._search_catalog(who, query, 6, 0, 4)
        songs = self._own_songs(result, profile)
        ideas = [
            *(card.name for card in cards),
            *(f"{t.artist} - {t.title}" for t in songs[:3]),
            *(f"{t.artist} - {t.title}" for t in found[:4]),
        ]
        by_text = {" ".join(idea.split()).lower(): " ".join(idea.split()) for idea in ideas}
        tracks = {normalize_key(t.artist, t.title): t for t in reversed([*songs, *found])}
        return SearchSuggestResponse(
            query=query,
            suggestions=[text for text in by_text.values() if text][:6],
            top_tracks=list(reversed(tracks.values()))[:5],
            top_artists=cards[:4],
        )

    async def add_search(self, who: Listener, entry: SearchHistoryRequest) -> None:
        await self.db.record_search_history(
            username=who.username,
            query=entry.query,
            kind=entry.kind,
            artwork_url=entry.artwork_url,
            subtitle=entry.subtitle,
        )

    async def lyrics(
        self, who: Listener, artist: str, title: str, duration_sec: int | None = None
    ) -> LyricsResponse:
        try:
            found = await self.catalog.get_lyrics(artist, title, duration_sec=duration_sec)
        except httpx.HTTPError:
            found = LyricsResponse(title=title, artist=artist)
        if found.lines:
            return found
        text = await self.navidrome.get_lyrics(who.username, who.password, artist, title)
        if not text:
            return found
        return LyricsResponse(
            title=title,
            artist=artist,
            source="navidrome",
            lines=[LyricsLineDTO(text=line) for line in text.splitlines() if line.strip()],
            plain_text=text,
        )

    # Audio

    async def discovery_track(self, track_id: str) -> TrackDTO:
        track = await self.db.get_discovery_track(track_id)
        if track is None:
            raise ServiceError(404, "Cadence doesn't know this track.", "track_unavailable")
        return track

    async def track(self, who: Listener, track_id: str) -> TrackDTO:
        """Any song by its id, from the catalog or the library."""
        if is_discovery(track_id):
            return await self.discovery_track(track_id)
        song = await self.navidrome.get_song(who.username, who.password, track_id)
        if not song:
            raise ServiceError(404, "This song isn't in your library.")
        return self.navidrome.song_to_dto(song)

    def library_stream_url(
        self, who: Listener, song_id: str, max_bitrate: int | None = None
    ) -> str:
        params: dict[str, Any] = {"id": song_id}
        if max_bitrate:
            params["maxBitRate"] = max_bitrate
            params["format"] = "mp3"  # Navidrome's own choice is Ogg, which iPhones play badly
        return self.navidrome.build_url("stream.view", who.username, who.password, params)

    async def open_stream(
        self, who: Listener, track_id: str, max_bitrate: int | None = None
    ) -> StreamSource:
        song_id: str | None = track_id
        track: TrackDTO | None = None
        if is_discovery(track_id):
            track = await self.discovery_track(track_id)
            song_id = track.navidrome_id
        if song_id:
            url = self.library_stream_url(who, song_id, max_bitrate)
            return StreamSource(url=url, from_library=True)
        assert track is not None
        found = await self._resolve(track)
        return StreamSource(
            file_path=found.file_path,
            url=found.remote_url,
            mime_type=found.mime_type,
            is_preview=found.is_preview,
        )

    async def _resolve(self, track: TrackDTO) -> ResolvedAudio:
        """Get the audio ready and remember tracks that turn out not to exist."""
        if time.monotonic() - self._refused.get(track.id, -_REFUSED_SEC) < _REFUSED_SEC:
            # Looking again takes seconds, and the listener hears them as a gap
            raise track_unavailable()
        if not self.provider.supports_full_save and track.deezer_id:
            fresh = await self.catalog.refresh_preview_url(track.deezer_id)
            track = track.model_copy(update={"preview_url": fresh or track.preview_url})
        try:
            found = await self.provider.resolve_stream(track)
        except TrackUnavailable as exc:
            logger.info("Not available: %s (%s)", track.id, exc)
            self._refused[track.id] = time.monotonic()
            await self._note_failure(track.id)
            raise track_unavailable() from exc
        except ProviderBroken as exc:
            logger.error("Audio provider problem: %s", exc)
            raise ServiceError(502, "The server can't fetch new music right now.") from exc
        if found.remote_url and not is_catalog_media_url(found.remote_url):
            raise track_unavailable()
        if found.file_path is not None:
            await self._note_success(track.id)
        if found.file_path is not None and self.loudness is not None and not found.is_preview:
            self.loudness.measure_soon(track.id, found.file_path)
        return found

    async def note_stream(self, track_id: str, *, works: bool) -> None:
        """Whether the address found for a catalog track really held audio."""
        await (self._note_success if works else self._note_failure)(track_id)

    async def _note_success(self, track_id: str) -> None:
        self._failed_in_a_row.clear()
        if await self.db.clear_unplayable(track_id):
            self.engine.availability_changed()

    async def _note_failure(self, track_id: str) -> None:
        """Leave the track out for a while, unless everything fails and the source is down."""
        if track_id not in self._failed_in_a_row:
            self._failed_in_a_row.append(track_id)
        if len(self._failed_in_a_row) < _FAILURES_THAT_MEAN_AN_OUTAGE:
            await self.db.mark_unplayable(track_id)
            self.engine.availability_changed()
            return
        self._refused.clear()
        if len(self._failed_in_a_row) == _FAILURES_THAT_MEAN_AN_OUTAGE:
            logger.warning("Several tracks failed in a row, so the source itself seems down")
            for failed in self._failed_in_a_row:
                await self.db.clear_unplayable(failed)
            self.engine.availability_changed()

    def prepare(self, tracks: Iterable[TrackDTO], limit: int = 3) -> int:
        """Fetch the next discovery tracks early, so they start at once."""
        if not self.provider.supports_full_save:
            return 0
        queued = 0
        for track in tracks:
            if queued >= limit:
                break
            if track.in_library or track.navidrome_id or not is_discovery(track.id):
                continue
            if track.id in self._preparing or self.provider.is_ready(track):
                continue
            task = asyncio.create_task(self._prepare(track))
            self._preparing[track.id] = task
            task.add_done_callback(lambda _, key=track.id: self._preparing.pop(key, None))
            queued += 1
        return queued

    async def _prepare(self, track: TrackDTO) -> None:
        async with self._prepare_slots:
            try:
                await self._resolve(track)
            except ServiceError:
                pass
            except Exception:
                logger.exception("Preparing %s failed", track.id)

    async def prefetch(self, track_ids: list[str]) -> int:
        tracks = [await self.db.get_discovery_track(i) for i in track_ids if is_discovery(i)]
        return self.prepare([t for t in tracks if t is not None])

    async def _measure_library(self, who: Listener) -> None:
        if self.loudness is None or not self.loudness.enabled:
            return
        library = await self.engine.library(who.username, who.password)
        songs = sorted(
            (t for t in library.songs if t.gain_db is None),
            key=lambda t: (t.is_starred, t.play_count or 0),
            reverse=True,
        )

        async def _fetch(song_id: str, path: Path) -> bool:
            url = self.library_stream_url(who, song_id) + "&format=raw"
            async with self.http.stream("GET", url, timeout=60.0) as resp:
                if resp.status_code != 200:
                    raise SongUnreadable(f"Navidrome answered {resp.status_code}")
                if any(kind in resp.headers.get("content-type", "") for kind in _TEXT_TYPES):
                    return False
                with path.open("wb") as file:
                    async for chunk in resp.aiter_bytes(1 << 18):
                        await asyncio.to_thread(file.write, chunk)
            return True

        self.loudness.measure_library([t.id for t in songs], _fetch)

    async def artwork(self, who: Listener, art_id: str, size: int) -> Artwork:
        cached = await asyncio.to_thread(self.artwork_cache.find, art_id, size)
        if cached is not None:
            return cached
        url = self.navidrome.build_url(
            "getCoverArt.view", who.username, who.password, {"id": art_id, "size": size}
        )
        resp = await self.http.get(url, timeout=10.0)
        media_type = resp.headers.get("content-type", "").split(";")[0].strip().lower()
        if resp.status_code != 200 or not media_type.startswith("image/"):
            raise ServiceError(404, "Artwork not found")
        return await self.artwork_cache.store(art_id, size, resp.content, media_type)

    # The library

    async def save(self, who: Listener, track_id: str, *, star: bool = False) -> SaveTrackResponse:
        if not is_discovery(track_id):
            if star:
                await self.star(who, track_id, starred=True)
            return SaveTrackResponse(
                status="already_in_library", track_id=track_id, navidrome_id=track_id
            )
        track = await self.discovery_track(track_id)
        owned = await self._owned_copy(who, track)
        if owned is not None:
            if star:
                await self.star(who, owned.id, starred=True)
            return SaveTrackResponse(
                status="already_in_library", track_id=track_id, navidrome_id=owned.id
            )
        if not self.provider.supports_full_save:
            raise ServiceError(
                501, "Full track saving requires a configured server audio provider."
            )
        saved = await self._saves.run((who.username, track.id), lambda: self._save(who, track))
        if star and saved.navidrome_id:
            await self.star(who, saved.navidrome_id, starred=True)
        elif star:
            await self._note(who, track, "star")
        return saved

    async def _save(self, who: Listener, track: TrackDTO) -> SaveTrackResponse:
        try:
            saved = await save_discovery_track(
                track=track,
                username=who.username,
                password=who.password,
                db=self.db,
                navidrome=self.navidrome,
                provider=self.provider,
                http_client=self.http,
                music_dir=self.settings.cadence_music_dir,
                staging_dir=self.settings.stream_cache_dir,
            )
        except TrackUnavailable as exc:
            logger.info("Could not save %s: %s", track.id, exc)
            raise track_unavailable() from exc
        except PermissionError as exc:
            raise ServiceError(403, "The server may not write to the music folder.") from exc
        except (ProviderBroken, OSError) as exc:
            logger.error("Saving %s failed: %s", track.id, exc)
            raise ServiceError(502, "The song could not be saved.") from exc
        self.engine.library_changed(who.username)
        await self._note(who, track, "save")
        return saved

    async def _owned_copy(self, who: Listener, track: TrackDTO) -> TrackDTO | None:
        """The library version of a catalog song, when there is one that still exists."""
        return owned_in(await self.engine.library(who.username, who.password), track)

    async def star(
        self, who: Listener, track_id: str, *, starred: bool, auto_save: bool = False
    ) -> StarTrackResponse:
        """Like or unlike a song. A liked discovery song moves to the top of Worth Saving."""
        song_id: str | None = track_id
        if is_discovery(track_id):
            track = await self.discovery_track(track_id)
            owned = await self._owned_copy(who, track)
            song_id = owned.id if owned else None
            if song_id is None and starred and auto_save and self.provider.supports_full_save:
                saved = await self.save(who, track_id, star=True)
                return StarTrackResponse(
                    track_id=track_id, starred=True, saved_navidrome_id=saved.navidrome_id
                )
            if song_id is None:
                await self._note(who, track, "star" if starred else "unstar")
                return StarTrackResponse(track_id=track_id, starred=starred)

        assert song_id is not None
        await self.navidrome.star(who.username, who.password, song_id, starred=starred)
        self.engine.library_changed(who.username)
        song = None
        with suppress(NavidromeError, httpx.HTTPError):  # The like itself is in
            song = await self.navidrome.get_song(who.username, who.password, song_id)
        if song:
            await self._note(who, self.navidrome.song_to_dto(song), "star" if starred else "unstar")
        return StarTrackResponse(track_id=track_id, starred=starred, saved_navidrome_id=song_id)

    async def likes(self, who: Listener) -> LikesResponse:
        """Liked songs and albums, from Navidrome and from the catalog, the latest first."""
        starred, profile, events = await asyncio.gather(
            self.navidrome.get_starred(who.username, who.password),
            self.engine.profile(who.username, who.password),
            self.db.get_like_events(who.username),
        )
        return LikesResponse(
            songs=await self._liked_songs(starred.get("song") or [], profile, events),
            albums=await self._liked_albums(who, starred.get("album") or [], profile.library),
        )

    async def _liked_songs(
        self,
        starred: list[dict[str, Any]],
        profile: TasteProfile,
        events: list[dict[str, Any]],
    ) -> list[TrackDTO]:
        def _liked(track: TrackDTO, at: int | None) -> TrackDTO:
            return profile.present(track).model_copy(update={"is_starred": True, "liked_at": at})

        songs = [
            _liked(self.navidrome.song_to_dto(s), timestamp(s.get("starred")) or None)
            for s in starred
        ]
        ids = {t.id for t in songs}
        keys = {normalize_key(t.artist, t.title) for t in songs}
        last = {row["track_id"]: row for row in events}
        for key, event in catalog_likes(events).items():
            track = await self.db.get_discovery_track(event["track_id"])
            if key in keys or track is None:
                continue
            owned = owned_in(profile.library, track)
            if owned is None:
                # The file may have left the library since this was noted
                gone = {"in_library": False, "navidrome_id": None, "is_preview": True}
                track = track.model_copy(update=gone)
            elif owned.id in ids or unliked_later(last, owned.id, event):
                continue
            else:
                track = owned
            ids.add(track.id)
            songs.append(_liked(track, event["created_at"]))
        return newest_likes_first(songs)

    async def _liked_albums(
        self, who: Listener, starred: list[dict[str, Any]], library: LibrarySnapshot
    ) -> list[AlbumCardDTO]:
        cards = [liked_album_card(a) for a in starred]
        shown = {c.id for c in cards}
        seen: set[tuple[str, int]] = set()
        from_catalog: list[tuple[dict[str, Any], list[str]]] = []
        for row in await self.db.get_liked_albums(who.username):
            record = (normalize_key(row["artist"], row["title"]), row["song_count"])
            held = library.albums_holding(*record)
            if record not in seen and not shown.intersection(held):
                seen.add(record)
                shown.update(held[:1])
                from_catalog.append((row, held[:1]))
        cards += await asyncio.gather(
            *(self._liked_catalog_album(who, row, held) for row, held in from_catalog)
        )
        return newest_likes_first(cards)

    async def _liked_catalog_album(
        self, who: Listener, row: dict[str, Any], held: list[str]
    ) -> AlbumCardDTO:
        """An album liked in the catalog, shown as the library one once the library has it."""
        raw = await self._library_album(who, held[0]) if held else {}
        if raw:
            card = self.navidrome.album_to_dto(raw)
        else:
            card = AlbumCardDTO(
                id=row["album_id"],
                title=row["title"],
                artist=row["artist"],
                year=row["year"],
                song_count=row["song_count"],
                artwork_url=row["artwork_url"],
                in_library=False,
            )
        return card.model_copy(update={"liked_at": row["liked_at"]})

    async def _library_album(self, who: Listener, album_id: str) -> dict[str, Any]:
        """A library album, or nothing when Navidrome can't say right now."""
        with suppress(NavidromeError, httpx.HTTPError):
            return await self.navidrome.get_album(who.username, who.password, album_id)
        return {}

    async def star_album(self, who: Listener, album_id: str, *, starred: bool) -> StarAlbumResponse:
        """Like or unlike an album, from the library or the catalog."""
        if not is_discovery(album_id):
            await self._star_library_album(who, album_id, starred=starred)
        elif starred:
            await self._like_catalog_album(who, album_id)
        else:
            await self._unlike_catalog_album(who, album_id)
        self.engine.library_changed(who.username)
        return StarAlbumResponse(album_id=album_id, starred=starred)

    async def _star_library_album(self, who: Listener, album_id: str, *, starred: bool) -> None:
        await self.navidrome.star(who.username, who.password, album_id, starred=starred, album=True)
        # From here the library version stands for any like it got as a catalog album
        raw = await self._library_album(who, album_id)
        songs = [self.navidrome.song_to_dto(s) for s in raw.get("song") or []]
        for row in likes_of_album(await self.db.get_liked_albums(who.username), songs):
            await self.db.unlike_album(who.username, row["album_id"])

    async def _like_catalog_album(self, who: Listener, album_id: str) -> None:
        found = await self._catalog_album(album_id)
        library = await self.engine.library(who.username, who.password)
        owned = bool(found.tracks) and all(owned_in(library, t) for t in found.tracks)
        if owned and (held := library_albums_of(library, found)):
            await self._star_library_album(who, held[0], starred=True)
            return
        await self.db.like_album(
            who.username,
            album_id,
            title=found.title,
            artist=found.artist,
            year=found.year,
            song_count=len(found.tracks),
            artwork_url=found.artwork_url,
        )

    async def _unlike_catalog_album(self, who: Listener, album_id: str) -> None:
        rows = await self.db.get_liked_albums(who.username)
        mine = next((r for r in rows if r["album_id"] == album_id), None)
        # It may have been liked here and be in the library by now
        library = await self.engine.library(who.username, who.password)
        if mine is not None:
            name = normalize_key(mine["artist"], mine["title"])
            song_count = mine["song_count"]
            held = set(library.albums_holding(name, song_count))
        else:
            found = await self._catalog_album(album_id)
            name, song_count = normalize_key(found.artist, found.title), len(found.tracks)
            held = set(library_albums_of(library, found))
        if held:
            starred = await self.navidrome.get_starred(who.username, who.password)
            for album in starred.get("album") or []:
                if str(album.get("id")) in held:
                    await self.navidrome.star(
                        who.username, who.password, str(album["id"]), starred=False, album=True
                    )
        for row in rows:
            if row["album_id"] == album_id or _is_twin(row, name, song_count):
                await self.db.unlike_album(who.username, row["album_id"])

    async def delete(self, who: Listener, track_id: str) -> DeleteTrackResponse:
        if is_discovery(track_id):
            raise ServiceError(400, "Only Navidrome library tracks can be deleted")
        if not self.settings.cadence_music_dir.exists():
            raise ServiceError(501, "Music directory is unavailable on this server.")
        try:
            result = await delete_library_track(
                track_id=track_id,
                username=who.username,
                password=who.password,
                db=self.db,
                navidrome=self.navidrome,
                music_dir=self.settings.cadence_music_dir,
            )
        except FileNotFoundError as exc:
            raise ServiceError(404, str(exc)) from exc
        except PermissionError as exc:
            raise ServiceError(403, str(exc)) from exc
        self.engine.library_changed(who.username)
        return result

    # Playlists

    async def _library_ids(
        self, who: Listener, track_ids: list[str]
    ) -> tuple[list[str], list[str]]:
        """Library ids for these tracks. Discovery songs are saved on the way."""
        ids: list[str] = []
        failed: list[str] = []
        for track_id in track_ids:
            if not is_discovery(track_id):
                ids.append(track_id)
                continue
            try:
                saved = await self.save(who, track_id)
            except ServiceError as exc:
                if exc.status == 501:
                    raise
                failed.append(track_id)
                continue
            if saved.navidrome_id:
                ids.append(saved.navidrome_id)
            else:
                failed.append(track_id)
        return list(dict.fromkeys(ids)), failed

    async def playlists(self, who: Listener) -> list[dict[str, Any]]:
        """The most recently changed first."""
        rows = await self.navidrome.get_playlists(who.username, who.password)
        return [
            {
                "id": str(row["id"]),
                "name": row.get("name") or "Playlist",
                "song_count": int(row.get("songCount") or 0),
                "duration_sec": int(row.get("duration") or 0),
                "changed_at": changed_at(row),
                "artwork_url": f"/api/v1/artwork/{row['coverArt']}"
                if row.get("coverArt")
                else None,
            }
            for row in last_changed_first(rows)
        ]

    async def create_playlist(
        self, who: Listener, name: str, track_ids: list[str]
    ) -> PlaylistChangeResponse:
        name = name.strip()
        if not name:
            raise ServiceError(422, "A playlist needs a name.")
        ids, failed = await self._library_ids(who, track_ids)
        playlist_id = await self.navidrome.create_playlist(who.username, who.password, name, ids)
        if not playlist_id:
            # Servers older than Subsonic 1.14 don't return the new playlist
            rows = await self.navidrome.get_playlists(who.username, who.password)
            playlist_id = next((str(r["id"]) for r in rows if r.get("name") == name), "")
        self.engine.library_changed(who.username)
        return PlaylistChangeResponse(playlist_id=playlist_id, added=len(ids), failed=failed)

    async def add_to_playlist(
        self, who: Listener, playlist_id: str, track_ids: list[str]
    ) -> PlaylistChangeResponse:
        playlist = await self.navidrome.get_playlist(who.username, who.password, playlist_id)
        present = {str(entry.get("id")) for entry in playlist.get("entry") or []}
        ids, failed = await self._library_ids(who, track_ids)
        new = [i for i in ids if i not in present]
        await self.navidrome.add_to_playlist(who.username, who.password, playlist_id, new)
        self.engine.library_changed(who.username)
        return PlaylistChangeResponse(
            playlist_id=playlist_id,
            added=len(new),
            already_there=len(ids) - len(new),
            failed=failed,
        )

    # Releases, albums and artists

    async def releases(self, who: Listener, days: int = 120) -> ReleasesResponse:
        rows = await self.engine.recent_releases(who.username, who.password, days)
        return ReleasesResponse(releases=rows)

    async def _catalog_album(self, album_id: str) -> AlbumDetailResponse:
        found = await self.catalog.get_release(album_id)
        if found is None:
            raise ServiceError(404, "This album isn't in the catalog any more.")
        return found

    async def album(self, who: Listener, album_id: str) -> AlbumDetailResponse:
        profile = await self.engine.profile(who.username, who.password)
        liked = await self.db.get_liked_albums(who.username)
        if is_discovery(album_id):
            found = await self._catalog_album(album_id)
            await self.db.upsert_discovery_tracks(found.tracks)
            tracks = [
                profile.present(t).model_copy(update={"track_number": t.track_number or n})
                for n, t in enumerate(found.tracks, start=1)
            ]
            owned = bool(tracks) and all(t.in_library for t in tracks)
            name = normalize_key(found.artist, found.title)
            held = library_albums_of(profile.library, found)
            is_starred = bool(profile.library.liked_album_ids.intersection(held)) or any(
                r["album_id"] == album_id or _is_twin(r, name, len(tracks)) for r in liked
            )
            return found.model_copy(
                update={"tracks": tracks, "in_library": owned, "is_starred": is_starred}
            )

        raw = await self.navidrome.get_album(who.username, who.password, album_id)
        if not raw:
            raise ServiceError(404, "This album isn't in your library.")
        tracks = [profile.present(self.navidrome.song_to_dto(s)) for s in raw.get("song") or []]
        tracks.sort(key=lambda t: (t.disc_number or 1, t.track_number or 999))
        card = self.navidrome.album_to_dto(raw)
        genres = Counter(t.genre for t in tracks if t.genre)
        return AlbumDetailResponse(
            id=card.id,
            title=card.title,
            artist=card.artist,
            kind="single" if len(tracks) == 1 else "album",
            year=card.year,
            artwork_url=card.artwork_url,
            genre=genres.most_common(1)[0][0] if genres else None,
            in_library=True,
            tracks=tracks,
            is_starred=bool(raw.get("starred")) or bool(likes_of_album(liked, tracks)),
        )

    async def artist(self, who: Listener, name: str) -> ArtistProfileResponse:
        profile = await self.engine.profile(who.username, who.password)
        titles = profile.known_titles(name)
        catalog = await self._artist_catalog(name, titles, listener=who.username)
        key = artist_key(name)
        info = catalog.facts or profile.facts.get(key) or {}
        own = sorted(profile.library.songs_by(name), key=lambda t: t.play_count or 0, reverse=True)
        if not info and not own and not catalog.top:
            raise ServiceError(404, f"Nothing found for {name}.")
        have = profile.library.album_keys | profile.library.by_key.keys()
        stat = profile.analytics.artist_stats.get(key)
        return ArtistProfileResponse(
            name=info.get("name") or name,
            picture_url=info.get("picture_url") or profile.library.artwork.get(key),
            genres=info.get("genres") or [],
            fans=info.get("fans") or 0,
            in_library=bool(own),
            blocked=key in profile.blocked_artists,
            plays=stat.plays_total if stat else 0,
            library_tracks=[profile.present(t) for t in own],
            top_tracks=[profile.present(t) for t in catalog.top],
            releases=[
                r.model_copy(update={"in_library": normalize_key(r.artist, r.title) in have})
                for r in catalog.releases
            ],
            related_artists=[
                a.model_copy(
                    update={
                        "in_library": profile.library.owns_artist(a.name),
                        "reason": f"Fans of {info.get('name') or name} play them too",
                    }
                )
                for a in catalog.related
            ],
        )

    async def _artist_catalog(
        self, name: str, titles: list[str], *, listener: str
    ) -> ArtistCatalog:
        """The catalog's side of an artist page. A part that hangs is left out and asked again.

        ``titles``, songs the listener knows the artist for, decide between namesakes. So the
        page is kept for that listener: another may mean another artist of this name.
        """
        cache_key = f"artist-page:{listener}:{artist_key(name)}"
        if (stored := await self.db.get_cache(cache_key)) is not None:
            return ArtistCatalog.model_validate(stored)
        deadline = asyncio.get_running_loop().time() + _ARTIST_PAGE_WAIT_SEC
        with count_lookups() as lookups:
            try:
                # Asked first and once: the other lookups then find the answer waiting
                found = await _by(deadline, self.catalog.find_exact_artist(name, titles=titles))
            except TimeoutError:
                return ArtistCatalog()
            if found is None:
                return ArtistCatalog()
            top_of = f"ext:deezer-artist:{found['id']}"
            parts = await asyncio.gather(
                _by(deadline, self.catalog.get_artist_facts(name, titles=titles)),
                _by(deadline, self.catalog.get_artist_top_tracks(top_of, limit=20)),
                _by(deadline, self.catalog.get_artist_releases(name, titles=titles)),
                _by(deadline, self.catalog.get_related_artists(name, limit=12, titles=titles)),
                return_exceptions=True,
            )
        for part in parts:
            if isinstance(part, Exception) and not isinstance(part, TimeoutError):
                logger.warning("Part of the artist page for %s failed", name, exc_info=part)
        facts, top, releases, related = (
            None if isinstance(part, BaseException) else part for part in parts
        )
        key = artist_key(name)
        songs = [t for t in top or [] if key in artist_keys(t.artist)]
        await self.db.upsert_discovery_tracks(songs)
        page = ArtistCatalog(facts=facts, top=songs, releases=releases or [], related=related or [])
        if not lookups.failed and not any(isinstance(part, BaseException) for part in parts):
            await self.db.set_cache(cache_key, page.model_dump(mode="json"), _ARTIST_PAGE_KEEP_SEC)
        return page

    async def artist_songs(self, who: Listener, name: str) -> ArtistSongsResponse:
        """Every song by an artist. A long discography comes in over a few requests."""
        profile, events = await asyncio.gather(
            self.engine.profile(who.username, who.password),
            self.db.get_like_events(who.username),
        )
        own = sorted(profile.library.songs_by(name), key=lambda t: t.play_count or 0, reverse=True)
        found = await self.discography.read(name, profile.known_titles(name), listener=who.username)
        if found.complete and not own and not found.songs:
            raise ServiceError(404, f"Nothing found for {name}.")
        liked = catalog_likes(events)
        songs = [
            t
            if t.in_library
            else t.model_copy(update={"is_starred": normalize_key(t.artist, t.title) in liked})
            for t in arrange(own, found.songs, profile.present)
        ]
        return ArtistSongsResponse(
            name=found.name or name, songs=songs, total=len(songs), complete=found.complete
        )

    # "Don't play this again"

    async def feedback(self, who: Listener) -> FeedbackResponse:
        rows = await self.db.get_feedback(who.username)
        return FeedbackResponse(
            items=[
                FeedbackItemDTO(key=row["item_key"], **{k: row[k] for k in row if k != "item_key"})
                for row in rows
            ]
        )

    async def block(self, who: Listener, request: FeedbackRequest) -> FeedbackResponse:
        if request.kind == "track" and request.track is not None:
            track = request.track
            key, label, subtitle = (
                normalize_key(track.artist, track.title),
                track.title,
                track.artist,
            )
            artwork = track.artwork_url
        elif request.kind == "artist" and request.artist:
            key, label, subtitle = artist_key(request.artist), request.artist.strip(), None
            facts = await self.engine.facts()
            artwork = (facts.get(key) or {}).get("picture_url")
        else:
            raise ServiceError(422, f"Which {request.kind}? The request doesn't say.")
        if not key:
            raise ServiceError(422, f"This {request.kind} has no usable name.")
        await self.db.set_feedback(
            who.username,
            kind=request.kind,
            item_key=key,
            label=label,
            subtitle=subtitle,
            artwork_url=artwork,
        )
        self.engine.note_activity(who.username)
        return await self.feedback(who)

    async def unblock(self, who: Listener, kind: str, key: str) -> FeedbackResponse:
        await self.db.delete_feedback(who.username, kind, key)
        self.engine.note_activity(who.username)
        return await self.feedback(who)

    # Carry on from another device

    async def playback_state(self, who: Listener) -> PlaybackStateResponse:
        row = await self.db.get_playback_state(who.username)
        if row is None:
            return PlaybackStateResponse()
        return PlaybackStateResponse(state=PlaybackStateRequest.model_validate(row["payload"]))

    async def set_playback_state(
        self, who: Listener, state: PlaybackStateRequest
    ) -> PlaybackStateResponse:
        # A device with a wrong clock must not lock the others out
        state.updated_at = min(state.updated_at, int(time.time()) + 60)
        if state.queue:
            state.index = min(state.index, len(state.queue) - 1)
        await self.db.set_playback_state(
            who.username,
            state.device_id,
            state.device_name,
            state.model_dump(mode="json", exclude_none=True),
            state.updated_at,
        )
        return await self.playback_state(who)


def build_provider(settings: Settings) -> AudioProvider:
    if settings.effective_provider == "command":
        return CommandAudioProvider(
            script_path=settings.cadence_provider_script.strip(),
            cache_dir=settings.stream_cache_dir,
            max_cache_mb=settings.cadence_cache_max_mb,
        )
    return PreviewAudioProvider()


@asynccontextmanager
async def open_service(settings: Settings) -> AsyncIterator[CadenceService]:
    """Everything the server needs, opened and closed together."""
    db = Database(settings.db_path)
    await db.connect()
    http_client = httpx.AsyncClient(
        timeout=httpx.Timeout(12.0, read=30.0),
        limits=httpx.Limits(max_connections=64, max_keepalive_connections=24),
        follow_redirects=True,
    )
    loudness = None
    if settings.cadence_loudness:
        loudness = LoudnessMeter(db, settings.cadence_data_dir / "cache")
        await loudness.load()
    service = CadenceService(
        settings=settings,
        db=db,
        navidrome=NavidromeClient(settings.navidrome_url, http_client=http_client),
        catalog=ExternalCatalogClient(db=db, http_client=http_client),
        provider=build_provider(settings),
        http_client=http_client,
        loudness=loudness,
    )
    try:
        yield service
    finally:
        await service.aclose()
        await http_client.aclose()
        await db.close()
