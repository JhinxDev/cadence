"""Joins library, listening history, artist facts and feedback into one taste profile."""

from collections import Counter
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from typing import Any

from cadence.clients.catalog import (
    artist_key,
    artist_keys,
    lead_artist,
    normalize_key,
    split_artists,
)
from cadence.engine.analytics import UserAnalytics, build_user_analytics
from cadence.engine.library import LibrarySnapshot
from cadence.models import TrackDTO

SUPPORTED_MOODS = (
    "All",
    "Chill",
    "Energize",
    "Discover",
    "Focus",
    "Late Night",
    "Workout",
    "Rap & Street",
)
_MOOD_BY_LOWER = {m.lower(): m for m in SUPPORTED_MOODS}

MOOD_GENRES: dict[str, frozenset[str]] = {
    "Energize": frozenset({"Dance", "Electronic", "Reggaeton", "Latin", "Rock", "Metal"}),
    "Chill": frozenset({"R&B", "Soul & Funk", "Jazz", "Folk", "French Chanson", "Blues"}),
    "Focus": frozenset({"Classical", "Soundtrack", "Jazz"}),
    "Workout": frozenset({"Rap", "Dance", "Electronic", "Metal", "Rock"}),
    "Late Night": frozenset({"R&B", "Soul & Funk", "Electronic", "Jazz"}),
    "Rap & Street": frozenset({"Rap"}),
}

_MOOD_WORDS: dict[str, tuple[str, ...]] = {
    "Energize": ("phonk", "club", "remix", "speed up", "sped up"),
    "Chill": ("lofi", "lo-fi", "chill", "acoustic", "slowed", "piano"),
    "Focus": ("instrumental", "lofi", "lo-fi", "ambient", "soundtrack", "theme", "piano"),
    "Workout": ("phonk", "workout", "hardstyle"),
    "Late Night": ("night", "nuit", "slowed", "midnight"),
    "Rap & Street": ("freestyle", "drill", "trap"),
}


def normalize_mood(mood: str | None) -> str:
    return _MOOD_BY_LOWER.get((mood or "").strip().lower(), "All")


def is_vibe(mood: str) -> bool:
    return mood in MOOD_GENRES


@dataclass
class TasteProfile:
    username: str
    library: LibrarySnapshot
    analytics: UserAnalytics
    facts: dict[str, dict[str, Any]] = field(default_factory=dict)
    top_artists: list[str] = field(default_factory=list)
    top_genres: list[str] = field(default_factory=list)
    blocked_tracks: set[str] = field(default_factory=set)
    blocked_artists: set[str] = field(default_factory=set)
    unplayable_ids: set[str] = field(default_factory=set)
    impressions: dict[str, int] = field(default_factory=dict)
    gain_for: Callable[[str], float | None] = lambda _track_id: None
    _titles: dict[str, list[str]] | None = field(default=None, repr=False)

    def genres_of(self, track: TrackDTO) -> list[str]:
        if track.genre:
            return [track.genre]
        for name in (track.artist, lead_artist(track.artist), *split_artists(track.artist)):
            fact = self.facts.get(artist_key(name))
            if fact and fact["genres"]:
                return fact["genres"]
        return []

    def blocks_artist(self, credit: str) -> bool:
        """True when any artist named in the credit is one the listener hid."""
        return bool(self.blocked_artists & artist_keys(credit))

    def is_blocked(self, track: TrackDTO) -> bool:
        return (
            track.id in self.unplayable_ids
            or normalize_key(track.artist, track.title) in self.blocked_tracks
            or self.blocks_artist(track.artist)
        )

    def knows_artist(self, credit: str) -> bool:
        """True when the listener owns something by the artist or has played them before."""
        if self.library.owns_artist(credit):
            return True
        stat = self.analytics.artist_affinity(credit)
        return stat is not None and stat.plays_total > 0

    def known_titles(self, artist: str, limit: int = 5) -> list[str]:
        """Songs the listener has by an artist. They tell apart artists who share a name."""
        if self._titles is None:
            self._titles = _titles_by_artist(self.library, self.analytics)
        return self._titles.get(artist_key(artist), [])[:limit]

    def present(self, track: TrackDTO) -> TrackDTO:
        """The same song with everything we know right now: owned copy, like, genre, level."""
        owned = self.library.by_id.get(track.id)
        if owned is None and track.navidrome_id:
            owned = self.library.by_id.get(track.navidrome_id)
        if owned is None:
            owned = self.library.by_key.get(normalize_key(track.artist, track.title))
        if owned is not None:
            track = owned.model_copy(
                update={"reason": track.reason, "affinity_label": track.affinity_label}
            )
        genres = self.genres_of(track)
        gain = self.gain_for(track.id)
        updates: dict[str, Any] = {}
        if owned is None:
            key = normalize_key(track.artist, track.title)
            updates["is_starred"] = key in self.analytics.liked_keys
        if genres and not track.genre:
            updates["genre"] = genres[0]
        # The meter only guesses for a library song that already says how loud it is
        if gain is not None and (owned is None or track.gain_db is None):
            updates["gain_db"] = gain
        return track.model_copy(update=updates) if updates else track

    def playable(self, tracks: Iterable[TrackDTO]) -> list[TrackDTO]:
        return [t for t in tracks if not self.is_blocked(t)]

    def matches_mood(self, track: TrackDTO, mood: str) -> bool:
        if not is_vibe(mood):
            return True
        in_playlists = self.library.vibe_tracks.get(mood) or []
        if any(t.id == track.id for t in in_playlists):
            return True
        if any(word in track.title.lower() for word in _MOOD_WORDS[mood]):
            return True
        return bool(MOOD_GENRES[mood] & set(self.genres_of(track)[:1]))

    def mood_songs(self, mood: str) -> list[TrackDTO]:
        """Library songs for a mood. The listener's own playlists count more than genres."""
        if not is_vibe(mood):
            return self.playable(self.library.songs)
        chosen = {t.id: t for t in self.library.vibe_tracks.get(mood) or []}
        if len(chosen) < 40:
            for track in self.library.songs:
                if track.id not in chosen and self.matches_mood(track, mood):
                    chosen[track.id] = track
        return self.playable(chosen.values())

    def seed_weights(self, mood: str = "All") -> dict[str, float]:
        """Artists to start discovery from, by display name, with how much each should count."""
        blocked = self.blocked_artists
        liked = {
            key: row
            for key, row in self.analytics.artist_stats.items()
            if row.score > 0 and key not in blocked
        }
        if is_vibe(mood):
            counts: Counter[str] = Counter(
                artist_key(lead_artist(t.artist)) for t in self.mood_songs(mood)
            )
            names = {
                artist_key(lead_artist(t.artist)): lead_artist(t.artist)
                for t in self.mood_songs(mood)
            }
            weights = {
                names[key]: count + (liked[key].score if key in liked else 0.0)
                for key, count in counts.items()
                if key and key not in blocked
            }
            if weights:
                return weights
        return {row.name: row.score for row in liked.values()}


