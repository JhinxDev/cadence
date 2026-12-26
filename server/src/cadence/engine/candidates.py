"""Finds music the listener doesn't have yet.

Every favourite artist votes for the artists its own fans also play. Someone who several
favourites point to is a much safer bet than the first neighbour of a single artist, and most
of what comes out is new to the listener.
"""

import asyncio
import logging
import math
import random
import re
from collections.abc import Awaitable, Iterable
from dataclasses import dataclass, field
from typing import Any

from cadence.clients.catalog import (
    ExternalCatalogClient,
    artist_key,
    lead_artist,
    normalize_key,
)
from cadence.engine.taste import TasteProfile
from cadence.models import ArtistCardDTO, TrackDTO

logger = logging.getLogger("cadence.engine")

NEW_ARTIST_SHARE = 0.8

_SEED_ARTISTS = 14
_NEW_ARTISTS = 20
_NEIGHBOURS = 20
_MIN_SEC, _MAX_SEC = 75, 600
_ALTERED_RE = re.compile(
    r"\b(?:slowed|sped[- ]up|speed(?:ed)?[- ]up|nightcore|karaoke|8d audio|a ?cappella|"
    r"instrumental|christmas|xmas|no[eë]l)\b",
    re.IGNORECASE,
)


@dataclass
class DiscoveryPool:
    """Songs from artists that are new to the listener, and unheard songs by known artists."""

    new: list[TrackDTO] = field(default_factory=list)
    known: list[TrackDTO] = field(default_factory=list)
    artists: list[ArtistCardDTO] = field(default_factory=list)
    reliable: bool = True  # False when the catalog was down while the songs were chosen

    @property
    def tracks(self) -> list[TrackDTO]:
        return self.new + self.known

    def to_payload(self) -> dict[str, Any]:
        return {
            "new": [t.model_dump(exclude_none=True) for t in self.new],
            "known": [t.model_dump(exclude_none=True) for t in self.known],
            "artists": [a.model_dump(exclude_none=True) for a in self.artists],
        }

    @classmethod
    def from_payload(cls, payload: dict[str, Any]) -> "DiscoveryPool":
        return cls(
            new=[TrackDTO.model_validate(t) for t in payload.get("new") or []],
            known=[TrackDTO.model_validate(t) for t in payload.get("known") or []],
            artists=[ArtistCardDTO.model_validate(a) for a in payload.get("artists") or []],
        )


def weighted_sample(
    weights: dict[str, float], count: int, rng: random.Random, *, spread: float = 0.6
) -> list[str]:
    """Draw names without repeats. ``spread`` below 1 lets smaller favourites come up too."""
    keyed = [
        (rng.random() ** (1.0 / max(weight, 1e-6) ** spread), name)
        for name, weight in sorted(weights.items())
        if weight > 0
    ]
    return [name for _, name in sorted(keyed, reverse=True)[:count]]


async def gather_ok(calls: Iterable[Awaitable[Any]]) -> list[Any]:
    """Run catalog calls together. A failed one counts as empty."""
    results = await asyncio.gather(*calls, return_exceptions=True)
    out: list[Any] = []
    for result in results:
        if isinstance(result, asyncio.CancelledError):
            raise result
        if isinstance(result, BaseException):
            logger.warning("Catalog lookup failed: %s", result)
            out.append([])
        else:
            out.append(result)
    return out


def is_fresh(track: TrackDTO, profile: TasteProfile, *, rest_days: float = 90.0) -> bool:
    """Not owned, not blocked, an ordinary full song, and not heard for a while."""
    key = normalize_key(track.artist, track.title)
    if not key or key in profile.library.by_key or profile.is_blocked(track):
        return False
    if _ALTERED_RE.search(track.title):
        return False
    if track.duration_sec and not _MIN_SEC <= track.duration_sec <= _MAX_SEC:
        return False
    heard = profile.analytics.last_heard(key)
    return not heard or profile.analytics.now - heard > rest_days * 86400


