"""Songs that go with particular songs the listener loves.

Artist lists only say whose fans overlap. The operator's program (``clients/similar.py``) knows
which songs go together, so each of a few songs the listener loves right now points to others, and
a song that several of them point to is the likeliest to land. Where the program says nothing, the
catalog answers the same question artist by artist.
"""

import asyncio
import math
import random
from collections import Counter
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass, field
from itertools import zip_longest
from typing import Any

from cadence.clients.catalog import ExternalCatalogClient, artist_key, lead_artist, normalize_key
from cadence.clients.similar import SimilarSong, SimilarSongs
from cadence.engine.candidates import gather_ok, is_fresh, pick_songs, unique, weighted_sample
from cadence.engine.sequence import blend, sampled
from cadence.engine.taste import TasteProfile, is_vibe
from cadence.engine.waiting import program_patience
from cadence.models import ArtistCardDTO, TrackDTO

POOL_SEEDS = 16
DAY_SEEDS = 24  # The playlists of the day look further than one shelf does
ASKED = 40  # Songs asked for with each seed
SMALL_FANS = 50_000  # An artist below this is one few people know
MIN_FINDS = 12  # A playlist of new music with fewer songs isn't worth showing
SONG_ID = "ext:song:"  # A song only the program has named so far
_SEEDS_PER_ARTIST = 2
_LIKELY_SEEDS = 80  # Drawn from the strongest, so an old one-off doesn't stand in for a favourite
_WORN_OUT = 6  # Offered this often and never played
_SAME_KIND = 0.35
_WIDENED_WITH = 8  # Related artists asked for their songs when a kind of music runs short
_DAY = 86400


@dataclass(frozen=True)
class Seed:
    track: TrackDTO
    weight: float

    @property
    def artist(self) -> str:
        return lead_artist(self.track.artist)

    @property
    def label(self) -> str:
        return f"{self.track.title} by {self.artist}"


@dataclass
class Strand:
    """One seed and what goes with it."""

    seed: Seed
    songs: list[TrackDTO] = field(default_factory=list)  # New to the listener, closest first
    keys: set[str] = field(default_factory=set)  # Every song named, owned ones too
    artists: set[str] = field(default_factory=set)  # Who is around it
    genre: str | None = None
    owned: list[TrackDTO] = field(default_factory=list)  # The listener's songs among the named
    answered: bool = True  # False when the program failed or hasn't answered yet


def seed_songs(
    profile: TasteProfile,
    mood: str,
    count: int,
    rng: random.Random,
    *,
    only: Callable[[TrackDTO], bool] | None = None,
) -> list[Seed]:
    """Songs that say what the listener likes now: finished, repeated, liked or saved ones.

    Recent and much-loved songs come up most, at most two by one artist. Songs of liked albums
    count too, but less than a liked song.
    """
    analytics = profile.analytics
    library = profile.library
    weights: dict[str, float] = {}
    tracks: dict[str, TrackDTO] = {}
    for key, stat in analytics.track_stats.items():
        track = stat.track
        liked = track.is_starred or key in analytics.liked_keys
        saved = key in analytics.saved_at
        on_liked_album = track.album_id in library.liked_album_ids
        played = stat.plays_total - stat.skips
        if not (liked or saved or on_liked_album or played > 0):
            continue
        if key in analytics.skipped_keys_recent:
            continue
        if stat.skips > stat.completes and not liked:
            continue
        if profile.is_blocked(track) or (only and not only(track)):
            continue
        if is_vibe(mood) and not profile.matches_mood(track, mood):
            continue
        affinity = (
            1.0
            + 3.0 * liked
            + 2.0 * saved
            + 1.0 * (on_liked_album and not liked)
            + 1.5 * math.log1p(max(0, played))
            + 0.5 * min(stat.completes, 4)
            + 0.5 * min(stat.plays_7d, 5)
        )
        last = max(
            stat.last_played_at,
            library.last_played.get(track.id, 0),
            library.starred_at.get(track.id, 0),
            analytics.liked_at.get(key, 0),
            analytics.saved_at.get(key, 0),
        )
        recency = math.exp(-max(0, analytics.now - last) / (30 * _DAY)) if last else 0.0
        weights[key] = affinity * (0.25 + 0.75 * recency)
        tracks[key] = track

    likely = dict(sorted(weights.items(), key=lambda item: item[1], reverse=True)[:_LIKELY_SEEDS])
    seeds: list[Seed] = []
    by_artist: Counter[str] = Counter()
    for key in weighted_sample(likely, len(likely), rng, spread=1.0):
        artist = artist_key(lead_artist(tracks[key].artist))
        if len(seeds) < count and by_artist[artist] < _SEEDS_PER_ARTIST:
            by_artist[artist] += 1
            seeds.append(Seed(tracks[key], likely[key]))
    return seeds


