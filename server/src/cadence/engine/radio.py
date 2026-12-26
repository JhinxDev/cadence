"""Endless radio that keeps to its seed, never repeats itself and follows skips."""

import random
import time
from collections import Counter
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from typing import Any

from cadence.clients.catalog import (
    ExternalCatalogClient,
    artist_key,
    lead_artist,
    normalize_key,
    split_artists,
)
from cadence.clients.navidrome import NavidromeClient
from cadence.engine.analytics import explain
from cadence.engine.candidates import DiscoveryPool, gather_ok, is_fresh, pick_songs, unique
from cadence.engine.mixes import FAMILIAR_SHARE, discoveries, favourites
from cadence.engine.sequence import blend
from cadence.engine.taste import TasteProfile, normalize_mood
from cadence.models import RadioMode, TrackDTO

MODES: tuple[RadioMode, ...] = ("familiar", "balanced", "discover")
_DAY = 86400
_KNOWN_SONGS = 300  # Many hours of music. The whole library in every radio would fill the memory


@dataclass
class RadioPool:
    username: str
    seed: dict[str, Any]
    label: str
    known: list[TrackDTO] = field(default_factory=list)
    fresh: list[TrackDTO] = field(default_factory=list)
    explored: set[str] = field(default_factory=set)
    created_at: float = field(default_factory=time.monotonic)


@dataclass(frozen=True)
class SessionSignals:
    """How the listener reacted since the radio started."""

    heard: set[str]
    finished_artists: list[str]
    tired_of: set[str]


def read_signals(profile: TasteProfile, since: int) -> SessionSignals:
    heard: set[str] = set()
    finished: list[str] = []
    skips: Counter[str] = Counter()
    for play in profile.analytics.plays:
        if play.started_at < since:
            continue
        heard.add(play.key)
        artist = lead_artist(play.track.artist)
        if play.skipped:
            skips[artist_key(artist)] += 1
        elif play.finished:
            finished.append(artist)
            skips[artist_key(artist)] -= 1
    recent = list(dict.fromkeys(reversed(finished)))
    return SessionSignals(heard, recent, {artist for artist, n in skips.items() if n >= 2})


def seed_label(seed: dict[str, Any]) -> str:
    track = seed.get("seed_track")
    if track:
        return f"{track['title']} Radio"
    if seed.get("seed_artist"):
        return f"{seed['seed_artist']} Radio"
    mood = normalize_mood(seed.get("mood"))
    return "Your Radio" if mood == "All" else f"{mood} Radio"