def unique(tracks: Iterable[TrackDTO], seen: set[str] | None = None) -> list[TrackDTO]:
    seen = set() if seen is None else seen
    out: list[TrackDTO] = []
    for track in tracks:
        key = normalize_key(track.artist, track.title)
        if key and key not in seen:
            seen.add(key)
            out.append(track)
    return out


def pick_songs(
    tracks: list[TrackDTO], count: int, profile: TasteProfile, rng: random.Random
) -> list[TrackDTO]:
    """Choose from an artist's best-known songs, leaning towards the top but not always the hit.

    Songs that were offered several times and never played slowly make room for others.
    """
    weights: dict[str, float] = {}
    by_key: dict[str, TrackDTO] = {}
    for position, track in enumerate(tracks):
        key = normalize_key(track.artist, track.title)
        if key in by_key or not is_fresh(track, profile):
            continue
        shown = profile.impressions.get(key, 0)
        if shown >= 6:
            continue
        by_key[key] = track
        weights[key] = 1.0 / (1.0 + 0.35 * position) / (1.0 + 0.6 * shown)
    return [by_key[key] for key in weighted_sample(weights, count, rng, spread=1.0)]


def _names(names: list[str]) -> str:
    return " and ".join(names[:2])


async def build_discovery_pool(
    catalog: ExternalCatalogClient,
    profile: TasteProfile,
    *,
    mood: str,
    rng: random.Random,
) -> DiscoveryPool:
    weights = profile.seed_weights(mood)
    ranked = dict(sorted(weights.items(), key=lambda item: item[1], reverse=True)[:40])
    seeds = weighted_sample(ranked, _SEED_ARTISTS, rng, spread=0.8)
    if not seeds:
        return DiscoveryPool()

    neighbours = await gather_ok(
        catalog.get_related_artists(seed, limit=_NEIGHBOURS) for seed in seeds
    )
    votes: dict[str, float] = {}
    voters: dict[str, list[str]] = {}
    cards: dict[str, ArtistCardDTO] = {}
    top_weight = max(ranked.values())
    for seed, related in zip(seeds, neighbours, strict=True):
        strength = 0.5 + 0.5 * math.sqrt(ranked[seed] / top_weight)
        for position, card in enumerate(related):
            key = artist_key(card.name)
            if not key or key in profile.blocked_artists or profile.knows_artist(card.name):
                continue
            votes[key] = votes.get(key, 0.0) + strength * (1.0 - position / 40)
            voters.setdefault(key, []).append(seed)
            cards.setdefault(key, card)

    chosen = weighted_sample(votes, _NEW_ARTISTS, rng, spread=2.0)
    known_seeds = seeds[:8]
    songs = await gather_ok(
        [
            *(catalog.get_artist_top_tracks(cards[key].id, limit=12) for key in chosen),
            *(catalog.get_artist_top_tracks(seed, limit=30) for seed in known_seeds),
        ]
    )

    pool = DiscoveryPool()
    seen: set[str] = set()
    for key, tracks in zip(chosen, songs[: len(chosen)], strict=True):
        reason = f"Because you play {_names(voters[key])}"
        for track in unique(pick_songs(tracks, 3, profile, rng), seen):
            if not profile.knows_artist(track.artist):
                pool.new.append(track.model_copy(update={"reason": reason}))
        card = cards[key]
        pool.artists.append(
            card.model_copy(
                update={
                    "reason": f"Fans of {_names(voters[key])} play them too",
                    "in_library": False,
                    "seed_artist": card.name,
                }
            )
        )
    for seed, tracks in zip(known_seeds, songs[len(chosen) :], strict=True):
        own = [t for t in tracks if artist_key(lead_artist(t.artist)) == artist_key(seed)]
        for track in unique(pick_songs(own, 3, profile, rng), seen):
            pool.known.append(
                track.model_copy(update={"reason": f"By {seed}, and you haven't heard it yet"})
            )
    return pool
