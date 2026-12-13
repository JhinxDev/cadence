"""Builds a weighted listener taste profile from Navidrome library & live listening telemetry."""

import asyncio
import random
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

from cadence.clients.catalog import normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.db import Database
from cadence.engine.analytics import UserAnalytics, build_user_analytics, resolve_time_bucket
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
    artist_artwork_map: dict[str, str] = field(default_factory=dict)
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
    analytics: UserAnalytics | None = None


def _playlist_vibes(name: str) -> list[str]:
    low = name.strip().lower()
    if any(ex in low for ex in _EXCLUDED_VIBE_PLAYLIST_PARTS):
        return []
    return [
        vibe for vibe, keywords in VIBE_PLAYLIST_RULES.items() if any(kw in low for kw in keywords)
    ]


def _rotate_candidates(items: list[Any], seed: int, keep_first: int = 1) -> list[Any]:
    """Gently rotate secondary items by hour/event seed so Speed Dial stays fresh."""
    if len(items) <= keep_first + 1:
        return list(items)
    head = list(items[:keep_first])
    tail = list(items[keep_first:])
    rng = random.Random(seed)
    rng.shuffle(tail)
    return head + tail


def _build_all_mood_speed_dial(
    *,
    analytics: UserAnalytics,
    playlists: list[dict[str, Any]],
    recent_cards: list[AlbumCardDTO],
    freq_cards: list[AlbumCardDTO],
    newest_cards: list[AlbumCardDTO],
    starred_songs: list[TrackDTO],
    frequent_tracks: list[TrackDTO],
    local_hour: int | None,
) -> list[SpeedDialItemDTO]:
    """Assemble up to 18 live-adaptive Speed Dial tiles across 2 pages."""
    hour = local_hour % 24 if local_hour is not None else datetime.now().hour
    seed_base = hour + analytics.last_event_id * 7

    dial: list[SpeedDialItemDTO] = []
    seen_targets: set[str] = set()
    seen_track_keys: set[str] = set()
    artist_counts: Counter[str] = Counter()

    def add_track_item(
        track: TrackDTO,
        *,
        badge: str,
        reason: str,
        max_per_artist: int = 1,
    ) -> bool:
        tkey = normalize_key(track.artist, track.title)
        item_id = f"track:{track.id}"
        art_low = track.artist.strip().lower()
        if tkey in analytics.skipped_keys_recent:
            return False
        if item_id in seen_targets or (tkey and tkey in seen_track_keys):
            return False
        if art_low and artist_counts[art_low] >= max_per_artist:
            return False
        seen_targets.add(item_id)
        if tkey:
            seen_track_keys.add(tkey)
        if art_low:
            artist_counts[art_low] += 1
        dial.append(
            SpeedDialItemDTO(
                id=item_id,
                kind="track",
                title=track.title,
                subtitle=track.artist,
                artwork_url=track.artwork_url,
                target_id=track.id,
                tracks=[track],
                badge=badge,
                reason=reason,
            )
        )
        return True

    def add_album_item(
        card: AlbumCardDTO,
        *,
        badge: str,
        reason: str,
        max_per_artist: int = 1,
        allow_noise: bool = False,
    ) -> bool:
        if not allow_noise and any(np in card.title.lower() for np in _SPEED_DIAL_NOISE_PARTS):
            return False
        item_id = f"album:{card.id}"
        art_low = card.artist.strip().lower()
        if item_id in seen_targets:
            return False
        if art_low and artist_counts[art_low] >= max_per_artist:
            return False
        seen_targets.add(item_id)
        if art_low:
            artist_counts[art_low] += 1
        dial.append(
            SpeedDialItemDTO(
                id=item_id,
                kind="album",
                title=card.title,
                subtitle=card.artist,
                artwork_url=card.artwork_url,
                target_id=card.id,
                badge=badge,
                reason=reason,
            )
        )
        return True

    def add_playlist_item(pl: dict[str, Any], *, badge: str, reason: str) -> bool:
        pid = str(pl.get("id", ""))
        item_id = f"playlist:{pid}"
        if not pid or item_id in seen_targets:
            return False
        seen_targets.add(item_id)
        cover = pl.get("coverArt") or pid
        dial.append(
            SpeedDialItemDTO(
                id=item_id,
                kind="playlist",
                title=str(pl.get("name") or "Playlist"),
                subtitle=f"{int(pl.get('songCount') or 0)} tracks",
                artwork_url=f"/api/v1/artwork/{cover}",
                target_id=pid,
                badge=badge,
                reason=reason,
            )
        )
        return True

    def _pl_rank(pl: dict[str, Any]) -> tuple[int, int]:
        low = str(pl.get("name") or "").strip().lower()
        for idx, pref in enumerate(_SPEED_DIAL_PREFERRED_PLAYLISTS):
            if pref in low:
                return (idx, -int(pl.get("songCount") or 0))
        return (len(_SPEED_DIAL_PREFERRED_PLAYLISTS), -int(pl.get("songCount") or 0))

    sorted_pls = [p for p in sorted(playlists, key=_pl_rank) if int(p.get("songCount") or 0) > 0]

    # Slot 1-3: Recent live listening & jump back in
    for track in analytics.recent_tracks[:3]:
        if len(dial) >= 3:
            break
        add_track_item(track, badge="RECENT", reason="Just played", max_per_artist=1)

    for card in recent_cards:
        if len(dial) >= 3:
            break
        add_album_item(card, badge="RECENT", reason="Recently played")

    # Slot 4-6: Always go back to (top playlist + heavy rotation tracks/albums)
    if sorted_pls and len(dial) < 6:
        add_playlist_item(sorted_pls[0], badge="ON REPEAT", reason="Your staple rotation")

    repeat_tracks = sorted(
        analytics.top_track_dtos + frequent_tracks + starred_songs,
        key=lambda t: (t.play_count or 0, 1 if t.is_starred else 0),
        reverse=True,
    )
    for track in _rotate_candidates(repeat_tracks, seed_base + 1, keep_first=2):
        if len(dial) >= 6:
            break
        plays = track.play_count or 0
        reason = f"Replayed {plays}x" if plays >= 2 else "Always in rotation"
        add_track_item(track, badge="ON REPEAT", reason=reason, max_per_artist=1)

    for card in _rotate_candidates(freq_cards, seed_base + 2, keep_first=1):
        if len(dial) >= 6:
            break
        add_album_item(card, badge="ON REPEAT", reason="Frequent album")

    # Slot 7-9: Time-of-day adaptive & second playlist
    time_badge = analytics.time_label.upper()
    time_matched = [
        t
        for t in starred_songs + frequent_tracks
        if (
            (aff := analytics.artist_affinity(t.artist)) is not None
            and aff.time_bucket_hits.get(analytics.time_bucket, 0) > 0
        )
    ]
    for track in _rotate_candidates(time_matched, seed_base + 3, keep_first=1):
        if len(dial) >= 8:
            break
        add_track_item(
            track,
            badge=time_badge,
            reason=f"Fits your {analytics.time_label.lower()} listening",
            max_per_artist=1,
        )

    if len(sorted_pls) > 1 and len(dial) < 9:
        add_playlist_item(
            sorted_pls[1],
            badge=time_badge,
            reason=f"Curated for {analytics.time_label.lower()}",
        )

    for card in _rotate_candidates(recent_cards + freq_cards + newest_cards, seed_base + 4):
        if len(dial) >= 9:
            break
        add_album_item(card, badge="FOR YOU", reason="Tailored pick")

    # Page 2 (Slots 10-18): Deeper rotation, forgotten favorites & fresh additions
    for track in _rotate_candidates(list(reversed(starred_songs)), seed_base + 5, keep_first=1):
        if len(dial) >= 12:
            break
        add_track_item(track, badge="REDISCOVER", reason="Liked favorite", max_per_artist=2)

    for card in _rotate_candidates(newest_cards + freq_cards + recent_cards, seed_base + 6):
        if len(dial) >= 16:
            break
        badge = "FRESH" if card in newest_cards else "ROTATION"
        reason = "Recently added" if card in newest_cards else "From your library"
        add_album_item(card, badge=badge, reason=reason, max_per_artist=2)

    for pl in sorted_pls[2:]:
        if len(dial) >= 18:
            break
        add_playlist_item(pl, badge="PLAYLIST", reason="Your playlist")

    if len(dial) < 18:
        for card in freq_cards + recent_cards + newest_cards:
            if len(dial) >= 18:
                break
            add_album_item(
                card,
                badge="LIBRARY",
                reason="In your collection",
                max_per_artist=3,
                allow_noise=True,
            )

    if len(dial) < 18:
        for track in starred_songs + frequent_tracks:
            if len(dial) >= 18:
                break
            add_track_item(track, badge="PICK", reason="From your library", max_per_artist=3)

    return dial[:18]


