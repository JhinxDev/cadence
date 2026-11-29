"""YouTube Music-style Home, Mixes, and Infinite Radio engine."""

import asyncio
import random
import secrets
import time
from typing import Any

from cadence.clients.catalog import ExternalCatalogClient, normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.db import Database
from cadence.engine.taste import TasteProfile, build_taste_profile
from cadence.models import (
    ArtistCardDTO,
    HomeFeedResponse,
    MixCardDTO,
    MixDetailResponse,
    RadioMode,
    RadioResponse,
    SpeedDialItemDTO,
    TrackDTO,
)

MOOD_LABELS = ["All", "Chill", "Energize", "Discover"]
SUPPORTED_MOODS = [
    "All",
    "Chill",
    "Energize",
    "Discover",
    "Focus",
    "Late Night",
    "Workout",
    "Rap & Street",
]

MOOD_KEYWORDS: dict[str, tuple[str, ...]] = {
    "Energize": (
        "rap",
        "hip",
        "trap",
        "drill",
        "pop",
        "dance",
        "electro",
        "club",
        "energize",
        "fast",
    ),
    "Chill": ("lofi", "lo-fi", "chill", "r&b", "soul", "acoustic", "jazz", "soft", "emotional"),
    "Focus": (
        "instrumental",
        "lofi",
        "ambient",
        "soundtrack",
        "classical",
        "piano",
        "cinematic",
        "focus",
    ),
    "Workout": ("rap", "hip-hop", "rock", "metal", "electronic", "phonk", "workout", "heavy"),
    "Late Night": ("r&b", "night", "dark", "cloud", "synth", "chill", "late night"),
    "Rap & Street": ("rap", "street", "hip-hop", "trap", "drill", "freestyle"),
    "Discover": (),
}

MIX_CATALOG: dict[str, dict[str, str]] = {
    "supermix": {
        "title": "My Supermix",
        "subtitle": "Your heavy rotation blended with fresh finds",
        "accent": "#FF3B5C",
        "badge": "PERSONALIZED",
    },
    "discover-mix": {
        "title": "Discover Mix",
        "subtitle": "New artists & tracks tailored to your taste",
        "accent": "#7C5CFF",
        "badge": "NEW MUSIC",
    },
    "replay-mix": {
        "title": "Replay Mix",
        "subtitle": "The songs and albums you keep coming back to",
        "accent": "#F59E0B",
        "badge": "ON REPEAT",
    },
    "new-releases": {
        "title": "New Release Mix",
        "subtitle": "Recent drops from artists in your orbit",
        "accent": "#EC4899",
        "badge": "FRESH DROPS",
    },
    "forgotten-favorites": {
        "title": "Forgotten Favorites",
        "subtitle": "Starred tracks ready for a comeback",
        "accent": "#14B8A6",
        "badge": "REDISCOVER",
    },
}


def _dedupe_tracks(
    tracks: list[TrackDTO],
    exclude_keys: set[str] | None = None,
    library_keys: set[str] | None = None,
) -> list[TrackDTO]:
    seen: set[str] = set(exclude_keys or set())
    out: list[TrackDTO] = []
    for t in tracks:
        key = normalize_key(t.artist, t.title)
        if not key or key in seen:
            continue
        seen.add(key)
        if library_keys and t.source == "discovery" and key in library_keys:
            # Skip external duplicates already owned in Navidrome
            continue
        out.append(t)
    return out


def _matches_mood(track: TrackDTO, mood: str, profile: TasteProfile | None = None) -> bool:
    if mood in ("All", "Discover"):
        return True
    if profile is not None:
        if track.id in profile.vibe_track_ids.get(mood, set()):
            return True
        vibe_artists_low = {a.strip().lower() for a in profile.vibe_artists.get(mood, [])}
        if track.artist.strip().lower() in vibe_artists_low:
            return True
    keywords = MOOD_KEYWORDS.get(mood, ())
    if not keywords:
        return True
    haystack = f"{track.genre or ''} {track.album} {track.title} {track.reason or ''}".lower()
    if any(kw in haystack for kw in keywords):
        return True
    if mood in ("Energize", "Workout") and track.bpm and track.bpm >= 112:
        return True
    return bool(mood in ("Chill", "Focus", "Late Night") and track.bpm and track.bpm <= 105)


