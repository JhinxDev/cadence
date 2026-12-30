"""The shelves on Home and the ideas on the Search screen."""

import random
from collections import Counter
from typing import Any

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.engine.analytics import explain, plural
from cadence.engine.candidates import DiscoveryPool
from cadence.engine.mixes import (
    FAMILIAR_SHARE,
    discoveries,
    favourites,
    forgotten,
    replayed,
)
from cadence.engine.sequence import blend
from cadence.engine.taste import MOOD_GENRES, TasteProfile, is_vibe
from cadence.models import (
    AlbumCardDTO,
    ArtistCardDTO,
    SearchHomeResponse,
    SmartSearchItemDTO,
    SpeedDialItemDTO,
    TrackDTO,
)

DIAL_SIZE = 18
PICKS_SIZE = 16


def quick_picks(
    profile: TasteProfile, pool: DiscoveryPool, mood: str, rng: random.Random
) -> list[TrackDTO]:
    fresh = discoveries(profile, pool, rng)
    known = favourites(profile, profile.mood_songs(mood), rng)
    share = 0.0 if mood == "Discover" else FAMILIAR_SHARE["balanced"]
    return blend(known, fresh, first_share=share, limit=PICKS_SIZE + 8, max_per_artist=2)


def _track_tile(track: TrackDTO, badge: str, reason: str) -> SpeedDialItemDTO:
    return SpeedDialItemDTO(
        id=f"track:{track.id}",
        kind="track",
        title=track.title,
        subtitle=track.artist,
        artwork_url=track.artwork_url,
        target_id=track.id,
        tracks=[track],
        badge=badge,
        reason=reason,
    )


def _album_tile(card: AlbumCardDTO, badge: str, reason: str) -> SpeedDialItemDTO:
    return SpeedDialItemDTO(
        id=f"album:{card.id}",
        kind="album",
        title=card.title,
        subtitle=card.artist,
        artwork_url=card.artwork_url,
        target_id=card.id,
        badge=badge,
        reason=reason,
    )


def _playlist_tile(playlist: dict[str, Any], reason: str) -> SpeedDialItemDTO:
    playlist_id = str(playlist["id"])
    return SpeedDialItemDTO(
        id=f"playlist:{playlist_id}",
        kind="playlist",
        title=str(playlist.get("name") or "Playlist"),
        subtitle=plural(int(playlist.get("songCount") or 0), "track"),
        artwork_url=f"/api/v1/artwork/{playlist.get('coverArt') or playlist_id}",
        target_id=playlist_id,
        badge="PLAYLIST",
        reason=reason,
    )


def speed_dial(
    profile: TasteProfile, pool: DiscoveryPool, mood: str, rng: random.Random
) -> list[SpeedDialItemDTO]:
    """Shortcuts for right now: what fits this part of the day, playlists, albums, old likes."""
    analytics = profile.analytics
    if mood == "Discover":
        new = discoveries(profile, pool, rng, limit=DIAL_SIZE)
        return [_track_tile(t, "NEW TO YOU", t.reason or "New to you") for t in new]

    def suits_now(track: TrackDTO) -> float:
        artist = analytics.artist_affinity(track.artist)
        return 2.0 * min(4, artist.buckets[analytics.time_bucket]) if artist else 0.0

    songs = profile.mood_songs(mood)
    tracks = [
        _track_tile(t, analytics.time_label.upper(), "Fits what you play around now")
        for t in favourites(profile, songs, rng, extra=suits_now)[:30]
    ]
    repeats = [
        _track_tile(profile.present(t), "ON REPEAT", "You play this a lot")
        for t in replayed(profile, mood)[:12]
    ]
    rng.shuffle(repeats)
    old_likes = [
        _track_tile(t, "REDISCOVER", "You liked it a while ago")
        for t in forgotten(profile, mood, rng)[:8]
    ]
    owned_playlists = (
        profile.library.vibe_playlists.get(mood, []) if is_vibe(mood) else profile.library.playlists
    )
    playlists = [
        _playlist_tile(p, "Your playlist")
        for p in owned_playlists
        if int(p.get("songCount") or 0) > 0 and not str(p.get("name")).startswith("Cadence ·")
    ]
    albums: list[SpeedDialItemDTO] = []
    if not is_vibe(mood):
        for card in visible_albums(
            profile, [*profile.library.recent_albums, *profile.library.frequent_albums]
        ):
            if card.song_count >= 3:
                albums.append(_album_tile(card, "ALBUM", "You played it recently"))

    # One page is nine tiles, so each page gets a bit of everything
    pattern = (repeats, playlists, tracks, tracks, albums, old_likes, tracks, playlists, repeats)
    tiles: list[SpeedDialItemDTO] = []
    seen: set[str] = set()
    artists: Counter[str] = Counter()

    def place(source: list[SpeedDialItemDTO], per_artist: int) -> bool:
        while source:
            tile = source.pop(0)
            artist = artist_key(lead_artist(tile.subtitle)) if tile.kind != "playlist" else ""
            if tile.id in seen or (artist and artists[artist] >= per_artist):
                continue
            seen.add(tile.id)
            if artist:
                artists[artist] += 1
            tiles.append(tile)
            return True
        return False

    for _ in range(2):
        for source in pattern:
            place(source, 1) or place(tracks, 1)
    leftovers = [
        _track_tile(t, "FOR YOU", "From your library") for t in favourites(profile, songs, rng)
    ]
    while len(tiles) < DIAL_SIZE and place(leftovers, 2):
        pass
    return tiles[:DIAL_SIZE]


