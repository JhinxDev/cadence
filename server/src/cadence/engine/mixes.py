"""The mixes made for one listener. Each keeps the same songs all day."""

import random
from collections.abc import Callable
from dataclasses import dataclass, field

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.engine.analytics import explain, freshness_penalty, track_affinity_score
from cadence.engine.candidates import NEW_ARTIST_SHARE, DiscoveryPool, is_fresh, unique
from cadence.engine.sequence import blend, ranked
from cadence.engine.taste import TasteProfile, is_vibe
from cadence.models import MixCardDTO, MixDetailResponse, MixStyle, RadioMode, TrackDTO

MIX_STYLES: tuple[MixStyle, ...] = ("natural", "deep_cuts", "upbeat", "chill")
MIX_LENGTH = 40

# Share of songs the listener already knows in each mode
FAMILIAR_SHARE: dict[RadioMode, float] = {"familiar": 0.8, "balanced": 0.5, "discover": 0.0}

_CORE_MIXES: dict[str, tuple[str, str, str]] = {
    "supermix": ("My Supermix", "#7C3AED", "FOR YOU"),
    "discover-mix": ("Discover Mix", "#A855F7", "NEW TO YOU"),
    "replay-mix": ("Replay Mix", "#F59E0B", "ON REPEAT"),
    "new-releases": ("New Release Mix", "#EC4899", "JUST OUT"),
    "forgotten-favorites": ("Forgotten Favorites", "#14B8A6", "REDISCOVER"),
}
_TIME_TITLES = {
    "morning": "Morning Mix",
    "afternoon": "Afternoon Mix",
    "evening": "Evening Mix",
    "late_night": "Late Night Mix",
}
_ARTIST_ACCENTS = ("#8B5CF6", "#3B82F6", "#14B8A6")
_GENRE_ACCENTS = ("#6366F1", "#D946EF", "#0EA5E9")
ARTIST_MIXES = 3
GENRE_MIXES = 3


def normalize_style(style: str | None) -> MixStyle:
    wanted = (style or "").strip().lower()
    return next((s for s in MIX_STYLES if s == wanted), "natural")


def default_mode(mix_id: str) -> RadioMode:
    if mix_id in ("discover-mix", "new-releases"):
        return "discover"
    if mix_id in ("replay-mix", "forgotten-favorites"):
        return "familiar"
    return "balanced"


def genre_slug(genre: str) -> str:
    return normalize_key("", genre).removeprefix("::").replace(" ", "-")


def mix_order(mood: str, artist_count: int, genre_count: int) -> list[str]:
    core = list(_CORE_MIXES)
    if mood == "Discover":
        core = ["discover-mix", "new-releases", "supermix", "replay-mix", "forgotten-favorites"]
    artists = [f"artist-mix-{i}" for i in range(min(ARTIST_MIXES, artist_count))]
    genres = [f"genre-mix-{i}" for i in range(min(GENRE_MIXES, genre_count))]
    return [*core, "time-mix", *artists, *genres]


@dataclass
class MixSources:
    """Everything a mix can draw from, fetched before the mix is put together."""

    pool: DiscoveryPool
    artist: str | None = None
    artist_radio: list[TrackDTO] = field(default_factory=list)
    genre: str | None = None
    released: list[TrackDTO] = field(default_factory=list)


def _style_score(style: MixStyle, profile: TasteProfile) -> Callable[[TrackDTO], float]:
    analytics = profile.analytics

    def score(track: TrackDTO) -> float:
        if style == "deep_cuts":
            stat = analytics.track_affinity(track.artist, track.title)
            plays = max(track.play_count or 0, stat.plays_total if stat else 0)
            return 14.0 - 5.0 * min(plays, 6)
        if style in ("upbeat", "chill"):
            wanted, other = ("Energize", "Chill") if style == "upbeat" else ("Chill", "Energize")
            points = 14.0 if profile.matches_mood(track, wanted) else 0.0
            points -= 10.0 if profile.matches_mood(track, other) else 0.0
            if track.bpm:
                fast = track.bpm >= 112
                points += 6.0 if fast == (style == "upbeat") else -6.0
            return points
        return 0.0

    return score


def favourites(
    profile: TasteProfile,
    songs: list[TrackDTO],
    rng: random.Random,
    *,
    style: MixStyle = "natural",
    jitter: float = 9.0,
    extra: Callable[[TrackDTO], float] | None = None,
) -> list[TrackDTO]:
    """Songs the listener owns, best first, resting the ones that just played."""
    analytics = profile.analytics
    style_score = _style_score(style, profile)

    def score(track: TrackDTO) -> float:
        points = track_affinity_score(track, analytics) - freshness_penalty(track, analytics)
        return points + style_score(track) + (extra(track) if extra else 0.0)

    rested = [
        t for t in songs if normalize_key(t.artist, t.title) not in analytics.skipped_keys_recent
    ]
    return ranked(rested, score, rng, jitter)


