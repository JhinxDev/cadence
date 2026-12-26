"""One listener's Navidrome library, read once and shared by every shelf."""

import asyncio
import time
from collections.abc import Iterable
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

from cadence.clients.catalog import artist_key, artist_keys, lead_artist, normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.models import AlbumCardDTO, TrackDTO

VIBE_PLAYLIST_RULES: dict[str, tuple[str, ...]] = {
    "Chill": ("chill", "soft", "late night", "jazz", "emotional", "acoustic"),
    "Energize": ("energize", "club", "pop", "heavy", "fast", "workout", "gym", "good mood"),
    "Focus": ("focus", "cinematic", "lofi", "ambient", "study", "instrumental"),
    "Late Night": ("late night", "chill", "soft", "r&b", "night", "jazz"),
    "Workout": ("energize", "heavy", "fast", "club", "rap", "workout", "gym"),
    "Rap & Street": ("rap", "street", "hip hop", "hip-hop", "trap", "drill"),
}

# Playlists that say when a song was liked or played, not how it sounds
_NOT_A_VIBE = (
    "liked",
    "saved",
    "on repeat",
    "unplayed",
    "rediscover",
    "new in navidrome",
    "episodes",
    "cadence ·",
)

_MAX_VIBE_PLAYLISTS = 12


def playlist_vibes(name: str) -> list[str]:
    low = name.strip().lower()
    if any(part in low for part in _NOT_A_VIBE):
        return []
    return [
        vibe for vibe, words in VIBE_PLAYLIST_RULES.items() if any(word in low for word in words)
    ]


def _timestamp(value: Any) -> int:
    if not value:
        return 0
    try:
        return int(datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp())
    except ValueError:
        return 0


@dataclass
class LibrarySnapshot:
    songs: list[TrackDTO] = field(default_factory=list)
    by_id: dict[str, TrackDTO] = field(default_factory=dict)
    by_key: dict[str, TrackDTO] = field(default_factory=dict)
    by_artist: dict[str, list[TrackDTO]] = field(default_factory=dict)
    album_keys: set[str] = field(default_factory=set)
    artwork: dict[str, str] = field(default_factory=dict)
    starred: list[TrackDTO] = field(default_factory=list)
    starred_at: dict[str, int] = field(default_factory=dict)
    added_at: dict[str, int] = field(default_factory=dict)
    last_played: dict[str, int] = field(default_factory=dict)
    recent_albums: list[AlbumCardDTO] = field(default_factory=list)
    newest_albums: list[AlbumCardDTO] = field(default_factory=list)
    frequent_albums: list[AlbumCardDTO] = field(default_factory=list)
    playlists: list[dict[str, Any]] = field(default_factory=list)
    vibe_tracks: dict[str, list[TrackDTO]] = field(default_factory=dict)
    vibe_playlists: dict[str, list[dict[str, Any]]] = field(default_factory=dict)
    loaded_at: float = field(default_factory=time.monotonic)

    def owns_artist(self, credit: str) -> bool:
        return any(key in self.by_artist for key in artist_keys(credit))

    def songs_by(self, artist: str) -> list[TrackDTO]:
        return self.by_artist.get(artist_key(artist), [])


def build_snapshot(
    songs: Iterable[dict[str, Any]],
    *,
    recent: Iterable[dict[str, Any]] = (),
    newest: Iterable[dict[str, Any]] = (),
    frequent: Iterable[dict[str, Any]] = (),
    playlists: list[dict[str, Any]] | None = None,
    playlist_entries: dict[str, list[dict[str, Any]]] | None = None,
) -> LibrarySnapshot:
    snap = LibrarySnapshot(playlists=playlists or [])

    for song in songs:
        track = NavidromeClient.song_to_dto(song)
        key = normalize_key(track.artist, track.title)
        if not key:
            continue
        snap.songs.append(track)
        snap.by_id[track.id] = track
        snap.by_key.setdefault(key, track)
        if track.album:
            snap.album_keys.add(normalize_key(track.artist, track.album))
        for name_key in artist_keys(track.artist):
            snap.by_artist.setdefault(name_key, []).append(track)
        if track.artwork_url:
            snap.artwork.setdefault(artist_key(lead_artist(track.artist)), track.artwork_url)
        if track.is_starred:
            snap.starred_at[track.id] = _timestamp(song.get("starred"))
        snap.added_at[track.id] = _timestamp(song.get("created"))
        if played := _timestamp(song.get("played")):
            snap.last_played[track.id] = played

    snap.starred = sorted(
        (t for t in snap.songs if t.is_starred),
        key=lambda t: snap.starred_at.get(t.id, 0),
        reverse=True,
    )
    snap.recent_albums = [NavidromeClient.album_to_dto(a) for a in recent]
    snap.newest_albums = [NavidromeClient.album_to_dto(a) for a in newest]
    snap.frequent_albums = [NavidromeClient.album_to_dto(a) for a in frequent]

    for playlist in snap.playlists:
        entries = (playlist_entries or {}).get(str(playlist.get("id")))
        for vibe in playlist_vibes(str(playlist.get("name") or "")):
            if int(playlist.get("songCount") or 0) > 0:
                snap.vibe_playlists.setdefault(vibe, []).append(playlist)
            known = snap.vibe_tracks.setdefault(vibe, [])
            seen = {t.id for t in known}
            for entry in entries or []:
                track = snap.by_id.get(str(entry.get("id")))
                if track is not None and track.id not in seen:
                    seen.add(track.id)
                    known.append(track)
    return snap


async def load_library(navidrome: NavidromeClient, username: str, password: str) -> LibrarySnapshot:
    """Read everything the engine needs from Navidrome.

    The song index has to succeed. Albums and playlists only make shelves richer, so one of them
    failing leaves its shelf empty instead of breaking Home.
    """

    async def optional(call: Any) -> list[dict[str, Any]]:
        try:
            return await call
        except Exception:
            return []

    songs, recent, newest, frequent, playlists = await asyncio.gather(
        navidrome.get_all_library_songs(username, password),
        optional(navidrome.get_album_list(username, password, "recent", size=20)),
        optional(navidrome.get_album_list(username, password, "newest", size=20)),
        optional(navidrome.get_album_list(username, password, "frequent", size=20)),
        optional(navidrome.get_playlists(username, password)),
    )

    wanted = [
        str(p["id"])
        for p in playlists
        if p.get("id") and p.get("songCount") and playlist_vibes(str(p.get("name") or ""))
    ][:_MAX_VIBE_PLAYLISTS]

    async def entries(playlist_id: str) -> list[dict[str, Any]]:
        detail = await navidrome.get_playlist(username, password, playlist_id)
        return detail.get("entry") or []

    loaded = await asyncio.gather(*(optional(entries(pid)) for pid in wanted))
    return build_snapshot(
        songs,
        recent=recent,
        newest=newest,
        frequent=frequent,
        playlists=playlists,
        playlist_entries=dict(zip(wanted, loaded, strict=True)),
    )