class RadioBuilder:
    def __init__(
        self,
        catalog: ExternalCatalogClient,
        navidrome: NavidromeClient,
        discovery_pool: Callable[[TasteProfile, str], Awaitable[DiscoveryPool]],
    ) -> None:
        self.catalog = catalog
        self.navidrome = navidrome
        self.discovery_pool = discovery_pool

    async def create(
        self, profile: TasteProfile, password: str, seed: dict[str, Any], rng: random.Random
    ) -> RadioPool:
        pool = RadioPool(username=profile.username, seed=seed, label=seed_label(seed))
        track = seed.get("seed_track") or {}
        credit = str(track.get("artist") or seed.get("seed_artist") or "")
        mood = normalize_mood(seed.get("mood"))

        if not credit:
            shelf = await self.discovery_pool(profile, mood)
            pool.known = self._rested(profile, favourites(profile, profile.mood_songs(mood), rng))
            pool.fresh = discoveries(profile, shelf, rng, limit=90)
            return pool

        similar: list[TrackDTO] = []
        library_id = track.get("navidrome_id") or (
            track.get("id") if track.get("source") == "library" else None
        )
        if library_id:
            rows = await self.navidrome.get_similar_songs2(
                profile.username, password, str(library_id), count=40
            )
            similar = [self.navidrome.song_to_dto(row) for row in rows]

        seeds = list(dict.fromkeys([lead_artist(credit), *split_artists(credit)]))[:3]
        await self.explore(pool, profile, seeds, rng)
        if len(pool.fresh) < 12:
            # A seed the catalog barely knows still deserves more than a handful of songs
            shelf = await self.discovery_pool(profile, "All")
            pool.fresh += discoveries(profile, shelf, rng, limit=40)
            pool.fresh = unique(pool.fresh)

        orbit = {artist_key(lead_artist(t.artist)) for t in pool.fresh} | pool.explored
        seed_keys = {artist_key(name) for name in seeds}

        def closeness(song: TrackDTO) -> float:
            key = artist_key(lead_artist(song.artist))
            if key in seed_keys:
                return 14.0
            if key in orbit:
                return 12.0
            shared = set(profile.genres_of(song)[:1]) & seed_genres
            return 6.0 if shared else 0.0

        seed_genres = {
            genre
            for key in seed_keys
            for genre in (profile.facts.get(key) or {}).get("genres", [])[:2]
        }
        near = favourites(profile, profile.playable(profile.library.songs), rng, extra=closeness)
        pool.known = self._rested(profile, profile.playable(unique([*similar, *near])))
        return pool

    @staticmethod
    def _rested(profile: TasteProfile, songs: list[TrackDTO]) -> list[TrackDTO]:
        """The best of them without what played in the last day, unless little else is left."""
        analytics = profile.analytics
        rested = [
            t
            for t in songs
            if analytics.now - analytics.last_heard(normalize_key(t.artist, t.title)) > _DAY
        ]
        return (rested if len(rested) >= 10 else songs)[:_KNOWN_SONGS]

    async def explore(
        self, pool: RadioPool, profile: TasteProfile, artists: list[str], rng: random.Random
    ) -> None:
        """Add songs from around these artists."""
        todo = [a for a in artists if a and artist_key(a) not in pool.explored][:4]
        if not todo:
            return
        pool.explored.update(artist_key(a) for a in todo)
        results = await gather_ok(
            [
                *(self.catalog.get_artist_radio(a, limit=40) for a in todo),
                *(self.catalog.get_related_artists(a, limit=12) for a in todo),
                *(self.catalog.get_artist_top_tracks(a, limit=20) for a in todo),
            ]
        )
        count = len(todo)
        radios, related, own = results[:count], results[count : 2 * count], results[2 * count :]

        cards = {
            artist_key(card.name): (card, artist)
            for artist, found in zip(todo, related, strict=True)
            for card in found
            if artist_key(card.name) not in profile.blocked_artists
        }
        picked = rng.sample(sorted(cards), min(8, len(cards)))
        tops = await gather_ok(
            self.catalog.get_artist_top_tracks(cards[key][0].id, limit=10) for key in picked
        )

        found_songs: list[TrackDTO] = []
        for artist, songs in zip(todo, radios, strict=True):
            fresh = [t for t in songs if is_fresh(t, profile)]
            rng.shuffle(fresh)
            found_songs += [t.model_copy(update={"reason": f"Goes with {artist}"}) for t in fresh]
        for key, songs in zip(picked, tops, strict=True):
            reason = f"Fans of {cards[key][1]} play this too"
            found_songs += [
                t.model_copy(update={"reason": reason}) for t in pick_songs(songs, 3, profile, rng)
            ]
        rng.shuffle(found_songs)
        # Artists the listener has never played come first, then unheard songs by known ones
        found_songs.sort(key=lambda t: profile.knows_artist(t.artist))
        for artist, songs in zip(todo, own, strict=True):
            mine = [t for t in songs if artist_key(lead_artist(t.artist)) == artist_key(artist)]
            extra = [
                t.model_copy(update={"reason": f"More from {artist}"})
                for t in pick_songs(mine, 4, profile, rng)
            ]
            for offset, song in enumerate(extra):
                found_songs.insert(min(len(found_songs), 2 + offset * 6), song)
        pool.fresh = unique([*pool.fresh, *found_songs])

    def serve(
        self,
        pool: RadioPool,
        profile: TasteProfile,
        mode: RadioMode,
        count: int,
        *,
        exclude: set[str],
        signals: SessionSignals | None = None,
        after: list[str] | None = None,
    ) -> list[TrackDTO]:
        track = pool.seed.get("seed_track")
        skip_keys = set(exclude)
        if track:
            skip_keys.add(normalize_key(str(track.get("artist")), str(track.get("title"))))
        tired = signals.tired_of if signals else set()

        def wanted(song: TrackDTO) -> bool:
            return artist_key(lead_artist(song.artist)) not in tired and not profile.is_blocked(
                song
            )

        songs = blend(
            [t for t in pool.known if wanted(t)],
            [t for t in pool.fresh if wanted(t) and is_fresh(t, profile, rest_days=30.0)],
            first_share=FAMILIAR_SHARE[mode],
            limit=count,
            exclude=skip_keys,
            fill=mode != "discover",
            max_per_artist=3,
            after=after or [],
        )
        return [explain(profile.present(t), profile.analytics) for t in songs]
