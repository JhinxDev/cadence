"""Fakes and helpers shared by the whole suite.

Every artist, song and listener here is invented. Nothing reaches the network: a test that tries
fails. Time is pinned to 15:00 today so that day and time-of-day rules give the same answer
whenever the suite runs.
"""

import asyncio
import hashlib
import shutil
import socket
import subprocess
import time
import unicodedata
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from urllib.parse import parse_qsl

import httpx
import mutagen
import pytest

from cadence import loudness as loudness_module
from cadence.clients import catalog as catalog_module
from cadence.clients.catalog import ExternalCatalogClient, artist_key, normalize_key
from cadence.clients.navidrome import NavidromeClient, NavidromeError
from cadence.config import Settings
from cadence.db import Database
from cadence.engine import analytics as analytics_module
from cadence.engine import discovery as discovery_module
from cadence.engine import saver as saver_module
from cadence.engine import waiting as waiting_module
from cadence.main import create_app
from cadence.models import (
    AlbumDetailResponse,
    ArtistCardDTO,
    ListeningEventRequest,
    LyricsLineDTO,
    LyricsResponse,
    ReleaseDTO,
    TrackDTO,
)
from cadence.providers.base import ProviderBroken, ResolvedAudio, TrackUnavailable
from cadence.services import CadenceService

NAVIDROME_URL = "http://navidrome.test:4533"
CADENCE_URL = "http://cadence.test"
SECRET_KEY = "only-for-tests-0123456789abcdef0123456789abcdef"
AGENT_KEY = "only-for-tests-agent-key-0123456789abcdef"
DAY = 86400


@dataclass(frozen=True)
class Who:
    username: str
    password: str


TESTER = Who("tester", "secret123")
OTHER = Who("other", "another-secret-456")


# The invented library: 12 artists with 5 songs each

LIBRARY = (
    ("Amélie Korso", "Pop", "Cartes postales",
     ("Été indien", "Paper Lanterns", "Rue des Lilas", "Slow Tide", "Marée basse")),
    ("Baptiste Nord", "Rap", "Quartier Nord",
     ("Béton armé", "Night Shift", "Dernier métro", "Cold Coffee", "Périph")),
    ("Cielo Marin", "Latin", "Sal y Luz",
     ("Marea Alta", "Faro Azul", "Calle Siete", "Luna Nueva", "Verano Lento")),
    ("Dune Palace", "Electronic", "Mirage Circuit",
     ("Heat Haze", "Saltflat", "Caravan Glow", "Oasis Protocol", "Drift Sand")),
    ("Elio Varga", "Rock", "Iron Garden",
     ("Rust and Roses", "Second Storm", "Glass Anthem", "Wolf Hour", "Harbour Road")),
    ("Faro Lights", "Dance", "Afterglow Club",
     ("Pulse Harbor", "Mirrorball Sea", "Neon Stairs", "Four AM Kiss", "Last Tram")),
    ("Gisèle Monroe", "R&B", "Velours",
     ("Satin Hours", "Café Crème", "Honey Static", "Midnight Letter", "Douce Nuit")),
    ("Halcyon Drift", "Jazz", "Blue Porcelain",
     ("Porcelain Rain", "Walking Home", "Brushed Snare", "Empty Boulevard", "Late Set")),
    ("Iris Kettering", "Folk", "Hearthwood",
     ("River Birch", "Kettle Song", "North Window", "Wool and Salt", "Orchard Fence")),
    ("Juno Tarrant", "R&B", "Second Skin",
     ("Undertow", "Bare Shoulder", "Slow Burn", "Open Door", "Copper Sky")),
    ("Kasimir Roe", "Rap", "Freight Yard",
     ("Overtime", "Chain Link", "Signal Box", "No Refund", "Tar Roof")),
    ("Lumen Choir", "Soundtrack", "Cathedral Static",
     ("Opening Light", "The Long Hall", "Stained Glass", "Procession", "Closing Dusk")),
)  # fmt: skip

LIBRARY_ARTISTS = tuple(row[0] for row in LIBRARY)
LIBRARY_GENRES = {row[0]: row[1] for row in LIBRARY}

_PLAYS = {0: (14, 9, 7, 3, 1), 1: (8, 6, 5, 2), 2: (6, 4, 2), 3: (5, 3, 1), 4: (4, 2),
          5: (3, 1), 6: (3,), 7: (2,), 8: (1,)}  # fmt: skip
_LIKED_DAYS_AGO = {(0, 0): 90, (0, 1): 80, (1, 0): 60, (2, 0): 45, (6, 0): 5, (7, 0): 120,
                   (8, 1): 200}  # fmt: skip
_AUDIO_SUFFIXES = (".mp3", ".flac", ".m4a", ".opus", ".ogg")


def song_id(artist: int, number: int) -> str:
    """The library id of song ``number`` (1 to 5) by artist ``artist`` (0 to 11)."""
    return f"s{artist:02d}-{number}"


def _iso(days_ago: float) -> str:
    return datetime.fromtimestamp(time.time() - days_ago * DAY).astimezone().isoformat()


def build_library() -> list[dict[str, Any]]:
    songs = []
    for a, (artist, genre, album, titles) in enumerate(LIBRARY):
        for n, title in enumerate(titles, start=1):
            song: dict[str, Any] = {
                "id": song_id(a, n),
                "title": title,
                "artist": artist,
                "album": album,
                "albumId": f"al-{a:02d}",
                "artistId": f"ar-{a:02d}",
                "track": n,
                "discNumber": 1,
                "duration": 178 + (a * 11 + n * 7) % 60,
                "genre": genre,
                "year": 2014 + a % 9,
                "coverArt": f"al-{a:02d}_6a1b2c3d",
                "created": _iso(400 - a * 30),
                "path": f"{artist}/{album}/{n:02d} - {title}.mp3",
            }
            plays = _PLAYS.get(a, ())
            if n <= len(plays):
                song["playCount"] = plays[n - 1]
                song["played"] = _iso(35 + a * 3 + n)
            if (a, n - 1) in _LIKED_DAYS_AGO:
                song["starred"] = _iso(_LIKED_DAYS_AGO[a, n - 1])
            songs.append(song)
    return songs


def _fold(text: str) -> str:
    plain = unicodedata.normalize("NFKD", text)
    return "".join(c for c in plain if not unicodedata.combining(c)).casefold()