def discoveries(
    profile: TasteProfile,
    pool: DiscoveryPool,
    rng: random.Random,
    *,
    style: MixStyle = "natural",
    limit: int = MIX_LENGTH,
) -> list[TrackDTO]:
    """Unheard songs, about four in five from artists that are new to the listener."""
    style_score = _style_score("natural" if style == "deep_cuts" else style, profile)
    new = ranked([t for t in pool.new if is_fresh(t, profile)], style_score, rng, 10.0)
    known = ranked([t for t in pool.known if is_fresh(t, profile)], style_score, rng, 10.0)
    return blend(new, known, first_share=NEW_ARTIST_SHARE, limit=limit, max_per_artist=2)


def replayed(profile: TasteProfile, mood: str) -> list[TrackDTO]:
    """What the listener kept coming back to, whether they own it or not."""
    analytics = profile.analytics
    allowed = {t.id for t in profile.mood_songs(mood)} if is_vibe(mood) else None
    rows = [
        stat
        for stat in analytics.track_stats.values()
        if stat.plays_total > stat.skips
        and (stat.plays_total >= 2 or stat.completes)
        and stat.key not in analytics.skipped_keys_recent
        and (allowed is None or stat.track.id in allowed)
    ]
    day = 86400
    rows.sort(
        key=lambda s: (
            s.plays_total
            + 2 * s.plays_7d
            + (3 if analytics.now - s.last_played_at < 30 * day else 0)
            - 2 * s.skips
        ),
        reverse=True,
    )
    return profile.playable(s.track for s in rows)


def forgotten(profile: TasteProfile, mood: str, rng: random.Random) -> list[TrackDTO]:
    """Liked or often-played songs that haven't been on for a month."""
    analytics = profile.analytics
    month = 30 * 86400

    def is_due(track: TrackDTO) -> bool:
        key = normalize_key(track.artist, track.title)
        if not (track.is_starred or (track.play_count or 0) >= 3):
            return False
        last = max(analytics.last_heard(key), profile.library.last_played.get(track.id, 0))
        liked = profile.library.starred_at.get(track.id, 0)
        return analytics.now - max(last, liked) > month

    due = [t for t in profile.mood_songs(mood) if is_due(t)]
    if len(due) < 10:
        due += [t for t in reversed(profile.library.starred) if t not in due][: 30 - len(due)]
    return ranked(profile.playable(due), lambda t: track_affinity_score(t, analytics), rng, 12.0)


def _by_genre(profile: TasteProfile, tracks: list[TrackDTO], genre: str) -> list[TrackDTO]:
    return [t for t in tracks if genre in profile.genres_of(t)[:2]]


def _artists_line(tracks: list[TrackDTO]) -> tuple[list[str], str]:
    names = list(dict.fromkeys(lead_artist(t.artist) for t in tracks if t.artist))
    if not names:
        return [], "Play some music and this fills up"
    shown = names[:3]
    return shown, ", ".join(shown) + (" and more" if len(names) > 3 else "")


def _covers(tracks: list[TrackDTO]) -> list[str]:
    return list(dict.fromkeys(t.artwork_url for t in tracks if t.artwork_url))[:4]


def _contents(owned: int, total: int) -> str:
    parts = [f"{owned} from your library"] if owned else []
    if total - owned:
        parts.append(f"{total - owned} new")
    return " and ".join(parts) + (" songs" if total else "")


