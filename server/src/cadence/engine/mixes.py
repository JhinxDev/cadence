"""The mixes made for one listener. Each keeps the same songs all day."""

import random
import zlib
from collections import Counter
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.engine.analytics import explain, freshness_penalty, track_affinity_score
from cadence.engine.candidates import NEW_ARTIST_SHARE, DiscoveryPool, is_fresh, unique
from cadence.engine.neighbours import by_rank
from cadence.engine.sequence import blend, sampled
from cadence.engine.taste import TasteProfile, is_vibe
from cadence.models import MixCardDTO, MixDetailResponse, MixStyle, RadioMode, TrackDTO

MIX_STYLES: tuple[MixStyle, ...] = ("natural", "deep_cuts", "upbeat", "chill")
MIX_LENGTH = 40
HEAD = 5  # The songs a mix opens with

# Share of songs the listener already knows in each mode
FAMILIAR_SHARE: dict[RadioMode, float] = {"familiar": 0.8, "balanced": 0.4, "discover": 0.0}

# Playlists of new music only. Home lists them first
WEEKLY_FINDS = "weekly-finds"
SMALL_ARTISTS = "small-artists"
AROUND = tuple(f"around-{i}" for i in range(4))
DISCOVERY_MIXES = (WEEKLY_FINDS, *AROUND, SMALL_ARTISTS)

_CORE_MIXES: dict[str, tuple[str, str, str]] = {
    "supermix": ("My Supermix", "#7C3AED", "FOR YOU"),
    "discover-mix": ("Discover Mix", "#A855F7", "NEW TO YOU"),
    "replay-mix": ("Replay Mix", "#F59E0B", "ON REPEAT"),
    "new-releases": ("New Release Mix", "#EC4899", "JUST OUT"),
    "forgotten-favorites": ("Forgotten Favorites", "#14B8A6", "REDISCOVER"),
}
_FINDS = {
    WEEKLY_FINDS: (
        "Weekly Finds",
        "#22C55E",
        "THIS WEEK",
        "New songs from every corner of your taste",
    ),
    SMALL_ARTISTS: (
        "Small Artists",
        "#F97316",
        "LITTLE KNOWN",
        "New songs by artists few people know yet",
    ),
}
_AROUND_ACCENTS = ("#F43F5E", "#06B6D4", "#84CC16", "#EAB308")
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
ARTIST_MIX_MIN = 15  # With fewer songs Home doesn't offer an artist mix

_ONLY_KNOWN = ("replay-mix", "forgotten-favorites")  # Nothing new ever goes into these
# How many of the listener's own songs each mix may open with. Those made only of them need more
_OPENERS = {"discover-mix": 2, "new-releases": 2, "replay-mix": 6, "forgotten-favorites": 6}
# Each of the day's new songs opens one mix at most: the pool's are shared out among these...
_POOL_SLOTS = (
    "supermix",
    "discover-mix",
    "time-mix",
    "genre-mix-0",
    "genre-mix-1",
    "genre-mix-2",
)
# ...and songs a mix found for itself among these
_OWN_SLOTS = (
    "artist-mix-0",
    "artist-mix-1",
    "artist-mix-2",
    "genre-mix-0",
    "genre-mix-1",
    "genre-mix-2",
)
# Which part of the pool a general mix draws from first, so that they don't offer the same songs
_PARTS = {
    "supermix": ("supermix", "genre-mix-0"),
    "discover-mix": ("discover-mix", "genre-mix-1"),
    "time-mix": ("time-mix", "genre-mix-2"),
}


def normalize_style(style: str | None) -> MixStyle:
    wanted = (style or "").strip().lower()
    return next((s for s in MIX_STYLES if s == wanted), "natural")


def default_mode(mix_id: str) -> RadioMode:
    if mix_id in ("discover-mix", "new-releases", *DISCOVERY_MIXES):
        return "discover"
    if mix_id in _ONLY_KNOWN:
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
    finds = DISCOVERY_MIXES if mood in ("All", "Discover") else ()
    return [*finds, *core, "time-mix", *artists, *genres]