class FakeNavidromeClient(NavidromeClient):
    """The real client with its one network method replaced by an in-memory Subsonic server.

    Everything above ``_send`` is the real code, so parsing, paging and error handling behave as
    they do against Navidrome.
    """

    def __init__(self, music_dir: Path | None = None) -> None:
        super().__init__(NAVIDROME_URL)
        self.users = {TESTER.username: TESTER.password, OTHER.username: OTHER.password}
        self.music_dir = music_dir
        self.songs: dict[str, dict[str, Any]] = {s["id"]: s for s in build_library()}
        self.playlists: dict[str, dict[str, Any]] = {}
        self.offline = False
        self.calls: list[tuple[str, dict[str, list[str]]]] = []
        self.stars: list[tuple[str, bool]] = []
        self.starred_albums: dict[str, str] = {}
        self.scans = 0
        self.lyrics: dict[tuple[str, str], str] = {}
        self._scanned: dict[str, str] = {}
        self._add_playlist("pl-chill", "Chill Evenings", [(a, n) for a in (6, 7, 8)
                                                          for n in (1, 2, 3)])  # fmt: skip
        self._add_playlist("pl-gym", "Gym Energy", [(a, n) for a in (3, 5) for n in (1, 2, 3, 4)])
        self._add_playlist("pl-rap", "Rap Street Heat", [(a, n) for a in (1, 10) for n in (1, 2)])
        self._add_playlist(
            "pl-liked", "Liked Music", [(a, n + 1) for a, n in sorted(_LIKED_DAYS_AGO)]
        )

    def _add_playlist(self, playlist_id: str, name: str, songs: list[tuple[int, int]]) -> None:
        self.playlists[playlist_id] = {
            "id": playlist_id,
            "name": name,
            "song_ids": [song_id(a, n) for a, n in songs],
        }

    def empty(self) -> None:
        self.songs.clear()
        self.playlists.clear()

    def add_song(self, song: dict[str, Any]) -> dict[str, Any]:
        song = {"album": "", "duration": 200, "coverArt": song["id"], **song}
        self.songs[song["id"]] = song
        return song

    def track(self, ident: str) -> TrackDTO:
        return self.song_to_dto(self.songs[ident])

    def owned_keys(self) -> set[str]:
        return {normalize_key(s["artist"], s["title"]) for s in self.songs.values()}

    def called(self, endpoint: str) -> list[dict[str, list[str]]]:
        return [params for name, params in self.calls if name == endpoint]

    async def server_reachable(self) -> bool:
        return not self.offline

    async def _send(self, endpoint: str, params: list[tuple[str, str]]) -> dict[str, Any]:
        await asyncio.sleep(0)
        return self.respond(endpoint, params)

    def respond(self, endpoint: str, params: Iterable[tuple[str, str]]) -> dict[str, Any]:
        if self.offline:
            raise httpx.ConnectError("Navidrome is down")
        args: dict[str, list[str]] = {}
        for key, value in params:
            args.setdefault(key, []).append(value)
        self._check_login(args)
        name = endpoint.removesuffix(".view")
        public = {k: v for k, v in args.items() if k not in ("u", "p", "t", "s", "v", "c", "f")}
        self.calls.append((name, public))
        handler = getattr(self, f"_do_{name}", None)
        if handler is None:
            raise NavidromeError(f"Unknown endpoint {name}", 0)
        return handler({k: v[0] for k, v in args.items()}, args)

    def _check_login(self, args: dict[str, list[str]]) -> None:
        username = args.get("u", [""])[0]
        password = self.users.get(username)
        if password is not None:
            if "t" in args:
                salted = f"{password}{args.get('s', [''])[0]}".encode()
                if args["t"][0] == hashlib.md5(salted).hexdigest():
                    return
            elif args.get("p", [""])[0] == password:
                return
        raise NavidromeError("Wrong username or password", NavidromeError.WRONG_LOGIN)

    def _song(self, ident: str) -> dict[str, Any]:
        if ident not in self.songs:
            raise NavidromeError("Song not found", NavidromeError.NOT_FOUND)
        return self.songs[ident]

    def _albums(self) -> dict[str, dict[str, Any]]:
        albums: dict[str, dict[str, Any]] = {}
        for song in self.songs.values():
            if not song.get("albumId"):
                continue
            album = albums.setdefault(
                song["albumId"],
                {
                    "id": song["albumId"],
                    "name": song["album"],
                    "artist": song["artist"],
                    "year": song.get("year"),
                    "coverArt": song.get("coverArt"),
                    "songCount": 0,
                    "created": song.get("created", ""),
                    "played": "",
                    "plays": 0,
                },
            )
            album["songCount"] += 1
            album["plays"] += song.get("playCount", 0)
            album["played"] = max(album["played"], song.get("played", ""))
        for album_id, when in self.starred_albums.items():
            if album_id in albums:
                albums[album_id]["starred"] = when
        return albums

    def _playlist_row(self, playlist: dict[str, Any]) -> dict[str, Any]:
        songs = [self.songs[i] for i in playlist["song_ids"] if i in self.songs]
        return {
            **{k: playlist[k] for k in ("changed", "created") if k in playlist},
            "id": playlist["id"],
            "name": playlist["name"],
            "songCount": len(songs),
            "duration": sum(s["duration"] for s in songs),
            "coverArt": songs[0]["coverArt"] if songs else playlist["id"],
        }

    def _do_ping(self, one: dict, many: dict) -> dict[str, Any]:
        return {}

    def _do_search3(self, one: dict, many: dict) -> dict[str, Any]:
        words = _fold(one.get("query", "")).replace('"', "").split()
        songs = [
            dict(s)
            for s in self.songs.values()
            if all(w in _fold(f"{s['title']} {s['artist']} {s['album']}") for w in words)
        ]
        offset, count = int(one.get("songOffset", 0)), int(one.get("songCount", 20))
        albums = [
            a
            for a in self._albums().values()
            if all(w in _fold(f"{a['name']} {a['artist']}") for w in words)
        ]
        return {
            "searchResult3": {
                "song": songs[offset : offset + count],
                "album": albums[: int(one.get("albumCount", 10))],
            }
        }

    def _do_getSong(self, one: dict, many: dict) -> dict[str, Any]:
        return {"song": dict(self._song(one["id"]))}

    def _do_getAlbum(self, one: dict, many: dict) -> dict[str, Any]:
        album = self._albums().get(one["id"])
        if album is None:
            raise NavidromeError("Album not found", NavidromeError.NOT_FOUND)
        songs = [dict(s) for s in self.songs.values() if s.get("albumId") == one["id"]]
        return {"album": {**album, "song": songs}}

    def _do_getAlbumList2(self, one: dict, many: dict) -> dict[str, Any]:
        albums = list(self._albums().values())
        kind = one.get("type")
        if kind == "newest":
            albums.sort(key=lambda a: a["created"], reverse=True)
        elif kind == "recent":
            albums = sorted(
                (a for a in albums if a["played"]), key=lambda a: a["played"], reverse=True
            )
        else:
            albums = sorted(
                (a for a in albums if a["plays"]), key=lambda a: a["plays"], reverse=True
            )
        offset, size = int(one.get("offset", 0)), int(one.get("size", 20))
        return {"albumList2": {"album": albums[offset : offset + size]}}

    def _do_getStarred2(self, one: dict, many: dict) -> dict[str, Any]:
        return {
            "starred2": {
                "song": [dict(s) for s in self.songs.values() if s.get("starred")],
                "album": [dict(a) for a in self._albums().values() if a.get("starred")],
            }
        }

    def _do_getPlaylists(self, one: dict, many: dict) -> dict[str, Any]:
        return {"playlists": {"playlist": [self._playlist_row(p) for p in self.playlists.values()]}}

    def _playlist(self, playlist_id: str) -> dict[str, Any]:
        if playlist_id not in self.playlists:
            raise NavidromeError("Playlist not found", NavidromeError.NOT_FOUND)
        return self.playlists[playlist_id]

    def _do_getPlaylist(self, one: dict, many: dict) -> dict[str, Any]:
        playlist = self._playlist(one["id"])
        entries = [dict(self.songs[i]) for i in playlist["song_ids"] if i in self.songs]
        return {"playlist": {**self._playlist_row(playlist), "entry": entries}}

    def _do_createPlaylist(self, one: dict, many: dict) -> dict[str, Any]:
        if "playlistId" in one:
            playlist = self._playlist(one["playlistId"])
        else:
            number = len(self.playlists) + 1
            playlist = {"id": f"pl-new-{number}", "name": one["name"], "song_ids": []}
            self.playlists[playlist["id"]] = playlist
        playlist["song_ids"] = list(many.get("songId", []))
        return {"playlist": self._playlist_row(playlist)}

    def _do_updatePlaylist(self, one: dict, many: dict) -> dict[str, Any]:
        playlist = self._playlist(one["playlistId"])
        if "songIndexToRemove" in one:
            del playlist["song_ids"][int(one["songIndexToRemove"])]
        playlist["song_ids"] += many.get("songIdToAdd", [])
        return {}

    def _star_album(self, album_id: str, starred: bool) -> dict[str, Any]:
        if album_id not in self._albums():
            raise NavidromeError("Album not found", NavidromeError.NOT_FOUND)
        if starred:
            self.starred_albums[album_id] = _iso(0)
        else:
            self.starred_albums.pop(album_id, None)
        return {}

    def _do_star(self, one: dict, many: dict) -> dict[str, Any]:
        if "albumId" in one:
            return self._star_album(one["albumId"], True)
        song = self._song(one["id"])
        song["starred"] = _iso(0)
        self.stars.append((one["id"], True))
        return {}

    def _do_unstar(self, one: dict, many: dict) -> dict[str, Any]:
        if "albumId" in one:
            return self._star_album(one["albumId"], False)
        self._song(one["id"]).pop("starred", None)
        self.stars.append((one["id"], False))
        return {}

    def _do_getSimilarSongs2(self, one: dict, many: dict) -> dict[str, Any]:
        seed = self._song(one["id"])
        near = [
            dict(s)
            for s in self.songs.values()
            if s["id"] != seed["id"] and s.get("genre") == seed.get("genre")
        ]
        return {"similarSongs2": {"song": near[: int(one.get("count", 20))]}}

    def _do_getRandomSongs(self, one: dict, many: dict) -> dict[str, Any]:
        return {
            "randomSongs": {
                "song": list(map(dict, self.songs.values()))[: int(one.get("size", 30))]
            }
        }

    def _do_getLyrics(self, one: dict, many: dict) -> dict[str, Any]:
        text = self.lyrics.get((one.get("artist", ""), one.get("title", "")))
        return {"lyrics": {"value": text} if text else {}}

    def _do_startScan(self, one: dict, many: dict) -> dict[str, Any]:
        self.scans += 1
        if self.music_dir is not None:
            self._scan()
        return {"scanStatus": {"scanning": True}}

    def _do_getScanStatus(self, one: dict, many: dict) -> dict[str, Any]:
        return {"scanStatus": {"scanning": False}}

    def _scan(self) -> None:
        """Index new files by their tags, as Navidrome does, and forget removed ones."""
        assert self.music_dir is not None
        present = set()
        for path in sorted(self.music_dir.rglob("*")):
            if path.suffix.lower() not in _AUDIO_SUFFIXES or path.name.startswith("."):
                continue
            relative = path.relative_to(self.music_dir).as_posix()
            present.add(relative)
            if relative in self._scanned:
                continue
            try:
                found = mutagen.File(path, easy=True)
            except mutagen.MutagenError:
                found = None
            tags = dict(found.tags or {}) if found is not None else {}
            ident = f"scan-{len(self._scanned) + 1}"
            self._scanned[relative] = ident
            self.add_song(
                {
                    "id": ident,
                    "title": tags.get("title", [path.stem])[0],
                    "artist": tags.get("artist", ["[Unknown Artist]"])[0],
                    "album": tags.get("album", ["[Unknown Album]"])[0],
                    "path": relative,
                }
            )
        for relative, ident in list(self._scanned.items()):
            if relative not in present:
                self.songs.pop(ident, None)
                del self._scanned[relative]


