"""YouTube Music-style Home, Mixes, and Infinite Radio engine."""

import asyncio
import random
import secrets
import time
from collections import Counter
from dataclasses import dataclass
from typing import Any

from cadence.clients.catalog import ExternalCatalogClient, normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.db import Database
from cadence.engine.analytics import (
    UserAnalytics,
    annotate_track,
    build_listening_pulse,
    build_user_analytics,
    resolve_time_bucket,
    score_track,
)
from cadence.engine.taste import TasteProfile, build_taste_profile
from cadence.models import (
    ArtistCardDTO,
    HomeFeedResponse,
    ListeningPulseDTO,
    MixCardDTO,
    MixDetailResponse,
    MixStyle,
    RadioMode,
    RadioResponse,
    SearchHomeResponse,
    SmartSearchItemDTO,
    SpeedDialItemDTO,
    TrackDTO,
)

SUPPORTED_MIX_STYLES: tuple[MixStyle, ...] = ("natural", "deep_cuts", "upbeat", "chill")
_MIX_STYLE_BY_LOWER: dict[str, MixStyle] = {s: s for s in SUPPORTED_MIX_STYLES}


def _normalize_mix_style(style: str | None) -> MixStyle:
    if not style:
        return "natural"
    return _MIX_STYLE_BY_LOWER.get(style.strip().lower(), "natural")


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
_MOOD_BY_LOWER = {m.lower(): m for m in SUPPORTED_MOODS}


def _normalize_mood(mood: str) -> str:
    return _MOOD_BY_LOWER.get(mood.strip().lower(), "All")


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
                if len(items) >= 18:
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
                        badge="DISCOVER",
                        reason=t.reason or "Fresh discovery",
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
                badge=active_mood.upper(),
                reason=f"{active_mood} playlist",
            )
        )

    vibe_pool = profile.vibe_tracks.get(active_mood, [])
    for pass_distinct in (True, False):
        for t in vibe_pool:
            if len(items) >= 18:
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
                    badge=active_mood.upper(),
                    reason=t.reason or f"{active_mood} pick",
                )
            )
    return items if items else profile.speed_dial


_RADIO_POOL_TTL_SEC = 1200.0
_RADIO_POOL_MAX = 64

RADIO_LIB_RATIOS: dict[RadioMode, float] = {
    "familiar": 0.80,
    "balanced": 0.50,
    "discover": 0.0,
}


@dataclass
class _RadioPool:
    created_at: float
    username: str
    seed_label: str
    seed: dict[str, Any]
    lib_candidates: list[TrackDTO]
    disc_candidates: list[TrackDTO]
    library_keys: set[str]
    expanded_artists: set[str]


def _blend_tracks(
    lib_candidates: list[TrackDTO],
    disc_candidates: list[TrackDTO],
    mode: RadioMode,
    count: int,
    exclude_keys: set[str] | None = None,
) -> list[TrackDTO]:
    """Blend library & discovery pools with strict ratio guarantees (0% library for discover)."""
    excluded = set(exclude_keys or set())
    filtered_lib: list[TrackDTO] = []
    for t in lib_candidates:
        key = normalize_key(t.artist, t.title)
        if key and key not in excluded:
            excluded.add(key)
            filtered_lib.append(t)

    filtered_disc: list[TrackDTO] = []
    for t in disc_candidates:
        if t.in_library:
            continue
        key = normalize_key(t.artist, t.title)
        if key and key not in excluded:
            excluded.add(key)
            filtered_disc.append(t)

    def _pick_non_clumping(pool: list[TrackDTO], last_artist: str) -> TrackDTO | None:
        if not pool:
            return None
        if not last_artist:
            return pool.pop(0)
        for idx, cand in enumerate(pool[:6]):
            if cand.artist.strip().lower() != last_artist:
                return pool.pop(idx)
        return pool.pop(0)

    if mode == "discover":
        out_disc: list[TrackDTO] = []
        pool_d = list(filtered_disc)
        while pool_d and len(out_disc) < count:
            last_art = out_disc[-1].artist.strip().lower() if out_disc else ""
            picked = _pick_non_clumping(pool_d, last_art)
            if picked:
                out_disc.append(picked)
        return out_disc[:count]

    lib_ratio = RADIO_LIB_RATIOS[mode]
    disc_ratio = 1.0 - lib_ratio
    blended: list[TrackDTO] = []
    pool_lib = list(filtered_lib)
    pool_disc = list(filtered_disc)
    lib_idx = 0
    disc_idx = 0

    while len(blended) < count and (pool_lib or pool_disc):
        last_art = blended[-1].artist.strip().lower() if blended else ""
        if pool_lib and pool_disc:
            if (lib_idx + 0.5) / lib_ratio <= (disc_idx + 0.5) / disc_ratio:
                picked = _pick_non_clumping(pool_lib, last_art)
                lib_idx += 1
            else:
                picked = _pick_non_clumping(pool_disc, last_art)
                disc_idx += 1
        elif pool_lib:
            picked = _pick_non_clumping(pool_lib, last_art)
            lib_idx += 1
        else:
            picked = _pick_non_clumping(pool_disc, last_art)
            disc_idx += 1
        if picked:
            blended.append(picked)

    return blended[:count]


def _style_bonus(
    track: TrackDTO,
    style: MixStyle,
    analytics: UserAnalytics | None,
) -> float:
    """Compute mix-style affinity adjustment on top of base taste scoring."""
    haystack = f"{track.genre or ''} {track.album} {track.title} {track.reason or ''}".lower()
    if style == "deep_cuts":
        plays = track.play_count or 0
        aff = analytics.track_affinity(track.artist, track.title) if analytics else None
        played_7d = aff.plays_7d if aff else 0
        bonus = 1.8 if (plays <= 2 and played_7d == 0) else (-0.8 if plays >= 6 else 0.4)
        return bonus
    if style == "upbeat":
        is_up = any(kw in haystack for kw in MOOD_KEYWORDS["Energize"] + MOOD_KEYWORDS["Workout"])
        if is_up or (track.bpm and track.bpm >= 108):
            return 2.2
        if track.bpm and track.bpm < 92:
            return -0.9
        return 0.0
    if style == "chill":
        is_chill = any(kw in haystack for kw in MOOD_KEYWORDS["Chill"] + MOOD_KEYWORDS["Focus"])
        if is_chill or (track.bpm and track.bpm <= 106):
            return 2.2
        if track.bpm and track.bpm > 124:
            return -0.9
        return 0.0
    return 0.0


