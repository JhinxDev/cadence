"""New albums, EPs and singles by the artists somebody listens to."""

import random
from collections import Counter
from datetime import date, timedelta

from cadence.clients.catalog import ExternalCatalogClient, artist_key, normalize_key
from cadence.engine.candidates import gather_ok, unique
from cadence.engine.taste import TasteProfile
from cadence.models import ReleaseDTO, TrackDTO

LOOK_BACK_DAYS = 365
_FOLLOWED = 60


def followed_artists(profile: TasteProfile) -> list[str]:
    """Favourites first, then anyone with several songs in the library."""
    names = {artist_key(name): name for name in profile.top_artists}
    owned = Counter(
        {key: len(songs) for key, songs in profile.library.by_artist.items() if len(songs) >= 3}
    )
    for key, _ in owned.most_common():
        names.setdefault(key, profile.library.by_artist[key][0].artist)
    return [n for k, n in names.items() if k and k not in profile.blocked_artists][:_FOLLOWED]


async def find_releases(
    catalog: ExternalCatalogClient, profile: TasteProfile, today: date
) -> list[ReleaseDTO]:
    since = (today - timedelta(days=LOOK_BACK_DAYS)).isoformat()
    found = await gather_ok(
        catalog.get_artist_releases(name, titles=profile.known_titles(name))
        for name in followed_artists(profile)
    )
    seen: set[str] = set()
    releases: list[ReleaseDTO] = []
    for release in (r for rows in found for r in rows):
        if release.release_date >= since and release.id not in seen:
            seen.add(release.id)
            releases.append(release)
    releases.sort(key=lambda r: r.release_date, reverse=True)
    return releases


def current_releases(
    releases: list[ReleaseDTO], profile: TasteProfile, today: date, days: int
) -> list[ReleaseDTO]:
    since = (today - timedelta(days=days)).isoformat()
    owned = profile.library.album_keys | profile.library.by_key.keys()
    return [
        r.model_copy(update={"in_library": normalize_key(r.artist, r.title) in owned})
        for r in releases
        if since <= r.release_date <= today.isoformat() and not profile.blocks_artist(r.artist)
    ]


def spread_out(releases: list[ReleaseDTO], limit: int) -> list[ReleaseDTO]:
    """For a shelf: the newest first, but one busy artist can't fill it."""
    counts: Counter[str] = Counter()
    out: list[ReleaseDTO] = []
    for release in releases:
        key = artist_key(release.artist)
        if counts[key] < 2:
            counts[key] += 1
            out.append(release)
        if len(out) >= limit:
            break
    return out


async def released_tracks(
    catalog: ExternalCatalogClient, releases: list[ReleaseDTO], rng: random.Random
) -> list[TrackDTO]:
    """Songs for the New Release Mix, newest records first."""
    chosen = spread_out(releases, 18)
    albums = await gather_ok(catalog.get_release(r.id) for r in chosen)
    rounds: list[list[TrackDTO]] = [[], [], []]
    for release, album in zip(chosen, albums, strict=True):
        if not album:
            continue
        songs = [t for t in album.tracks if t.duration_sec >= 75]
        first, rest = songs[:1], songs[1:]
        rng.shuffle(rest)
        kind = {"single": "single", "ep": "EP"}.get(release.kind, "album")
        for position, track in enumerate([*first, *rest][: len(rounds)]):
            reason = f"From {release.artist}'s new {kind}"
            rounds[position].append(track.model_copy(update={"reason": reason}))
    return unique(t for group in rounds for t in group)