# The invented catalog

NEW_ARTISTS = tuple(
    f"{first} {second}"
    for first in ("Amber", "Borrowed", "Cobalt", "Distant", "Ember", "Fallow", "Gilded", "Hollow")
    for second in ("Arcade", "Meridian", "Orchard", "Signal", "Tundra", "Vessel")
)
UNWANTED = "Grim Static"
"""An artist every other artist is related to, so it surfaces unless a test blocks it."""

_FIRST_WORDS = ("Silver", "Paper", "Velvet", "Northern", "Broken", "Golden", "Hushed", "Electric",
                "Wild", "Salt", "Hidden", "Summer", "Winter", "Crystal")  # fmt: skip
_SECOND_WORDS = ("Harbour", "Letters", "Machine", "Meadow", "Motel", "Beacons", "Rivers", "Weather",
                 "Mirrors", "Station", "Parade", "Theory", "Season", "Horizon")  # fmt: skip
_GENRES = ("Pop", "Rap", "R&B", "Electronic", "Rock", "Jazz", "Dance", "Folk")
TRAP_MARKS = ("Slowed", "Christmas", "Studio Chatter", "(feat. Nova Reed)")
"""Words that only appear on catalog songs which must never be offered as new."""

_RELEASES = (
    (-5, "single"),
    (12, "single"),
    (60, "ep"),
    (150, "album"),
    (300, "single"),
    (500, "album"),
)


