"""The engine behind Home, mixes, radio, releases and stats."""

import asyncio
import logging
import random
import secrets
import time
from collections import defaultdict
from collections.abc import Awaitable, Callable, Coroutine, Iterable
from contextlib import nullcontext
from datetime import UTC, date, datetime, timedelta
from itertools import islice
from typing import Any

from cadence.clients.catalog import (
    ExternalCatalogClient,
    Pace,
    artist_key,
    artist_keys,
    count_lookups,
    current_pace,
    hurry,
    lead_artist,
    normalize_key,
    without_hurry,
)
from cadence.clients.navidrome import NavidromeClient
from cadence.clients.similar import SimilarSongs
from cadence.db import Database
from cadence.engine import home, mixes, neighbours, releases, stats, waiting
from cadence.engine.analytics import build_listening_pulse, explain, resolve_time_bucket
from cadence.engine.cache import SingleFlight
from cadence.engine.candidates import (
    DiscoveryPool,
    build_discovery_pool,
    gather_ok,
    is_fresh,
    unique,
)
from cadence.engine.library import LibrarySnapshot, load_library
from cadence.engine.plays import build_plays, hours_from_utc
from cadence.engine.radio import MODES, RadioBuilder, RadioPool, SessionSignals, read_signals
from cadence.engine.taste import (
    TasteProfile,
    build_taste_profile,
    normalize_mood,
)
from cadence.models import (
    HomeFeedResponse,
    ListeningPulseDTO,
    MixDetailResponse,
    MixStyle,
    RadioMode,
    RadioResponse,
    ReleaseDTO,
    SearchHomeResponse,
    SpeedDialItemDTO,
    StatsRange,
    StatsResponse,
    TrackDTO,
)

logger = logging.getLogger("cadence.engine")

MOOD_LABELS = ["All", "Chill", "Energize", "Discover"]

_LIBRARY_FRESH_SEC = 600.0
_PROFILE_FRESH_SEC = 300.0
_HISTORY_SEC = 200 * 86400
_HISTORY_LIMIT = 20_000
_IMPRESSION_MEMORY_SEC = 45 * 86400
_FACT_MAX_AGE_SEC = 45 * 86400
_FACTS_PER_RUN = 400
_FACT_PAUSE_SEC = 0.5
_RADIO_POOL_TTL_SEC = 3600.0
_RADIO_POOL_MAX = 32
_RECENT_RADIOS = 3  # Their songs step back in the next one
_OUTAGE_PAUSE_SEC = 600.0
_LATE_PAUSE_SEC = 20.0  # The similar songs program was slow, and its answers are kept by now
_POOL_SPARE_SEC = 1.0  # A page stops waiting for the pool this early, to build from it
_PART_SPARE_SEC = 0.75  # ...and this early for one part of a mix
_CARD_AT_LEAST_SEC = 0.5  # A mix that needs no lookups is made in less
_DAY_STARTS_AT = 4  # A late night still belongs to the day before
_POOL_NEIGHBOURS = 130
_GENRE_SEEDS = 8
_GENRE_ENOUGH = 40
_ARTIST_SEEDS = 8
_ARTIST_ENOUGH = 40
_ARTIST_OWN = 12  # New songs by the artist in their own mix, at most
_AROUND_ENOUGH = 60  # Fewer candidates than this and a kind of music is widened
_FINDS_SIZE = 30
_WEEKLY_SIZE = 50
_BENCH = 80  # Candidates kept aside for "give me a new one"
_SHOWN_REST_DAYS = 14
_SMALL_LOOKUPS = 60


def _keys(tracks: Iterable[TrackDTO]) -> set[str]:
    return {normalize_key(t.artist, t.title) for t in tracks}


def _dump(tracks: Iterable[TrackDTO]) -> list[dict[str, Any]]:
    return [t.model_dump(mode="json", exclude_none=True) for t in tracks]


def _load(rows: Iterable[dict[str, Any]]) -> list[TrackDTO]:
    return [TrackDTO.model_validate(row) for row in rows]


def _monday(day: date) -> str:
    return (day - timedelta(days=day.weekday())).isoformat()


def _worth_showing(detail: Any) -> bool:
    """Whether Home shows a mix. Some kinds need more songs than others to be worth a card."""
    if not isinstance(detail, MixDetailResponse):
        return False
    least = {"discovery": neighbours.MIN_FINDS, "artist": mixes.ARTIST_MIX_MIN}
    return len(detail.tracks) >= least.get(detail.mix.kind, 3)