@dataclass
class MixSources:
    """Everything a mix can draw from, fetched before the mix is put together."""

    pool: DiscoveryPool
    artist: str | None = None
    artist_songs: list[TrackDTO] = field(default_factory=list)  # See DiscoveryEngine
    genre: str | None = None
    genre_songs: list[TrackDTO] = field(default_factory=list)  # New ones that go with the genre
    released: list[TrackDTO] = field(default_factory=list)
    openers: dict[str, list[str]] = field(default_factory=dict)  # See deal_openers
    salt: str = ""  # Makes the day's choices the same whichever mix is built first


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
    temperature: float = 5.0,
    extra: Callable[[TrackDTO], float] | None = None,
) -> list[TrackDTO]:
    """Songs the listener owns, the loved ones usually early, resting the ones that just played."""
    analytics = profile.analytics
    style_score = _style_score(style, profile)

    def score(track: TrackDTO) -> float:
        points = track_affinity_score(track, analytics) - freshness_penalty(track, analytics)
        return points + style_score(track) + (extra(track) if extra else 0.0)

    rested = [
        t for t in songs if normalize_key(t.artist, t.title) not in analytics.skipped_keys_recent
    ]
    return sampled(rested, score, rng, temperature)


def discoveries(
    profile: TasteProfile,
    pool: DiscoveryPool,
    rng: random.Random,
    *,
    style: MixStyle = "natural",
    limit: int = MIX_LENGTH,
    first: Callable[[TrackDTO], int] | None = None,
) -> list[TrackDTO]:
    """Unheard songs, about four in five from artists that are new to the listener.

    The pool's strongest songs come up more often. ``first`` puts a part of the pool ahead.
    """
    style_score = _style_score("natural" if style == "deep_cuts" else style, profile)

    def drawn(tracks: list[TrackDTO]) -> list[TrackDTO]:
        fresh = [t for t in tracks if is_fresh(t, profile)]
        place = {id(t): position / len(fresh) for position, t in enumerate(fresh)}
        found = sampled(fresh, lambda t: style_score(t) + 4.0 * (1.0 - place[id(t)]), rng, 3.0)
        if first is not None:
            found.sort(key=first)
        return found

    return blend(
        drawn(pool.new),
        drawn(pool.known),
        first_share=NEW_ARTIST_SHARE,
        limit=limit,
        max_per_artist=2,
    )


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


def _heard_at(profile: TasteProfile, track: TrackDTO) -> int:
    key = normalize_key(track.artist, track.title)
    return max(profile.analytics.last_heard(key), profile.library.last_played.get(track.id, 0))


def replay_songs(profile: TasteProfile, mood: str) -> list[TrackDTO]:
    """What the Replay Mix is made of: only songs the listener really liked or played.

    This month's first. Older ones belong to Forgotten Favorites and only fill in.
    """
    analytics = profile.analytics
    songs = replayed(profile, mood)
    lately = [t for t in songs if analytics.now - _heard_at(profile, t) <= 30 * 86400]
    if len(lately) >= 15:
        return lately
    if len(songs) >= 15:
        return songs

    def enjoyed(track: TrackDTO) -> bool:
        stat = analytics.track_affinity(track.artist, track.title)
        played = bool(track.play_count) or (stat is not None and stat.plays_total > stat.skips)
        skipped = normalize_key(track.artist, track.title) in analytics.skipped_keys_recent
        return (track.is_starred or played) and not skipped

    rest = [t for t in profile.mood_songs(mood) if enjoyed(t)]
    rest.sort(key=lambda t: track_affinity_score(t, analytics), reverse=True)
    return unique([*songs, *rest])


