"""Builds a weighted listener taste profile from Navidrome library & playback history."""

import asyncio
from collections import Counter
from dataclasses import dataclass, field
from typing import Any

from cadence.clients.catalog import normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.models import AlbumCardDTO, SpeedDialItemDTO, TrackDTO

VIBE_PLAYLIST_RULES: dict[str, tuple[str, ...]] = {
    "Chill": ("chill", "soft", "late night", "jazz", "emotional", "acoustic"),
    "Energize": ("energize", "club", "pop", "heavy", "fast", "workout", "gym", "good mood"),
    "Focus": ("focus", "cinematic", "lofi", "ambient", "study", "instrumental"),
    "Late Night": ("late night", "chill", "soft", "r&b", "night", "jazz"),
    "Workout": ("energize", "heavy", "fast", "club", "rap", "workout", "gym"),
    "Rap & Street": ("rap", "street", "hip hop", "hip-hop", "trap", "drill"),
}

_EXCLUDED_VIBE_PLAYLIST_PARTS = (
    "liked",
    "saved",
    "on repeat",
    "unplayed",
    "rediscover",
    "new in navidrome",
    "episodes",
)

_SPEED_DIAL_PREFERRED_PLAYLISTS = (
    "on repeat",
    "chill",
    "energize",
    "rap & street",
    "liked music",
)

_SPEED_DIAL_NOISE_PARTS = ("1 hour", "gaming music")


@dataclass
class TasteProfile:
    top_artists: list[str] = field(default_factory=list)
    top_genres: list[str] = field(default_factory=list)
    library_keys: set[str] = field(default_factory=set)
    library_artists_lower: set[str] = field(default_factory=set)
    starred_tracks: list[TrackDTO] = field(default_factory=list)
    frequent_tracks: list[TrackDTO] = field(default_factory=list)
    recent_albums: list[AlbumCardDTO] = field(default_factory=list)
    newest_albums: list[AlbumCardDTO] = field(default_factory=list)
    frequent_albums: list[AlbumCardDTO] = field(default_factory=list)
    playlists: list[dict[str, Any]] = field(default_factory=list)
    speed_dial: list[SpeedDialItemDTO] = field(default_factory=list)
    random_pool: list[TrackDTO] = field(default_factory=list)
    vibe_tracks: dict[str, list[TrackDTO]] = field(default_factory=dict)
    vibe_track_ids: dict[str, set[str]] = field(default_factory=dict)
    vibe_artists: dict[str, list[str]] = field(default_factory=dict)
    vibe_playlists: dict[str, list[dict[str, Any]]] = field(default_factory=dict)


def _playlist_vibes(name: str) -> list[str]:
    low = name.strip().lower()
    if any(ex in low for ex in _EXCLUDED_VIBE_PLAYLIST_PARTS):
        return []
    return [
        vibe for vibe, keywords in VIBE_PLAYLIST_RULES.items() if any(kw in low for kw in keywords)
    ]