def artist_seeds(profile: TasteProfile, artist: str, count: int) -> list[Seed]:
    """The listener's best songs by an artist, liked and most played first."""
    key = artist_key(artist)
    stats = profile.analytics.track_stats
    songs = {
        k: stat.track
        for k, stat in stats.items()
        if artist_key(lead_artist(stat.track.artist)) == key
    }
    for track in profile.library.songs_by(artist):
        songs.setdefault(normalize_key(track.artist, track.title), track)

    def worth(item: tuple[str, TrackDTO]) -> tuple[bool, int, int]:
        song_key, track = item
        stat = stats.get(song_key)
        liked = track.is_starred or song_key in profile.analytics.liked_keys
        played = stat.plays_total - stat.skips if stat else track.play_count or 0
        return liked, played, stat.last_played_at if stat else 0

    ranked = sorted(
        (
            item
            for item in songs.items()
            if not profile.is_blocked(item[1])
            and item[0] not in profile.analytics.skipped_keys_recent
        ),
        key=worth,
        reverse=True,
    )
    return [Seed(track, count - i) for i, (_, track) in enumerate(ranked[:count])]


async def ask(
    similar: SimilarSongs, songs: Sequence[TrackDTO], *, unhurried: bool = False
) -> tuple[list[list[SimilarSong] | None], list[asyncio.Task]]:
    """What goes with each song, all asked at once. None: it failed or hasn't answered yet.

    Answers that were kept cost nothing. When a page may be waiting, the others get a short while.
    Those still running are returned as tasks, so the caller can hold on to them.
    """
    answers = [
        await similar.kept_similar(t.artist, t.title, limit=ASKED) if similar.is_enabled else []
        for t in songs
    ]
    tasks = {
        i: asyncio.create_task(
            similar.similar(
                t.artist, t.title, album=t.album, duration_sec=t.duration_sec, limit=ASKED
            )
        )
        for i, t in enumerate(songs)
        if answers[i] is None
    }
    if tasks:
        await asyncio.wait(tasks.values(), timeout=None if unhurried else program_patience())
    for i, task in tasks.items():
        if task.done() and not task.exception():
            answers[i] = task.result()
    return answers, [t for t in tasks.values() if not t.done()]


async def asked_strands(
    similar: SimilarSongs | None,
    profile: TasteProfile,
    seeds: Sequence[Seed],
    *,
    unhurried: bool = False,
) -> tuple[list[Strand], list[asyncio.Task]]:
    """The program's side of each seed. Its songs aren't playable yet, see ``playable``."""
    answers: list[list[SimilarSong] | None] = [[] for _ in seeds]
    late: list[asyncio.Task] = []
    if similar is not None and similar.is_enabled:
        answers, late = await ask(similar, [s.track for s in seeds], unhurried=unhurried)
    own = {normalize_key(s.track.artist, s.track.title) for s in seeds}
    strands = []
    for seed, answer in zip(seeds, answers, strict=True):
        songs = answer or []
        named = [
            song.to_track().model_copy(update={"reason": f"Goes with {seed.label}"})
            for song in songs
            if song.key not in own
        ]
        strands.append(
            Strand(
                seed=seed,
                songs=[t for t in named if is_fresh(t, profile)],
                keys={song.key for song in songs},
                artists={artist_key(lead_artist(song.artist)) for song in songs},
                genre=next(iter(profile.genres_of(seed.track)), None),
                owned=[
                    profile.library.by_key[s.key] for s in songs if s.key in profile.library.by_key
                ],
                answered=answer is not None,
            )
        )
    return strands, late