def forgotten(profile: TasteProfile, mood: str, rng: random.Random) -> list[TrackDTO]:
    """Liked or often-played songs that haven't been on for a month."""
    analytics = profile.analytics
    month = 30 * 86400

    def is_due(track: TrackDTO) -> bool:
        if not (track.is_starred or (track.play_count or 0) >= 3):
            return False
        last = max(_heard_at(profile, track), profile.library.starred_at.get(track.id, 0))
        return analytics.now - last > month

    due = [t for t in profile.mood_songs(mood) if is_due(t)]
    if len(due) < 10:
        # Likes from this month may join, as long as the song itself hasn't been on
        due += [
            t
            for t in reversed(profile.library.starred)
            if t not in due
            and profile.matches_mood(t, mood)
            and analytics.now - _heard_at(profile, t) > month
        ][: 30 - len(due)]
    due = [
        t
        for t in profile.playable(due)
        if normalize_key(t.artist, t.title) not in analytics.skipped_keys_recent
    ]
    return sampled(due, lambda t: track_affinity_score(t, analytics), rng, 5.0)


def genre_library(profile: TasteProfile, genre: str) -> list[TrackDTO]:
    """Owned songs of a genre. Songs that only have it second join when there are very few."""
    songs = [t for t in profile.library.songs if profile.genres_of(t)[:1] == [genre]]
    if len(songs) < 8:
        songs += [t for t in profile.library.songs if profile.genres_of(t)[1:2] == [genre]]
    return profile.playable(songs)


def deal_openers(
    profile: TasteProfile, mood: str, subjects: dict[str, list[str]], salt: str
) -> dict[str, list[str]]:
    """Which of the listener's own songs may open which mix on this day.

    Every mix is dealt its openers in turn, from its own songs, and no song is dealt more than
    twice. So the mixes don't all start with the same favourites, in whatever order they're built.
    """
    everything = profile.mood_songs(mood)
    own = {
        mix_id: everything for mix_id in ("supermix", "time-mix", "discover-mix", "new-releases")
    }
    own["replay-mix"] = replay_songs(profile, mood)
    own["forgotten-favorites"] = forgotten(profile, mood, random.Random(f"{salt}:forgotten"))
    for number, artist in enumerate(subjects["artists"]):
        own[f"artist-mix-{number}"] = profile.playable(profile.library.songs_by(artist))
    for number, genre in enumerate(subjects["genres"]):
        own[f"genre-mix-{number}"] = genre_library(profile, genre)

    order = sorted(own, key=lambda mix_id: len(own[mix_id]))  # The narrow ones choose first
    queues = {
        mix_id: [
            normalize_key(t.artist, t.title)
            for t in favourites(profile, own[mix_id], random.Random(f"{salt}:{mix_id}"))
        ]
        for mix_id in order
    }
    hands: dict[str, list[str]] = {mix_id: [] for mix_id in order}
    dealt: Counter[str] = Counter()
    for turn in range(max(_OPENERS.values())):
        for mix_id in order:
            if turn >= _OPENERS.get(mix_id, 4):
                continue
            for already in (1, 2):  # A song nobody opens with yet, if there is one
                key = next(
                    (k for k in queues[mix_id] if dealt[k] < already and k not in hands[mix_id]),
                    None,
                )
                if key:
                    hands[mix_id].append(key)
                    dealt[key] += 1
                    break
    return hands


def _number(salt: str, key: str) -> int:
    return zlib.crc32(f"{salt}:{key}".encode())


def pool_turns(pool: DiscoveryPool, salt: str) -> dict[str, str]:
    """Which mix each of the day's new songs may open, spread evenly."""
    turns: dict[str, str] = {}
    for tracks in (pool.new, pool.known):
        keys = sorted(
            (normalize_key(t.artist, t.title) for t in tracks), key=lambda k: _number(salt, k)
        )
        turns |= {key: _POOL_SLOTS[i % len(_POOL_SLOTS)] for i, key in enumerate(keys)}
    return turns


