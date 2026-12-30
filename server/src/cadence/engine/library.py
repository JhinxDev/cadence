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
_SHORT_RELEASE = 3  # A single or a two or three song release


def playlist_vibes(name: str) -> list[str]:
    low = name.strip().lower()
    if any(part in low for part in _NOT_A_VIBE):
        return []
    return [
        vibe for vibe, words in VIBE_PLAYLIST_RULES.items() if any(word in low for word in words)
    ]


def timestamp(value: Any) -> int:
    """Seconds since 1970 from a date Navidrome sent, or 0."""
    if not value:
        return 0
    try:
        return int(datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp())
    except ValueError:
        return 0


def newest_likes_first[Liked: (TrackDTO, AlbumCardDTO)](items: Iterable[Liked]) -> list[Liked]:
    """Likes nobody knows the day of go last."""
    return sorted(items, key=lambda item: item.liked_at or 0, reverse=True)


def liked_album_card(album: dict[str, Any]) -> AlbumCardDTO:
    card = NavidromeClient.album_to_dto(album)
    return card.model_copy(update={"liked_at": timestamp(album.get("starred")) or None})


def same_record(held: int, songs: int) -> bool:
    """Whether a library album with ``held`` songs is the release of that name with ``songs``.

    It needs all of them, and a single never stands for the album that shares its title.
    """
    return held >= max(1, songs) and (songs > _SHORT_RELEASE or held <= _SHORT_RELEASE)


def changed_at(playlist: dict[str, Any]) -> int | None:
    return timestamp(playlist.get("changed")) or timestamp(playlist.get("created")) or None


def last_changed_first(playlists: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(playlists, key=lambda p: changed_at(p) or 0, reverse=True)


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
    album_songs: dict[str, list[TrackDTO]] = field(default_factory=dict)
    albums_named: dict[str, set[str]] = field(default_factory=dict)
    liked_albums: list[AlbumCardDTO] = field(default_factory=list)
    liked_album_ids: set[str] = field(default_factory=set)
    loaded_at: float = field(default_factory=time.monotonic)

    def albums_holding(self, name: str, song_count: int) -> list[str]:
        """Library albums that are this record (``name`` from normalize_key), fullest first."""
        held = {i: len(self.album_songs[i]) for i in self.albums_named.get(name, ())}
        ids = [i for i, count in held.items() if same_record(count, song_count)]
        return sorted(ids, key=lambda i: (-held[i], i))

    def editions_holding(self, name: str, songs: set[str]) -> list[str]:
        """Albums with a longer title, such as a deluxe copy, that hold all of ``songs``."""
        if len(songs) <= _SHORT_RELEASE:
            return []
        return sorted(
            album_id
            for title, ids in self.albums_named.items()
            if title.startswith(f"{name} ")
            for album_id in ids
            if songs <= {normalize_key(t.artist, t.title) for t in self.album_songs[album_id]}
        )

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
    starred_albums: Iterable[dict[str, Any]] = (),
) -> LibrarySnapshot:
    snap = LibrarySnapshot(playlists=last_changed_first(playlists or []))

    for song in songs:
        track = NavidromeClient.song_to_dto(song)
        key = normalize_key(track.artist, track.title)
        if not key:
            continue
        snap.songs.append(track)
        snap.by_id[track.id] = track
        snap.by_key.setdefault(key, track)
        if track.album:
            name = normalize_key(track.artist, track.album)
            snap.album_keys.add(name)
            if track.album_id:
                snap.album_songs.setdefault(track.album_id, []).append(track)
                snap.albums_named.setdefault(name, set()).add(track.album_id)
        for name_key in artist_keys(track.artist):
            snap.by_artist.setdefault(name_key, []).append(track)
        if track.artwork_url:
            snap.artwork.setdefault(artist_key(lead_artist(track.artist)), track.artwork_url)
        if track.is_starred:
            snap.starred_at[track.id] = timestamp(song.get("starred"))
        snap.added_at[track.id] = timestamp(song.get("created"))
        if played := timestamp(song.get("played")):
            snap.last_played[track.id] = played

    snap.starred = sorted(
        (t for t in snap.songs if t.is_starred),
        key=lambda t: snap.starred_at.get(t.id, 0),
        reverse=True,
    )
    snap.recent_albums = [NavidromeClient.album_to_dto(a) for a in recent]
    snap.newest_albums = [NavidromeClient.album_to_dto(a) for a in newest]
    snap.frequent_albums = [NavidromeClient.album_to_dto(a) for a in frequent]
    snap.liked_albums = newest_likes_first(map(liked_album_card, starred_albums))
    snap.liked_album_ids = {card.id for card in snap.liked_albums}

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

    The song index has to succeed. Albums, playlists and likes only make shelves richer, so one of
    them failing leaves its shelf empty instead of breaking Home.
    """

    async def optional(call: Any) -> list[dict[str, Any]]:
        try:
            return await call
        except Exception:
            return []

    async def starred() -> list[dict[str, Any]]:
        return (await navidrome.get_starred(username, password)).get("album") or []

    songs, recent, newest, frequent, playlists, liked = await asyncio.gather(
        navidrome.get_all_library_songs(username, password),
        optional(navidrome.get_album_list(username, password, "recent", size=20)),
        optional(navidrome.get_album_list(username, password, "newest", size=20)),
        optional(navidrome.get_album_list(username, password, "frequent", size=20)),
        optional(navidrome.get_playlists(username, password)),
        optional(starred()),
    )

    wanted = [
        str(p["id"])
        for p in last_changed_first(playlists)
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
        starred_albums=liked,
    )