def _build_vibe_speed_dial(
    profile: TasteProfile,
    active_mood: str,
    discovery_tracks: list[TrackDTO],
) -> list[SpeedDialItemDTO]:
    if active_mood == "All":
        return profile.speed_dial

    items: list[SpeedDialItemDTO] = []
    seen_ids: set[str] = set()
    seen_artists: set[str] = set()

    if active_mood == "Discover":
        for pass_distinct in (True, False):
            for t in discovery_tracks:
                if len(items) >= 9:
                    break
                key = f"track:{t.id}"
                if key in seen_ids:
                    continue
                art_key = t.artist.strip().lower()
                if pass_distinct and art_key in seen_artists:
                    continue
                seen_ids.add(key)
                if art_key:
                    seen_artists.add(art_key)
                items.append(
                    SpeedDialItemDTO(
                        id=key,
                        kind="track",
                        title=t.title,
                        subtitle=t.artist,
                        artwork_url=t.artwork_url,
                        target_id=t.id,
                        tracks=[t],
                    )
                )
        return items

    for pl in profile.vibe_playlists.get(active_mood, [])[:2]:
        pid = str(pl.get("id", ""))
        key = f"playlist:{pid}"
        if not pid or key in seen_ids:
            continue
        seen_ids.add(key)
        cover = pl.get("coverArt") or pid
        items.append(
            SpeedDialItemDTO(
                id=key,
                kind="playlist",
                title=str(pl.get("name") or active_mood),
                subtitle=f"{int(pl.get('songCount') or 0)} tracks",
                artwork_url=f"/api/v1/artwork/{cover}",
                target_id=pid,
            )
        )

    vibe_pool = profile.vibe_tracks.get(active_mood, [])
    for pass_distinct in (True, False):
        for t in vibe_pool:
            if len(items) >= 9:
                break
            key = f"track:{t.id}"
            if key in seen_ids:
                continue
            art_key = t.artist.strip().lower()
            if pass_distinct and art_key in seen_artists:
                continue
            seen_ids.add(key)
            if art_key:
                seen_artists.add(art_key)
            items.append(
                SpeedDialItemDTO(
                    id=key,
                    kind="track",
                    title=t.title,
                    subtitle=t.artist,
                    artwork_url=t.artwork_url,
                    target_id=t.id,
                    tracks=[t],
                )
            )
    return items if items else profile.speed_dial