def _may_open(
    mix_id: str, track: TrackDTO, openers: set[str], turns: dict[str, str], salt: str
) -> bool:
    key = normalize_key(track.artist, track.title)
    if key in openers:
        return True
    if track.in_library:
        return False
    if key in turns:
        return turns[key] == mix_id
    if mix_id in _OWN_SLOTS:
        return _OWN_SLOTS[_number(salt, key) % len(_OWN_SLOTS)] == mix_id
    return mix_id not in _ONLY_KNOWN


def _open_with(
    tracks: list[TrackDTO], may_open: Callable[[TrackDTO], bool], spare: list[TrackDTO]
) -> list[TrackDTO]:
    """Give the first places to songs that may open this mix, without changing its balance."""
    out = list(tracks)
    used = {normalize_key(t.artist, t.title) for t in out}

    def clashes(position: int, track: TrackDTO) -> bool:
        artist = artist_key(lead_artist(track.artist))
        return any(
            artist_key(lead_artist(out[n].artist)) == artist
            for n in (position - 1, position + 1)
            if 0 <= n < len(out)
        )

    for i in range(min(HEAD, len(out))):
        current = out[i]
        if may_open(current):
            continue
        later = next(
            (
                j
                for j in range(HEAD, len(out))
                if out[j].in_library == current.in_library
                and may_open(out[j])
                and not clashes(i, out[j])
                and not clashes(j, current)
            ),
            None,
        )
        if later is not None:
            out[i], out[later] = out[later], current
            continue
        other = next(
            (
                t
                for t in spare
                if t.in_library == current.in_library
                and normalize_key(t.artist, t.title) not in used
                and may_open(t)
                and not clashes(i, t)
            ),
            None,
        )
        if other is not None:
            used.add(normalize_key(other.artist, other.title))
            out[i] = other
    return out