def number_of(text: str) -> int:
    return int(hashlib.sha1(artist_key(text).encode()).hexdigest()[:7], 16)


def catalog_track(
    artist: str, title: str, *, duration: int = 0, reason: str | None = None, **extra: Any
) -> TrackDTO:
    """A song as the catalog describes it."""
    number = number_of(f"{artist} {title}")
    values: dict[str, Any] = {
        "id": f"ext:deezer:{number}",
        "title": title,
        "artist": artist,
        "album": f"{title} Single",
        "duration_sec": duration or 160 + number % 80,
        "artwork_url": f"https://e-cdns-images.dzcdn.net/images/cover/{number}.jpg",
        "preview_url": f"https://cdnt-preview.dzcdn.net/stream/{number}.mp3",
        "deezer_id": str(number),
        "source": "discovery",
        "in_library": False,
        "is_preview": True,
        "reason": reason,
    }
    return TrackDTO(**{**values, **extra})


class FakeCatalogClient(ExternalCatalogClient):
    """A deterministic catalog that knows something about any artist name."""

    def __init__(self, db: Database | None = None) -> None:
        super().__init__(db, None)  # type: ignore[arg-type]
        self.offline = False
        self.unknown: set[str] = set()
        self.no_lyrics: set[str] = set()
        self.extra_releases: dict[str, list[ReleaseDTO]] = {}
        self.calls: list[tuple[str, str]] = []
        self.titles_told: list[tuple[str, str, list[str]]] = []
        self._names: dict[str, str] = {}
        self._albums: dict[str, AlbumDetailResponse] = {}
        for name in (*LIBRARY_ARTISTS, *NEW_ARTISTS, UNWANTED):
            self._register(name)

    async def _get_json(self, *args: Any, **kwargs: Any) -> Any:
        raise AssertionError(f"The fake catalog must not fetch anything: {args}")

    def _register(self, name: str) -> str:
        self._names.setdefault(artist_key(name), name)
        self._names.setdefault(str(number_of(name)), name)
        return self._names[artist_key(name)]

    def _resolve(self, ident: str) -> str | None:
        if self.offline:
            return None
        plain = ident.removeprefix("ext:deezer-artist:")
        name = self._names.get(plain) if plain.isdigit() else self._register(plain)
        if name is None or artist_key(name) in {artist_key(n) for n in self.unknown}:
            return None
        return name

    def known_names(self) -> list[str]:
        return list(dict.fromkeys(self._names.values()))

    def _genre(self, name: str) -> str:
        return LIBRARY_GENRES.get(name) or _GENRES[number_of(name) % len(_GENRES)]

    def _card(self, name: str, reason: str, seed: str) -> ArtistCardDTO:
        return ArtistCardDTO(
            id=f"ext:deezer-artist:{number_of(name)}",
            name=name,
            reason=reason,
            artwork_url=f"https://e-cdns-images.dzcdn.net/images/artist/{number_of(name)}.jpg",
            seed_artist=seed,
        )

    def _related_names(self, name: str) -> list[str]:
        if name in LIBRARY_ARTISTS:
            i = LIBRARY_ARTISTS.index(name)
            near = [LIBRARY_ARTISTS[(i + 1) % 12], UNWANTED]
            return near + [NEW_ARTISTS[(i * 4 + j) % 48] for j in range(12)]
        start = number_of(name)
        near = [NEW_ARTISTS[(start + j * 5) % 48] for j in range(12)]
        return [n for n in (UNWANTED, *near) if n != name]

    def _fresh_titles(self, name: str) -> list[str]:
        h = number_of(name)
        return [
            f"{_FIRST_WORDS[(h + i) % 14]} {_SECOND_WORDS[(h // 14 + i * 3) % 14]}"
            for i in range(12)
        ]

    def songs_of(self, name: str) -> list[TrackDTO]:
        """Popular songs, with the traps near the top where they are picked most easily."""
        titles = self._fresh_titles(name)
        rows: list[TrackDTO] = []
        if name in LIBRARY_ARTISTS:
            owned = LIBRARY[LIBRARY_ARTISTS.index(name)][3]
            plain = "".join(
                c for c in unicodedata.normalize("NFKD", owned[0]) if not unicodedata.combining(c)
            )
            rows.append(catalog_track(name, f"{plain} (feat. Nova Reed)"))
            rows.append(catalog_track(name, owned[1]))
        rows.append(catalog_track(name, f"{titles[10]} (Slowed + Reverb)"))
        rows.append(catalog_track(name, f"{titles[11]} (Christmas Version)"))
        rows.append(catalog_track(name, "Studio Chatter", duration=40))
        rows += [catalog_track(name, title) for title in titles[:10]]
        return rows

    async def search_tracks(self, query: str, limit: int = 12) -> list[TrackDTO]:
        self.calls.append(("search_tracks", query))
        if self.offline:
            return []
        wanted = artist_key(query)
        for name in self.known_names():
            if wanted and wanted in artist_key(name):
                return self.songs_of(name)[:limit]
        found = [
            t
            for name in (*LIBRARY_ARTISTS, *NEW_ARTISTS, UNWANTED)
            for t in self.songs_of(name)
            if wanted in artist_key(f"{t.artist} {t.title}")
        ]
        return found[:limit]

    def _told(self, what: str, name: str, titles: Iterable[str]) -> None:
        """The songs a caller named to say which artist of this name it means."""
        self.titles_told.append((what, name, list(titles)))

    async def find_artist(self, name: str, titles: Iterable[str] = ()) -> dict[str, Any] | None:
        self._told("find", name, titles)
        found = self._resolve(name)
        if found is None:
            return None
        return {"id": number_of(found), "name": found, "nb_fan": 100 + number_of(found) % 90000}

    async def find_exact_artist(
        self, name: str, *, titles: Iterable[str] = ()
    ) -> dict[str, Any] | None:
        return await self.find_artist(name, titles)

    async def search_artists(self, query: str, limit: int = 4) -> list[ArtistCardDTO]:
        self.calls.append(("search_artists", query))
        wanted = artist_key(query)
        if self.offline:
            return []
        found = [n for n in self.known_names() if wanted and wanted in artist_key(n)]
        return [self._card(n, "Artist · Tap for radio", n) for n in found[:limit]]

    async def get_related_artists(
        self, artist_name: str, limit: int = 8, *, titles: Iterable[str] = ()
    ) -> list[ArtistCardDTO]:
        self.calls.append(("related", artist_name))
        self._told("related", artist_name, titles)
        name = self._resolve(artist_name)
        if name is None:
            return []
        return [
            self._card(other, f"Similar to {name}", name)
            for other in self._related_names(name)[:limit]
        ]

    async def get_artist_top_tracks(
        self,
        artist_id_or_name: str,
        limit: int = 10,
        reason: str | None = None,
        *,
        titles: Iterable[str] = (),
    ) -> list[TrackDTO]:
        self.calls.append(("top", artist_id_or_name))
        self._told("top", artist_id_or_name, titles)
        name = self._resolve(artist_id_or_name)
        if name is None:
            return []
        return [t.model_copy(update={"reason": reason}) for t in self.songs_of(name)[:limit]]

    async def get_artist_radio(
        self,
        artist_name: str,
        limit: int = 25,
        reason: str | None = None,
        *,
        titles: Iterable[str] = (),
    ) -> list[TrackDTO]:
        self.calls.append(("radio", artist_name))
        self._told("radio", artist_name, titles)
        name = self._resolve(artist_name)
        if name is None:
            return []
        near = [self.songs_of(n)[3:9] for n in self._related_names(name)[:6]]
        mixed = self.songs_of(name)[:8] + [t for group in zip(*near, strict=False) for t in group]
        reason = reason or f"Goes with {artist_name}"
        return [t.model_copy(update={"reason": reason}) for t in mixed[:limit]]

    async def refresh_preview_url(self, deezer_id: str) -> str | None:
        self.calls.append(("preview", deezer_id))
        if not deezer_id.isdigit() or self.offline:
            return None
        return f"https://cdnt-preview.dzcdn.net/stream/{deezer_id}.mp3?fresh=1"

    async def get_artist_releases(
        self, artist_name: str, *, titles: Iterable[str] = ()
    ) -> list[ReleaseDTO]:
        self.calls.append(("releases", artist_name))
        self._told("releases", artist_name, titles)
        name = self._resolve(artist_name)
        if name is None:
            return []
        today = datetime.fromtimestamp(time.time()).date()
        h = number_of(name)
        plan = [
            (days, kind, f"{_SECOND_WORDS[(h + k) % 14]} Sessions {k}")
            for k, (days, kind) in enumerate(_RELEASES)
        ]
        if name in LIBRARY_ARTISTS:
            plan.append((40, "album", LIBRARY[LIBRARY_ARTISTS.index(name)][2]))
        releases = []
        for k, (days, kind, title) in enumerate(plan):
            release = ReleaseDTO(
                id=f"ext:deezer-album:{h}{k}",
                title=title,
                artist=name,
                kind=kind,
                release_date=(today - timedelta(days=days)).isoformat(),
                artwork_url=f"https://e-cdns-images.dzcdn.net/images/cover/{h}{k}.jpg",
                track_count={"single": 1, "ep": 4}.get(kind, 8),
            )
            releases.append(release)
            self._albums[release.id] = self._album(release, name)
        releases += self.extra_releases.get(name, [])
        return sorted(releases, key=lambda r: r.release_date, reverse=True)

    async def get_discography(self, artist: dict[str, Any], limit: int = 300) -> list[ReleaseDTO]:
        self.calls.append(("discography", artist["name"]))
        return (await self.get_artist_releases(artist["name"]))[:limit]

    def _album(self, release: ReleaseDTO, name: str) -> AlbumDetailResponse:
        owned = next((row[3] for row in LIBRARY if row[2] == release.title), None)
        titles = owned or [f"{release.title} Part {p + 1}" for p in range(release.track_count)]
        year = int(release.release_date[:4])
        tracks = [
            catalog_track(
                name, title, album=release.title, year=year, genre=self._genre(name)
            ).model_copy(update={"track_number": p + 1})
            for p, title in enumerate(titles)
        ]
        return AlbumDetailResponse(
            id=release.id,
            title=release.title,
            artist=release.artist,
            kind=release.kind,
            release_date=release.release_date,
            year=year,
            artwork_url=release.artwork_url,
            genre=self._genre(name),
            tracks=tracks,
        )

    async def get_release(self, release_id: str) -> AlbumDetailResponse | None:
        self.calls.append(("release", release_id))
        return None if self.offline else self._albums.get(release_id)

    async def get_artist_facts(
        self, artist_name: str, *, titles: Iterable[str] = ()
    ) -> dict[str, Any] | None:
        self._told("facts", artist_name, titles)
        self.calls.append(("facts", artist_name))
        name = self._resolve(artist_name)
        if name is None:
            return None
        return {
            "name": name,
            "deezer_id": str(number_of(name)),
            "picture_url": f"https://e-cdns-images.dzcdn.net/images/artist/{number_of(name)}.jpg",
            "genres": [self._genre(name)],
            "fans": 100 + number_of(name) % 90000,
        }

    async def get_lyrics(
        self, artist: str, title: str, duration_sec: int | None = None
    ) -> LyricsResponse:
        self.calls.append(("lyrics", title))
        if self.offline or title in self.no_lyrics:
            return LyricsResponse(title=title, artist=artist)
        return LyricsResponse(
            title=title,
            artist=artist,
            synced=True,
            source="lrclib",
            lines=[LyricsLineDTO(time_ms=1000, text="An invented first line")],
        )