def visible_albums(profile: TasteProfile, albums: list[AlbumCardDTO]) -> list[AlbumCardDTO]:
    return [a for a in albums if not profile.blocks_artist(a.artist)]


def refresh_tiles(items: list[SpeedDialItemDTO], profile: TasteProfile) -> list[SpeedDialItemDTO]:
    """Stored tiles with today's likes, without what is gone or hidden."""
    playlists = {str(p.get("id")) for p in profile.library.playlists}
    out: list[SpeedDialItemDTO] = []
    for item in items:
        if item.kind == "playlist" and item.target_id not in playlists:
            continue
        if item.kind == "album" and profile.blocks_artist(item.subtitle):
            continue
        if item.kind == "track":
            tracks = [profile.present(t) for t in profile.playable(item.tracks)]
            if not tracks:
                continue
            item = item.model_copy(update={"tracks": tracks, "target_id": tracks[0].id})
        out.append(item)
    return out


def refresh_picks(tracks: list[TrackDTO], profile: TasteProfile) -> list[TrackDTO]:
    return [explain(profile.present(t), profile.analytics) for t in profile.playable(tracks)][
        :PICKS_SIZE
    ]


def worth_saving(profile: TasteProfile, limit: int = 12) -> list[TrackDTO]:
    """Songs the listener finished more than once and doesn't own yet."""
    return [
        profile.present(t)
        for t in profile.playable(profile.analytics.worth_saving)
        if normalize_key(t.artist, t.title) not in profile.library.by_key
    ][:limit]


def recommended_artists(profile: TasteProfile, pool: DiscoveryPool) -> list[ArtistCardDTO]:
    return [
        a
        for a in pool.artists
        if artist_key(a.name) not in profile.blocked_artists and not profile.knows_artist(a.name)
    ][:12]


def search_home(
    profile: TasteProfile, pool: DiscoveryPool, recent: list[dict[str, Any]]
) -> SearchHomeResponse:
    analytics = profile.analytics
    artists: list[ArtistCardDTO] = []
    for index, name in enumerate(profile.top_artists[:4]):
        stat = analytics.artist_stats.get(artist_key(name))
        plays = stat.plays_7d if stat else 0
        fact = profile.facts.get(artist_key(name)) or {}
        artists.append(
            ArtistCardDTO(
                id=f"search-art-{index}",
                name=name,
                reason=f"{plural(plays, 'play')} this week" if plays else "One of your favourites",
                artwork_url=fact.get("picture_url")
                or profile.library.artwork.get(artist_key(name)),
                in_library=profile.library.owns_artist(name),
                seed_artist=name,
            )
        )
    artists += recommended_artists(profile, pool)[:3]

    suggestions = [
        SmartSearchItemDTO(
            id=f"sugg-track-{track.id}",
            kind="track",
            title=track.title,
            subtitle=track.artist,
            query=f"{lead_artist(track.artist)} {track.title}",
            artwork_url=track.artwork_url,
            icon_name="clock",
            badge="RECENT",
            track=profile.present(track),
            artist_name=track.artist,
        )
        for track in profile.playable(analytics.recent_tracks)[:3]
    ] + [
        SmartSearchItemDTO(
            id=f"sugg-art-{card.id}",
            kind="artist",
            title=card.name,
            subtitle=card.reason,
            query=card.name,
            artwork_url=card.artwork_url,
            icon_name="music",
            badge="ARTIST" if card.in_library else "NEW TO YOU",
            artist_name=card.name,
        )
        for card in artists[:3]
    ]

    covers: dict[str, str] = {}
    for song in profile.playable([*analytics.recent_tracks, *profile.library.starred]):
        for genre in profile.genres_of(song)[:1]:
            if song.artwork_url:
                covers.setdefault(genre, song.artwork_url)
    tiles = [
        SmartSearchItemDTO(
            id=f"tile-{mood.lower().replace(' ', '-').replace('&', 'and')}",
            kind="vibe",
            title=mood,
            subtitle=subtitle,
            query=mood,
            artwork_url=next(
                (t.artwork_url for t in profile.mood_songs(mood)[:20] if t.artwork_url), None
            ),
            icon_name=icon,
            accent_hex=accent,
        )
        for mood, subtitle, icon, accent in (
            ("Discover", "Artists you don't know yet", "compass", "#A855F7"),
            ("Chill", "Slow and soft", "headphones", "#3B82F6"),
            ("Energize", "Loud and fast", "bolt", "#F97316"),
            ("Focus", "Few or no words", "sparkles", "#14B8A6"),
        )
        if mood not in MOOD_GENRES or profile.mood_songs(mood)
    ] + [
        SmartSearchItemDTO(
            id=f"tile-genre-{genre.lower().replace(' ', '-').replace('&', 'and')}",
            kind="genre",
            title=genre,
            subtitle="A genre you play a lot",
            query=genre,
            artwork_url=covers.get(genre),
            icon_name="flame",
            accent_hex="#7C3AED",
        )
        for genre in profile.top_genres[:4]
    ]

    return SearchHomeResponse(
        recent_searches=[
            SmartSearchItemDTO(
                id=f"recent-{row['id']}",
                kind="recent",
                title=row["query"],
                subtitle=row.get("subtitle") or "Recent search",
                query=row["query"],
                artwork_url=row.get("artwork_url"),
                icon_name="clock",
            )
            for row in recent
        ],
        for_you_artists=artists,
        suggested_queries=suggestions,
        vibe_tiles=tiles,
    )