def _apart(songs: list[TrackDTO], held: set[str]) -> list[TrackDTO]:
    """Songs that Replay Mix or Forgotten Favorites hold come up here as one in three at most."""
    own = [t for t in songs if normalize_key(t.artist, t.title) not in held]
    theirs = [t for t in songs if normalize_key(t.artist, t.title) in held]
    out: list[TrackDTO] = []
    for i in range(max((len(own) + 1) // 2, len(theirs))):
        out += own[2 * i : 2 * i + 2] + theirs[i : i + 1]
    return out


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


def _detail(
    mix_id: str,
    tracks: list[TrackDTO],
    *,
    title: str,
    accent: str,
    badge: str,
    kind: str,
    reason: str,
    mood: str,
    mode: RadioMode,
    style: MixStyle,
    now: int,
    updated: str = "Updated today",
) -> MixDetailResponse:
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
            updated_label=updated,
        ),
        tracks=tracks,
        mode=mode,
        style=style,
        library_ratio=round(owned / len(tracks), 2) if tracks else 0.0,
        insights_note=_contents(owned, len(tracks)),
        generated_at=now,
    )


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
    if mix_id not in (*_CORE_MIXES, "time-mix") and not (sources.artist or sources.genre):
        mix_id = "supermix"
    turns = pool_turns(sources.pool, sources.salt)
    parts = _PARTS.get(mix_id, (mix_id,))

    def part(track: TrackDTO) -> int:
        turn = turns.get(normalize_key(track.artist, track.title))
        return parts.index(turn) if turn in parts else len(parts)

    known: list[TrackDTO]
    fresh = discoveries(profile, sources.pool, rng, style=style, first=part)
    title, accent, badge = _CORE_MIXES.get(mix_id, _CORE_MIXES["supermix"])
    reason = "Your favourites and new songs that go with them"

    def general() -> list[TrackDTO]:
        songs = favourites(profile, profile.mood_songs(mood), rng, style=style)
        held = [
            *replay_songs(profile, mood)[:MIX_LENGTH],
            *forgotten(profile, mood, random.Random(sources.salt))[:MIX_LENGTH],
        ]
        return _apart(songs, {normalize_key(t.artist, t.title) for t in held})

    if mix_id == "replay-mix":
        known = by_rank(replay_songs(profile, mood), rng)
        fresh = []
        reason = "The songs you play most right now"
    elif mix_id == "forgotten-favorites":
        known = forgotten(profile, mood, rng)
        fresh = []
        reason = "Songs you liked and haven't played for a while"
    elif mix_id == "new-releases":
        known = general()
        fresh = [t for t in sources.released if not profile.is_blocked(t)]
        reason = "Out in the last few months, from artists you play"
    elif mix_id == "discover-mix":
        known = general()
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
            for t in sources.artist_songs
            for name in (t.artist, lead_artist(t.artist))
        }
        own = favourites(profile, profile.library.songs_by(sources.artist), rng, style=style)
        named = [t for t in sources.artist_songs if t.in_library]
        near = favourites(
            profile,
            [
                t
                for t in profile.playable(profile.library.songs)
                if artist_key(lead_artist(t.artist)) in orbit
            ],
            rng,
            style=style,
        )
        known = blend(
            profile.playable(own),
            unique([*profile.playable(by_rank(named, rng)), *near]),
            first_share=0.5,
            limit=MIX_LENGTH,
        )
        fresh = [t for t in sources.artist_songs if is_fresh(t, profile)]
    elif sources.genre:
        kind, title, badge = "genre", f"{sources.genre} Mix", "GENRE"
        accent = _GENRE_ACCENTS[int(mix_id[-1]) % 3 if mix_id[-1].isdigit() else 0]
        reason = f"Your {sources.genre} songs, with new ones added"
        known = favourites(profile, genre_library(profile, sources.genre), rng, style=style)
        near = [
            t
            for t in by_rank(sources.genre_songs, rng)
            if is_fresh(t, profile) and profile.genres_of(t)[:1] in ([], [sources.genre])
        ]
        pooled = [t for t in fresh if profile.genres_of(t)[:1] == [sources.genre]]
        fresh = unique([*near, *pooled])
    else:
        known = general()

    if is_vibe(mood) and kind == "editorial":
        title = f"{mood} {title.removeprefix('My ')}"

    only_known = mix_id in _ONLY_KNOWN
    tracks = blend(
        known,
        fresh,
        first_share=1.0 if only_known else FAMILIAR_SHARE[mode],
        limit=MIX_LENGTH,
        fill=only_known or mode != "discover",
        max_per_artist=8 if sources.artist else 3,
    )
    if not tracks:
        # Nothing new could be found, so the listener's own music is better than an empty mix
        tracks = blend(known, fresh, first_share=0.5, limit=MIX_LENGTH)
    openers = set(sources.openers.get(mix_id, ()))
    tracks = _open_with(
        tracks,
        lambda t: _may_open(mix_id, t, openers, turns, sources.salt),
        [*known, *fresh],
    )
    return _detail(
        mix_id,
        [explain(profile.present(t), analytics) for t in tracks],
        title=title,
        accent=accent,
        badge=badge,
        kind=kind,
        reason=reason,
        mood=mood,
        mode=mode,
        style=style,
        now=now,
    )


def finds_mix(
    profile: TasteProfile,
    mix_id: str,
    artists: Sequence[str],
    tracks: list[TrackDTO],
    now: int,
) -> MixDetailResponse:
    """One playlist of new music. ``artists`` are those an "If you like" playlist is built on."""
    if mix_id in _FINDS:
        title, accent, badge, reason = _FINDS[mix_id]
    else:
        named = [a for a in artists if not profile.blocks_artist(a)]
        title = f"If you like {named[0]}" if named else "New for You"
        accent = _AROUND_ACCENTS[AROUND.index(mix_id)]
        badge = "NEW TO YOU"
        reason = f"New songs that go with {' and '.join(named[:2]) or 'what you play'}"
    return _detail(
        mix_id,
        [explain(profile.present(t), profile.analytics) for t in tracks],
        title=title,
        accent=accent,
        badge=badge,
        kind="discovery",
        reason=reason,
        mood="All",
        mode="discover",
        style="natural",
        now=now,
        updated="New every Monday" if mix_id == WEEKLY_FINDS else "Updated today",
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
