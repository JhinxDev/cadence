"""Puts songs in an order that sounds chosen: a set balance and no artist twice in a row."""

import math
import random
from collections import Counter
from collections.abc import Callable, Iterable

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.models import TrackDTO


def sampled(
    tracks: Iterable[TrackDTO],
    score: Callable[[TrackDTO], float],
    rng: random.Random,
    temperature: float,
) -> list[TrackDTO]:
    """Every song in a drawn order: a better score comes early more often, not every time.

    The same as drawing without repeats with odds of ``exp(score / temperature)``.
    """

    def draw(track: TrackDTO) -> float:
        return score(track) / temperature - math.log(-math.log(rng.uniform(1e-12, 1 - 1e-12)))

    return sorted(tracks, key=draw, reverse=True)


def _take(
    pool: list[TrackDTO], recent: list[str], counts: Counter[str], cap: int, gap: int
) -> TrackDTO | None:
    for index, track in enumerate(pool):
        artist = artist_key(lead_artist(track.artist))
        if counts[artist] < cap and artist not in recent[-gap:]:
            return pool.pop(index)
    return None


def _spot_for(artist: str, recent: list[str], start: int) -> int:
    """The latest place where the artist doesn't meet themselves, else the end."""
    for index in range(len(recent) - 1, start - 1, -1):
        before = recent[index - 1] if index else None
        if artist not in (before, recent[index]):
            return index
    return len(recent)


def blend(
    first: Iterable[TrackDTO],
    second: Iterable[TrackDTO],
    *,
    first_share: float,
    limit: int,
    exclude: set[str] | None = None,
    max_per_artist: int = 3,
    fill: bool = True,
    after: Iterable[str] = (),
) -> list[TrackDTO]:
    """Merge two ranked lists so ``first`` makes up ``first_share`` of every stretch.

    With ``fill`` one list may stand in when the other runs out. Without it the result gets
    shorter instead, which keeps a promise such as "nothing you already own". ``after`` names the
    artists that just played, so a radio doesn't continue with the same voice.
    """
    seen = set(exclude or ())
    pools: list[list[TrackDTO]] = []
    for source in (first, second):
        pool: list[TrackDTO] = []
        for track in source:
            key = normalize_key(track.artist, track.title)
            if key and key not in seen:
                seen.add(key)
                pool.append(track)
        pools.append(pool)

    shares = (first_share, 1.0 - first_share)
    if not fill:
        pools = [pool if share > 0 else [] for pool, share in zip(pools, shares, strict=True)]
    recent = [artist_key(lead_artist(name)) for name in after]
    start = len(recent)
    counts: Counter[str] = Counter()
    used = [0, 0]
    out: list[TrackDTO] = []

    while len(out) < limit and any(pools):
        due = [(used[i] + 0.5) / shares[i] if shares[i] > 0 else float("inf") for i in range(2)]
        order = (0, 1) if due[0] <= due[1] else (1, 0)
        picked = None
        # Loosen the rules step by step: spacing first, then the limit per artist
        for cap, gap in ((max_per_artist, 3), (max_per_artist, 1), (max_per_artist * 2, 1)):
            for i in order:
                picked = _take(pools[i], recent, counts, cap, gap)
                if picked is not None:
                    used[i] += 1
                    break
            if picked is not None:
                break
        if picked is None:
            if out and len(out) >= min(limit, 10):
                break
            rest = next(pool for pool in pools if pool)
            picked = rest.pop(0)
        artist = artist_key(lead_artist(picked.artist))
        counts[artist] += 1
        spot = len(recent)
        if recent and recent[-1] == artist:
            spot = _spot_for(artist, recent, start)
        recent.insert(spot, artist)
        out.insert(spot - start, picked)
    return out