def _sequence_natural_mix(
    lib_pool: list[TrackDTO],
    disc_pool: list[TrackDTO],
    analytics: UserAnalytics | None,
    *,
    top_artists: list[str],
    top_genres: list[str],
    mode: RadioMode,
    style: MixStyle,
    limit: int,
    rng: random.Random,
    anchor_artist: str | None = None,
    max_per_artist: int = 3,
) -> tuple[list[TrackDTO], float]:
    """Sequence tracks like an editorial DJ: varied strong opener, organic blend, zero clumping."""
    jitter_scale = 1.8 if style == "deep_cuts" else (1.1 if style in ("upbeat", "chill") else 1.25)

    def _prepare(tracks: list[TrackDTO], force_discovery: bool = False) -> list[TrackDTO]:
        deduped: list[TrackDTO] = []
        seen: set[str] = set()
        for t in tracks:
            if force_discovery and t.in_library:
                continue
            key = normalize_key(t.artist, t.title)
            if not key or key in seen:
                continue
            seen.add(key)
            deduped.append(t)

        if analytics and analytics.skipped_keys_recent:
            non_skipped = [
                t
                for t in deduped
                if normalize_key(t.artist, t.title) not in analytics.skipped_keys_recent
            ]
            if len(non_skipped) >= 2 or (not deduped):
                deduped = non_skipped

        scored_pairs: list[tuple[float, TrackDTO]] = []
        for t in deduped:
            base = score_track(t, analytics, top_artists=top_artists, top_genres=top_genres)
            bonus = _style_bonus(t, style, analytics)
            if anchor_artist and t.artist.strip().lower() == anchor_artist.strip().lower():
                bonus += 1.4
            jitter = rng.uniform(0.0, jitter_scale)
            scored_pairs.append((base + bonus + jitter, t))
        scored_pairs.sort(key=lambda pair: pair[0], reverse=True)
        return [pair[1] for pair in scored_pairs]

    avail_lib = [] if mode == "discover" else _prepare(lib_pool, force_discovery=False)
    avail_disc = _prepare(disc_pool, force_discovery=True)

    # Deduplicate across pools by artist+title while keeping preferred pool entries
    pool_keys_seen: set[str] = set()
    clean_lib: list[TrackDTO] = []
    for t in avail_lib:
        k = normalize_key(t.artist, t.title)
        if k not in pool_keys_seen:
            pool_keys_seen.add(k)
            clean_lib.append(t)
    clean_disc: list[TrackDTO] = []
    for t in avail_disc:
        k = normalize_key(t.artist, t.title)
        if k not in pool_keys_seen:
            pool_keys_seen.add(k)
            clean_disc.append(t)

    avail_lib = clean_lib
    avail_disc = clean_disc

    target_lib_ratio = RADIO_LIB_RATIOS[mode]
    out: list[TrackDTO] = []
    recent_artists: list[str] = []
    recent_albums: list[str] = []
    artist_counts: Counter[str] = Counter()
    lib_picked = 0
    same_source_run = 0
    last_source: str | None = None
    anchor_low = anchor_artist.strip().lower() if anchor_artist else ""

    def _allowed_artist_cap(art_low: str) -> int:
        if anchor_low and art_low == anchor_low:
            return max(4, max_per_artist)
        return max_per_artist

    def _pick_from_pool(
        pool: list[TrackDTO], *, is_opener: bool = False, max_pass: int = 3
    ) -> TrackDTO | None:
        if not pool:
            return None
        if is_opener:
            top_window = min(len(pool), 5)
            idx = rng.randrange(top_window)
            return pool.pop(idx)

        # Tier 1: strict artist cooldown (window 3, or 2 for anchor artist) + distinct album + cap
        # Tier 2: avoid immediate back-to-back artist + respect cap
        # Tier 3: relax cooldown if pool has limited distinct artists
        for pass_level in range(1, max_pass + 1):
            for idx, cand in enumerate(pool):
                art_low = cand.artist.strip().lower()
                alb_low = cand.album.strip().lower()
                cap = _allowed_artist_cap(art_low)
                if pass_level <= 2 and art_low and artist_counts[art_low] >= cap:
                    continue
                if pass_level == 1 and art_low:
                    cooldown = 2 if (anchor_low and art_low == anchor_low) else 3
                    if art_low in recent_artists[-cooldown:]:
                        continue
                    if alb_low and recent_albums and alb_low == recent_albums[-1]:
                        continue
                elif (
                    pass_level == 2 and art_low and recent_artists and art_low == recent_artists[-1]
                ):
                    continue
                return pool.pop(idx)
        return pool.pop(0) if max_pass >= 3 else None

    while len(out) < limit and (avail_lib or avail_disc):
        is_opener = len(out) == 0
        if mode == "discover" or not avail_lib:
            use_lib = False
        elif not avail_disc:
            use_lib = True
        elif is_opener:
            if target_lib_ratio >= 0.70:
                use_lib = True
            elif target_lib_ratio <= 0.10:
                use_lib = False
            else:
                use_lib = rng.random() < (target_lib_ratio + 0.15)
        else:
            current_ratio = lib_picked / len(out)
            deficit = target_lib_ratio - current_ratio
            prob_lib = max(0.12, min(0.88, target_lib_ratio + deficit * 1.4))
            max_run = 4 if mode == "familiar" else 2
            if last_source == "lib" and same_source_run >= max_run:
                use_lib = False
            elif last_source == "disc" and same_source_run >= max_run:
                use_lib = True
            else:
                use_lib = rng.random() < prob_lib

        familiar_cap_reached = (
            mode == "familiar"
            and lib_picked > 0
            and len(out) >= 4
            and (lib_picked / (len(out) + 1)) < 0.65
        )
        if not avail_lib and not use_lib and familiar_cap_reached:
            break

        primary_pool = avail_lib if use_lib else avail_disc
        alt_pool = avail_disc if use_lib else avail_lib

        picked = _pick_from_pool(primary_pool, is_opener=is_opener, max_pass=2)
        if picked is None and not (use_lib and familiar_cap_reached):
            picked = _pick_from_pool(alt_pool, is_opener=is_opener, max_pass=2)
        if picked is None:
            picked = _pick_from_pool(primary_pool, is_opener=is_opener, max_pass=3)
        if picked is None and not (use_lib and familiar_cap_reached):
            picked = _pick_from_pool(alt_pool, is_opener=is_opener, max_pass=3)
        if picked is None:
            break

        source_tag = "lib" if picked.in_library else "disc"
        if source_tag == last_source:
            same_source_run += 1
        else:
            last_source = source_tag
            same_source_run = 1
        if picked.in_library:
            lib_picked += 1

        art_low = picked.artist.strip().lower()
        alb_low = picked.album.strip().lower()
        if art_low:
            artist_counts[art_low] += 1
        recent_artists.append(art_low)
        recent_albums.append(alb_low)
        out.append(picked)

    # Gentle energy shaping for upbeat / chill while preserving opener and artist separation
    if len(out) >= 6 and style in ("upbeat", "chill"):
        head = out[:1]
        tail = out[1:]
        with_bpm = [t for t in tail if t.bpm]
        if len(with_bpm) >= 4:
            # Soft nudges among adjacent pairs that do not create back-to-back artist repeats
            for i in range(len(tail) - 1):
                a, b = tail[i], tail[i + 1]
                if not a.bpm or not b.bpm:
                    continue
                swap = (a.bpm > b.bpm + 12) if style == "upbeat" else (a.bpm + 12 < b.bpm)
                if not swap:
                    continue
                prev_art = (
                    head[-1].artist.strip().lower()
                    if i == 0
                    else tail[i - 1].artist.strip().lower()
                )
                next_art = tail[i + 2].artist.strip().lower() if i + 2 < len(tail) else ""
                if (
                    b.artist.strip().lower() != prev_art
                    and a.artist.strip().lower() != next_art
                    and b.artist.strip().lower() != a.artist.strip().lower()
                ):
                    tail[i], tail[i + 1] = b, a
        out = head + tail

    top_ctx = ([anchor_artist] + top_artists) if anchor_artist else top_artists
    annotated = [annotate_track(t, analytics, top_artists=top_ctx) for t in out[:limit]]
    actual_lib = sum(1 for t in annotated if t.in_library)
    actual_ratio = round(actual_lib / len(annotated), 2) if annotated else 0.0
    return annotated, actual_ratio