# Audio

FFMPEG = shutil.which("ffmpeg")


def _minimal_mp3() -> bytes:
    """40 silent MPEG-1 Layer III frames: 128 kbit/s, 44.1 kHz."""
    return (b"\xff\xfb\x90\x64" + bytes(413)) * 40


def _minimal_flac() -> bytes:
    """A FLAC stream header with no audio frames, padded so it isn't mistaken for a stub."""
    info = bytearray()
    info += (4096).to_bytes(2, "big") * 2 + bytes(6)
    info += ((44100 << 44) | (0 << 41) | (15 << 36)).to_bytes(8, "big") + bytes(16)
    padding = 8192
    return (
        b"fLaC"
        + b"\x00"
        + len(info).to_bytes(3, "big")
        + bytes(info)
        + b"\x81"
        + padding.to_bytes(3, "big")
        + bytes(padding)
    )


@pytest.fixture(scope="session")
def audio_samples(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Path]:
    """One tiny real audio file per format. Without ffmpeg there are only MP3 and FLAC."""
    folder = tmp_path_factory.mktemp("audio")
    samples: dict[str, Path] = {}
    if FFMPEG:
        codecs = {
            ".mp3": ["-c:a", "libmp3lame", "-b:a", "96k"],
            ".flac": ["-c:a", "flac"],
            ".m4a": ["-c:a", "aac", "-b:a", "96k"],
            ".opus": ["-c:a", "libopus", "-b:a", "96k"],
        }
        for suffix, codec in codecs.items():
            target = folder / f"tone{suffix}"
            done = subprocess.run(
                [FFMPEG, "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi",
                 "-i", "sine=frequency=440:duration=1", "-ac", "2", *codec, str(target)],
                capture_output=True,
            )  # fmt: skip
            if done.returncode == 0:
                samples[suffix] = target
    for suffix, build in ((".mp3", _minimal_mp3), (".flac", _minimal_flac)):
        if suffix not in samples:
            samples[suffix] = folder / f"minimal{suffix}"
            samples[suffix].write_bytes(build())
    return samples