def _titles_by_artist(library: LibrarySnapshot, analytics: UserAnalytics) -> dict[str, list[str]]:
    """Owned songs first, then catalog songs they liked or played. Skipped ones prove nothing:
    they may be what a mix-up of two artists put in front of them."""
    owned = sorted(library.songs, key=lambda t: t.play_count or 0, reverse=True)
    enjoyed = sorted(
        (
            s
            for s in analytics.track_stats.values()
            if s.key not in library.by_key
            and (s.key in analytics.liked_keys or s.plays_total > s.skips)
        ),
        key=lambda s: (s.key in analytics.liked_keys, s.plays_total, s.completes, s.last_played_at),
        reverse=True,
    )
    tracks = [*owned, *(s.track for s in enjoyed)]
    found: dict[str, dict[str, None]] = {}
    # A song an artist leads is found under their name in the catalog, a guest spot often isn't
    for track in tracks:
        found.setdefault(artist_key(lead_artist(track.artist)), {})[track.title] = None
    for track in tracks:
        for key in artist_keys(track.artist):
            found.setdefault(key, {})[track.title] = None
    return {key: list(titles) for key, titles in found.items()}


def build_taste_profile(
    username: str,
    library: LibrarySnapshot,
    events: list[dict[str, Any]],
    *,
    facts: dict[str, dict[str, Any]] | None = None,
    feedback: Iterable[dict[str, Any]] = (),
    unplayable_ids: set[str] | None = None,
    impressions: dict[str, int] | None = None,
    gain_for: Callable[[str], float | None] | None = None,
    local_hour: int | None = None,
    now_ts: int | None = None,
) -> TasteProfile:
    feedback = list(feedback)
    analytics = build_user_analytics(events, library=library, local_hour=local_hour, now_ts=now_ts)
    profile = TasteProfile(
        username=username,
        library=library,
        analytics=analytics,
        facts=facts or {},
        blocked_tracks={r["item_key"] for r in feedback if r["kind"] == "track"},
        blocked_artists={r["item_key"] for r in feedback if r["kind"] == "artist"},
        unplayable_ids=unplayable_ids or set(),
        impressions=impressions or {},
    )
    if gain_for is not None:
        profile.gain_for = gain_for

    ranked = sorted(profile.seed_weights().items(), key=lambda item: item[1], reverse=True)
    profile.top_artists = [name for name, _ in ranked[:40]]

    genres: Counter[str] = Counter()
    for row in analytics.artist_stats.values():
        found = profile.facts.get(artist_key(row.name))
        for position, genre in enumerate((found or {}).get("genres") or []):
            genres[genre] += max(0.0, row.score) / (position + 1)  # type: ignore[assignment]
    if not genres:
        for song in library.songs:
            if song.genre:
                liked = 2 if song.is_starred else int(song.album_id in library.liked_album_ids)
                genres[song.genre] += 1 + (song.play_count or 0) + liked
    profile.top_genres = [genre for genre, _ in genres.most_common(8)]
    return profile
