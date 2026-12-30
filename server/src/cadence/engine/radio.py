"""Endless radio that keeps to its seed, never repeats itself and follows skips."""

import asyncio
import logging
import random
import time
from collections import Counter
from collections.abc import Awaitable, Callable, Coroutine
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
from cadence.clients.similar import SimilarSongs
from cadence.engine.analytics import explain
from cadence.engine.candidates import DiscoveryPool, gather_ok, is_fresh, pick_songs, unique
from cadence.engine.mixes import FAMILIAR_SHARE, discoveries, favourites
from cadence.engine.neighbours import Seed, asked_strands, interleave, playable
from cadence.engine.sequence import blend
from cadence.engine.taste import TasteProfile, normalize_mood
from cadence.engine.waiting import own_time, time_left
from cadence.models import RadioMode, TrackDTO

logger = logging.getLogger("cadence.engine")

MODES: tuple[RadioMode, ...] = ("familiar", "balanced", "discover")
_DAY = 86400
_KNOWN_SONGS = 300  # Many hours of music. The whole library in every radio would fill the memory
_ENOUGH = 20  # Songs from the program that let a radio start while the catalog is still looking
_PATIENCE_SEC = 3.0  # The longest a radio waits for the similar songs program
_SEEDS = 3
_PROGRAM_SONGS = 80
_COMES_BACK_EVERY = 5


@dataclass
class RadioPool:
    username: str
    seed: dict[str, Any]
    label: str
    known: list[TrackDTO] = field(default_factory=list)
    fresh: list[TrackDTO] = field(default_factory=list)
    explored: set[str] = field(default_factory=set)
    created_at: float = field(default_factory=time.monotonic)
    # What ties the listener's own songs to the seed, see ``RadioBuilder._own_part``
    around: set[str] = field(default_factory=set)  # Its artists and those near them
    genres: set[str] = field(default_factory=set)
    named: list[TrackDTO] = field(default_factory=list)  # Owned songs the program named
    similar: list[TrackDTO] = field(default_factory=list)  # Owned songs Navidrome named
    recent: set[str] = field(default_factory=set)  # Owned songs the last few radios had


@dataclass(frozen=True)
class SessionSignals:
    """How the listener reacted since the radio started."""

    heard: set[str]
    finished_artists: list[str]
    tired_of: set[str]
    finished_songs: list[TrackDTO] = field(default_factory=list)  # The latest first