class FakeProvider:
    """A full-song provider that can fail for one track or altogether."""

    name = "command"
    supports_full_save = True

    def __init__(self, folder: Path, sample: Path) -> None:
        self.folder = folder
        self.sample = sample
        self.unavailable: set[str] = set()
        self.broken = False
        self.gate: asyncio.Event | None = None
        self.ready: set[str] = set()
        self.resolved: list[str] = []
        self.acquired: list[str] = []
        self.closed = False

    def is_ready(self, track: TrackDTO) -> bool:
        return track.id in self.ready

    async def _deliver(self, track: TrackDTO, folder: Path) -> ResolvedAudio:
        if self.gate is not None:
            await self.gate.wait()
        if self.broken:
            raise ProviderBroken("The provider is not working")
        if track.id in self.unavailable:
            raise TrackUnavailable("Not available")
        folder.mkdir(parents=True, exist_ok=True)
        target = folder / f"{track.id.replace(':', '_')}{self.sample.suffix}"
        shutil.copyfile(self.sample, target)
        self.ready.add(track.id)
        mime = {".mp3": "audio/mpeg", ".flac": "audio/flac", ".m4a": "audio/mp4"}
        return ResolvedAudio(
            file_path=target,
            mime_type=mime.get(target.suffix, "audio/ogg"),
            is_preview=False,
            source_label="fake",
        )

    async def resolve_stream(self, track: TrackDTO) -> ResolvedAudio:
        self.resolved.append(track.id)
        return await self._deliver(track, self.folder)

    async def acquire_for_library(self, track: TrackDTO, target_dir: Path) -> ResolvedAudio:
        self.acquired.append(track.id)
        return await self._deliver(track, target_dir)

    async def aclose(self) -> None:
        self.closed = True


# Everything Cadence reaches over HTTP


def ranged(request: httpx.Request, data: bytes, media_type: str) -> httpx.Response:
    wanted = request.headers.get("range", "")
    if not wanted.startswith("bytes="):
        return httpx.Response(
            200, content=data, headers={"content-type": media_type, "accept-ranges": "bytes"}
        )
    first, _, last = wanted.removeprefix("bytes=").partition("-")
    size = len(data)
    start = int(first) if first else max(0, size - int(last))
    end = min(int(last), size - 1) if first and last else size - 1
    if start >= size:
        return httpx.Response(416, headers={"content-range": f"bytes */{size}"})
    return httpx.Response(
        206,
        content=data[start : end + 1],
        headers={
            "content-type": media_type,
            "accept-ranges": "bytes",
            "content-range": f"bytes {start}-{end}/{size}",
        },
    )


class FakeUpstream:
    """Navidrome's HTTP face and the catalog's media servers, as one mock transport."""

    PNG = b"\x89PNG\r\n\x1a\n" + bytes(600)
    JPEG = b"\xff\xd8\xff\xe0" + bytes(600)

    def __init__(self, navidrome: FakeNavidromeClient, audio: bytes) -> None:
        self.navidrome = navidrome
        self.audio = audio
        self.requests: list[httpx.Request] = []
        self.answer: Any = None
        """Set to a callable to answer the next requests differently."""

    def seen(self, part: str) -> list[httpx.Request]:
        return [r for r in self.requests if part in str(r.url)]

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if self.answer is not None:
            return self.answer(request)
        host, path = request.url.host, request.url.path
        if host.endswith("dzcdn.net"):
            if "images" in path:
                return httpx.Response(
                    200, content=self.JPEG, headers={"content-type": "image/jpeg"}
                )
            return ranged(request, self.audio, "audio/mpeg")
        if host != "navidrome.test":
            raise AssertionError(f"Unexpected upstream request to {host}")
        return self._navidrome(request, path.removeprefix("/rest/"))

    def _navidrome(self, request: httpx.Request, endpoint: str) -> httpx.Response:
        if self.navidrome.offline:
            raise httpx.ConnectError("Navidrome is down", request=request)
        params = list(request.url.params.multi_items())
        if request.headers.get("content-type", "").startswith("application/x-www-form-urlencoded"):
            params += parse_qsl(request.read().decode())
        args = dict(params)
        try:
            if endpoint == "stream.view":
                self.navidrome.respond("getSong.view", params)
                if args.get("maxBitRate"):
                    return httpx.Response(
                        200, content=self.audio[::2], headers={"content-type": "audio/mpeg"}
                    )
                return ranged(request, self.audio, "audio/mpeg")
            if endpoint == "getCoverArt.view":
                self.navidrome.respond("ping.view", params)
                if args.get("id", "").startswith("missing"):
                    raise NavidromeError("Artwork not found", NavidromeError.NOT_FOUND)
                return httpx.Response(200, content=self.PNG, headers={"content-type": "image/png"})
            payload = self.navidrome.respond(endpoint, params)
            body = {"status": "ok", "version": "1.16.1", **payload}
        except NavidromeError as exc:
            body = {"status": "failed", "error": {"code": exc.code, "message": str(exc)}}
        if args.get("f") != "json":
            xml = f'<subsonic-response status="{body["status"]}"></subsonic-response>'
            return httpx.Response(200, content=xml, headers={"content-type": "application/xml"})
        return httpx.Response(200, json={"subsonic-response": body})