class DiscoveryEngine:
    """Orchestrates Home feed, editorial mixes, and endless multi-mode radio."""

    _TASTE_FRESH_TTL_SEC = 45.0
    _TASTE_STALE_TTL_SEC = 600.0
    _HOME_FRESH_TTL_SEC = 45.0
    _HOME_STALE_TTL_SEC = 1800.0
    _MIX_FRESH_TTL_SEC = 180.0
    _MIX_STALE_TTL_SEC = 1800.0

    def __init__(
        self,
        db: Database,
        navidrome: NavidromeClient,
        catalog: ExternalCatalogClient,
    ) -> None:
        self.db = db
        self.navidrome = navidrome
        self.catalog = catalog
        self._taste_cache: dict[tuple[str, str], tuple[float, TasteProfile]] = {}
        self._home_cache: dict[tuple[str, str, str], tuple[float, HomeFeedResponse]] = {}
        self._mix_cache: dict[
            tuple[str, str, str, str, str, str], tuple[float, MixDetailResponse]
        ] = {}
        self._inflight_taste: dict[tuple[str, str], asyncio.Task[TasteProfile]] = {}
        self._inflight_home: dict[tuple[str, str, str], asyncio.Task[HomeFeedResponse]] = {}
        self._inflight_mix: dict[
            tuple[str, str, str, str, str, str], asyncio.Task[MixDetailResponse]
        ] = {}
        self._user_gen: dict[str, int] = {}
        self._radio_pools: dict[str, _RadioPool] = {}
        self._background_tasks: set[asyncio.Task[Any]] = set()

    def _track_background_task(self, task: asyncio.Task[Any]) -> None:
        self._background_tasks.add(task)
        task.add_done_callback(self._background_tasks.discard)

    def invalidate_user(self, username: str) -> None:
        self.invalidate_home(username)
        for sid in [sid for sid, pool in self._radio_pools.items() if pool.username == username]:
            self._radio_pools.pop(sid, None)

    def invalidate_home(self, username: str) -> None:
        """Clear cached taste & home feeds immediately after a playback or search event."""
        self._user_gen[username] = self._user_gen.get(username, 0) + 1
        for tkey in [k for k in self._taste_cache if k[0] == username]:
            self._taste_cache.pop(tkey, None)
        for hkey in [k for k in self._home_cache if k[0] == username]:
            self._home_cache.pop(hkey, None)
        for mkey in [k for k in self._mix_cache if k[0] == username]:
            self._mix_cache.pop(mkey, None)
        for ikey in [k for k in self._inflight_taste if k[0] == username]:
            task = self._inflight_taste.pop(ikey, None)
            if task and not task.done():
                task.cancel()
        for ikey in [k for k in self._inflight_home if k[0] == username]:
            task = self._inflight_home.pop(ikey, None)
            if task and not task.done():
                task.cancel()
        for ikey in [k for k in self._inflight_mix if k[0] == username]:
            task = self._inflight_mix.pop(ikey, None)
            if task and not task.done():
                task.cancel()

    def warm_home(
        self,
        username: str,
        password: str,
        mood: str = "All",
        local_hour: int | None = None,
    ) -> None:
        active_mood = _normalize_mood(mood)
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, active_mood, bucket_key)
        now = time.monotonic()
        cached = self._home_cache.get(key)
        if cached is not None and (now - cached[0]) < self._HOME_FRESH_TTL_SEC:
            return
        if key in self._inflight_home:
            return
        task = self._get_or_start_home_task(
            username, password, active_mood, force_refresh=False, local_hour=local_hour
        )
        self._track_background_task(task)

    async def aclose(self) -> None:
        pending = [t for t in self._background_tasks if not t.done()]
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        self._background_tasks.clear()

    def _get_or_start_taste_task(
        self,
        username: str,
        password: str,
        local_hour: int | None = None,
    ) -> asyncio.Task[TasteProfile]:
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, bucket_key)
        existing = self._inflight_taste.get(key)
        if existing is not None and not existing.done():
            return existing

        gen = self._user_gen.get(username, 0)

        async def _run() -> TasteProfile:
            try:
                profile = await build_taste_profile(
                    self.navidrome,
                    username,
                    password,
                    db=self.db,
                    local_hour=local_hour,
                )
                if self._user_gen.get(username, 0) == gen:
                    self._taste_cache[key] = (time.monotonic(), profile)
                return profile
            finally:
                if self._inflight_taste.get(key) is task:
                    self._inflight_taste.pop(key, None)

        task = asyncio.create_task(_run())
        self._inflight_taste[key] = task
        return task

    async def get_taste_profile(
        self,
        username: str,
        password: str,
        force_refresh: bool = False,
        local_hour: int | None = None,
    ) -> TasteProfile:
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, bucket_key)
        now = time.monotonic()
        cached = self._taste_cache.get(key)
        if not force_refresh and cached is not None:
            age = now - cached[0]
            if age < self._TASTE_FRESH_TTL_SEC:
                return cached[1]
            if age < self._TASTE_STALE_TTL_SEC:
                task = self._get_or_start_taste_task(username, password, local_hour=local_hour)
                self._track_background_task(task)
                return cached[1]

        return await self._get_or_start_taste_task(username, password, local_hour=local_hour)

    def _get_or_start_home_task(
        self,
        username: str,
        password: str,
        active_mood: str,
        force_refresh: bool,
        local_hour: int | None = None,
    ) -> asyncio.Task[HomeFeedResponse]:
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, active_mood, bucket_key)
        existing = self._inflight_home.get(key)
        if existing is not None and not existing.done():
            return existing

        gen = self._user_gen.get(username, 0)

        async def _run() -> HomeFeedResponse:
            try:
                feed = await self._compute_home(
                    username=username,
                    password=password,
                    active_mood=active_mood,
                    force_refresh=force_refresh,
                    local_hour=local_hour,
                )
                if self._user_gen.get(username, 0) == gen:
                    self._home_cache[key] = (time.monotonic(), feed)
                return feed
            finally:
                if self._inflight_home.get(key) is task:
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
        local_hour: int | None = None,
    ) -> HomeFeedResponse:
        active_mood = _normalize_mood(mood)
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, active_mood, bucket_key)
        now = time.monotonic()
        cached = self._home_cache.get(key)
        if not force_refresh and cached is not None:
            age = now - cached[0]
            if age < self._HOME_FRESH_TTL_SEC:
                return cached[1]
            if age < self._HOME_STALE_TTL_SEC:
                task = self._get_or_start_home_task(
                    username,
                    password,
                    active_mood,
                    force_refresh=False,
                    local_hour=local_hour,
                )
                self._track_background_task(task)
                return cached[1]

        return await self._get_or_start_home_task(
            username,
            password,
            active_mood,
            force_refresh=force_refresh,
            local_hour=local_hour,
        )

    @staticmethod
    def _rank_diversity_tracks(
        tracks: list[TrackDTO],
        analytics: UserAnalytics | None,
        *,
        top_artists: list[str],
        top_genres: list[str],
        limit: int,
        max_per_artist: int = 2,
    ) -> list[TrackDTO]:
        scored = sorted(
            tracks,
            key=lambda t: score_track(t, analytics, top_artists=top_artists, top_genres=top_genres),
            reverse=True,
        )
        out: list[TrackDTO] = []
        counts: Counter[str] = Counter()
        for track in scored:
            if (
                analytics
                and normalize_key(track.artist, track.title) in analytics.skipped_keys_recent
            ):
                continue
            art_low = track.artist.strip().lower()
            if art_low and counts[art_low] >= max_per_artist:
                continue
            if art_low:
                counts[art_low] += 1
            out.append(annotate_track(track, analytics, top_artists=top_artists))
            if len(out) >= limit:
                break
        return out

    async def _compute_home(
        self,
        username: str,
        password: str,
        active_mood: str,
        force_refresh: bool = False,
        local_hour: int | None = None,
    ) -> HomeFeedResponse:
        profile = await self.get_taste_profile(
            username, password, force_refresh=force_refresh, local_hour=local_hour
        )
        analytics = profile.analytics or build_user_analytics(
            [], library_keys=profile.library_keys, local_hour=local_hour
        )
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

        ranked_lib = self._rank_diversity_tracks(
            lib_pool,
            analytics,
            top_artists=profile.top_artists,
            top_genres=profile.top_genres,
            limit=12,
        )
        ranked_disc = self._rank_diversity_tracks(
            discovery_tracks,
            analytics,
            top_artists=profile.top_artists,
            top_genres=profile.top_genres,
            limit=12,
        )

        # Quick Picks: intelligent interleaved blend (16 items for 4x4 swipeable pages)
        quick_picks: list[TrackDTO] = []
        if active_mood == "Discover":
            quick_picks = ranked_disc[:16]
            if len(quick_picks) < 12:
                quick_picks.extend(ranked_lib[: 16 - len(quick_picks)])
        else:
            lib_sample = ranked_lib[:10]
            disc_sample = ranked_disc[:8]
            for i in range(max(len(lib_sample), len(disc_sample))):
                if i < len(lib_sample):
                    quick_picks.append(lib_sample[i])
                if i < len(disc_sample):
                    quick_picks.append(disc_sample[i])
            quick_picks = quick_picks[:16]

        speed_dial = _build_vibe_speed_dial(profile, active_mood, ranked_disc or discovery_tracks)

        # Worth Saving shelf: discovery tracks user replayed/completed, plus top discovery matches
        worth_saving: list[TrackDTO] = []
        seen_worth_keys: set[str] = set()
        for cand in analytics.worth_saving_candidates + ranked_disc:
            key = normalize_key(cand.artist, cand.title)
            if not key or key in seen_worth_keys or key in profile.library_keys or cand.in_library:
                continue
            if key in analytics.skipped_keys_recent:
                continue
            seen_worth_keys.add(key)
            worth_saving.append(
                annotate_track(
                    cand,
                    analytics,
                    top_artists=profile.top_artists,
                    fallback_reason=cand.reason or "Matched to your rotation",
                )
            )
            if len(worth_saving) >= 10:
                break

        def collage_from(tracks: list[TrackDTO], fallback: list[str]) -> list[str]:
            urls = [t.artwork_url for t in tracks if t.artwork_url]
            deduped = list(dict.fromkeys(urls))
            if len(deduped) < 4:
                for fb in fallback:
                    if fb not in deduped:
                        deduped.append(fb)
            return deduped[:4]

        def lead_artists(tracks: list[TrackDTO]) -> list[str]:
            names: list[str] = []
            for t in tracks:
                if t.artist and t.artist not in names:
                    names.append(t.artist)
                if len(names) >= 3:
                    break
            return names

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
            reason = "Adapted to your live rotation"
            mix_artists: list[str] = []

            if mix_id == "discover-mix":
                src = ranked_disc or discovery_tracks
                arts = collage_from(src, fallback_arts)
                count = max(len(src), 20)
                mix_artists = lead_artists(src)
                reason = (
                    f"Built around {mix_artists[0]} & similar"
                    if mix_artists
                    else "Fresh catalog finds"
                )
                if active_mood not in ("All", "Discover"):
                    title = f"{active_mood} Discovery"
                    subtitle = f"Fresh {active_mood.lower()} artists & tracks"
            elif mix_id == "replay-mix":
                replay_src = (
                    lib_pool
                    if active_mood not in ("All", "Discover")
                    else analytics.top_track_dtos + profile.frequent_tracks + profile.starred_tracks
                )
                arts = collage_from(replay_src, fallback_arts)
                count = min(max(len(replay_src), 15), 25)
                mix_artists = lead_artists(replay_src)
                reason = "Driven by your recent completions"
                if active_mood not in ("All", "Discover"):
                    title = f"{active_mood} Replay"
                    subtitle = f"Your {active_mood.lower()} favorites on repeat"
            elif mix_id == "new-releases":
                src = list(reversed(ranked_disc or discovery_tracks))
                arts = collage_from(src, fallback_arts)
                count = 20
                mix_artists = profile.top_artists[:3]
                reason = "Fresh drops near your top artists"
            elif mix_id == "forgotten-favorites":
                forgotten_src = (
                    lib_pool[::-1]
                    if active_mood not in ("All", "Discover")
                    else profile.starred_tracks[::-1]
                )
                arts = collage_from(forgotten_src, fallback_arts)
                count = min(max(len(forgotten_src), 15), 25)
                mix_artists = lead_artists(forgotten_src)
                reason = "Starred gems due for another spin"
            else:  # supermix
                arts = collage_from(quick_picks, fallback_arts)
                count = 25
                mix_artists = lead_artists(quick_picks)
                reason = (
                    f"Blends {', '.join(mix_artists[:2])}"
                    if len(mix_artists) >= 2
                    else "Live blend of favorites & discoveries"
                )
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
                    kind="editorial",
                    reason=reason,
                    featured_artists=mix_artists,
                    updated_label="Updated live",
                )
            )

        # Add Time-of-Day Mix & up to 3 dynamic Artist Mixes on All/vibe views
        time_titles = {
            "morning": ("Morning Momentum", "Upbeat favorites to start your day"),
            "afternoon": ("Afternoon Flow", "Steady focus and rhythm for midday"),
            "evening": ("Evening Unwind", "Warm rotation for winding down"),
            "late_night": ("Late Night Blend", "Smooth cuts built for after hours"),
        }
        t_title, t_sub = time_titles.get(
            analytics.time_bucket, ("Right Now Mix", "Tuned to your current hour")
        )
        time_src = [
            t
            for t in quick_picks + profile.starred_tracks
            if (aff := analytics.artist_affinity(t.artist)) is not None
            and aff.time_bucket_hits.get(analytics.time_bucket, 0) > 0
        ] or quick_picks
        made_for_you.append(
            MixCardDTO(
                id="time-mix",
                title=t_title,
                subtitle=t_sub,
                accent_hex=analytics.time_accent,
                track_count=20,
                mood=active_mood if active_mood != "All" else None,
                artwork_urls=collage_from(time_src, fallback_arts),
                badge=analytics.time_label.upper(),
                kind="time",
                reason=f"Tuned for {analytics.time_label.lower()}",
                featured_artists=lead_artists(time_src),
                updated_label="Time-aware",
            )
        )

        artist_accents = ("#FF3B5C", "#7C5CFF", "#14B8A6")
        for idx, artist_name in enumerate(profile.top_artists[:3]):
            art_tracks = [
                t
                for t in lib_pool + (ranked_disc or discovery_tracks)
                if t.artist.strip().lower() == artist_name.strip().lower()
                or (t.reason and artist_name.lower() in t.reason.lower())
            ]
            featured = [artist_name] + [
                a for a in lead_artists(art_tracks) if a.lower() != artist_name.lower()
            ]
            made_for_you.append(
                MixCardDTO(
                    id=f"artist-mix-{idx}",
                    title=f"{artist_name} Mix",
                    subtitle=f"{', '.join(featured[:3])} and similar artists",
                    accent_hex=artist_accents[idx % len(artist_accents)],
                    track_count=20,
                    mood=active_mood if active_mood != "All" else None,
                    artwork_urls=collage_from(art_tracks, fallback_arts),
                    badge="ARTIST MIX",
                    kind="artist",
                    reason=f"Inspired by {artist_name}",
                    featured_artists=featured[:3],
                    updated_label="Adaptive",
                )
            )

        pulse = build_listening_pulse(
            analytics,
            top_artists=profile.top_artists,
            top_genres=profile.top_genres,
            artist_artwork_map=profile.artist_artwork_map,
            fallback_tracks=ranked_lib or profile.starred_tracks,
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
            worth_saving=worth_saving,
            listening_pulse=pulse,
            generated_at=int(time.time()),
            time_bucket=analytics.time_bucket,
        )

    @staticmethod
    def _default_mode_for_mix(mix_id: str) -> RadioMode:
        if mix_id in ("discover-mix", "new-releases"):
            return "discover"
        if mix_id in ("replay-mix", "forgotten-favorites"):
            return "familiar"
        return "balanced"

    def _get_or_start_mix_task(
        self,
        username: str,
        password: str,
        mix_id: str,
        active_mood: str,
        effective_mode: RadioMode,
        active_style: MixStyle,
        force_refresh: bool = False,
        local_hour: int | None = None,
        seed: int | None = None,
    ) -> asyncio.Task[MixDetailResponse]:
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, mix_id, active_mood, bucket_key, effective_mode, active_style)
        if not force_refresh and seed is None:
            existing = self._inflight_mix.get(key)
            if existing is not None and not existing.done():
                return existing

        gen = self._user_gen.get(username, 0)

        async def _run() -> MixDetailResponse:
            try:
                detail = await self._compute_mix(
                    username=username,
                    password=password,
                    mix_id=mix_id,
                    active_mood=active_mood,
                    effective_mode=effective_mode,
                    active_style=active_style,
                    force_refresh=force_refresh,
                    local_hour=local_hour,
                    seed=seed,
                )
                if self._user_gen.get(username, 0) == gen:
                    self._mix_cache[key] = (time.monotonic(), detail)
                return detail
            finally:
                if self._inflight_mix.get(key) is task:
                    self._inflight_mix.pop(key, None)

        task = asyncio.create_task(_run())
        self._inflight_mix[key] = task
        return task

    async def build_mix(
        self,
        username: str,
        password: str,
        mix_id: str,
        mood: str = "All",
        force_refresh: bool = False,
        local_hour: int | None = None,
        mode: RadioMode | None = None,
        style: MixStyle = "natural",
        seed: int | None = None,
    ) -> MixDetailResponse:
        active_mood = _normalize_mood(mood)
        effective_mode: RadioMode = mode or self._default_mode_for_mix(mix_id)
        active_style = _normalize_mix_style(style)
        bucket_key = resolve_time_bucket(local_hour)[0]
        key = (username, mix_id, active_mood, bucket_key, effective_mode, active_style)
        now = time.monotonic()
        cached = self._mix_cache.get(key)
        if not force_refresh and seed is None and cached is not None:
            age = now - cached[0]
            if age < self._MIX_FRESH_TTL_SEC:
                return cached[1]
            if age < self._MIX_STALE_TTL_SEC:
                task = self._get_or_start_mix_task(
                    username,
                    password,
                    mix_id,
                    active_mood,
                    effective_mode,
                    active_style,
                    force_refresh=False,
                    local_hour=local_hour,
                )
                self._track_background_task(task)
                return cached[1]

        return await self._get_or_start_mix_task(
            username,
            password,
            mix_id,
            active_mood,
            effective_mode,
            active_style,
            force_refresh=force_refresh,
            local_hour=local_hour,
            seed=seed,
        )

    async def _compute_mix(
        self,
        username: str,
        password: str,
        mix_id: str,
        active_mood: str,
        effective_mode: RadioMode = "balanced",
        active_style: MixStyle = "natural",
        force_refresh: bool = False,
        local_hour: int | None = None,
        seed: int | None = None,
    ) -> MixDetailResponse:
        profile = await self.get_taste_profile(username, password, local_hour=local_hour)
        analytics = profile.analytics or build_user_analytics(
            [], library_keys=profile.library_keys, local_hour=local_hour
        )
        vibe_seed_artists = (
            profile.vibe_artists.get(active_mood)
            if active_mood not in ("All", "Discover")
            else None
        )

        effective_seed = (
            seed
            if seed is not None
            else (
                secrets.randbits(32)
                if force_refresh
                else hash(
                    (
                        username,
                        mix_id,
                        active_mood,
                        effective_mode,
                        active_style,
                        int(time.time() // 900),
                    )
                )
            )
        )
        rng = random.Random(effective_seed)

        vibe_own = (
            profile.vibe_tracks.get(active_mood, [])
            if active_mood not in ("All", "Discover")
            else []
        )
        base_lib_all = _dedupe_tracks(
            vibe_own
            + analytics.top_track_dtos
            + profile.starred_tracks
            + profile.frequent_tracks
            + profile.random_pool
        )

        lib_pool: list[TrackDTO] = []
        disc_pool: list[TrackDTO] = []
        anchor_artist: str | None = None
        limit = 25
        card_title: str
        card_subtitle: str
        card_accent: str
        card_badge: str
        card_kind = "editorial"
        card_reason = "Adapted to your listening"

        if mix_id == "time-mix":
            time_titles = {
                "morning": ("Morning Momentum", "Upbeat favorites to start your day"),
                "afternoon": ("Afternoon Flow", "Steady focus and rhythm for midday"),
                "evening": ("Evening Unwind", "Warm rotation for winding down"),
                "late_night": ("Late Night Blend", "Smooth cuts built for after hours"),
            }
            card_title, card_subtitle = time_titles.get(
                analytics.time_bucket, ("Right Now Mix", "Tuned to your current hour")
            )
            card_accent = analytics.time_accent
            card_badge = analytics.time_label.upper()
            card_kind = "time"
            card_reason = f"Curated for {analytics.time_label.lower()}"

            disc_pool, _ = await self._discover_for_artists(
                profile,
                limit_artists=5,
                seed_artists=vibe_seed_artists or None,
            )
            lib_pool = base_lib_all

        elif mix_id.startswith("artist-mix-"):
            idx_raw = mix_id.removeprefix("artist-mix-")
            idx = int(idx_raw) if idx_raw.isdigit() else 0
            artist_name = (
                profile.top_artists[idx]
                if idx < len(profile.top_artists)
                else (profile.top_artists[0] if profile.top_artists else "Your Rotation")
            )
            anchor_artist = artist_name
            accents = ("#FF3B5C", "#7C5CFF", "#14B8A6")
            card_title = f"{artist_name} Mix"
            card_subtitle = f"{artist_name} blended with similar tracks & fresh cuts"
            card_accent = accents[idx % len(accents)]
            card_badge = "ARTIST MIX"
            card_kind = "artist"
            card_reason = f"Inspired by your {artist_name} plays"

            disc_pool, _ = await self._discover_for_artists(
                profile,
                limit_artists=4,
                seed_artists=[artist_name],
            )
            own_lib = [
                t for t in base_lib_all if t.artist.strip().lower() == artist_name.strip().lower()
            ]
            # Include other library tracks matching anchor artist genre/orbit for natural variety
            anchor_genres = {t.genre.strip().lower() for t in own_lib if t.genre}
            orbit_lib = [
                t
                for t in base_lib_all
                if t.artist.strip().lower() != artist_name.strip().lower()
                and (not anchor_genres or (t.genre and t.genre.strip().lower() in anchor_genres))
            ]
            lib_pool = _dedupe_tracks(own_lib + orbit_lib + base_lib_all)

        elif mix_id == "discover-mix":
            meta = MIX_CATALOG["discover-mix"]
            card_title, card_subtitle, card_accent, card_badge = (
                meta["title"],
                meta["subtitle"],
                meta["accent"],
                meta["badge"],
            )
            disc_pool, _ = await self._discover_for_artists(
                profile,
                limit_artists=6,
                seed_artists=vibe_seed_artists or None,
            )
            lib_pool = base_lib_all if effective_mode != "discover" else []
            limit = 30

        elif mix_id == "new-releases":
            meta = MIX_CATALOG["new-releases"]
            card_title, card_subtitle, card_accent, card_badge = (
                meta["title"],
                meta["subtitle"],
                meta["accent"],
                meta["badge"],
            )
            artist_list = (vibe_seed_artists or profile.top_artists)[:6]
            tasks = [self.catalog.get_artist_latest_tracks(name, limit=4) for name in artist_list]
            results = await asyncio.gather(*tasks, return_exceptions=True)
            raw: list[TrackDTO] = []
            for r in results:
                if not isinstance(r, BaseException):
                    raw.extend(r)
            disc_pool = _dedupe_tracks(raw, library_keys=profile.library_keys)[:35]
            await self.db.upsert_discovery_tracks(disc_pool)
            lib_pool = base_lib_all if effective_mode != "discover" else []
            limit = 30

        elif mix_id == "replay-mix":
            meta = MIX_CATALOG["replay-mix"]
            card_title, card_subtitle, card_accent, card_badge = (
                meta["title"],
                meta["subtitle"],
                meta["accent"],
                meta["badge"],
            )
            lib_pool = _dedupe_tracks(
                vibe_own
                + analytics.top_track_dtos
                + profile.frequent_tracks
                + profile.starred_tracks
                + profile.random_pool
            )
            if effective_mode != "familiar":
                disc_pool, _ = await self._discover_for_artists(
                    profile,
                    limit_artists=4,
                    seed_artists=vibe_seed_artists or None,
                )

        elif mix_id == "forgotten-favorites":
            meta = MIX_CATALOG["forgotten-favorites"]
            card_title, card_subtitle, card_accent, card_badge = (
                meta["title"],
                meta["subtitle"],
                meta["accent"],
                meta["badge"],
            )
            lib_pool = _dedupe_tracks(
                vibe_own + list(reversed(profile.starred_tracks)) + profile.random_pool
            )
            if effective_mode != "familiar":
                disc_pool, _ = await self._discover_for_artists(
                    profile,
                    limit_artists=4,
                    seed_artists=vibe_seed_artists or None,
                )

        else:  # supermix
            meta = MIX_CATALOG["supermix"]
            card_title, card_subtitle, card_accent, card_badge = (
                meta["title"],
                meta["subtitle"],
                meta["accent"],
                meta["badge"],
            )
            disc_pool, _ = await self._discover_for_artists(
                profile,
                limit_artists=5,
                seed_artists=vibe_seed_artists or None,
            )
            lib_pool = base_lib_all
            limit = 30

        if active_mood not in ("All", "Discover"):
            lib_mood = [t for t in lib_pool if _matches_mood(t, active_mood, profile)]
            if len(lib_mood) >= 6:
                lib_pool = lib_mood
            disc_mood = [t for t in disc_pool if _matches_mood(t, active_mood, profile)]
            if len(disc_mood) >= 6:
                disc_pool = disc_mood

        tracks, actual_lib_ratio = _sequence_natural_mix(
            lib_pool=lib_pool,
            disc_pool=disc_pool,
            analytics=analytics,
            top_artists=profile.top_artists,
            top_genres=profile.top_genres,
            mode=effective_mode,
            style=active_style,
            limit=limit,
            rng=rng,
            anchor_artist=anchor_artist,
            max_per_artist=3,
        )

        # Fallback if selected mode has an empty primary pool (e.g. cold library without discovery)
        if not tracks and (lib_pool or disc_pool):
            fallback_mode: RadioMode = "familiar" if lib_pool else "discover"
            tracks, actual_lib_ratio = _sequence_natural_mix(
                lib_pool=lib_pool,
                disc_pool=disc_pool,
                analytics=analytics,
                top_artists=profile.top_artists,
                top_genres=profile.top_genres,
                mode=fallback_mode,
                style=active_style,
                limit=limit,
                rng=rng,
                anchor_artist=anchor_artist,
                max_per_artist=3,
            )

        style_labels = {
            "natural": "Natural flow",
            "deep_cuts": "Deep cuts",
            "upbeat": "High energy",
            "chill": "Chill down",
        }
        lib_pct = round(actual_lib_ratio * 100)
        disc_pct = max(0, 100 - lib_pct)
        skip_suffix = (
            f" · {len(analytics.skipped_keys_recent)} skips filtered"
            if analytics.skipped_keys_recent
            else f" · Tuned for {analytics.time_label.lower()}"
        )
        insights_note = (
            f"{style_labels[active_style]} · {lib_pct}% Library / "
            f"{disc_pct}% Discovery{skip_suffix}"
        )

        arts = list(dict.fromkeys([t.artwork_url for t in tracks if t.artwork_url]))[:4]
        featured_artists: list[str] = []
        for t in tracks:
            if t.artist and t.artist not in featured_artists:
                featured_artists.append(t.artist)
            if len(featured_artists) >= 3:
                break

        card = MixCardDTO(
            id=mix_id,
            title=card_title,
            subtitle=card_subtitle,
            accent_hex=card_accent,
            track_count=len(tracks),
            mood=active_mood if active_mood != "All" else None,
            artwork_urls=arts,
            badge=card_badge,
            kind=card_kind,
            reason=card_reason,
            featured_artists=featured_artists,
            updated_label="Updated live",
        )
        return MixDetailResponse(
            mix=card,
            tracks=tracks,
            mode=effective_mode,
            style=active_style,
            library_ratio=actual_lib_ratio,
            insights_note=insights_note,
            generated_at=int(time.time()),
        )

    async def build_insights(
        self,
        username: str,
        password: str,
        local_hour: int | None = None,
    ) -> ListeningPulseDTO:
        profile = await self.get_taste_profile(username, password, local_hour=local_hour)
        analytics = profile.analytics or build_user_analytics(
            [], library_keys=profile.library_keys, local_hour=local_hour
        )
        return build_listening_pulse(
            analytics,
            top_artists=profile.top_artists,
            top_genres=profile.top_genres,
            artist_artwork_map=profile.artist_artwork_map,
            fallback_tracks=profile.frequent_tracks + profile.starred_tracks,
        )

    async def build_search_home(
        self,
        username: str,
        password: str,
        local_hour: int | None = None,
    ) -> SearchHomeResponse:
        profile = await self.get_taste_profile(username, password, local_hour=local_hour)
        analytics = profile.analytics or build_user_analytics(
            [], library_keys=profile.library_keys, local_hour=local_hour
        )
        recent_rows, (_, rec_artists) = await asyncio.gather(
            self.db.get_recent_searches(username, limit=6),
            self._discover_for_artists(profile, limit_artists=3),
        )

        recent_searches = [
            SmartSearchItemDTO(
                id=f"recent-{row['id']}",
                kind="recent",
                title=row["query"],
                subtitle=row.get("subtitle") or "Recent search",
                query=row["query"],
                artwork_url=row.get("artwork_url"),
                icon_name="clock",
            )
            for row in recent_rows
        ]

        # Build artwork-backed artist cards for "Picked From Your Listening"
        for_you_artists: list[ArtistCardDTO] = []
        seen_art: set[str] = set()
        for name in profile.top_artists[:4]:
            low = name.strip().lower()
            if not low or low in seen_art:
                continue
            seen_art.add(low)
            aff = analytics.artist_affinity(name)
            reason = (
                f"{aff.plays_7d} plays this week"
                if aff and aff.plays_7d > 0
                else "In your heavy rotation"
            )
            for_you_artists.append(
                ArtistCardDTO(
                    id=f"search-art-{len(for_you_artists)}",
                    name=name,
                    reason=reason,
                    artwork_url=profile.artist_artwork_map.get(low),
                    in_library=True,
                    seed_artist=name,
                )
            )
        for rec in rec_artists[:3]:
            low = rec.name.strip().lower()
            if low not in seen_art:
                seen_art.add(low)
                for_you_artists.append(rec)

        suggested_queries: list[SmartSearchItemDTO] = []
        seen_queries: set[str] = set()

        def add_suggestion_item(item: SmartSearchItemDTO) -> None:
            qlow = item.query.strip().lower()
            if not qlow or qlow in seen_queries or len(suggested_queries) >= 6:
                return
            seen_queries.add(qlow)
            suggested_queries.append(item)

        for track in analytics.recent_tracks[:2]:
            add_suggestion_item(
                SmartSearchItemDTO(
                    id=f"sugg-track-{track.id}",
                    kind="track",
                    title=track.title,
                    subtitle=f"More like {track.artist}",
                    query=f"{track.artist} {track.title}",
                    artwork_url=track.artwork_url,
                    icon_name="sparkles",
                    badge="RECENT",
                    track=track,
                    artist_name=track.artist,
                )
            )

        for artist_card in for_you_artists[:3]:
            add_suggestion_item(
                SmartSearchItemDTO(
                    id=f"sugg-art-{artist_card.id}",
                    kind="artist",
                    title=artist_card.name,
                    subtitle=artist_card.reason,
                    query=artist_card.name,
                    artwork_url=artist_card.artwork_url,
                    icon_name="music",
                    badge="TOP ARTIST" if artist_card.in_library else "DISCOVER",
                    artist_name=artist_card.name,
                )
            )

        for genre in profile.top_genres[:2]:
            genre_track = next(
                (
                    t
                    for t in profile.starred_tracks + profile.frequent_tracks
                    if t.genre and t.genre.lower() == genre.lower()
                ),
                None,
            )
            add_suggestion_item(
                SmartSearchItemDTO(
                    id=f"sugg-genre-{genre.lower()}",
                    kind="genre",
                    title=f"{genre} rotation",
                    subtitle="From your listening taste",
                    query=genre,
                    artwork_url=genre_track.artwork_url if genre_track else None,
                    icon_name="headphones",
                    badge="YOUR GENRE",
                )
            )

        # Rich gradient + icon + cover-art vibe & genre tiles
        time_icon = "moon" if analytics.time_bucket == "late_night" else "clock"
        lead_artist = profile.top_artists[0] if profile.top_artists else "New music"
        vibe_specs: list[tuple[str, str, str, str, str]] = [
            (
                analytics.time_label,
                f"Sounds for {analytics.time_label.lower()}",
                analytics.time_label,
                time_icon,
                analytics.time_accent,
            ),
            (
                "Discover",
                "Fresh artists outside your library",
                lead_artist,
                "compass",
                "#EC4899",
            ),
            ("Energize", "High-tempo & workout cuts", "Energize", "bolt", "#FF5E3A"),
            ("Chill", "Laid-back R&B, acoustic & soft", "Chill", "headphones", "#3B82F6"),
            ("Focus", "Instrumental & deep work flow", "Focus", "sparkles", "#14B8A6"),
        ]
        for g in profile.top_genres[:3]:
            vibe_specs.append((g, "Top genre in your library", g, "flame", "#7C5CFF"))

        vibe_tiles: list[SmartSearchItemDTO] = []
        seen_tiles: set[str] = set()
        pool_for_art = (
            analytics.recent_tracks
            + profile.starred_tracks
            + profile.frequent_tracks
            + profile.random_pool
        )
        for title, subtitle, query, icon_name, accent in vibe_specs:
            tlow = title.strip().lower()
            if not tlow or tlow in seen_tiles:
                continue
            seen_tiles.add(tlow)
            matched_track = next(
                (
                    t
                    for t in pool_for_art
                    if t.artwork_url
                    and (
                        _matches_mood(t, title, profile)
                        or (t.genre and t.genre.lower() == tlow)
                        or (t.artist and t.artist.lower() == query.lower())
                    )
                ),
                next((t for t in pool_for_art if t.artwork_url), None),
            )
            vibe_names = ("Discover", "Energize", "Chill", "Focus", analytics.time_label)
            vibe_tiles.append(
                SmartSearchItemDTO(
                    id=f"tile-{tlow.replace(' ', '-')}",
                    kind="vibe" if title in vibe_names else "genre",
                    title=title,
                    subtitle=subtitle,
                    query=query,
                    artwork_url=matched_track.artwork_url if matched_track else None,
                    icon_name=icon_name,
                    accent_hex=accent,
                )
            )
            if len(vibe_tiles) >= 8:
                break

        return SearchHomeResponse(
            recent_searches=recent_searches,
            for_you_artists=for_you_artists[:6],
            suggested_queries=suggested_queries[:6],
            vibe_tiles=vibe_tiles,
        )

    @staticmethod
    def _seed_label(seed: dict[str, Any]) -> str:
        seed_track = seed.get("seed_track")
        if seed_track:
            return f"{seed_track['title']} Radio"
        if seed.get("seed_artist"):
            return f"{seed['seed_artist']} Radio"
        mood = seed.get("mood")
        return f"{mood} Radio" if mood else "Personal Radio"

    def _store_radio_pool(self, session_id: str, pool: _RadioPool) -> None:
        if len(self._radio_pools) >= _RADIO_POOL_MAX and session_id not in self._radio_pools:
            oldest = min(self._radio_pools.items(), key=lambda item: item[1].created_at)[0]
            self._radio_pools.pop(oldest, None)
        self._radio_pools[session_id] = pool

    def _build_mode_map(
        self,
        pool: _RadioPool,
        count: int,
        exclude_keys: set[str] | None = None,
    ) -> dict[RadioMode, list[TrackDTO]]:
        modes: tuple[RadioMode, ...] = ("familiar", "balanced", "discover")
        return {
            m: _blend_tracks(
                pool.lib_candidates,
                pool.disc_candidates,
                mode=m,
                count=count,
                exclude_keys=exclude_keys,
            )
            for m in modes
        }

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
        pool = await self._build_radio_pool(
            username=username,
            password=password,
            seed=seed_dict,
            min_disc_count=max(count, 20),
        )
        self._store_radio_pool(session_id, pool)
        mode_tracks = self._build_mode_map(pool, count=count)
        tracks = mode_tracks[mode]
        served_keys = [normalize_key(t.artist, t.title) for t in tracks]
        await self.db.save_radio_session(session_id, username, seed_dict, mode, served_keys)
        return RadioResponse(
            session_id=session_id,
            mode=mode,
            seed_label=pool.seed_label,
            tracks=tracks,
            mode_tracks=mode_tracks,
        )

    async def next_radio(
        self,
        username: str,
        password: str,
        session_id: str,
        mode_override: RadioMode | None,
        count: int,
        replace: bool = False,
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
        pool = self._radio_pools.get(session_id)
        now = time.monotonic()
        if pool is None or (now - pool.created_at) >= _RADIO_POOL_TTL_SEC:
            pool = await self._build_radio_pool(
                username=username,
                password=password,
                seed=seed,
                min_disc_count=max(count, 20),
            )
            self._store_radio_pool(session_id, pool)

        if replace:
            mode_tracks = self._build_mode_map(pool, count=max(count, 20))
            tracks = mode_tracks[mode][:count]
            new_keys = [normalize_key(t.artist, t.title) for t in tracks]
            await self.db.save_radio_session(session_id, username, seed, mode, new_keys)
            return RadioResponse(
                session_id=session_id,
                mode=mode,
                seed_label=pool.seed_label,
                tracks=tracks,
                mode_tracks=mode_tracks,
            )

        exclude_keys = set(session["served_keys"])
        remaining_disc = [
            t
            for t in pool.disc_candidates
            if not t.in_library and normalize_key(t.artist, t.title) not in exclude_keys
        ]
        if len(remaining_disc) < count:
            await self._expand_discovery_pool(
                username=username,
                password=password,
                pool=pool,
                exclude_keys=exclude_keys,
                target_extra=count + 10,
            )

        tracks = _blend_tracks(
            pool.lib_candidates,
            pool.disc_candidates,
            mode=mode,
            count=count,
            exclude_keys=exclude_keys,
        )
        new_keys = session["served_keys"] + [normalize_key(t.artist, t.title) for t in tracks]
        await self.db.save_radio_session(session_id, username, seed, mode, new_keys)
        return RadioResponse(
            session_id=session_id,
            mode=mode,
            seed_label=pool.seed_label,
            tracks=tracks,
            mode_tracks={},
        )

    async def _build_radio_pool(
        self,
        username: str,
        password: str,
        seed: dict[str, Any],
        min_disc_count: int = 20,
    ) -> _RadioPool:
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

        seed_exclude: set[str] = set()
        if seed_artist and seed_title:
            seed_exclude.add(normalize_key(seed_artist, seed_title))

        # Wave 1: run Navidrome Maestro similarity + initial catalog queries concurrently
        maestro_task = (
            self.navidrome.get_similar_songs2(username, password, str(seed_nav_id), count=30)
            if seed_nav_id
            else None
        )
        radio_task = (
            self.catalog.get_track_radio(
                seed_artist, seed_title, limit=25, reason=f"Radio from {seed_title}"
            )
            if seed_artist and seed_title
            else None
        )
        seed_top_task = (
            self.catalog.get_artist_top_tracks(
                seed_artist, limit=10, reason=f"More from {seed_artist}"
            )
            if seed_artist
            else None
        )
        anchor_artists = (
            [seed_artist]
            if seed_artist
            else (
                (
                    profile.vibe_artists.get(seed_mood)
                    if seed_mood and seed_mood not in ("All", "Discover")
                    else None
                )
                or profile.top_artists
            )[:3]
        )
        related_tasks = [
            self.catalog.get_related_artists(artist, limit=6) for artist in anchor_artists
        ]

        async def _empty_songs() -> list[dict[str, Any]]:
            return []

        async def _empty_tracks() -> list[TrackDTO]:
            return []

        maestro_res, radio_res, seed_top_res, *related_results = await asyncio.gather(
            maestro_task or _empty_songs(),
            radio_task or _empty_tracks(),
            seed_top_task or _empty_tracks(),
            *related_tasks,
            return_exceptions=True,
        )

        # 1. Library candidates (vibe playlist / Maestro getSimilarSongs2 / library favorites)
        lib_candidates: list[TrackDTO] = []
        if seed_mood and seed_mood not in ("All", "Discover"):
            lib_candidates.extend(profile.vibe_tracks.get(seed_mood, []))
        if not isinstance(maestro_res, BaseException):
            lib_candidates.extend(
                [
                    self.navidrome.song_to_dto(s, reason="Similar sound via Maestro")
                    for s in maestro_res
                ]
            )
        lib_candidates.extend(profile.starred_tracks + profile.random_pool)
        lib_candidates = _dedupe_tracks(lib_candidates, exclude_keys=seed_exclude)

        # 2. Discovery candidates from Wave 1 + related artists Wave 2
        disc_raw: list[TrackDTO] = []
        if not isinstance(radio_res, BaseException):
            disc_raw.extend(radio_res)
        if not isinstance(seed_top_res, BaseException):
            disc_raw.extend(seed_top_res)

        seen_rel: set[str] = set()
        wave2_tasks = []
        for rel_res in related_results:
            if isinstance(rel_res, BaseException):
                continue
            for rel in rel_res:
                rel_key = rel.name.strip().lower()
                if not rel_key or rel_key in seen_rel:
                    continue
                seen_rel.add(rel_key)
                reason = (
                    f"Similar to {seed_artist}"
                    if seed_artist
                    else f"Similar to {rel.seed_artist or 'your library'}"
                )
                wave2_tasks.append(
                    self.catalog.get_artist_top_tracks(rel.name, limit=6, reason=reason)
                )
                if len(wave2_tasks) >= 6:
                    break
            if len(wave2_tasks) >= 6:
                break

        if wave2_tasks:
            wave2_results = await asyncio.gather(*wave2_tasks, return_exceptions=True)
            for res in wave2_results:
                if not isinstance(res, BaseException):
                    disc_raw.extend(res)

        disc_candidates = _dedupe_tracks(
            disc_raw, exclude_keys=seed_exclude, library_keys=profile.library_keys
        )

        pool = _RadioPool(
            created_at=time.monotonic(),
            username=username,
            seed_label=self._seed_label(seed),
            seed=seed,
            lib_candidates=lib_candidates,
            disc_candidates=disc_candidates,
            library_keys=set(profile.library_keys),
            expanded_artists=set(),
        )

        if len(pool.disc_candidates) < min_disc_count:
            await self._expand_discovery_pool(
                username=username,
                password=password,
                pool=pool,
                exclude_keys=seed_exclude,
                target_extra=min_disc_count - len(pool.disc_candidates),
            )
        elif pool.disc_candidates:
            await self.db.upsert_discovery_tracks(pool.disc_candidates)

        return pool

    async def _expand_discovery_pool(
        self,
        username: str,
        password: str,
        pool: _RadioPool,
        exclude_keys: set[str],
        target_extra: int,
    ) -> None:
        if target_extra <= 0:
            if pool.disc_candidates:
                await self.db.upsert_discovery_tracks(pool.disc_candidates)
            return
        profile = await self.get_taste_profile(username, password)
        pool.library_keys.update(profile.library_keys)

        # Prefer unexplored artists from the current discovery pool before repeating profile seeds
        discovered_artists = [
            t.artist
            for t in pool.disc_candidates
            if t.artist and t.artist.strip().lower() not in pool.expanded_artists
        ]
        seed_artists: list[str] = []
        for candidate in [*profile.top_artists, *discovered_artists]:
            low = candidate.strip().lower()
            if low and low not in pool.expanded_artists and candidate not in seed_artists:
                seed_artists.append(candidate)
            if len(seed_artists) >= 4:
                break
        if not seed_artists:
            seed_artists = profile.top_artists[:4]
        for a in seed_artists:
            pool.expanded_artists.add(a.strip().lower())

        rel_results = await asyncio.gather(
            *[self.catalog.get_related_artists(a, limit=5) for a in seed_artists],
            return_exceptions=True,
        )
        top_tasks = []
        seen_names: set[str] = set()
        for rel_list in rel_results:
            if isinstance(rel_list, BaseException):
                continue
            for rel in rel_list:
                low = rel.name.strip().lower()
                if low and low not in seen_names:
                    seen_names.add(low)
                    top_tasks.append(
                        self.catalog.get_artist_top_tracks(
                            rel.name, limit=6, reason="Fresh discovery pick"
                        )
                    )
                if len(top_tasks) >= 6:
                    break
            if len(top_tasks) >= 6:
                break

        for artist in seed_artists:
            top_tasks.append(
                self.catalog.get_artist_top_tracks(
                    artist, limit=6, reason=f"Because you listen to {artist}"
                )
            )

        extra_raw: list[TrackDTO] = []
        if top_tasks:
            top_results = await asyncio.gather(*top_tasks, return_exceptions=True)
            for res in top_results:
                if not isinstance(res, BaseException):
                    extra_raw.extend(res)

        existing_keys = {normalize_key(t.artist, t.title) for t in pool.disc_candidates}
        new_tracks = _dedupe_tracks(
            extra_raw,
            exclude_keys=exclude_keys | existing_keys,
            library_keys=pool.library_keys,
        )
        pool.disc_candidates.extend(new_tracks)
        if pool.disc_candidates:
            await self.db.upsert_discovery_tracks(pool.disc_candidates)