def read_signals(profile: TasteProfile, since: int) -> SessionSignals:
    heard: set[str] = set()
    finished: list[str] = []
    songs: dict[str, TrackDTO] = {}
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
            songs.pop(play.key, None)
            songs[play.key] = play.track
    recent = list(dict.fromkeys(reversed(finished)))
    tired = {artist for artist, n in skips.items() if n >= 2}
    return SessionSignals(heard, recent, tired, list(reversed(songs.values())))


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
        discovery_pool: Callable[..., Awaitable[DiscoveryPool]],
        similar: SimilarSongs | None,
        hold: Callable[[asyncio.Task], None],
        store: Callable[[list[TrackDTO]], Awaitable[None]],
    ) -> None:
        self.catalog = catalog
        self.navidrome = navidrome
        self.discovery_pool = discovery_pool
        self.similar = similar
        self.hold = hold  # Keeps work going that a radio didn't wait for
        self.store = store

    @property
    def _knows_songs(self) -> bool:
        return self.similar is not None and self.similar.is_enabled

    def _start(self, work: Coroutine[Any, Any, None]) -> asyncio.Task[None]:
        async def _run() -> None:
            own_time()  # The radio stops waiting, the work goes on
            try:
                await work
            except Exception:
                logger.exception("Could not find songs for a radio")

        return asyncio.create_task(_run())

    async def _wait(self, *tasks: asyncio.Task[None]) -> None:
        left = time_left()
        await asyncio.wait(
            tasks, timeout=_PATIENCE_SEC if left is None else min(left, _PATIENCE_SEC)
        )

    async def create(
        self,
        profile: TasteProfile,
        password: str,
        seed: dict[str, Any],
        rng: random.Random,
        *,
        recent: set[str] | None = None,
    ) -> RadioPool:
        """``recent`` are the listener's own songs that the last few radios played."""
        pool = RadioPool(username=profile.username, seed=seed, label=seed_label(seed))
        pool.recent = recent or set()
        track = seed.get("seed_track") or {}
        credit = str(track.get("artist") or seed.get("seed_artist") or "")
        mood = normalize_mood(seed.get("mood"))

        if not credit:
            shelf = await self.discovery_pool(profile, mood)
            pool.known = self._rested(profile, favourites(profile, profile.mood_songs(mood), rng))
            pool.fresh = discoveries(profile, shelf, rng, limit=90)
            return pool

        library_id = track.get("navidrome_id") or (
            track.get("id") if track.get("source") == "library" else None
        )
        if library_id:
            rows = await self.navidrome.get_similar_songs2(
                profile.username, password, str(library_id), count=40
            )
            pool.similar = [self.navidrome.song_to_dto(row) for row in rows]

        seeds = list(dict.fromkeys([lead_artist(credit), *split_artists(credit)]))[:3]
        pool.around = {artist_key(name) for name in seeds}
        pool.genres = self._seed_genres(profile, track, seeds)
        explored = self._start(self.explore(pool, profile, seeds, rng, of_seed=True))
        if self._knows_songs:
            program = self._start(self._from_program(pool, profile, track, seeds[0], rng))
            await self._wait(program, explored)
            if not explored.done() and len(pool.fresh) < _ENOUGH:
                await explored
            for task in (program, explored):
                if not task.done():
                    self.hold(task)
        else:
            await explored
        if len(pool.fresh) < 12:
            # A seed the catalog barely knows still deserves more than a handful of songs
            shelf = await self.discovery_pool(profile, "All")
            pool.fresh += discoveries(profile, shelf, rng, limit=40)
            pool.fresh = unique(pool.fresh)

        pool.known = self._own_part(pool, profile, rng)
        return pool

    @staticmethod
    def _seed_genres(profile: TasteProfile, track: dict[str, Any], seeds: list[str]) -> set[str]:
        """The main genre of the seed, or of its artists."""
        if track and (genres := profile.genres_of(TrackDTO.model_validate(track))[:1]):
            return set(genres)
        found: set[str] = set()
        for name in seeds:
            genres = (profile.facts.get(artist_key(name)) or {}).get("genres")
            if not genres and (songs := profile.library.songs_by(name)):
                genres = profile.genres_of(songs[0])
            found |= set((genres or [])[:1])
        return found

    def _own_part(
        self, pool: RadioPool, profile: TasteProfile, rng: random.Random
    ) -> list[TrackDTO]:
        """The listener's songs that belong to this radio, the closest to its seed first.

        Songs the program named, then songs by artists around the seed, then its genre. A
        favourite with none of these stays out and new songs take its place: the balance of a
        mode is the most of the listener's songs a radio holds, not a number to make up. Songs
        the last few radios had step back.
        """
        named = {normalize_key(t.artist, t.title) for t in pool.named}
        nearby = {t.id for t in pool.similar}

        def closeness(song: TrackDTO) -> int | None:
            if normalize_key(song.artist, song.title) in named:
                return 0
            if song.id in nearby or artist_key(lead_artist(song.artist)) in pool.around:
                return 1
            return 2 if set(profile.genres_of(song)[:1]) & pool.genres else None

        songs = favourites(profile, profile.library.songs, rng, temperature=3.0)
        ranked = []
        for song in unique([*pool.named, *pool.similar, *songs]):
            close = closeness(song)
            if close is not None:
                recent = normalize_key(song.artist, song.title) in pool.recent
                ranked.append((close + recent, recent, len(ranked), song))
        fitting = profile.playable(row[-1] for row in sorted(ranked, key=lambda row: row[:3]))
        analytics = profile.analytics
        rested = [
            t
            for t in fitting
            if analytics.now - analytics.last_heard(normalize_key(t.artist, t.title)) > _DAY
        ]
        return (rested or fitting)[:_KNOWN_SONGS]

    async def _own_songs(self, profile: TasteProfile, artist: str) -> list[TrackDTO]:
        """The songs that stand for an artist: what the listener plays most, else the best known."""
        key = artist_key(artist)
        played = sorted(
            (
                stat
                for stat in profile.analytics.track_stats.values()
                if artist_key(lead_artist(stat.track.artist)) == key
                and stat.plays_total > stat.skips
            ),
            key=lambda stat: (stat.plays_total - stat.skips, stat.last_played_at),
            reverse=True,
        )
        if played:
            return [stat.track for stat in played[:_SEEDS]]
        top = await self.catalog.get_artist_top_tracks(
            artist, limit=10, titles=profile.known_titles(artist)
        )
        return (top or profile.library.songs_by(artist))[:_SEEDS]

    async def _from_program(
        self,
        pool: RadioPool,
        profile: TasteProfile,
        track: dict[str, Any],
        artist: str,
        rng: random.Random,
    ) -> None:
        if track:
            seeds = [TrackDTO.model_validate(track)]
        else:
            seeds = await self._own_songs(profile, artist)
        songs, owned, artists = await self._similar_to(profile, seeds, rng)
        pool.fresh = unique([*songs, *pool.fresh])
        pool.named = unique([*owned, *pool.named])
        pool.around |= artists
        pool.known = self._own_part(pool, profile, rng)

    async def _similar_to(
        self, profile: TasteProfile, seeds: list[TrackDTO], rng: random.Random
    ) -> tuple[list[TrackDTO], list[TrackDTO], set[str]]:
        """New and owned songs that go with these, the closest first, and who they are by."""
        strands, _ = await asked_strands(
            self.similar, profile, [Seed(t, 1.0) for t in seeds], unhurried=True
        )
        fresh = unique(interleave([s.songs for s in strands]))
        # Closest first, with only a light shuffle, so two radios from one song differ a little
        order = sorted(range(len(fresh)), key=lambda i: i + rng.uniform(0.0, 3.0))
        songs = await playable(self.similar, [fresh[i] for i in order[:_PROGRAM_SONGS]])
        owned = profile.playable(unique(interleave([s.owned for s in strands])))
        return songs, owned, set().union(*(s.artists for s in strands))

    async def follow(
        self,
        pool: RadioPool,
        profile: TasteProfile,
        finished: list[TrackDTO],
        rng: random.Random,
    ) -> None:
        """Bring in songs that go with what the listener just finished."""
        if not self._knows_songs:
            return
        new = {
            f"song:{normalize_key(t.artist, t.title)}": t
            for t in finished[:_SEEDS]
            if f"song:{normalize_key(t.artist, t.title)}" not in pool.explored
        }
        if not new:
            return
        pool.explored.update(new)

        async def _bring() -> None:
            songs, owned, _ = await self._similar_to(profile, list(new.values()), rng)
            # Taking turns with what was waiting keeps the radio close to where it started
            pool.fresh = unique(interleave([songs, pool.fresh]))
            pool.named = unique(interleave([owned, pool.named]))
            pool.known = self._own_part(pool, profile, rng)

        task = self._start(_bring())
        await self._wait(task)
        if not task.done():
            self.hold(task)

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
        self,
        pool: RadioPool,
        profile: TasteProfile,
        artists: list[str],
        rng: random.Random,
        *,
        of_seed: bool = False,
    ) -> None:
        """Add songs from around these artists.

        With ``of_seed`` they are the seed's, so those around them count as close to it.
        """
        todo = [a for a in artists if a and artist_key(a) not in pool.explored][:4]
        if not todo:
            return
        pool.explored.update(artist_key(a) for a in todo)
        results = await gather_ok(
            [
                *(
                    self.catalog.get_artist_radio(a, limit=40, titles=profile.known_titles(a))
                    for a in todo
                ),
                *(
                    self.catalog.get_related_artists(a, limit=12, titles=profile.known_titles(a))
                    for a in todo
                ),
                *(
                    self.catalog.get_artist_top_tracks(a, limit=20, titles=profile.known_titles(a))
                    for a in todo
                ),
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
        await self.store(found_songs)  # A song may be served the moment it is in the pool
        pool.fresh = unique([*pool.fresh, *found_songs])
        if of_seed:
            pool.around |= set(cards)
            pool.around |= {artist_key(lead_artist(t.artist)) for songs in radios for t in songs}
            pool.known = self._own_part(pool, profile, rng)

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
        seed_artist = pool.seed.get("seed_artist")
        if seed_artist and not track:
            lane = [
                t
                for t in [*pool.fresh, *pool.known]
                if artist_key(lead_artist(t.artist)) == artist_key(lead_artist(seed_artist))
                and wanted(t)
                and normalize_key(t.artist, t.title) not in skip_keys
                and (t.in_library or is_fresh(t, profile, rest_days=30.0))
            ]
            songs = _come_back(songs, lane)
        return [explain(profile.present(t), profile.analytics) for t in songs]


def _come_back(songs: list[TrackDTO], lane: list[TrackDTO]) -> list[TrackDTO]:
    """A radio from an artist returns to them about every fifth song.

    The one of theirs takes the place of a song of the same kind, so the balance stays.
    """
    if not lane:
        return songs
    out = list(songs)
    theirs = artist_key(lead_artist(lane[0].artist))
    used = {normalize_key(t.artist, t.title) for t in out}
    for i in range(1, len(out), _COMES_BACK_EVERY):
        if any(artist_key(lead_artist(t.artist)) == theirs for t in out[max(0, i - 2) : i + 3]):
            continue
        pick = next(
            (
                t
                for t in lane
                if t.in_library == out[i].in_library
                and normalize_key(t.artist, t.title) not in used
            ),
            None,
        )
        if pick is not None:
            used.add(normalize_key(pick.artist, pick.title))
            out[i] = pick
    return out