# Time


class Clock:
    """Today at 15:00 when the test starts. ``advance`` moves it forward."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        real_time, real_monotonic = time.time, time.monotonic
        start = datetime.now().replace(hour=15, minute=0, second=0, microsecond=0)
        self._offset = start.timestamp() - real_time()
        self._passed = 0.0
        monkeypatch.setattr(time, "time", lambda: real_time() + self._offset)
        real_datetime = datetime

        class _Datetime(real_datetime):
            @classmethod
            def now(cls, tz: Any = None) -> datetime:
                return real_datetime.fromtimestamp(time.time(), tz)

        monkeypatch.setattr(discovery_module, "datetime", _Datetime)
        monkeypatch.setattr(analytics_module, "datetime", _Datetime)
        # The engine's caches age with the clock too, as they would in real life
        monkeypatch.setattr(
            discovery_module,
            "time",
            SimpleNamespace(
                time=lambda: time.time(), monotonic=lambda: real_monotonic() + self._passed
            ),
        )

    def now(self) -> datetime:
        return datetime.fromtimestamp(time.time())

    def advance(self, *, days: float = 0, hours: float = 0, seconds: float = 0) -> None:
        passed = days * DAY + hours * 3600 + seconds
        self._offset += passed
        self._passed += passed


@pytest.fixture(autouse=True)
def clock(monkeypatch: pytest.MonkeyPatch) -> Clock:
    return Clock(monkeypatch)


# Safety


@pytest.fixture(autouse=True)
def hermetic(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    """No settings, sign-in file or environment variable from this computer reaches a test."""
    import os

    for name in list(os.environ):
        if name.upper().startswith(("CADENCE_", "NAVIDROME_")):
            monkeypatch.delenv(name)
    home = tmp_path / "home"
    for name in ("APPDATA", "XDG_CONFIG_HOME", "HOME", "USERPROFILE"):
        monkeypatch.setenv(name, str(home))


@pytest.fixture(autouse=True)
def no_network(monkeypatch: pytest.MonkeyPatch):
    """Fail any test that reaches for the network, even if the code swallows the error."""
    reached: list[str] = []
    local = (None, "localhost", "127.0.0.1", "::1")
    real_lookup, real_connect = socket.getaddrinfo, socket.socket.connect

    def lookup(host, *args, **kwargs):
        if host not in local:
            reached.append(str(host))
            raise OSError(f"Tests must not look up {host}")
        return real_lookup(host, *args, **kwargs)

    def connect(sock, address):
        if isinstance(address, tuple) and address[0] not in local:
            reached.append(str(address[0]))
            raise OSError(f"Tests must not connect to {address[0]}")
        return real_connect(sock, address)

    async def refuse_async(self, request):
        reached.append(str(request.url.host))
        raise httpx.ConnectError("Tests must not use the network", request=request)

    def refuse(self, request):
        reached.append(str(request.url.host))
        raise httpx.ConnectError("Tests must not use the network", request=request)

    monkeypatch.setattr(socket, "getaddrinfo", lookup)
    monkeypatch.setattr(socket.socket, "connect", connect)
    monkeypatch.setattr(httpx.AsyncHTTPTransport, "handle_async_request", refuse_async)
    monkeypatch.setattr(httpx.HTTPTransport, "handle_request", refuse)
    yield reached
    assert not reached, f"The test reached for the network: {reached}"


class _NoWait:
    """``asyncio`` with pauses that don't take time."""

    def __getattr__(self, name: str) -> Any:
        return getattr(asyncio, name)

    async def sleep(self, delay: float, result: Any = None) -> Any:
        return await asyncio.sleep(0, result)


@pytest.fixture(autouse=True)
def quick_waits(monkeypatch: pytest.MonkeyPatch) -> None:
    for module in (saver_module, loudness_module, catalog_module):
        monkeypatch.setattr(module, "asyncio", _NoWait())
    monkeypatch.setattr(discovery_module, "_FACT_PAUSE_SEC", 0)
    # A page gives a partial answer after a few seconds, which a busy computer needs for everything
    monkeypatch.setattr(waiting_module, "PAGE_SEC", 60.0)


# The server under test


def make_settings(root: Path, **overrides: Any) -> Settings:
    (root / "music").mkdir(parents=True, exist_ok=True)
    values: dict[str, Any] = {
        "NAVIDROME_URL": NAVIDROME_URL,
        "CADENCE_DATA_DIR": root / "data",
        "CADENCE_MUSIC_DIR": root / "music",
        "CADENCE_SECRET_KEY": SECRET_KEY,
        "CADENCE_PROVIDER": "preview",
        "CADENCE_LOUDNESS": False,
    }
    return Settings(_env_file=None, **{**values, **overrides})


@pytest.fixture
def settings(tmp_path: Path) -> Settings:
    return make_settings(tmp_path)


@pytest.fixture
def navidrome(settings: Settings) -> FakeNavidromeClient:
    return FakeNavidromeClient(settings.cadence_music_dir)


@pytest.fixture
def catalog() -> FakeCatalogClient:
    return FakeCatalogClient()


@pytest.fixture
def provider(tmp_path: Path, audio_samples: dict[str, Path]) -> FakeProvider:
    return FakeProvider(tmp_path / "provider", audio_samples[".mp3"])


@pytest.fixture
def upstream(navidrome: FakeNavidromeClient, audio_samples: dict[str, Path]) -> FakeUpstream:
    return FakeUpstream(navidrome, audio_samples[".mp3"].read_bytes())