def build_mix(
    profile: TasteProfile,
    sources: MixSources,
    *,
    mix_id: str,
    mood: str,
    mode: RadioMode,
    style: MixStyle,
    rng: random.Random,
    now: int,
) -> MixDetailResponse:
    analytics = profile.analytics
    kind = "editorial"
    known: list[TrackDTO]
    fresh = discoveries(profile, sources.pool, rng, style=style)
    title, accent, badge = _CORE_MIXES.get(mix_id, _CORE_MIXES["supermix"])
    reason = "Your favourites and new songs that go with them"

    if mix_id == "replay-mix":
        known = replayed(profile, mood)
        if len(known) < 15:
            known = unique([*known, *favourites(profile, profile.mood_songs(mood), rng)])
        reason = "The songs you play most right now"
    elif mix_id == "forgotten-favorites":
        known = forgotten(profile, mood, rng)
        reason = "Songs you liked and haven't played for a while"
    elif mix_id == "new-releases":
        known = favourites(profile, profile.mood_songs(mood), rng, style=style)
        fresh = [t for t in sources.released if not profile.is_blocked(t)]
        reason = "Out in the last few months, from artists you play"
    elif mix_id == "discover-mix":
        known = favourites(profile, profile.mood_songs(mood), rng, style=style)
        reason = "Mostly artists you've never played"
    elif mix_id == "time-mix":
        kind, badge, accent = "time", analytics.time_label.upper(), analytics.time_accent
        title = _TIME_TITLES[analytics.time_bucket]
        reason = f"What you usually play in the {analytics.time_label.lower()}"
        if analytics.time_bucket == "late_night":
            reason = "What you usually play late at night"

        def fits_now(track: TrackDTO) -> float:
            stat = analytics.track_affinity(track.artist, track.title)
            artist = analytics.artist_affinity(track.artist)
            hits = 6.0 * min(3, stat.buckets[analytics.time_bucket]) if stat else 0.0
            return hits + (2.0 * min(4, artist.buckets[analytics.time_bucket]) if artist else 0.0)

        known = favourites(profile, profile.mood_songs(mood), rng, style=style, extra=fits_now)
    elif sources.artist:
        kind, title, badge = "artist", f"{sources.artist} Mix", "ARTIST MIX"
        accent = _ARTIST_ACCENTS[int(mix_id[-1]) % 3 if mix_id[-1].isdigit() else 0]
        reason = f"{sources.artist} and artists their fans also play"
        orbit = {
            artist_key(name)
            for t in sources.artist_radio
            for name in (t.artist, lead_artist(t.artist))
        }
        own = favourites(profile, profile.library.songs_by(sources.artist), rng, style=style)
        near = [
            t
            for t in favourites(profile, profile.playable(profile.library.songs), rng, style=style)
            if artist_key(lead_artist(t.artist)) in orbit
        ]
        known = blend(profile.playable(own), near, first_share=0.5, limit=MIX_LENGTH)
        fresh = [t for t in sources.artist_radio if is_fresh(t, profile)]
    elif sources.genre:
        kind, title, badge = "genre", f"{sources.genre} Mix", "GENRE"
        accent = _GENRE_ACCENTS[int(mix_id[-1]) % 3 if mix_id[-1].isdigit() else 0]
        reason = f"Your {sources.genre} songs, with new ones added"
        songs = profile.playable(_by_genre(profile, profile.library.songs, sources.genre))
        known = favourites(profile, songs, rng, style=style)
        fresh = _by_genre(profile, fresh, sources.genre)
    else:
        mix_id = "supermix"
        known = favourites(profile, profile.mood_songs(mood), rng, style=style)

    if is_vibe(mood) and kind == "editorial":
        title = f"{mood} {title.removeprefix('My ')}"

    tracks = blend(
        known,
        fresh,
        first_share=FAMILIAR_SHARE[mode],
        limit=MIX_LENGTH,
        fill=mode != "discover",
        max_per_artist=8 if sources.artist else 3,
    )
    if not tracks:
        # Nothing new could be found, so the listener's own music is better than an empty mix
        tracks = blend(known, fresh, first_share=0.5, limit=MIX_LENGTH)
    tracks = [explain(profile.present(t), analytics) for t in tracks]

    owned = sum(1 for t in tracks if t.in_library)
    featured, line = _artists_line(tracks)
    return MixDetailResponse(
        mix=MixCardDTO(
            id=mix_id,
            title=title,
            subtitle=line,
            accent_hex=accent,
            track_count=len(tracks),
            mood=mood if mood != "All" else None,
            artwork_urls=_covers(tracks),
            badge=badge,
            kind=kind,
            reason=reason,
            featured_artists=featured,
            updated_label="Updated today",
        ),
        tracks=tracks,
        mode=mode,
        style=style,
        library_ratio=round(owned / len(tracks), 2) if tracks else 0.0,
        insights_note=_contents(owned, len(tracks)),
        generated_at=now,
    )


def refreshed(detail: MixDetailResponse, profile: TasteProfile) -> MixDetailResponse:
    """A mix from earlier today with current likes, play counts and blocks applied."""
    tracks = [
        explain(
            profile.present(t.model_copy(update={"affinity_label": None, "play_count": None})),
            profile.analytics,
        )
        for t in detail.tracks
        if not profile.is_blocked(t) and (not t.in_library or _still_owned(t, profile))
    ]
    owned = sum(1 for t in tracks if t.in_library)
    card_changes: dict[str, object] = {"track_count": len(tracks)}
    changes: dict[str, object] = {
        "tracks": tracks,
        "library_ratio": round(owned / len(tracks), 2) if tracks else 0.0,
    }
    if len(tracks) != len(detail.tracks):
        # The card mustn't go on naming or showing what was taken out
        featured, line = _artists_line(tracks)
        card_changes |= {
            "subtitle": line,
            "featured_artists": featured,
            "artwork_urls": _covers(tracks),
        }
        changes["insights_note"] = _contents(owned, len(tracks))
    changes["mix"] = detail.mix.model_copy(update=card_changes)
    return detail.model_copy(update=changes)


def built_around_hidden(detail: MixDetailResponse, profile: TasteProfile) -> bool:
    """An artist mix whose artist was hidden since it was made has to be made again."""
    card = detail.mix
    return card.kind == "artist" and profile.blocks_artist(card.title.removesuffix(" Mix"))


def _still_owned(track: TrackDTO, profile: TasteProfile) -> bool:
    library = profile.library
    return track.id in library.by_id or normalize_key(track.artist, track.title) in library.by_key