async def build_taste_profile(
    navidrome: NavidromeClient,
    username: str,
    password: str,
    *,
    db: Database | None = None,
    local_hour: int | None = None,
) -> TasteProfile:
    """Aggregate Navidrome signals + live SQLite events into an adaptive TasteProfile."""
    starred_task = navidrome.get_starred(username, password)
    recent_task = navidrome.get_album_list(username, password, "recent", size=14)
    frequent_task = navidrome.get_album_list(username, password, "frequent", size=14)
    newest_task = navidrome.get_album_list(username, password, "newest", size=14)
    playlists_task = navidrome.get_playlists(username, password)
    random_task = navidrome.get_random_songs(username, password, size=60)
    all_songs_task = navidrome.get_all_library_songs(username, password)
    events_task = db.get_listening_events(username, limit=800) if db is not None else None

    async def _no_events() -> list[dict[str, Any]]:
        return []

    (
        starred,
        recent_albs,
        freq_albs,
        newest_albs,
        playlists,
        random_songs,
        all_library_songs,
        events,
    ) = await asyncio.gather(
        starred_task,
        recent_task,
        frequent_task,
        newest_task,
        playlists_task,
        random_task,
        all_songs_task,
        events_task or _no_events(),
    )

    artist_scores: Counter[str] = Counter()
    genre_scores: Counter[str] = Counter()
    library_keys: set[str] = set()
    library_artists_lower: set[str] = set()
    artist_artwork_map: dict[str, str] = {}

    for song in all_library_songs:
        title = str(song.get("title") or "").strip()
        artist = str(song.get("artist") or "").strip()
        if title and artist:
            library_keys.add(normalize_key(artist, title))
            art_low = artist.lower()
            library_artists_lower.add(art_low)
            cover_id = song.get("coverArt") or song.get("id")
            if cover_id and art_low not in artist_artwork_map:
                artist_artwork_map[art_low] = f"/api/v1/artwork/{cover_id}"
            plays = int(song.get("playCount") or 0)
            if plays > 0:
                artist_scores[artist] += min(plays, 25)
                if song.get("genre"):
                    genre_scores[str(song["genre"])] += min(plays, 12)

    analytics = build_user_analytics(
        events,
        library_songs=all_library_songs,
        library_keys=library_keys,
        local_hour=local_hour,
    )
    for aff in analytics.artist_stats.values():
        if aff.score > 0:
            artist_scores[aff.name] += max(1, int(round(aff.score)))
        if aff.artwork_url and aff.name.lower() not in artist_artwork_map:
            artist_artwork_map[aff.name.lower()] = aff.artwork_url
    for genre, g_score in analytics.genre_scores.items():
        genre_scores[genre] += g_score

    starred_songs = [
        navidrome.song_to_dto(s, reason="From your Liked songs")
        for s in (starred.get("song") or [])
    ]
    random_pool = [navidrome.song_to_dto(s) for s in random_songs]

    for track in starred_songs:
        library_keys.add(normalize_key(track.artist, track.title))
        art_low = track.artist.strip().lower()
        library_artists_lower.add(art_low)
        if track.artwork_url and art_low not in artist_artwork_map:
            artist_artwork_map[art_low] = track.artwork_url
        artist_scores[track.artist] += 4
        if track.genre:
            genre_scores[track.genre] += 3

    for track in random_pool:
        library_keys.add(normalize_key(track.artist, track.title))
        art_low = track.artist.strip().lower()
        library_artists_lower.add(art_low)
        if track.artwork_url and art_low not in artist_artwork_map:
            artist_artwork_map[art_low] = track.artwork_url
        artist_scores[track.artist] += 1
        if track.genre:
            genre_scores[track.genre] += 1

    # Wave 2a (top frequent albums) & Wave 2b (vibe playlists) concurrently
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

    frequent_tracks: list[TrackDTO] = []
    for alb_data in freq_details:
        if isinstance(alb_data, BaseException):
            continue
        for song in alb_data.get("song") or []:
            dto = navidrome.song_to_dto(song, reason="Heavy rotation")
            frequent_tracks.append(dto)
            library_keys.add(normalize_key(dto.artist, dto.title))
            art_low = dto.artist.strip().lower()
            library_artists_lower.add(art_low)
            if dto.artwork_url and art_low not in artist_artwork_map:
                artist_artwork_map[art_low] = dto.artwork_url
            artist_scores[dto.artist] += 3
            if dto.genre:
                genre_scores[dto.genre] += 2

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

    for card in recent_cards + freq_cards + newest_cards:
        if card.artist:
            art_low = card.artist.strip().lower()
            library_artists_lower.add(art_low)
            if card.artwork_url and art_low not in artist_artwork_map:
                artist_artwork_map[art_low] = card.artwork_url
            if card in recent_cards or card in freq_cards:
                artist_scores[card.artist] += 2

    if local_hour is None:
        _bucket_key, _bucket_label, _ = resolve_time_bucket(None)

    speed_dial = _build_all_mood_speed_dial(
        analytics=analytics,
        playlists=playlists,
        recent_cards=recent_cards,
        freq_cards=freq_cards,
        newest_cards=newest_cards,
        starred_songs=starred_songs,
        frequent_tracks=frequent_tracks,
        local_hour=local_hour,
    )

    return TasteProfile(
        top_artists=[name for name, _ in artist_scores.most_common(12)],
        top_genres=[g for g, _ in genre_scores.most_common(8)],
        library_keys=library_keys,
        library_artists_lower=library_artists_lower,
        artist_artwork_map=artist_artwork_map,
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
        analytics=analytics,
    )