class ServiceFactory:
    """Builds services the way ``open_service`` does, with the fakes in place of the network."""

    def __init__(self, settings: Settings, navidrome, catalog, provider, upstream) -> None:
        self.settings = settings
        self.navidrome = navidrome
        self.catalog = catalog
        self.provider = provider
        self.upstream = upstream
        self.opened: list[CadenceService] = []

    async def __call__(self, **overrides: Any) -> CadenceService:
        settings = overrides.get("settings", self.settings)
        db = Database(settings.db_path)
        await db.connect()
        self.catalog.db = db
        service = CadenceService(
            settings=settings,
            db=db,
            navidrome=overrides.get("navidrome", self.navidrome),
            catalog=self.catalog,
            provider=overrides.get("provider", self.provider),
            http_client=httpx.AsyncClient(transport=httpx.MockTransport(self.upstream)),
            loudness=overrides.get("loudness"),
        )
        # The first Home is warmed in the background after a sign-in. Tests that want it call it.
        service.engine.warm_home = lambda username, password: None  # type: ignore[method-assign]
        self.opened.append(service)
        return service

    async def close(self, service: CadenceService) -> None:
        await service.aclose()
        await service.http.aclose()
        await service.db.close()


@pytest.fixture
async def make_service(settings, navidrome, catalog, provider, upstream):
    factory = ServiceFactory(settings, navidrome, catalog, provider, upstream)
    yield factory
    for service in factory.opened:
        await factory.close(service)


@pytest.fixture
async def service(make_service: ServiceFactory) -> CadenceService:
    return await make_service()


def attach(app: Any, service: CadenceService) -> None:
    app.state.service = service
    app.state.db = service.db
    app.state.settings = service.settings
    app.state.http_client = service.http


@pytest.fixture
def app(service: CadenceService):
    app = create_app(service.settings)
    attach(app, service)
    return app


@pytest.fixture
async def client(app):
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url=CADENCE_URL) as http:
        yield http


async def login(client: httpx.AsyncClient, who: Who = TESTER) -> dict[str, str]:
    """Sign in and return the headers that prove it."""
    answer = await client.post(
        "/api/v1/auth/login", json={"username": who.username, "password": who.password}
    )
    assert answer.status_code == 200, answer.text
    return {"Authorization": f"Bearer {answer.json()['token']}"}


@pytest.fixture
async def auth(client: httpx.AsyncClient) -> dict[str, str]:
    return await login(client)


@pytest.fixture
async def other_auth(client: httpx.AsyncClient) -> dict[str, str]:
    return await login(client, OTHER)


# Listening


def as_json(track: TrackDTO) -> dict[str, Any]:
    return track.model_dump(mode="json", exclude_none=True)


def event(track: TrackDTO, kind: str, **extra: Any) -> ListeningEventRequest:
    return ListeningEventRequest(track=track, event_type=kind, **extra)  # type: ignore[arg-type]


async def listen(
    service: CadenceService,
    track: TrackDTO,
    *,
    ago: float = 0,
    who: Who = TESTER,
    finished: bool = True,
    heard: float | None = None,
) -> None:
    """One play that ended ``ago`` seconds before now: a start and an ending, as players send."""
    length = track.duration_sec or 200
    listened = heard if heard is not None else (length if finished else 8)
    ended = int(time.time() - ago)
    started = ended - int(listened)
    hour = datetime.fromtimestamp(started).hour
    await service.record_events(
        who,
        [
            event(track, "play_start", duration_sec=length, occurred_at=started, local_hour=hour),
            event(
                track,
                "play_complete" if finished else "skip",
                duration_sec=length,
                listened_sec=listened,
                occurred_at=ended,
                local_hour=hour,
            ),
        ],
    )


async def history(service: CadenceService, *, who: Who = TESTER) -> None:
    """A believable few weeks: favourites, a skip and some songs the listener doesn't own."""
    nav = service.navidrome
    assert isinstance(nav, FakeNavidromeClient)
    for days in (2, 3, 4, 6, 9, 15):
        for ident in (song_id(0, 1), song_id(1, 1), song_id(2, 1)):
            await listen(service, nav.track(ident), ago=days * DAY, who=who)
    await listen(service, nav.track(song_id(4, 1)), ago=2 * DAY, who=who, finished=False)
    for days in (3, 5):
        await listen(
            service, catalog_track(NEW_ARTISTS[0], "Lantern Fields"), ago=days * DAY, who=who
        )


async def settle(service: CadenceService) -> None:
    """Wait for the background work a request started."""
    for _ in range(100):
        tasks = [
            *service.engine._background,
            *service.engine._shared._running.values(),
            *service._preparing.values(),
            *service.discography._running._running.values(),
        ]
        pending = [t for t in tasks if not t.done()]
        if not pending:
            return
        await asyncio.gather(*pending, return_exceptions=True)
    raise AssertionError("Background work never finished")


class FakeSongProgram:
    """The operator's program for similar songs, with invented answers that never change.

    ``told`` fixes the answer for one song. ``gate`` holds answers back until it is set and
    ``failing`` makes every run fail, like a program that is down.
    """

    def __init__(self, service: CadenceService) -> None:
        self.asked: list[dict[str, Any]] = []
        self.told: dict[str, list[tuple[str, str]]] = {}
        self.artists: dict[str, list[tuple[str, str]]] = {}
        self.gate: asyncio.Event | None = None
        self.failing = False
        self.catalog = service.catalog
        service.similar.script = "song-program"
        service.similar._run_program = self._run  # type: ignore[method-assign]

    async def _run(self, question: dict[str, Any]) -> dict[str, Any] | None:
        self.asked.append(question)
        if self.gate is not None:
            await self.gate.wait()
        if self.failing:
            return None
        if question["action"] == "similar":
            songs = self.songs_like(question["artist"], question["title"])
        else:
            songs = self.artists.get(question["artist"], [])
        return {"songs": [{"artist": artist, "title": title} for artist, title in songs]}

    def songs_like(self, artist: str, title: str) -> list[tuple[str, str]]:
        key = normalize_key(artist, title)
        if key in self.told:
            return self.told[key]
        # Three songs each by six artists, which ones depends on the seed
        start = number_of(key)
        near = [NEW_ARTISTS[(start + j * 7) % len(NEW_ARTISTS)] for j in range(6)]
        return [(a, self.catalog._fresh_titles(a)[n]) for n in range(3) for a in near]

    def seeds(self) -> list[tuple[str, str]]:
        """The songs it was asked about."""
        return [(q["artist"], q["title"]) for q in self.asked if q["action"] == "similar"]


@pytest.fixture
def program(service: CadenceService) -> FakeSongProgram:
    return FakeSongProgram(service)