class DiscoveryEngine:
    def __init__(
        self,
        db: Database,
        navidrome: NavidromeClient,
        catalog: ExternalCatalogClient,
        gain_for: Callable[[str], float | None] | None = None,
        similar: SimilarSongs | None = None,
    ) -> None:
        self.db = db
        self.navidrome = navidrome
        self.catalog = catalog
        self.gain_for = gain_for
        self.similar = similar
        self._shared = SingleFlight()
        self._background: set[asyncio.Task[Any]] = set()
        self._libraries: dict[str, LibrarySnapshot] = {}
        self._outdated: set[str] = set()
        self._activity: dict[str, int] = {}
        self._profiles: dict[tuple[str, str], tuple[tuple[Any, ...], float, TasteProfile]] = {}
        self._facts: dict[str, dict[str, Any]] | None = None
        self._facts_version = 0
        self._availability_version = 0
        self._hour_offset: dict[str, int] = {}
        self._radio_pools: dict[str, RadioPool] = {}
        self._makeshift: dict[tuple[str, str], tuple[float, Any]] = {}
        self._prepared: set[tuple[str, date]] = set()
        self._release_paces: dict[str, Pace] = {}
        self._paces: dict[Any, Pace | None] = {}  # Of the shared work that is running
        self._finds_locks: defaultdict[str, asyncio.Lock] = defaultdict(asyncio.Lock)
        self._shown_lock = asyncio.Lock()
        self._subjects_locks: defaultdict[str, asyncio.Lock] = defaultdict(asyncio.Lock)
        self._radio = RadioBuilder(
            catalog,
            navidrome,
            self.discovery_pool,
            similar,
            self._hold,
            db.upsert_discovery_tracks,
        )

    # Background work

    def _in_background(
        self, name: str, work: Coroutine[Any, Any, Any], *, hurry: bool = False
    ) -> None:
        async def _run() -> None:
            waiting.own_time()
            try:
                with nullcontext() if hurry else without_hurry():
                    await work
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("Background work failed: %s", name)

        self._hold(asyncio.create_task(_run()))

    def _hold(self, task: asyncio.Task[Any]) -> None:
        """Keep work that nobody waits for, so it isn't lost and closing the server stops it."""
        self._background.add(task)
        task.add_done_callback(self._background.discard)
        task.add_done_callback(lambda done: done.cancelled() or done.exception())

    def _share(self, key: Any, work: Callable[[], Awaitable[Any]]) -> asyncio.Task[Any]:
        """The one running build of this. When a page joins a background one, it hurries."""
        task = self._shared.start(key, work)
        if key in self._paces:
            hurry(self._paces[key])
        else:
            self._paces[key] = current_pace()
            task.add_done_callback(lambda _: self._paces.pop(key, None))
        return task

    async def _soon(
        self, work: Coroutine[Any, Any, Any], *, spare: float = 0.0, at_least: float = 0.0
    ) -> Any | None:
        """What ``work`` gives, or None when the page can't wait. It is finished either way."""
        task = asyncio.create_task(work)
        self._hold(task)
        return await waiting.soon(task, spare=spare, at_least=at_least)

    def _redo_later(
        self,
        late: list[asyncio.Task],
        key: tuple[str, str],
        again: Callable[[], Awaitable[Any]],
    ) -> None:
        """Once the program has answered, make this again, in full.

        Called from the build that had to do without, after it kept what it made for now.
        """
        if not late:
            return
        build = asyncio.current_task()
        assert build is not None

        async def _wait() -> None:
            await asyncio.wait([*late, build])
            self._makeshift.pop(key, None)
            await again()

        self._in_background("late answers", _wait())

    def _kept(self, key: tuple[str, str]) -> Any | None:
        """Something made while the day's best wasn't to be had, still good for a moment."""
        until, value = self._makeshift.get(key, (0.0, None))
        return value if time.monotonic() < until else None

    def _keep_for_now(
        self, key: tuple[str, str], value: Any, seconds: float = _OUTAGE_PAUSE_SEC
    ) -> None:
        now = time.monotonic()
        self._makeshift = {k: v for k, v in self._makeshift.items() if now < v[0]}
        self._makeshift[key] = (now + seconds, value)

    async def aclose(self) -> None:
        for task in self._background:
            task.cancel()
        await asyncio.gather(*self._background, return_exceptions=True)
        await self._shared.aclose()

    # What changed

    def note_activity(self, username: str) -> None:
        """New plays, likes or feedback: the next request sees them."""
        self._activity[username] = self._activity.get(username, 0) + 1

    def library_changed(self, username: str) -> None:
        """Something was saved, liked or deleted, so read the library again."""
        self._outdated.add(username)
        self.note_activity(username)

    def availability_changed(self) -> None:
        """A catalog track stopped working, or works again. That is true for every listener."""
        self._availability_version += 1

    # The listener's own day

    def local_now(self, username: str, local_hour: int | None = None) -> datetime:
        utc = datetime.now(UTC)
        if local_hour is not None:
            self._hour_offset[username] = hours_from_utc(local_hour, utc.hour)
        offset = self._hour_offset.get(username)
        if offset is None:
            return datetime.now()
        return (utc + timedelta(hours=offset)).replace(tzinfo=None)

    def listener_day(self, username: str, local_hour: int | None = None) -> date:
        return (self.local_now(username, local_hour) - timedelta(hours=_DAY_STARTS_AT)).date()

    # Library and taste

    async def library(
        self, username: str, password: str, *, refresh: bool = False
    ) -> LibrarySnapshot:
        known = self._libraries.get(username)
        age = time.monotonic() - known.loaded_at if known else float("inf")
        must_wait = known is None or refresh or username in self._outdated
        if known is not None and not must_wait and age < _LIBRARY_FRESH_SEC:
            return known

        async def _load() -> LibrarySnapshot:
            self._outdated.discard(username)
            try:
                snapshot = await load_library(self.navidrome, username, password)
            except Exception:
                self._outdated.add(username)
                raise
            self._libraries[username] = snapshot
            return snapshot

        task = self._shared.start(("library", username), _load)
        if not must_wait and known is not None:
            return known
        try:
            return await asyncio.shield(task)
        except Exception:
            if known is None:
                raise
            logger.warning("Navidrome did not answer, using the library read earlier")
            return known

    async def facts(self) -> dict[str, dict[str, Any]]:
        if self._facts is None:
            self._facts = await self.db.get_artist_facts()
        return self._facts

    async def profile(
        self,
        username: str,
        password: str,
        *,
        local_hour: int | None = None,
        refresh: bool = False,
    ) -> TasteProfile:
        hour = self.local_now(username, local_hour).hour
        library = await self.library(username, password, refresh=refresh)
        key = (username, resolve_time_bucket(hour)[0])
        version = (
            self._activity.get(username, 0),
            library.loaded_at,
            self._facts_version,
            self._availability_version,
        )
        cached = self._profiles.get(key)
        if (
            cached is not None
            and cached[0] == version
            and time.monotonic() - cached[1] < _PROFILE_FRESH_SEC
        ):
            return cached[2]

        async def _build() -> TasteProfile:
            now = int(time.time())
            events, feedback, unplayable, impressions, facts = await asyncio.gather(
                self.db.get_listening_events(
                    username, since_ts=now - _HISTORY_SEC, limit=_HISTORY_LIMIT
                ),
                self.db.get_feedback(username),
                self.db.get_unplayable_ids(),
                self.db.get_impressions(username, now - _IMPRESSION_MEMORY_SEC),
                self.facts(),
            )
            # In a thread: a big library takes a moment, and songs are playing meanwhile
            profile = await asyncio.to_thread(
                build_taste_profile,
                username,
                library,
                events,
                facts=facts,
                feedback=feedback,
                unplayable_ids=unplayable,
                impressions=impressions,
                gain_for=self.gain_for,
                local_hour=hour,
            )
            self._profiles[key] = (version, time.monotonic(), profile)
            return profile

        return await self._shared.run(("profile", key, version), _build)

    async def _learn_artists(self, names: list[str], profile: TasteProfile | None = None) -> None:
        """Fetch genres and pictures for artists we know nothing about, slowly."""
        facts = await self.facts()
        now = int(time.time())
        todo = {
            artist_key(name): name
            for name in names
            if artist_key(name)
            and now - (facts.get(artist_key(name)) or {}).get("fetched_at", 0) > _FACT_MAX_AGE_SEC
        }
        learned = failed_in_a_row = 0
        for key, name in list(todo.items())[:_FACTS_PER_RUN]:
            titles = profile.known_titles(name) if profile else []
            with count_lookups() as lookups:
                known = await self.catalog.get_artist_facts(name, titles=titles)
            if lookups.failed:
                failed_in_a_row += 1
                if failed_in_a_row >= 3:
                    break  # The catalog is down. A later run asks again
                continue
            failed_in_a_row = 0
            found = known or {
                "name": name,
                "deezer_id": None,
                "picture_url": None,
                "genres": [],
                "fans": 0,
            }
            await self.db.store_artist_fact(key, **found)
            facts[key] = {**found, "fetched_at": now}
            learned += 1
            if learned % 25 == 0:
                self._facts_version += 1
            await asyncio.sleep(_FACT_PAUSE_SEC)
        if learned:
            self._facts_version += 1
            logger.info("Learned genres for %d artists", learned)

    def _learn_in_background(self, profile: TasteProfile, extra: list[str]) -> None:
        names = [
            *profile.top_artists,
            *extra,
            *dict.fromkeys(lead_artist(t.artist) for t in profile.library.songs),
        ]
        self._in_background(
            "artist genres",
            self._shared.run("facts", lambda: self._learn_artists(names, profile)),
        )

    # Discovery

    async def discovery_pool(self, profile: TasteProfile, mood: str) -> DiscoveryPool:
        """Today's candidates. They are drawn once a day, so shelves stay put.

        A page that can't wait gets the last choice made, or none, and today's next time.
        """
        day = self.listener_day(profile.username)
        pool = await waiting.soon(self._start_pool(profile, mood, day), spare=_POOL_SPARE_SEC)
        return pool if pool is not None else await self._last_pool(profile.username, mood)

    async def _last_pool(self, username: str, mood: str) -> DiscoveryPool:
        prefix = f"pool:{'All' if mood == 'Discover' else mood}:"
        keys = [k for k in await self.db.get_mix_snapshot_keys(username) if k.startswith(prefix)]
        stored = await self.db.get_mix_snapshot(username, max(keys)) if keys else None
        pool = DiscoveryPool.from_payload(stored or {})
        pool.reliable = False
        return pool

    def _prepare_tomorrow(self, profile: TasteProfile) -> None:
        day = self.listener_day(profile.username) + timedelta(days=1)
        if (profile.username, day) in self._prepared:
            return
        self._prepared = {p for p in self._prepared if p[1] >= day - timedelta(days=1)}
        self._prepared.add((profile.username, day))
        self._in_background("tomorrow's songs", self._prepare(profile, day))
        self._in_background("old data", self.db.prune_expired())

    async def _prepare(self, profile: TasteProfile, day: date) -> None:
        """Look up tomorrow's songs today, so the first visit doesn't have to wait for them."""
        today = self.listener_day(profile.username)
        subjects = self._mix_subjects(profile)
        steps: list[Callable[[], Awaitable[Any]]] = [
            # Today's playlists first, so that tomorrow's don't repeat them
            lambda: asyncio.shield(self._start_finds(profile, today)),
            lambda: self._pool_for(profile, "All", day),
            lambda: asyncio.shield(self._start_finds(profile, day)),
            *(
                lambda artist=artist: self._artist_songs(profile, artist, day)
                for artist in subjects["artists"]
            ),
            *(
                lambda genre=genre: self._genre_songs(profile, genre, day)
                for genre in subjects["genres"]
            ),
        ]
        for step in steps:
            with without_hurry():  # Each its own, so that a page hurries only what it waits for
                await step()

    async def _unseen(self, username: str, prefix: str, day: date) -> Any | None:
        """What was prepared for a day the listener stayed away, so nobody has seen it yet."""
        last_visit = await self.db.get_mix_snapshot_day(username, "subjects")
        if last_visit is None or day != self.listener_day(username):
            return None
        days = [
            key.removeprefix(prefix)
            for key in await self.db.get_mix_snapshot_keys(username)
            if key.startswith(prefix)
        ]
        unseen = [d for d in days if last_visit < d < day.isoformat()]
        return await self.db.get_mix_snapshot(username, prefix + max(unseen)) if unseen else None

    @staticmethod
    def _seed_rng(username: str, day: date, mood: str) -> random.Random:
        """The pool and the day's playlists start from the same songs, so ask about them once."""
        return random.Random(f"{username}:{day.isoformat()}:seeds:{mood}")

    async def _pool_for(self, profile: TasteProfile, mood: str, day: date) -> DiscoveryPool:
        return await asyncio.shield(self._start_pool(profile, mood, day))

    def _start_pool(
        self, profile: TasteProfile, mood: str, day: date
    ) -> asyncio.Task[DiscoveryPool]:
        source_mood = "All" if mood == "Discover" else mood
        key = f"pool:{source_mood}:{day.isoformat()}"
        username = profile.username

        async def _build() -> DiscoveryPool:
            stored = await self.db.get_mix_snapshot(username, key)
            if stored is None:
                stored = await self._unseen(username, f"pool:{source_mood}:", day)
                if stored is not None:
                    await self.db.set_mix_snapshot(username, key, day.isoformat(), stored)
            if stored is not None:
                self._makeshift.pop((username, key), None)
                return DiscoveryPool.from_payload(stored)
            if (makeshift := self._kept((username, key))) is not None:
                return makeshift
            seeds = neighbours.seed_songs(
                profile,
                source_mood,
                neighbours.POOL_SEEDS,
                self._seed_rng(username, day, source_mood),
            )
            late: list[asyncio.Task] = []
            whole = True

            async def near() -> list[TrackDTO]:
                nonlocal whole
                if self.similar is None or not self.similar.is_enabled:
                    return []
                tracks, unanswered, whole = await neighbours.song_neighbours(
                    self.similar, profile, seeds, limit=_POOL_NEIGHBOURS
                )
                late.extend(unanswered)
                return tracks

            rng = random.Random(f"{username}:{key}")
            with count_lookups() as lookups:
                pool = await build_discovery_pool(
                    self.catalog, profile, mood=source_mood, rng=rng, neighbours=near()
                )
            pool.reliable = lookups.reliable and whole
            await self.db.upsert_discovery_tracks(pool.tracks)
            if not pool.reliable:
                # Good enough for now, but the day deserves a full choice
                pause = _LATE_PAUSE_SEC if late else _OUTAGE_PAUSE_SEC
                self._keep_for_now((username, key), pool, pause)
                self._redo_later(
                    late,
                    (username, key),
                    lambda: asyncio.shield(self._start_pool(profile, mood, day)),
                )
            elif pool.tracks:
                await self.db.set_mix_snapshot(username, key, day.isoformat(), pool.to_payload())
            self._learn_in_background(profile, [a.name for a in pool.artists])
            return pool

        return self._share((username, key), _build)

    # What a mix needs beyond the pool, looked up once a day

    async def _daily_songs(
        self,
        username: str,
        name: str,
        day: date,
        find: Callable[[], Awaitable[tuple[list[TrackDTO], bool, list[asyncio.Task]]]],
    ) -> tuple[list[TrackDTO], bool]:
        """A list of songs for one day, and whether it is all it should be.

        ``find`` gives the songs, whether every source has answered and what is still working.
        """
        today = day.isoformat()
        key = f"{name}:{today}"

        async def _build() -> tuple[list[TrackDTO], bool]:
            stored = await self.db.get_mix_snapshot(username, key, today)
            if stored is not None:
                return _load(stored), True
            if (makeshift := self._kept((username, key))) is not None:
                return makeshift, False
            with count_lookups() as lookups:
                songs, whole, late = await find()
            await self.db.upsert_discovery_tracks(songs)
            whole = whole and lookups.reliable
            if whole:
                await self.db.set_mix_snapshot(username, key, today, _dump(songs))
            else:
                self._keep_for_now((username, key), songs)
                self._redo_later(
                    late, (username, key), lambda: self._daily_songs(username, name, day, find)
                )
            return songs, whole

        return await asyncio.shield(self._share((username, key), _build))

    async def _artist_songs(
        self, profile: TasteProfile, artist: str, day: date
    ) -> tuple[list[TrackDTO], bool]:
        """What an artist mix holds besides the listener's own songs by the artist.

        New songs that go with their best songs by the artist, a few by the artist they don't
        have, and at the end their own songs that were named along the way.
        """

        async def _find() -> tuple[list[TrackDTO], bool, list[asyncio.Task]]:
            titles = profile.known_titles(artist)
            top = (
                await gather_ok(
                    [self.catalog.get_artist_top_tracks(artist, limit=30, titles=titles)]
                )
            )[0]
            seeds = neighbours.artist_seeds(profile, artist, _ARTIST_SEEDS) or [
                neighbours.Seed(t, 1.0) for t in profile.playable(top)[:_ARTIST_SEEDS]
            ]
            strands, late = await neighbours.asked_strands(self.similar, profile, seeds)
            near = neighbours.tally(profile, strands)
            if len(near) < _ARTIST_ENOUGH:
                radio = await gather_ok(
                    [self.catalog.get_artist_radio(artist, limit=40, titles=titles)]
                )
                near = unique(
                    [
                        *near,
                        *(
                            t.model_copy(update={"reason": f"Goes with {artist}"})
                            for t in radio[0]
                            if is_fresh(t, profile)
                        ),
                    ]
                )

            def theirs(track: TrackDTO) -> bool:
                return artist_key(artist) in artist_keys(track.artist)

            more = (
                t.model_copy(update={"reason": f"More from {artist}"})
                for t in top
                if theirs(t) and is_fresh(t, profile)
            )
            own = unique([*filter(theirs, near), *more])[:_ARTIST_OWN]
            others = iter(neighbours.capped((t for t in near if not theirs(t)), limit=60))
            songs: list[TrackDTO] = []
            for song in own:  # Every fourth song is by the artist
                songs += [song, *islice(others, 3)]
            songs = await neighbours.playable(self.similar, unique([*songs, *others]))
            self._learn_in_background(profile, [lead_artist(t.artist) for t in songs])
            named = profile.playable(unique(neighbours.interleave([s.owned for s in strands])))
            return [*songs, *named], neighbours.well_answered(strands, late), late

        return await self._daily_songs(
            profile.username, f"artist-songs:{artist_key(artist)}", day, _find
        )

    @staticmethod
    def _genre_seeds(profile: TasteProfile, genre: str, day: date) -> list[neighbours.Seed]:
        return neighbours.seed_songs(
            profile,
            "All",
            _GENRE_SEEDS,
            random.Random(f"{profile.username}:{day.isoformat()}:genre:{genre}"),
            only=lambda t: profile.genres_of(t)[:1] == [genre],
        )

    async def _genre_songs(
        self, profile: TasteProfile, genre: str, day: date
    ) -> tuple[list[TrackDTO], bool]:
        """New songs that go with the listener's songs of one genre."""

        async def _find() -> tuple[list[TrackDTO], bool, list[asyncio.Task]]:
            seeds = self._genre_seeds(profile, genre, day)
            strands, late = await neighbours.asked_strands(self.similar, profile, seeds)
            songs = neighbours.tally(profile, strands)
            if len(songs) < _GENRE_ENOUGH:
                artists = list(dict.fromkeys(s.artist for s in seeds))[:3]
                radios = await gather_ok(
                    self.catalog.get_artist_radio(a, limit=40, titles=profile.known_titles(a))
                    for a in artists
                )
                around = neighbours.interleave(
                    [t.model_copy(update={"reason": f"Goes with {artist}"}) for t in radio]
                    for artist, radio in zip(artists, radios, strict=True)
                )
                songs = unique([*songs, *around])
            fitting = [
                t
                for t in songs
                if is_fresh(t, profile) and profile.genres_of(t)[:1] in ([], [genre])
            ]
            found = await neighbours.playable(self.similar, neighbours.capped(fitting, limit=60))
            self._learn_in_background(profile, [lead_artist(t.artist) for t in found])
            return found, neighbours.well_answered(strands, late), late

        return await self._daily_songs(profile.username, f"genre:{genre}", day, _find)

    async def _openers(self, profile: TasteProfile, mood: str) -> dict[str, list[str]]:
        """Which songs may open which of today's mixes, see ``mixes.deal_openers``."""
        username = profile.username
        day = self.listener_day(username).isoformat()
        subjects = await self._subjects(profile)
        key = f"openers:{mood}"

        async def _deal() -> dict[str, list[str]]:
            stored = await self.db.get_mix_snapshot(username, key, day)
            if stored is not None and stored["subjects"] == subjects:
                return stored["hands"]
            hands = await asyncio.to_thread(
                mixes.deal_openers, profile, mood, subjects, f"{username}:{day}"
            )
            payload = {"subjects": subjects, "hands": hands}
            await self.db.set_mix_snapshot(username, key, day, payload)
            return hands

        return await asyncio.shield(self._share((username, key, day), _deal))

    # Playlists of new music: made together once a day, so that no song is in two of them

    def _start_finds(self, profile: TasteProfile, day: date) -> asyncio.Task[Any]:
        key = (profile.username, "finds", day)
        return self._share(key, lambda: self._build_finds(profile, day))

    async def _stored_finds(self, username: str, day: date) -> dict[str, Any]:
        daily = await self.db.get_mix_snapshot(username, f"finds:{day.isoformat()}", str(day))
        weekly = await self.db.get_mix_snapshot(username, f"weekly:{_monday(day)}", _monday(day))
        found = dict(daily or {})
        if weekly is not None:
            found[mixes.WEEKLY_FINDS] = weekly
        return found

    async def _todays_finds(self, username: str, day: date) -> dict[str, Any]:
        """The stored playlists, with those prepared while the listener stayed away as today's."""
        stored = await self._stored_finds(username, day)
        if not any(mix_id != mixes.WEEKLY_FINDS for mix_id in stored):
            unseen = await self._unseen(username, "finds:", day)
            if unseen is not None:
                key = f"finds:{day.isoformat()}"
                await self.db.set_mix_snapshot(username, key, day.isoformat(), unseen)
                stored |= unseen
        return stored

    @staticmethod
    def _usable(profile: TasteProfile, entry: dict[str, Any]) -> list[TrackDTO]:
        """A stored playlist without what was hidden, saved or found unplayable since."""
        return [
            profile.present(t)
            for t in profile.playable(_load(entry.get("tracks", [])))
            if normalize_key(t.artist, t.title) not in profile.library.by_key
        ]

    async def first_new_songs(self, username: str, password: str) -> list[TrackDTO]:
        """What each of today's playlists of new music starts with, as far as they are made."""
        profile = await self.profile(username, password)
        stored = await self._stored_finds(username, self.listener_day(username))
        firsts = []
        for entry in stored.values():
            # One song at a time, because the first one nearly always is the one
            for track in entry.get("tracks", []):
                if usable := self._usable(profile, {"tracks": [track]}):
                    firsts += usable
                    break
        return firsts

    async def _last_finds(self, username: str, day: date) -> dict[str, Any]:
        keys = await self.db.get_mix_snapshot_keys(username)
        found: dict[str, Any] = {}
        for prefix, until in (("finds:", day.isoformat()), ("weekly:", _monday(day))):
            earlier = [k for k in keys if k.startswith(prefix) and k < prefix + until]
            stored = await self.db.get_mix_snapshot(username, max(earlier)) if earlier else None
            if stored is not None:
                found |= {mixes.WEEKLY_FINDS: stored} if prefix == "weekly:" else stored
        return found

    async def _build_finds(self, profile: TasteProfile, day: date) -> dict[str, Any]:
        username = profile.username
        key = f"finds:{day.isoformat()}"
        stored = await self._todays_finds(username, day)
        has_weekly = mixes.WEEKLY_FINDS in stored
        has_daily = any(mix_id != mixes.WEEKLY_FINDS for mix_id in stored)
        if has_weekly and has_daily:
            return stored
        if (makeshift := self._kept((username, key))) is not None:
            return makeshift
        with count_lookups() as lookups:
            lists, answered, late = await self._new_finds(profile, day, stored, has_daily=has_daily)
        self._learn_little_known(profile, lists)
        if not lookups.reliable or not answered:
            # Good enough for now. The day's own lists are made once every source has answered
            pause = _LATE_PAUSE_SEC if late else _OUTAGE_PAUSE_SEC
            self._keep_for_now((username, key), lists, pause)
            self._redo_later(
                late, (username, key), lambda: asyncio.shield(self._start_finds(profile, day))
            )
            return lists
        daily = {k: v for k, v in lists.items() if k != mixes.WEEKLY_FINDS}
        if not has_weekly and lists[mixes.WEEKLY_FINDS]["tracks"]:
            monday = _monday(day)
            await self.db.set_mix_snapshot(
                username, f"weekly:{monday}", monday, lists[mixes.WEEKLY_FINDS]
            )
        if not has_daily and any(entry["tracks"] for entry in daily.values()):
            await self.db.set_mix_snapshot(username, key, day.isoformat(), daily)
        return lists

    async def _new_finds(
        self,
        profile: TasteProfile,
        day: date,
        stored: dict[str, Any],
        *,
        has_daily: bool,
    ) -> tuple[dict[str, Any], bool, list[asyncio.Task]]:
        """Fill in whatever of the week's and the day's playlists isn't there yet.

        With the lists come whether the program answered for enough songs, and what it is still
        working on.
        """
        username = profile.username
        seeds = neighbours.seed_songs(
            profile, "All", neighbours.DAY_SEEDS, self._seed_rng(username, day, "All")
        )
        strands, late = await neighbours.asked_strands(self.similar, profile, seeds)
        answered = neighbours.well_answered(strands, late)
        await neighbours.catalog_strands(self.catalog, profile, strands)
        pool = await self._pool_for(profile, "All", day)
        corners = neighbours.interleave([s.songs for s in strands])
        everything = unique([*corners, *pool.new, *pool.known])
        # Not today's own: a list built again the same day may keep what it showed earlier
        resting = await self._resting(username, day, before=day)
        lists = dict(stored)
        taken = {key for entry in lists.values() for key in _keys(_load(entry["tracks"]))}

        async def _fill(
            mix_id: str, candidates: list[TrackDTO], size: int, artists: list[str]
        ) -> None:
            rng = random.Random(f"{username}:{day.isoformat()}:{mix_id}")
            entry = await self._playlist(candidates, size, rng, taken=taken, resting=resting)
            lists[mix_id] = {**entry, "artists": artists}
            taken.update(_keys(_load(entry["tracks"])))

        if mixes.WEEKLY_FINDS not in lists:
            await _fill(mixes.WEEKLY_FINDS, everything, _WEEKLY_SIZE, [])
        if has_daily:
            return lists, answered, late
        facts = await self.facts()
        small = [t for t in everything if neighbours.little_known(facts, t)]
        if len(small) >= neighbours.MIN_FINDS:
            await _fill(mixes.SMALL_ARTISTS, small, _FINDS_SIZE, [])
        named: set[str] = set()
        for mix_id, group in zip(mixes.AROUND, neighbours.kinds(strands), strict=False):
            artists = neighbours.leading_artists(group)
            artists.sort(key=lambda a: artist_key(a) in named)  # Never "If you like X" twice
            named.add(artist_key(artists[0]))
            near, rest = neighbours.closest_to(group, artists[0])
            songs = neighbours.tally(profile, near)
            if len([t for t in songs if not _keys([t]) & taken]) < _AROUND_ENOUGH:
                rng = random.Random(f"{username}:{day.isoformat()}:{mix_id}:wider")
                songs = unique([*songs, *await neighbours.widen(self.catalog, profile, near, rng)])
            songs = unique([*songs, *neighbours.tally(profile, rest)])
            await _fill(mix_id, songs, _FINDS_SIZE, artists)
        return lists, answered, late

    async def _playlist(
        self,
        candidates: list[TrackDTO],
        size: int,
        rng: random.Random,
        *,
        taken: set[str],
        resting: dict[str, str],
    ) -> dict[str, Any]:
        """Draw one playlist and keep the next best aside for a new version."""
        wanted = size
        if self.similar is not None and not self.similar.plays_anything:
            wanted += size // 3  # Some of the program's songs aren't in the catalog
        picked = neighbours.choose(candidates, wanted, rng, taken=taken, resting=resting)
        tracks = (await neighbours.playable(self.similar, picked))[:size]
        await self.db.upsert_discovery_tracks(tracks)
        used = taken | _keys(picked)
        bench = [t for t in candidates if normalize_key(t.artist, t.title) not in used]
        return {"tracks": _dump(tracks), "bench": _dump(bench[:_BENCH])}

    async def _resting(
        self, username: str, day: date, *, before: date | None = None
    ) -> dict[str, str]:
        """Songs these playlists showed lately, with the day they were last shown."""
        log = await self.db.get_mix_snapshot(username, "finds-shown") or {}
        since = (day - timedelta(days=_SHOWN_REST_DAYS)).isoformat()
        until = before.isoformat() if before else "9999"
        resting = {key: when for when in sorted(log) if since <= when < until for key in log[when]}
        today = self.listener_day(username)
        if day > today:  # Today's may not have been opened yet
            for entry in (await self._stored_finds(username, today)).values():
                for key in _keys(_load(entry["tracks"])):
                    resting.setdefault(key, today.isoformat())
        return resting

    async def _note_shown(self, username: str, day: date, tracks: list[TrackDTO]) -> None:
        async with self._shown_lock:
            log = await self.db.get_mix_snapshot(username, "finds-shown") or {}
            today = day.isoformat()
            new = _keys(tracks) - set(log.get(today, []))
            if not new:
                return
            since = (day - timedelta(days=_SHOWN_REST_DAYS)).isoformat()
            log = {when: keys for when, keys in log.items() if when >= since}
            log[today] = sorted(new | set(log.get(today, [])))
            await self.db.set_mix_snapshot(username, "finds-shown", today, log)
        await self._remember_shown(username, tracks)

    def _learn_little_known(self, profile: TasteProfile, lists: dict[str, Any]) -> None:
        """Ask how many fans a few of the candidates' artists have, for the Small Artists list."""
        known = self._facts or {}
        names = list(
            dict.fromkeys(
                lead_artist(row["artist"]) for entry in lists.values() for row in entry["bench"]
            )
        )
        unknown = [n for n in names if artist_key(n) not in known][:_SMALL_LOOKUPS]
        if unknown:
            self._in_background(
                "small artists",
                self._shared.run("small facts", lambda: self._learn_artists(unknown, profile)),
            )

    async def _keep_list(self, username: str, day: date, mix_id: str, entry: dict) -> None:
        """Put one new version in the place of the old, wherever that one was kept."""
        if mix_id == mixes.WEEKLY_FINDS:
            key, when = f"weekly:{_monday(day)}", _monday(day)
            stored = await self.db.get_mix_snapshot(username, key, when)
        else:
            key, when = f"finds:{day.isoformat()}", day.isoformat()
            stored = await self.db.get_mix_snapshot(username, key, when)
        if stored is None:
            makeshift = self._kept((username, f"finds:{day.isoformat()}"))
            if makeshift is not None:
                makeshift[mix_id] = entry
            return
        payload = entry if mix_id == mixes.WEEKLY_FINDS else {**stored, mix_id: entry}
        await self.db.set_mix_snapshot(username, key, when, payload)

    async def _small_artists(
        self, profile: TasteProfile, day: date, lists: dict[str, Any]
    ) -> dict[str, Any] | None:
        """Made later from the candidates left over, once enough is known about their artists."""
        facts = await self.facts()
        candidates = [
            t
            for entry in lists.values()
            for t in _load(entry["bench"])
            if neighbours.little_known(facts, t)
        ]
        if len(candidates) < neighbours.MIN_FINDS:
            return None
        taken = {
            key
            for mix_id, entry in lists.items()
            if mix_id != mixes.SMALL_ARTISTS
            for key in _keys(_load(entry["tracks"]))
        }
        rng = random.Random(f"{profile.username}:{day.isoformat()}:{mixes.SMALL_ARTISTS}")
        resting = await self._resting(profile.username, day)
        entry = await self._playlist(candidates, _FINDS_SIZE, rng, taken=taken, resting=resting)
        if len(entry["tracks"]) < neighbours.MIN_FINDS:
            return None
        await self._keep_list(profile.username, day, mixes.SMALL_ARTISTS, entry)
        return entry

    async def _redraw(
        self,
        profile: TasteProfile,
        day: date,
        mix_id: str,
        lists: dict[str, Any],
        seed: int | None,
    ) -> dict[str, Any]:
        """A new version of one playlist. With a ``seed`` it is a look that replaces nothing."""
        entry = lists[mix_id]
        rng = random.Random(secrets.randbits(32) if seed is None else seed)
        size = _WEEKLY_SIZE if mix_id == mixes.WEEKLY_FINDS else _FINDS_SIZE
        current, bench = _load(entry["tracks"]), _load(entry["bench"])
        others = {
            key
            for other, listed in lists.items()
            if other != mix_id
            for key in _keys(_load(listed["tracks"]))
        }
        resting = await self._resting(profile.username, day)
        if seed is None:
            taken, candidates = others | _keys(current), bench
        else:
            taken, candidates = others, [*current, *bench]
        fresh = await self._playlist(candidates, size, rng, taken=taken, resting=resting)
        if len(fresh["tracks"]) < min(neighbours.MIN_FINDS, len(current)):
            both = [*bench, *current]
            fresh = await self._playlist(both, size, rng, taken=others, resting=resting)
        fresh["artists"] = entry.get("artists", [])
        if seed is None:
            used = _keys(_load(fresh["tracks"]))
            spare = unique([*_load(fresh["bench"]), *current])
            left = [t for t in spare if normalize_key(t.artist, t.title) not in used]
            fresh["bench"] = _dump(left[:_BENCH])
            await self._keep_list(profile.username, day, mix_id, fresh)
        return fresh

    async def _finds_mix(
        self,
        profile: TasteProfile,
        mix_id: str,
        *,
        refresh: bool = False,
        seed: int | None = None,
        listed: bool = False,
    ) -> MixDetailResponse | None:
        """One of the day's playlists.

        When they aren't made yet and the page can't wait, a card ``listed`` on Home is left out
        and a playlist asked for by name shows the last one there was.
        """
        username = profile.username
        day = self.listener_day(username)
        made = await waiting.soon(
            self._start_finds(profile, day), at_least=_CARD_AT_LEAST_SEC if listed else 0.0
        )
        if made is None and listed:
            return None
        if made is None:
            made = await self._last_finds(username, day)

        async with self._finds_locks[username]:
            lists = made | await self._stored_finds(username, day)
            entry = lists.get(mix_id)
            if mix_id == mixes.SMALL_ARTISTS and (
                entry is None or len(self._usable(profile, entry)) < neighbours.MIN_FINDS
            ):
                entry = await self._small_artists(profile, day, lists) or entry
            if entry is not None and (refresh or seed is not None):
                entry = await self._redraw(profile, day, mix_id, lists | {mix_id: entry}, seed)
        tracks = self._usable(profile, entry or {})
        if seed is None:
            await self._note_shown(username, day, tracks)
        artists = (entry or {}).get("artists", [])
        return mixes.finds_mix(profile, mix_id, artists, tracks, int(time.time()))

    # Mixes

    @staticmethod
    def _artist_candidates(profile: TasteProfile) -> list[str]:
        """Who could have an artist mix, the likeliest first."""
        owned = [n for n in profile.top_artists if len(profile.library.songs_by(n)) >= 2]
        return list(dict.fromkeys([*owned, *profile.top_artists]))

    def _mix_subjects(self, profile: TasteProfile) -> dict[str, list[str]]:
        owned = sum(len(profile.library.songs_by(n)) >= 2 for n in profile.top_artists)
        count = min(mixes.ARTIST_MIXES, owned or mixes.ARTIST_MIXES)
        return {
            "artists": self._artist_candidates(profile)[:count],
            "genres": profile.top_genres[: mixes.GENRE_MIXES],
        }

    async def _replace_thin(self, profile: TasteProfile, thin: list[str]) -> list[str]:
        """Give the places of artists whose mix came out too small to the next ones.

        Returns the ids of the mixes that now have another artist.
        """
        async with self._subjects_locks[profile.username]:
            subjects = await self._subjects(profile)
            dropped = {*subjects.get("thin", []), *thin}
            spare = [
                a
                for a in self._artist_candidates(profile)
                if a not in subjects["artists"] and a not in dropped
            ]
            changed: list[str] = []
            for number, name in enumerate(subjects["artists"]):
                if name in thin and spare:
                    subjects["artists"][number] = spare.pop(0)
                    changed.append(f"artist-mix-{number}")
            subjects["thin"] = sorted(dropped)
            day = self.listener_day(profile.username).isoformat()
            await self.db.set_mix_snapshot(profile.username, "subjects", day, subjects)
            return changed

    async def _subjects(self, profile: TasteProfile) -> dict[str, list[str]]:
        """Artist and genre mixes keep the same subject all day."""
        day = self.listener_day(profile.username).isoformat()
        stored = await self.db.get_mix_snapshot(profile.username, "subjects", day)
        hidden = stored is not None and any(map(profile.blocks_artist, stored["artists"]))
        if stored is not None and not hidden and (stored["genres"] or not profile.top_genres):
            return stored
        subjects = self._mix_subjects(profile)
        if stored is not None:
            # A hidden artist's place goes to the next favourite. The other mixes stay where
            # they are, so their cards keep opening the same songs
            spare = [a for a in subjects["artists"] if a not in stored["artists"]]
            subjects["artists"] = [
                spare.pop(0) if profile.blocks_artist(name) else name
                for name in stored["artists"]
                if spare or not profile.blocks_artist(name)
            ]
        else:
            # This notes the visit, after which nothing counts as unseen any more
            await self._todays_finds(profile.username, self.listener_day(profile.username))
        await self.db.set_mix_snapshot(profile.username, "subjects", day, subjects)
        return subjects

    async def _sources(
        self,
        profile: TasteProfile,
        mix_id: str,
        mood: str,
        rng: random.Random,
        *,
        wait_for_releases: bool,
    ) -> tuple[mixes.MixSources, bool]:
        """What a mix is made from, and whether that is everything it should be made from."""
        today = self.listener_day(profile.username)
        sources = mixes.MixSources(
            pool=await self.discovery_pool(profile, mood),
            openers=await self._openers(profile, mood),
            salt=f"{profile.username}:{today.isoformat()}",
        )
        complete = sources.pool.reliable
        kind, _, number = mix_id.rpartition("-")
        if kind in ("artist-mix", "genre-mix") and number.isdigit():
            subjects = await self._subjects(profile)
            names = subjects["artists" if kind == "artist-mix" else "genres"]
            subject = names[int(number)] if int(number) < len(names) else None
            if subject and kind == "artist-mix":
                sources.artist = subject
                made = await self._soon(
                    self._artist_songs(profile, subject, today), spare=_PART_SPARE_SEC
                )
                sources.artist_songs, found = made or ([], False)
                complete = complete and found
            elif subject:
                sources.genre = subject
                made = await self._soon(
                    self._genre_songs(profile, subject, today), spare=_PART_SPARE_SEC
                )
                sources.genre_songs, found = made or ([], False)
                complete = complete and found
        elif mix_id == "new-releases":
            username = profile.username
            day = self.listener_day(username).isoformat()
            stored = await self.db.get_mix_snapshot(username, "releases", day)
            found = await self._soon(
                self.releases(profile, wait=wait_for_releases), spare=_PART_SPARE_SEC
            )
            up_to_date = stored is not None or (
                wait_for_releases
                and await self.db.get_mix_snapshot(username, "releases", day) is not None
            )
            today = self.local_now(username).date()
            recent = releases.current_releases(found or [], profile, today, 120)
            with count_lookups() as lookups:
                released = await self._soon(
                    releases.released_tracks(self.catalog, recent, rng), spare=_PART_SPARE_SEC
                )
            sources.released = released or []
            complete = complete and up_to_date and lookups.reliable and released is not None
            await self.db.upsert_discovery_tracks(sources.released)
        return sources, complete

    async def build_mix(
        self,
        username: str,
        password: str,
        mix_id: str,
        *,
        mood: str = "All",
        mode: RadioMode | None = None,
        style: str = "natural",
        refresh: bool = False,
        seed: int | None = None,
        local_hour: int | None = None,
    ) -> MixDetailResponse:
        with waiting.page():
            profile = await self.profile(username, password, local_hour=local_hour)
            if mix_id in mixes.DISCOVERY_MIXES:
                # Always new music only, whatever mode, mood or style was asked for
                found = await self._finds_mix(profile, mix_id, refresh=refresh, seed=seed)
                assert found is not None  # Only a card on Home is ever left out
                return found
            return await self._mix(
                profile,
                mix_id,
                normalize_mood(mood),
                mode or mixes.default_mode(mix_id),
                mixes.normalize_style(style),
                refresh=refresh,
                seed=seed,
            )

    async def _mix(
        self,
        profile: TasteProfile,
        mix_id: str,
        mood: str,
        mode: RadioMode,
        style: MixStyle,
        *,
        refresh: bool = False,
        seed: int | None = None,
        wait_for_releases: bool = True,
    ) -> MixDetailResponse:
        username = profile.username
        day = self.listener_day(username).isoformat()
        variant = profile.analytics.time_bucket if mix_id == "time-mix" else ""
        kind, _, number = mix_id.rpartition("-")
        if kind in ("artist-mix", "genre-mix") and number.isdigit():
            names = (await self._subjects(profile))[f"{kind.removesuffix('-mix')}s"]
            variant = names[int(number)] if int(number) < len(names) else ""
        key = f"mix:{mix_id}:{mood}:{mode}:{style}:{variant}"
        if not refresh and seed is None:
            stored = await self.db.get_mix_snapshot(username, key, day)
            if stored is not None:
                detail = mixes.refreshed(MixDetailResponse.model_validate(stored), profile)
                if detail.tracks and not mixes.built_around_hidden(detail, profile):
                    return detail

        chosen_seed = secrets.randbits(32) if refresh and seed is None else seed
        rng = random.Random(f"{username}:{day}:{key}" if chosen_seed is None else chosen_seed)

        async def _build() -> MixDetailResponse:
            sources, complete = await self._sources(
                profile, mix_id, mood, rng, wait_for_releases=wait_for_releases
            )
            detail = await asyncio.to_thread(
                mixes.build_mix,
                profile,
                sources,
                mix_id=mix_id,
                mood=mood,
                mode=mode,
                style=style,
                rng=rng,
                now=int(time.time()),
            )
            if detail.tracks and seed is None and complete:
                await self.db.set_mix_snapshot(
                    username, key, day, detail.model_dump(mode="json", exclude_none=True)
                )
                await self._remember_shown(username, detail.tracks)
            return detail

        run_key = (username, day, key, chosen_seed, wait_for_releases)
        return await asyncio.shield(self._share(run_key, _build))

    async def _remember_shown(self, username: str, tracks: list[TrackDTO]) -> None:
        await self.db.record_impressions(
            username, [normalize_key(t.artist, t.title) for t in tracks if not t.in_library]
        )

    async def recently_offered(self, username: str, limit: int) -> list[TrackDTO]:
        """New songs this listener was shown, latest find first, without what was saved since."""
        shown = await self.db.get_impressions(username, int(time.time()) - _IMPRESSION_MEMORY_SEC)
        tracks = await self.db.get_recent_discovery_tracks(limit=5000)
        return [t for t in tracks if normalize_key(t.artist, t.title) in shown][:limit]

    # Home

    async def build_home(
        self,
        username: str,
        password: str,
        *,
        mood: str = "All",
        refresh: bool = False,
        local_hour: int | None = None,
    ) -> HomeFeedResponse:
        with waiting.page():
            return await self._home(
                username, password, normalize_mood(mood), refresh=refresh, local_hour=local_hour
            )

    async def _home(
        self,
        username: str,
        password: str,
        mood: str,
        *,
        refresh: bool,
        local_hour: int | None,
    ) -> HomeFeedResponse:
        profile = await self.profile(username, password, local_hour=local_hour, refresh=refresh)
        pool = await self.discovery_pool(profile, mood)
        subjects = await self._subjects(profile)
        order = mixes.mix_order(mood, len(subjects["artists"]), len(subjects["genres"]))
        if await self.db.get_mix_snapshot(username, "releases") is None:
            # The very first lookup still has to run, so there is nothing to make this one from
            order = [mix_id for mix_id in order if mix_id != "new-releases"]
        cards, (tiles, picks), found = await asyncio.gather(
            self._cards(profile, order, mood),
            self._shelves(profile, pool, mood, refresh=refresh),
            self.releases(profile, wait=False),
        )
        for mix_id, detail in zip(order, cards, strict=True):
            if isinstance(detail, BaseException):
                logger.warning("Could not build %s: %r", mix_id, detail)
        today = self.local_now(username).date()
        current = releases.current_releases(found, profile, today, 120)
        self._prepare_tomorrow(profile)  # Last, so that today's page comes first
        return HomeFeedResponse(
            mood=mood,
            moods=MOOD_LABELS,
            speed_dial=tiles,
            quick_picks=picks,
            made_for_you=[d.mix for d in cards if _worth_showing(d)],
            listen_again=home.visible_albums(profile, profile.library.recent_albums)[:12],
            recommended_artists=home.recommended_artists(profile, pool),
            new_in_library=home.visible_albums(profile, profile.library.newest_albums)[:12],
            worth_saving=home.worth_saving(profile),
            new_releases=releases.spread_out(current, 20),
            listening_pulse=self._pulse(profile),
            generated_at=int(time.time()),
            time_bucket=profile.analytics.time_bucket,
        )

    async def _cards(self, profile: TasteProfile, order: list[str], mood: str) -> list[Any]:
        """What Home's mixes hold: one entry for each id, None when there was no time for it."""

        async def _card(mix_id: str) -> MixDetailResponse | None:
            if mix_id in mixes.DISCOVERY_MIXES:
                return await self._finds_mix(profile, mix_id, listed=True)
            work = self._mix(
                profile,
                mix_id,
                mood,
                mixes.default_mode(mix_id),
                "natural",
                wait_for_releases=False,
            )
            return await self._soon(work, at_least=_CARD_AT_LEAST_SEC)

        cards = await asyncio.gather(*map(_card, order), return_exceptions=True)
        day = self.listener_day(profile.username)
        for _ in range(mixes.ARTIST_MIXES):  # The next artist may be a thin one too
            thin = []
            names = (await self._subjects(profile))["artists"]
            for mix_id, detail in zip(order, cards, strict=True):
                kind, _sep, number = mix_id.rpartition("-")
                if kind != "artist-mix" or not isinstance(detail, MixDetailResponse):
                    continue
                if len(detail.tracks) >= mixes.ARTIST_MIX_MIN or int(number) >= len(names):
                    continue
                # Only once everything about them has answered is it really too little
                key = f"artist-songs:{artist_key(names[int(number)])}:{day.isoformat()}"
                if (
                    await self.db.get_mix_snapshot(profile.username, key, day.isoformat())
                    is not None
                ):
                    thin.append(names[int(number)])
            changed = await self._replace_thin(profile, thin) if thin else []
            if not changed:
                break
            again = await asyncio.gather(*map(_card, changed), return_exceptions=True)
            for mix_id, detail in zip(changed, again, strict=True):
                cards[order.index(mix_id)] = detail
        return cards

    async def _shelves(
        self, profile: TasteProfile, pool: DiscoveryPool, mood: str, *, refresh: bool
    ) -> tuple[list[SpeedDialItemDTO], list[TrackDTO]]:
        """Speed dial and quick picks. They change with the time of day, not with every song."""
        username = profile.username
        day = self.listener_day(username).isoformat()
        key = f"shelves:{mood}:{profile.analytics.time_bucket}"
        stored = None if refresh else await self.db.get_mix_snapshot(username, key, day)
        if stored is not None:
            tiles = [SpeedDialItemDTO.model_validate(t) for t in stored["dial"]]
            picks = [TrackDTO.model_validate(t) for t in stored["picks"]]
        else:
            rng = random.Random(secrets.randbits(32) if refresh else f"{username}:{day}:{key}")
            tiles = home.speed_dial(profile, pool, mood, rng)
            picks = home.quick_picks(profile, pool, mood, rng)
            if (tiles or picks) and pool.reliable:
                payload = {
                    "dial": [t.model_dump(mode="json", exclude_none=True) for t in tiles],
                    "picks": [t.model_dump(mode="json", exclude_none=True) for t in picks],
                }
                await self.db.set_mix_snapshot(username, key, day, payload)
                if not refresh:
                    # Older apps refresh on every visit, which would wear out all new songs
                    await self._remember_shown(username, picks[: home.PICKS_SIZE])
        return home.refresh_tiles(tiles, profile), home.refresh_picks(picks, profile)

    def warm_home(self, username: str, password: str) -> None:
        self._in_background("first Home", self.build_home(username, password), hurry=True)

    @staticmethod
    def _pulse(profile: TasteProfile) -> ListeningPulseDTO:
        top = [profile.present(t) for t in mixes.replayed(profile, "All")[:5]]
        return build_listening_pulse(
            profile.analytics,
            top_artists=profile.top_artists,
            top_genres=profile.top_genres,
            top_tracks=[explain(t, profile.analytics) for t in top],
            owns_artist=profile.library.owns_artist,
            hidden=profile.blocked_artists,
        )

    async def build_insights(
        self, username: str, password: str, local_hour: int | None = None
    ) -> ListeningPulseDTO:
        return self._pulse(await self.profile(username, password, local_hour=local_hour))

    async def build_search_home(
        self, username: str, password: str, local_hour: int | None = None
    ) -> SearchHomeResponse:
        with waiting.page():
            profile = await self.profile(username, password, local_hour=local_hour)
            pool, recent = await asyncio.gather(
                self.discovery_pool(profile, "All"),
                self.db.get_recent_searches(username, limit=8),
            )
        return home.search_home(profile, pool, recent)

    # Releases

    async def releases(self, profile: TasteProfile, *, wait: bool = True) -> list[ReleaseDTO]:
        """Releases by followed artists, looked up once a day.

        Home doesn't wait for the lookup: it shows the last list and gets the new one next time.
        """
        username = profile.username
        day = self.listener_day(username).isoformat()
        key = (username, "releases", day)

        async def _find() -> list[ReleaseDTO]:
            today = self.local_now(username).date()
            try:
                with count_lookups() as lookups:
                    found = await releases.find_releases(self.catalog, profile, today)
            finally:
                self._release_paces.pop(username, None)
            if not lookups.reliable:
                last = await self.db.get_mix_snapshot(username, "releases") or []
                return [ReleaseDTO.model_validate(r) for r in last] or found
            payload = [r.model_dump(mode="json", exclude_none=True) for r in found]
            await self.db.set_mix_snapshot(username, "releases", day, payload)
            return found

        stored = await self.db.get_mix_snapshot(username, "releases", day)
        if stored is None:
            if wait:
                if pace := self._release_paces.get(username):
                    pace.can_wait = False  # Home started it, and now a page waits for it
                return await self._shared.run(key, _find)
            with without_hurry() as pace:
                self._shared.start(key, _find)
            self._release_paces.setdefault(username, pace)
            stored = await self.db.get_mix_snapshot(username, "releases") or []
        return [ReleaseDTO.model_validate(r) for r in stored]

    async def recent_releases(
        self, username: str, password: str, days: int = 120
    ) -> list[ReleaseDTO]:
        profile = await self.profile(username, password)
        today = self.local_now(username).date()
        return releases.current_releases(await self.releases(profile), profile, today, days)

    # Stats

    async def build_stats(
        self, username: str, password: str, wanted: StatsRange, local_hour: int | None = None
    ) -> StatsResponse:
        profile = await self.profile(username, password, local_hour=local_hour)
        plays = profile.analytics.plays
        if wanted in ("year", "all"):
            events = await self.db.get_listening_events(username, limit=200_000)
            plays = await asyncio.to_thread(build_plays, events)
        today = self.local_now(username, local_hour).date()
        return stats.build_stats(profile, plays, wanted, today)

    # Radio

    async def start_radio(
        self,
        username: str,
        password: str,
        *,
        seed_track: TrackDTO | None,
        seed_artist: str | None,
        mood: str | None,
        mode: RadioMode,
        count: int,
    ) -> RadioResponse:
        profile = await self.profile(username, password)
        seed = {
            "seed_track": seed_track.model_dump(mode="json") if seed_track else None,
            "seed_artist": seed_artist,
            "mood": mood,
        }
        session_id = secrets.token_hex(16)  # Never starts with "-", see create_user_session
        with waiting.page():
            pool = await self._new_radio_pool(session_id, profile, password, seed)
        after = [seed_track.artist] if seed_track else []
        return await self._serve_all_modes(session_id, pool, profile, mode, count, set(), after)

    async def _new_radio_pool(
        self, session_id: str, profile: TasteProfile, password: str, seed: dict[str, Any]
    ) -> RadioPool:
        recent = await self._radio_heard(profile.username, but=session_id)
        pool = await self._radio.create(profile, password, seed, random.Random(), recent=recent)
        await self.db.upsert_discovery_tracks(pool.fresh)
        now = time.monotonic()
        self._radio_pools = {
            session: known
            for session, known in self._radio_pools.items()
            if now - known.created_at <= _RADIO_POOL_TTL_SEC
        }
        while len(self._radio_pools) >= _RADIO_POOL_MAX:
            oldest = min(self._radio_pools, key=lambda s: self._radio_pools[s].created_at)
            del self._radio_pools[oldest]
        self._radio_pools[session_id] = pool
        return pool

    async def _radio_heard(self, username: str, *, but: str) -> set[str]:
        """The listener's own songs that the last few other radios played."""
        log = await self.db.get_mix_snapshot(username, "radio-library") or []
        return {key for session, keys in log if session != but for key in keys}

    async def _note_radio(self, username: str, session_id: str, tracks: list[TrackDTO]) -> None:
        keys = {normalize_key(t.artist, t.title) for t in tracks if t.in_library}
        async with self._shown_lock:
            log = await self.db.get_mix_snapshot(username, "radio-library") or []
            held = next((songs for session, songs in log if session == session_id), [])
            others = [row for row in log if row[0] != session_id]
            log = [[session_id, sorted(keys.union(held))], *others][:_RECENT_RADIOS]
            today = self.listener_day(username).isoformat()
            await self.db.set_mix_snapshot(username, "radio-library", today, log)

    async def _serve_all_modes(
        self,
        session_id: str,
        pool: RadioPool,
        profile: TasteProfile,
        mode: RadioMode,
        count: int,
        exclude: set[str],
        after: list[str],
        signals: SessionSignals | None = None,
    ) -> RadioResponse:
        """One answer for each mode, so switching between them is instant in the player."""
        by_mode = {
            m: self._radio.serve(
                pool, profile, m, count, exclude=exclude, signals=signals, after=after
            )
            for m in MODES
        }
        served = [normalize_key(t.artist, t.title) for t in by_mode[mode]]
        await self.db.save_radio_session(
            session_id, profile.username, pool.seed, mode, [*exclude, *served]
        )
        await self._note_radio(profile.username, session_id, by_mode[mode])
        await self._remember_shown(profile.username, by_mode[mode])
        return RadioResponse(
            session_id=session_id,
            mode=mode,
            seed_label=pool.label,
            tracks=by_mode[mode],
            mode_tracks=by_mode,
        )

    async def next_radio(
        self,
        username: str,
        password: str,
        *,
        session_id: str,
        mode: RadioMode | None,
        count: int,
        replace: bool = False,
    ) -> RadioResponse:
        session = await self.db.get_radio_session(session_id, username)
        if session is None:
            return await self.start_radio(
                username,
                password,
                seed_track=None,
                seed_artist=None,
                mood=None,
                mode=mode or "balanced",
                count=count,
            )
        active: RadioMode = mode or session["mode"]
        profile = await self.profile(username, password)
        with waiting.page():
            pool = self._radio_pools.get(session_id)
            if pool is None or time.monotonic() - pool.created_at > _RADIO_POOL_TTL_SEC:
                pool = await self._new_radio_pool(session_id, profile, password, session["seed"])
            signals = read_signals(profile, session["created_at"])
            after = [p.track.artist for p in profile.analytics.plays[-3:]]
            await self._radio.follow(pool, profile, signals.finished_songs, random.Random())
        if replace:
            # The listener changed the mode. What they heard stays out, the unheard rest may return
            return await self._serve_all_modes(
                session_id, pool, profile, active, max(count, 20), signals.heard, after, signals
            )

        exclude = set(session["served_keys"]) | signals.heard
        # Follow what the listener finished, then let the pool lead further out
        ahead = [t for t in pool.fresh if normalize_key(t.artist, t.title) not in exclude]
        if len(ahead) < count * 2:
            rng = random.Random()
            leads = [*signals.finished_artists[:4], *(lead_artist(t.artist) for t in pool.fresh)]
            for _ in range(3):
                unexplored = [
                    a
                    for a in dict.fromkeys(leads)
                    if artist_key(a) not in pool.explored and artist_key(a) not in signals.tired_of
                ]
                await self._radio.explore(pool, profile, unexplored[:3], rng)
                ahead = [t for t in pool.fresh if normalize_key(t.artist, t.title) not in exclude]
                if len(ahead) >= count * 2 or not unexplored:
                    break
                leads = [lead_artist(t.artist) for t in ahead]
            await self.db.upsert_discovery_tracks(ahead)

        tracks = self._radio.serve(
            pool, profile, active, count, exclude=exclude, signals=signals, after=after
        )
        served = [normalize_key(t.artist, t.title) for t in tracks]
        await self.db.save_radio_session(
            session_id, username, pool.seed, active, [*session["served_keys"], *served]
        )
        await self._note_radio(username, session_id, tracks)
        await self._remember_shown(username, tracks)
        return RadioResponse(
            session_id=session_id, mode=active, seed_label=pool.label, tracks=tracks
        )