async def build_taste_profile(
    navidrome: NavidromeClient,
    username: str,
    password: str,
) -> TasteProfile:
    """Aggregate Navidrome signals into a TasteProfile with bounded concurrency."""
    starred_task = navidrome.get_starred(username, password)
    recent_task = navidrome.get_album_list(username, password, "recent", size=14)
    frequent_task = navidrome.get_album_list(username, password, "frequent", size=14)
    newest_task = navidrome.get_album_list(username, password, "newest", size=14)
    playlists_task = navidrome.get_playlists(username, password)
    random_task = navidrome.get_random_songs(username, password, size=60)
    all_songs_task = navidrome.get_all_library_songs(username, password)

    (
        starred,
        recent_albs,
        freq_albs,
        newest_albs,
        playlists,
        random_songs,
        all_library_songs,
    ) = await asyncio.gather(
        starred_task,
        recent_task,
        frequent_task,
        newest_task,
        playlists_task,
        random_task,
        all_songs_task,
    )

    artist_scores: Counter[str] = Counter()
    genre_scores: Counter[str] = Counter()
    library_keys: set[str] = set()
    library_artists_lower: set[str] = set()

    for song in all_library_songs:
        title = str(song.get("title") or "").strip()
        artist = str(song.get("artist") or "").strip()
        if title and artist:
            library_keys.add(normalize_key(artist, title))
            library_artists_lower.add(artist.lower())

    starred_songs = [
        navidrome.song_to_dto(s, reason="From your Liked songs")
        for s in (starred.get("song") or [])
    ]
    random_pool = [navidrome.song_to_dto(s) for s in random_songs]

    for track in starred_songs:
        library_keys.add(normalize_key(track.artist, track.title))
        library_artists_lower.add(track.artist.strip().lower())
        artist_scores[track.artist] += 4
        if track.genre:
            genre_scores[track.genre] += 3

    for track in random_pool:
        library_keys.add(normalize_key(track.artist, track.title))
        library_artists_lower.add(track.artist.strip().lower())
        artist_scores[track.artist] += 1
        if track.genre:
            genre_scores[track.genre] += 1

    # Prepare Wave 2a (top frequent albums) & Wave 2b (vibe playlists) to run concurrently
    freq_detail_tasks = [
        navidrome.get_album(username, password, str(alb["id"])) for alb in freq_albs[:5]
    ]
    vibe_candidates: list[tuple[dict[str, Any], list[str]]] = []
    vibe_playlists: dict[str, list[dict[str, Any]]] = {}
    for pl in playlists:
        pid = str(pl.get("id", ""))
        song_count = int(pl.get("songCount") or 0)
        name = str(pl.get("name") or "")
        matched_vibes = _playlist_vibes(name)
        if not pid or song_count <= 0 or not matched_vibes:
            continue
        for v in matched_vibes:
            vibe_playlists.setdefault(v, []).append(pl)
        if len(vibe_candidates) < 6:
            vibe_candidates.append((pl, matched_vibes))

    pl_detail_tasks = [
        navidrome.get_playlist(username, password, str(pl["id"])) for pl, _ in vibe_candidates
    ]

    freq_details, pl_details = await asyncio.gather(
        asyncio.gather(*freq_detail_tasks, return_exceptions=True),
        asyncio.gather(*pl_detail_tasks, return_exceptions=True),
    )

    # Populate songs from top frequent albums to seed heavy-rotation tracks
    frequent_tracks: list[TrackDTO] = []
    for alb_data in freq_details:
        if isinstance(alb_data, BaseException):
            continue
        for song in alb_data.get("song") or []:
            dto = navidrome.song_to_dto(song, reason="Heavy rotation")
            frequent_tracks.append(dto)
            library_keys.add(normalize_key(dto.artist, dto.title))
            library_artists_lower.add(dto.artist.strip().lower())
            artist_scores[dto.artist] += 3
            if dto.genre:
                genre_scores[dto.genre] += 2

    # Populate playlist-backed vibes from concurrent results
    vibe_tracks_raw: dict[str, list[TrackDTO]] = {}
    vibe_track_ids: dict[str, set[str]] = {}
    vibe_artist_counts: dict[str, Counter[str]] = {}

    for (pl, matched_vibes), detail in zip(vibe_candidates, pl_details, strict=False):
        if isinstance(detail, BaseException):
            continue
        pl_name = str(pl.get("name") or "Playlist")
        for song in detail.get("entry") or []:
            dto = navidrome.song_to_dto(song, reason=f"From {pl_name}")
            library_keys.add(normalize_key(dto.artist, dto.title))
            library_artists_lower.add(dto.artist.strip().lower())
            for vibe in matched_vibes:
                vibe_tracks_raw.setdefault(vibe, []).append(dto)
                vibe_track_ids.setdefault(vibe, set()).add(dto.id)
                vibe_artist_counts.setdefault(vibe, Counter())[dto.artist] += 1

    vibe_tracks: dict[str, list[TrackDTO]] = {}
    for vibe, rows in vibe_tracks_raw.items():
        seen_ids: set[str] = set()
        deduped_rows: list[TrackDTO] = []
        for row in rows:
            if row.id in seen_ids:
                continue
            seen_ids.add(row.id)
            deduped_rows.append(row)
        vibe_tracks[vibe] = deduped_rows

    vibe_artists: dict[str, list[str]] = {
        vibe: [name for name, _ in counts.most_common(10)]
        for vibe, counts in vibe_artist_counts.items()
    }

    recent_cards = [navidrome.album_to_dto(a) for a in recent_albs]
    newest_cards = [navidrome.album_to_dto(a) for a in newest_albs]
    freq_cards = [navidrome.album_to_dto(a) for a in freq_albs]

    for card in recent_cards + freq_cards:
        if card.artist:
            artist_scores[card.artist] += 2
            library_artists_lower.add(card.artist.strip().lower())

    speed_dial: list[SpeedDialItemDTO] = []
    seen_dial: set[str] = set()

    # Include up to 3 top curated/smart playlists in Speed Dial for accuracy
    def _pl_rank(pl: dict[str, Any]) -> tuple[int, int]:
        low = str(pl.get("name") or "").strip().lower()
        for idx, pref in enumerate(_SPEED_DIAL_PREFERRED_PLAYLISTS):
            if pref in low:
                return (idx, -int(pl.get("songCount") or 0))
        return (len(_SPEED_DIAL_PREFERRED_PLAYLISTS), -int(pl.get("songCount") or 0))

    sorted_pls = [p for p in sorted(playlists, key=_pl_rank) if int(p.get("songCount") or 0) > 0]
    for pl in sorted_pls[:3]:
        pid = str(pl.get("id", ""))
        key = f"playlist:{pid}"
        if not pid or key in seen_dial:
            continue
        seen_dial.add(key)
        cover = pl.get("coverArt") or pid
        speed_dial.append(
            SpeedDialItemDTO(
                id=key,
                kind="playlist",
                title=str(pl.get("name") or "Playlist"),
                subtitle=f"{int(pl.get('songCount') or 0)} tracks",
                artwork_url=f"/api/v1/artwork/{cover}",
                target_id=pid,
            )
        )

    # Prefer frequent & clean recent albums with max 1 album per artist for diversity
    seen_artists: set[str] = set()
    candidate_albums = freq_cards + recent_cards + newest_cards
    for allow_noise in (False, True):
        for card in candidate_albums:
            if len(speed_dial) >= 9:
                break
            key = f"album:{card.id}"
            if key in seen_dial:
                continue
            if not allow_noise and any(np in card.title.lower() for np in _SPEED_DIAL_NOISE_PARTS):
                continue
            art_key = card.artist.strip().lower()
            if not allow_noise and art_key in seen_artists:
                continue
            seen_dial.add(key)
            if art_key:
                seen_artists.add(art_key)
            speed_dial.append(
                SpeedDialItemDTO(
                    id=key,
                    kind="album",
                    title=card.title,
                    subtitle=card.artist,
                    artwork_url=card.artwork_url,
                    target_id=card.id,
                )
            )
        if len(speed_dial) >= 9:
            break

    if len(speed_dial) < 9:
        for pl in sorted_pls[3:]:
            pid = str(pl.get("id", ""))
            key = f"playlist:{pid}"
            if not pid or key in seen_dial:
                continue
            seen_dial.add(key)
            cover = pl.get("coverArt") or pid
            speed_dial.append(
                SpeedDialItemDTO(
                    id=key,
                    kind="playlist",
                    title=str(pl.get("name") or "Playlist"),
                    subtitle=f"{int(pl.get('songCount') or 0)} tracks",
                    artwork_url=f"/api/v1/artwork/{cover}",
                    target_id=pid,
                )
            )
            if len(speed_dial) >= 9:
                break

    return TasteProfile(
        top_artists=[name for name, _ in artist_scores.most_common(12)],
        top_genres=[g for g, _ in genre_scores.most_common(8)],
        library_keys=library_keys,
        library_artists_lower=library_artists_lower,
        starred_tracks=starred_songs,
        frequent_tracks=frequent_tracks,
        recent_albums=recent_cards,
        newest_albums=newest_cards,
        frequent_albums=freq_cards,
        playlists=playlists,
        speed_dial=speed_dial,
        random_pool=random_pool,
        vibe_tracks=vibe_tracks,
        vibe_track_ids=vibe_track_ids,
        vibe_artists=vibe_artists,
        vibe_playlists=vibe_playlists,
    )