class DiscoveryEngine:
    """Orchestrates Home feed, editorial mixes, and endless multi-mode radio."""

    _TASTE_FRESH_TTL_SEC = 90.0
    _TASTE_STALE_TTL_SEC = 600.0
    _HOME_FRESH_TTL_SEC = 120.0
    _HOME_STALE_TTL_SEC = 1800.0

    def __init__(
        self,
        db: Database,
        navidrome: NavidromeClient,
        catalog: ExternalCatalogClient,
    ) -> None:
        self.db = db
        self.navidrome = navidrome
        self.catalog = catalog
        self._taste_cache: dict[str, tuple[float, TasteProfile]] = {}
        self._home_cache: dict[tuple[str, str], tuple[float, HomeFeedResponse]] = {}
        self._inflight_taste: dict[str, asyncio.Task[TasteProfile]] = {}
        self._inflight_home: dict[tuple[str, str], asyncio.Task[HomeFeedResponse]] = {}
        self._background_tasks: set[asyncio.Task[Any]] = set()

    def _track_background_task(self, task: asyncio.Task[Any]) -> None:
        self._background_tasks.add(task)
        task.add_done_callback(self._background_tasks.discard)

    def invalidate_user(self, username: str) -> None:
        self._taste_cache.pop(username, None)
        stale_keys = [key for key in self._home_cache if key[0] == username]
        for key in stale_keys:
            self._home_cache.pop(key, None)

    def warm_home(self, username: str, password: str, mood: str = "All") -> None:
        active_mood = mood if mood in SUPPORTED_MOODS else "All"
        key = (username, active_mood)
        now = time.monotonic()
        cached = self._home_cache.get(key)
        if cached is not None and (now - cached[0]) < self._HOME_FRESH_TTL_SEC:
            return
        if key in self._inflight_home:
            return
        task = self._get_or_start_home_task(username, password, active_mood, force_refresh=False)
        self._track_background_task(task)

    async def aclose(self) -> None:
        pending = [t for t in self._background_tasks if not t.done()]
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        self._background_tasks.clear()

    def _get_or_start_taste_task(self, username: str, password: str) -> asyncio.Task[TasteProfile]:
        existing = self._inflight_taste.get(username)
        if existing is not None and not existing.done():
            return existing

        async def _run() -> TasteProfile:
            try:
                profile = await build_taste_profile(self.navidrome, username, password)
                self._taste_cache[username] = (time.monotonic(), profile)
                return profile
            finally:
                self._inflight_taste.pop(username, None)

        task = asyncio.create_task(_run())
        self._inflight_taste[username] = task
        return task

    async def get_taste_profile(
        self,
        username: str,
        password: str,
        force_refresh: bool = False,
    ) -> TasteProfile:
        now = time.monotonic()
        cached = self._taste_cache.get(username)
        if not force_refresh and cached is not None:
            age = now - cached[0]
            if age < self._TASTE_FRESH_TTL_SEC:
                return cached[1]
            if age < self._TASTE_STALE_TTL_SEC:
                task = self._get_or_start_taste_task(username, password)
                self._track_background_task(task)
                return cached[1]

        return await self._get_or_start_taste_task(username, password)

    def _get_or_start_home_task(
        self,
        username: str,
        password: str,
        active_mood: str,
        force_refresh: bool,
    ) -> asyncio.Task[HomeFeedResponse]:
        key = (username, active_mood)
        existing = self._inflight_home.get(key)
        if existing is not None and not existing.done():
            return existing

        async def _run() -> HomeFeedResponse:
            try:
                feed = await self._compute_home(
                    username=username,
                    password=password,
                    active_mood=active_mood,
                    force_refresh=force_refresh,
                )
                self._home_cache[key] = (time.monotonic(), feed)
                return feed
            finally:
                self._inflight_home.pop(key, None)

        task = asyncio.create_task(_run())
        self._inflight_home[key] = task
        return task

    async def _discover_for_artists(
        self,
        profile: TasteProfile,
        limit_artists: int = 4,
        seed_artists: list[str] | None = None,
    ) -> tuple[list[TrackDTO], list[ArtistCardDTO]]:
        seeds = (seed_artists or profile.top_artists)[:limit_artists]
        if not seeds:
            return [], []

        related_tasks = [self.catalog.get_related_artists(name, limit=5) for name in seeds]
        top_tasks = [
            self.catalog.get_artist_top_tracks(
                name, limit=4, reason=f"Because you listen to {name}"
            )
            for name in seeds
        ]
        related_lists, top_lists = await asyncio.gather(
            asyncio.gather(*related_tasks, return_exceptions=True),
            asyncio.gather(*top_tasks, return_exceptions=True),
        )

        rec_artists: list[ArtistCardDTO] = []
        seen_artists: set[str] = set()
        for result in related_lists:
            if isinstance(result, BaseException):
                continue
            for card in result:
                low = card.name.strip().lower()
                if low in seen_artists:
                    continue
                seen_artists.add(low)
                card.in_library = low in profile.library_artists_lower
                if not card.in_library:
                    rec_artists.append(card)

        discovery_tracks: list[TrackDTO] = []
        for result in top_lists:
            if isinstance(result, BaseException):
                continue
            discovery_tracks.extend(result)

        # Also pull top tracks from top 4 recommended new artists
        new_artist_tasks = [
            self.catalog.get_artist_top_tracks(artist.name, limit=4, reason=artist.reason)
            for artist in rec_artists[:4]
        ]
        if new_artist_tasks:
            new_tracks_lists = await asyncio.gather(*new_artist_tasks, return_exceptions=True)
            for result in new_tracks_lists:
                if isinstance(result, BaseException):
                    continue
                discovery_tracks.extend(result)

        filtered = _dedupe_tracks(discovery_tracks, library_keys=profile.library_keys)
        await self.db.upsert_discovery_tracks(filtered)
        return filtered, rec_artists[:10]

    async def build_home(
        self,
        username: str,
        password: str,
        mood: str = "All",
        force_refresh: bool = False,
    ) -> HomeFeedResponse:
        active_mood = mood if mood in SUPPORTED_MOODS else "All"
        key = (username, active_mood)
        now = time.monotonic()
        cached = self._home_cache.get(key)
        if not force_refresh and cached is not None:
            age = now - cached[0]
            if age < self._HOME_FRESH_TTL_SEC:
                return cached[1]
            if age < self._HOME_STALE_TTL_SEC:
                task = self._get_or_start_home_task(
                    username, password, active_mood, force_refresh=False
                )
                self._track_background_task(task)
                return cached[1]

        return await self._get_or_start_home_task(
            username, password, active_mood, force_refresh=force_refresh
        )

    async def _compute_home(
        self,
        username: str,
        password: str,
        active_mood: str,
        force_refresh: bool = False,
    ) -> HomeFeedResponse:
        profile = await self.get_taste_profile(username, password, force_refresh=force_refresh)
        vibe_seed_artists = (
            profile.vibe_artists.get(active_mood)
            if active_mood not in ("All", "Discover")
            else None
        )
        discovery_tracks, rec_artists = await self._discover_for_artists(
            profile,
            limit_artists=5 if active_mood == "Discover" else 4,
            seed_artists=vibe_seed_artists or None,
        )

        base_lib_pool = _dedupe_tracks(
            profile.starred_tracks + profile.frequent_tracks + profile.random_pool
        )
        if active_mood not in ("All", "Discover"):
            vibe_own = profile.vibe_tracks.get(active_mood, [])
            matched_lib = [t for t in base_lib_pool if _matches_mood(t, active_mood, profile)]
            lib_pool = _dedupe_tracks(vibe_own + matched_lib) or base_lib_pool
            mood_disc = [t for t in discovery_tracks if _matches_mood(t, active_mood, profile)]
            if len(mood_disc) >= 4:
                discovery_tracks = mood_disc
        else:
            lib_pool = base_lib_pool

        # Quick Picks: interleave library favorites + fresh discovery tracks (16 items for 4x4 grid)
        quick_picks: list[TrackDTO] = []
        if active_mood == "Discover":
            quick_picks = discovery_tracks[:16]
            if len(quick_picks) < 12:
                quick_picks.extend(lib_pool[: 16 - len(quick_picks)])
        else:
            lib_sample = lib_pool[:10]
            disc_sample = discovery_tracks[:8]
            for i in range(max(len(lib_sample), len(disc_sample))):
                if i < len(lib_sample):
                    quick_picks.append(lib_sample[i])
                if i < len(disc_sample):
                    quick_picks.append(disc_sample[i])
            quick_picks = quick_picks[:16]

        speed_dial = _build_vibe_speed_dial(profile, active_mood, discovery_tracks)

        def collage_from(tracks: list[TrackDTO], fallback: list[str]) -> list[str]:
            urls = [t.artwork_url for t in tracks if t.artwork_url]
            deduped = list(dict.fromkeys(urls))
            if len(deduped) < 4:
                for fb in fallback:
                    if fb not in deduped:
                        deduped.append(fb)
            return deduped[:4]

        fallback_arts = [
            a.artwork_url for a in profile.recent_albums + profile.newest_albums if a.artwork_url
        ]

        mix_order = (
            ("discover-mix", "new-releases", "supermix", "replay-mix", "forgotten-favorites")
            if active_mood == "Discover"
            else ("supermix", "discover-mix", "replay-mix", "new-releases", "forgotten-favorites")
        )

        made_for_you: list[MixCardDTO] = []
        for mix_id in mix_order:
            meta = MIX_CATALOG[mix_id]
            title = meta["title"]
            subtitle = meta["subtitle"]

            if mix_id == "discover-mix":
                arts = collage_from(discovery_tracks, fallback_arts)
                count = max(len(discovery_tracks), 20)
                if active_mood not in ("All", "Discover"):
                    title = f"{active_mood} Discovery"
                    subtitle = f"Fresh {active_mood.lower()} artists & tracks"
            elif mix_id == "replay-mix":
                replay_src = (
                    lib_pool
                    if active_mood not in ("All", "Discover")
                    else profile.frequent_tracks + profile.starred_tracks
                )
                arts = collage_from(replay_src, fallback_arts)
                count = min(max(len(replay_src), 15), 25)
                if active_mood not in ("All", "Discover"):
                    title = f"{active_mood} Replay"
                    subtitle = f"Your {active_mood.lower()} favorites on repeat"
            elif mix_id == "new-releases":
                arts = collage_from(discovery_tracks[::-1], fallback_arts)
                count = 20
            elif mix_id == "forgotten-favorites":
                forgotten_src = (
                    lib_pool[::-1]
                    if active_mood not in ("All", "Discover")
                    else profile.starred_tracks[::-1]
                )
                arts = collage_from(forgotten_src, fallback_arts)
                count = min(max(len(forgotten_src), 15), 25)
            else:  # supermix
                arts = collage_from(quick_picks, fallback_arts)
                count = 25
                if active_mood == "Discover":
                    subtitle = "Discovery-heavy blend picked for your taste"
                elif active_mood != "All":
                    title = f"{active_mood} Mix"
                    subtitle = f"Your {active_mood.lower()} rotation with fresh finds"

            made_for_you.append(
                MixCardDTO(
                    id=mix_id,
                    title=title,
                    subtitle=subtitle,
                    accent_hex=meta["accent"],
                    track_count=count,
                    mood=active_mood if active_mood != "All" else None,
                    artwork_urls=arts,
                    badge=meta["badge"],
                )
            )

        return HomeFeedResponse(
            mood=active_mood,
            moods=MOOD_LABELS,
            speed_dial=speed_dial,
            quick_picks=quick_picks,
            made_for_you=made_for_you,
            listen_again=profile.recent_albums[:10],
            recommended_artists=rec_artists,
            new_in_library=profile.newest_albums[:10],
        )

    async def build_mix(
        self,
        username: str,
        password: str,
        mix_id: str,
        mood: str = "All",
    ) -> MixDetailResponse:
        meta = MIX_CATALOG.get(mix_id, MIX_CATALOG["supermix"])
        active_mood = mood if mood in SUPPORTED_MOODS else "All"
        profile = await self.get_taste_profile(username, password)
        vibe_seed_artists = (
            profile.vibe_artists.get(active_mood)
            if active_mood not in ("All", "Discover")
            else None
        )

        tracks: list[TrackDTO] = []
        if mix_id == "discover-mix":
            disc, _ = await self._discover_for_artists(
                profile,
                limit_artists=6,
                seed_artists=vibe_seed_artists or None,
            )
            tracks = disc[:30]
        elif mix_id == "new-releases":
            artist_list = (vibe_seed_artists or profile.top_artists)[:6]
            tasks = [self.catalog.get_artist_latest_tracks(name, limit=4) for name in artist_list]
            results = await asyncio.gather(*tasks, return_exceptions=True)
            raw: list[TrackDTO] = []
            for r in results:
                if not isinstance(r, BaseException):
                    raw.extend(r)
            tracks = _dedupe_tracks(raw, library_keys=profile.library_keys)[:30]
            await self.db.upsert_discovery_tracks(tracks)
        elif mix_id == "replay-mix":
            vibe_own = (
                profile.vibe_tracks.get(active_mood, [])
                if active_mood not in ("All", "Discover")
                else []
            )
            tracks = _dedupe_tracks(vibe_own + profile.frequent_tracks + profile.starred_tracks)[
                :25
            ]
        elif mix_id == "forgotten-favorites":
            vibe_own = (
                profile.vibe_tracks.get(active_mood, [])
                if active_mood not in ("All", "Discover")
                else []
            )
            pool = list(vibe_own if vibe_own else profile.starred_tracks)
            random.shuffle(pool)
            tracks = _dedupe_tracks(pool)[:25]
        else:  # supermix
            disc, _ = await self._discover_for_artists(
                profile,
                limit_artists=5,
                seed_artists=vibe_seed_artists or None,
            )
            vibe_own = (
                profile.vibe_tracks.get(active_mood, [])
                if active_mood not in ("All", "Discover")
                else []
            )
            lib = _dedupe_tracks(
                vibe_own + profile.starred_tracks + profile.frequent_tracks + profile.random_pool
            )
            for i in range(max(len(lib), len(disc))):
                if i < len(lib):
                    tracks.append(lib[i])
                if i < len(disc):
                    tracks.append(disc[i])
            tracks = _dedupe_tracks(tracks)[:30]

        if active_mood not in ("All", "Discover"):
            mood_filtered = [t for t in tracks if _matches_mood(t, active_mood, profile)]
            if len(mood_filtered) >= 6:
                tracks = mood_filtered

        arts = list(dict.fromkeys([t.artwork_url for t in tracks if t.artwork_url]))[:4]
        card = MixCardDTO(
            id=mix_id,
            title=meta["title"],
            subtitle=meta["subtitle"],
            accent_hex=meta["accent"],
            track_count=len(tracks),
            mood=active_mood if active_mood != "All" else None,
            artwork_urls=arts,
            badge=meta["badge"],
        )
        return MixDetailResponse(mix=card, tracks=tracks)

    async def start_radio(
        self,
        username: str,
        password: str,
        seed_track: TrackDTO | None,
        seed_artist: str | None,
        mood: str | None,
        mode: RadioMode,
        count: int,
    ) -> RadioResponse:
        session_id = secrets.token_urlsafe(16)
        seed_dict: dict[str, Any] = {
            "seed_track": seed_track.model_dump() if seed_track else None,
            "seed_artist": seed_artist,
            "mood": mood,
        }
        seed_label = (
            f"{seed_track.title} Radio"
            if seed_track
            else (f"{seed_artist} Radio" if seed_artist else f"{mood or 'Personal'} Radio")
        )
        tracks = await self._generate_radio_batch(
            username=username,
            password=password,
            seed=seed_dict,
            mode=mode,
            exclude_keys=set(),
            count=count,
        )
        served_keys = [normalize_key(t.artist, t.title) for t in tracks]
        await self.db.save_radio_session(session_id, username, seed_dict, mode, served_keys)
        return RadioResponse(
            session_id=session_id,
            mode=mode,
            seed_label=seed_label,
            tracks=tracks,
        )

    async def next_radio(
        self,
        username: str,
        password: str,
        session_id: str,
        mode_override: RadioMode | None,
        count: int,
    ) -> RadioResponse:
        session = await self.db.get_radio_session(session_id, username)
        if session is None:
            return await self.start_radio(
                username=username,
                password=password,
                seed_track=None,
                seed_artist=None,
                mood=None,
                mode=mode_override or "balanced",
                count=count,
            )
        mode: RadioMode = mode_override or session["mode"]
        seed = session["seed"]
        exclude_keys = set(session["served_keys"])
        tracks = await self._generate_radio_batch(
            username=username,
            password=password,
            seed=seed,
            mode=mode,
            exclude_keys=exclude_keys,
            count=count,
        )
        new_keys = session["served_keys"] + [normalize_key(t.artist, t.title) for t in tracks]
        await self.db.save_radio_session(session_id, username, seed, mode, new_keys)
        seed_track = seed.get("seed_track")
        seed_label = (
            f"{seed_track['title']} Radio"
            if seed_track
            else (
                f"{seed.get('seed_artist')} Radio" if seed.get("seed_artist") else "Personal Radio"
            )
        )
        return RadioResponse(
            session_id=session_id,
            mode=mode,
            seed_label=seed_label,
            tracks=tracks,
        )

    async def _generate_radio_batch(
        self,
        username: str,
        password: str,
        seed: dict[str, Any],
        mode: RadioMode,
        exclude_keys: set[str],
        count: int,
    ) -> list[TrackDTO]:
        profile = await self.get_taste_profile(username, password)
        seed_mood = seed.get("mood")
        seed_track_raw = seed.get("seed_track")
        seed_artist = seed.get("seed_artist") or (
            seed_track_raw.get("artist") if seed_track_raw else None
        )
        seed_title = seed_track_raw.get("title") if seed_track_raw else None
        seed_nav_id = (
            seed_track_raw.get("navidrome_id") or seed_track_raw.get("id")
            if seed_track_raw and seed_track_raw.get("source") == "library"
            else None
        )

        # Exclude the seed itself on first page
        local_exclude = set(exclude_keys)
        if seed_artist and seed_title:
            local_exclude.add(normalize_key(seed_artist, seed_title))

        # 1. Library candidates (vibe playlist / Maestro getSimilarSongs2 / library favorites)
        lib_candidates: list[TrackDTO] = []
        if seed_mood and seed_mood not in ("All", "Discover"):
            lib_candidates.extend(profile.vibe_tracks.get(seed_mood, []))
        if seed_nav_id:
            maestro_songs = await self.navidrome.get_similar_songs2(
                username, password, str(seed_nav_id), count=25
            )
            lib_candidates.extend(
                [
                    self.navidrome.song_to_dto(s, reason="Similar sound via Maestro")
                    for s in maestro_songs
                ]
            )
        lib_candidates.extend(profile.starred_tracks + profile.random_pool)
        lib_candidates = _dedupe_tracks(lib_candidates, exclude_keys=local_exclude)

        # 2. Discovery candidates (Deezer track radio + related artists)
        disc_raw: list[TrackDTO] = []
        tasks = []
        if seed_artist and seed_title:
            tasks.append(
                self.catalog.get_track_radio(
                    seed_artist, seed_title, limit=20, reason=f"Radio from {seed_title}"
                )
            )
        if seed_artist:
            tasks.append(
                self.catalog.get_artist_top_tracks(
                    seed_artist, limit=8, reason=f"More from {seed_artist}"
                )
            )
            related = await self.catalog.get_related_artists(seed_artist, limit=4)
            for rel in related[:3]:
                tasks.append(
                    self.catalog.get_artist_top_tracks(
                        rel.name, limit=5, reason=f"Similar to {seed_artist}"
                    )
                )
        else:
            radio_artists = (
                profile.vibe_artists.get(seed_mood)
                if seed_mood and seed_mood not in ("All", "Discover")
                else None
            ) or profile.top_artists
            for artist in radio_artists[:4]:
                tasks.append(
                    self.catalog.get_artist_top_tracks(
                        artist,
                        limit=5,
                        reason=f"{seed_mood} radio · {artist}"
                        if seed_mood and seed_mood not in ("All", "Discover")
                        else f"Because you listen to {artist}",
                    )
                )

        if tasks:
            results = await asyncio.gather(*tasks, return_exceptions=True)
            for r in results:
                if not isinstance(r, BaseException):
                    disc_raw.extend(r)

        disc_candidates = _dedupe_tracks(
            disc_raw, exclude_keys=local_exclude, library_keys=profile.library_keys
        )
        await self.db.upsert_discovery_tracks(disc_candidates)

        # Mix ratio by mode (Discover mood pushes heavily toward external discovery)
        ratio_map: dict[RadioMode, float] = {
            "familiar": 0.75,
            "balanced": 0.45,
            "discover": 0.15,
        }
        lib_ratio = 0.10 if seed_mood == "Discover" else ratio_map[mode]
        target_lib = int(round(count * lib_ratio))
        target_disc = count - target_lib

        chosen_lib = lib_candidates[:target_lib]
        chosen_disc = disc_candidates[:target_disc]

        # Backfill if either side came up short
        if len(chosen_disc) < target_disc:
            chosen_lib.extend(
                lib_candidates[target_lib : target_lib + (target_disc - len(chosen_disc))]
            )
        if len(chosen_lib) < target_lib:
            chosen_disc.extend(
                disc_candidates[target_disc : target_disc + (target_lib - len(chosen_lib))]
            )

        blended: list[TrackDTO] = []
        for i in range(max(len(chosen_lib), len(chosen_disc))):
            if i < len(chosen_lib):
                blended.append(chosen_lib[i])
            if i < len(chosen_disc):
                blended.append(chosen_disc[i])
        return blended[:count]