def well_answered(strands: Sequence[Strand], late: Sequence[asyncio.Task]) -> bool:
    """Whether the program told enough to settle a day's choice.

    A song it fails on every time must not keep the whole list from being settled.
    """
    missing = sum(not s.answered for s in strands)
    # A mix of one artist can start from as few as two songs
    allowed = max(len(strands) // 5, int(len(strands) > 1))
    return missing == 0 or (not late and missing <= allowed)


async def catalog_strands(
    catalog: ExternalCatalogClient, profile: TasteProfile, strands: Sequence[Strand]
) -> None:
    """Let the catalog answer for the seeds the program knew nothing about."""
    missing = [s for s in strands if not s.keys]
    artists = list(dict.fromkeys(s.seed.artist for s in missing))
    found = await gather_ok(
        [
            *(
                catalog.get_related_artists(a, limit=20, titles=profile.known_titles(a))
                for a in artists
            ),
            *(
                catalog.get_artist_radio(a, limit=40, titles=profile.known_titles(a))
                for a in artists
            ),
        ]
    )
    related = dict(zip(artists, found[: len(artists)], strict=True))
    radios = dict(zip(artists, found[len(artists) :], strict=True))
    for strand in missing:
        artist = strand.seed.artist
        strand.songs = [
            t.model_copy(update={"reason": f"Goes with {artist}"})
            for t in radios[artist]
            if is_fresh(t, profile)
        ]
        strand.keys = {normalize_key(t.artist, t.title) for t in radios[artist]}
        strand.artists = {artist_key(card.name) for card in related[artist]}


def tally(profile: TasteProfile, strands: Sequence[Strand]) -> list[TrackDTO]:
    """Every song the seeds lead to, once. Songs several of them point to come first.

    A vote counts more from a seed the listener loves more and for a closer match. Songs that were
    offered before and never played slowly make room.
    """
    top = max((s.seed.weight for s in strands), default=1.0)
    total: dict[str, float] = {}
    best: dict[str, tuple[float, TrackDTO]] = {}
    for strand in strands:
        strength = 0.5 + 0.5 * math.sqrt(strand.seed.weight / top)
        for position, track in enumerate(strand.songs):
            key = normalize_key(track.artist, track.title)
            vote = strength / (1.0 + position / 10)
            total[key] = total.get(key, 0.0) + vote
            if key not in best or vote > best[key][0]:
                best[key] = (vote, track)
    scored = {
        key: score / (1.0 + 0.6 * profile.impressions.get(key, 0))
        for key, score in total.items()
        if profile.impressions.get(key, 0) < _WORN_OUT
    }
    return [best[key][1] for key in sorted(scored, key=lambda k: scored[k], reverse=True)]


def capped(tracks: Iterable[TrackDTO], *, per_artist: int = 2, limit: int) -> list[TrackDTO]:
    counts: Counter[str] = Counter()
    out: list[TrackDTO] = []
    for track in tracks:
        artist = artist_key(lead_artist(track.artist))
        if len(out) < limit and counts[artist] < per_artist:
            counts[artist] += 1
            out.append(track)
    return out


async def playable(similar: SimilarSongs | None, tracks: list[TrackDTO]) -> list[TrackDTO]:
    """The program's songs as tracks this server can play, in the same order.

    With only previews that means finding each one in the catalog, so some drop out.
    """
    named = [t for t in tracks if t.id.startswith(SONG_ID)]
    if similar is None or not named:
        return tracks
    songs = [
        SimilarSong(
            artist=t.artist,
            title=t.title,
            album=t.album,
            duration_sec=t.duration_sec,
            artwork_url=t.artwork_url,
            year=t.year,
        )
        for t in named
    ]
    found = {
        normalize_key(t.artist, t.title): t
        for t in await similar.to_tracks(songs, limit=len(songs))
    }
    out: list[TrackDTO] = []
    for track in tracks:
        if track.id.startswith(SONG_ID):
            real = found.get(normalize_key(track.artist, track.title))
            if real is None:
                continue
            track = real.model_copy(update={"reason": track.reason})
        out.append(track)
    return out


async def song_neighbours(
    similar: SimilarSongs, profile: TasteProfile, seeds: Sequence[Seed], *, limit: int
) -> tuple[list[TrackDTO], list[asyncio.Task], bool]:
    """New songs that go with the seeds, at most two by one artist, best first.

    Also the questions still running, and whether enough seeds were answered.
    """
    strands, late = await asked_strands(similar, profile, seeds)
    tracks = await playable(similar, capped(tally(profile, strands), limit=limit))
    fresh = [t for t in tracks if is_fresh(t, profile)]
    return fresh, late, well_answered(strands, late)


def _overlap(a: set[str], b: set[str]) -> float:
    return len(a & b) / len(a | b) if a and b else 0.0


def _likeness(a: Strand, b: Strand) -> float:
    score = 3.0 * _overlap(a.keys, b.keys) + _overlap(a.artists, b.artists)
    score += 1.0 if artist_key(a.seed.artist) == artist_key(b.seed.artist) else 0.0
    return score + (0.2 if a.genre and a.genre == b.genre else 0.0)


def kinds(strands: Sequence[Strand], limit: int = 4) -> list[list[Strand]]:
    """The seeds grouped into kinds of music, by how much their songs, artists and genres overlap.

    Alike ones always merge. While there are more than ``limit`` groups the closest two join too,
    unless they have nothing in common. The groups the listener loves most come first.
    """
    groups = [[s] for s in strands if s.songs]

    def link(a: list[Strand], b: list[Strand]) -> float:
        return sum(_likeness(x, y) for x in a for y in b) / (len(a) * len(b))

    while len(groups) > 1:
        best, i, j = max(
            (link(groups[i], groups[j]), i, j)
            for i in range(len(groups))
            for j in range(i + 1, len(groups))
        )
        if best <= 0 or (best < _SAME_KIND and len(groups) <= limit):
            break
        groups[i] += groups.pop(j)
    groups.sort(key=lambda group: sum(s.seed.weight for s in group), reverse=True)
    return groups[:limit]


def leading_artists(group: Sequence[Strand]) -> list[str]:
    """The artists of a group's seeds, the one the listener loves most first."""
    weights: Counter[str] = Counter()
    for strand in group:
        weights[strand.seed.artist] += strand.seed.weight  # type: ignore[assignment]
    return [artist for artist, _ in weights.most_common()]


def closest_to(group: Sequence[Strand], artist: str) -> tuple[list[Strand], list[Strand]]:
    """A group split into the artist's own seeds with those like them, and the rest.

    With few groups to make, one of them collects what fits nowhere else. A playlist that names
    the artist must not be filled with that.
    """
    own = [s for s in group if artist_key(s.seed.artist) == artist_key(artist)]
    near = [s for s in group if s in own or any(_likeness(s, o) >= _SAME_KIND for o in own)]
    return near, [s for s in group if s not in near]


async def widen(
    catalog: ExternalCatalogClient,
    profile: TasteProfile,
    group: Sequence[Strand],
    rng: random.Random,
) -> list[TrackDTO]:
    """More songs from around a kind of music, for when its own lists are too short."""
    artists = leading_artists(group)[:2]
    found = await gather_ok(
        [
            *(
                catalog.get_artist_radio(a, limit=40, titles=profile.known_titles(a))
                for a in artists
            ),
            *(
                catalog.get_related_artists(a, limit=20, titles=profile.known_titles(a))
                for a in artists
            ),
        ]
    )
    songs = [
        t.model_copy(update={"reason": f"Goes with {artist}"})
        for artist, radio in zip(artists, found[: len(artists)], strict=True)
        for t in radio
        if is_fresh(t, profile)
    ]
    cards: dict[str, tuple[ArtistCardDTO, str]] = {}
    for artist, related in zip(artists, found[len(artists) :], strict=True):
        for card in related:
            if artist_key(card.name) not in profile.blocked_artists:
                cards.setdefault(artist_key(card.name), (card, artist))
    picked = rng.sample(sorted(cards), min(_WIDENED_WITH, len(cards)))
    tops = await gather_ok(
        catalog.get_artist_top_tracks(cards[key][0].id, limit=20) for key in picked
    )
    for key, top in zip(picked, tops, strict=True):
        reason = f"Fans of {cards[key][1]} play this too"
        songs += [t.model_copy(update={"reason": reason}) for t in pick_songs(top, 3, profile, rng)]
    return unique(songs)


def by_rank(tracks: list[TrackDTO], rng: random.Random) -> list[TrackDTO]:
    """Mostly in the order given, with enough chance in it that two days don't sound alike."""
    place = {id(t): position for position, t in enumerate(tracks)}
    return sampled(tracks, lambda t: -place[id(t)] / 8, rng, 1.0)


def interleave(lists: Iterable[Sequence[TrackDTO]]) -> list[TrackDTO]:
    """One from each in turn."""
    return [t for row in zip_longest(*lists) for t in row if t is not None]


def little_known(facts: dict[str, dict[str, Any]], track: TrackDTO) -> bool:
    """True when we asked about the artist: few fans, or the catalog doesn't know them."""
    fact = facts.get(artist_key(lead_artist(track.artist)))
    return fact is not None and fact["fans"] < SMALL_FANS


def choose(
    candidates: Iterable[TrackDTO],
    size: int,
    rng: random.Random,
    *,
    taken: set[str],
    resting: dict[str, str],
) -> list[TrackDTO]:
    """The songs of one playlist of new music, from candidates that are best first.

    Songs in another playlist today stay out. Songs shown in the last two weeks rest, the longest
    rested returning first when less than half a playlist would be left. Two songs by one artist,
    three when there is no other way to fill it.
    """

    def key(track: TrackDTO) -> str:
        return normalize_key(track.artist, track.title)

    free = [t for t in unique(candidates) if key(t) not in taken]
    awake = by_rank([t for t in free if key(t) not in resting], rng)
    picked = capped(awake, limit=size)
    if len(picked) < size // 2:
        tired = sorted((t for t in free if key(t) in resting), key=lambda t: resting[key(t)])
        picked = capped([*picked, *tired], limit=size // 2)
    if len(picked) < size:
        picked = capped(unique([*picked, *awake]), per_artist=3, limit=size)
    return blend(picked, [], first_share=1.0, limit=size, max_per_artist=3)
