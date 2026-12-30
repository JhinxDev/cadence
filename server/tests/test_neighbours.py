"""New songs come from songs the listener loves, not only from the artists around them."""

import asyncio
from collections import Counter
from random import Random

import pytest
from conftest import (
    NEW_ARTISTS,
    TESTER,
    FakeSongProgram,
    _iso,
    catalog_track,
    history,
    settle,
    song_id,
)

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.engine import neighbours
from cadence.engine.analytics import track_affinity_score
from cadence.engine.candidates import POOL_ENOUGH, POOL_MAX
from cadence.engine.taste import TasteProfile
from cadence.services import CadenceService


async def _profile(service: CadenceService) -> TasteProfile:
    return await service.engine.profile(TESTER.username, TESTER.password)


def _per_artist(tracks: list) -> int:
    return max(Counter(artist_key(lead_artist(t.artist)) for t in tracks).values())


def _key(track) -> str:
    return normalize_key(track.artist, track.title)


async def test_seeds_are_loved_songs_at_most_two_by_an_artist(service) -> None:
    await history(service)
    profile = await _profile(service)

    seeds = neighbours.seed_songs(profile, "All", 16, Random(1))

    assert len(seeds) == 16
    assert _per_artist([s.track for s in seeds]) <= 2
    skipped = _key(service.navidrome.track(song_id(4, 1)))
    assert skipped not in {_key(s.track) for s in seeds}
    everything = neighbours.seed_songs(profile, "All", 99, Random(1))
    loved = {s.track.id: s.weight for s in everything}
    assert loved[song_id(0, 1)] > loved[song_id(0, 5)], "played this week weighs more"


async def test_a_liked_album_counts_less_than_a_liked_song(service) -> None:
    service.navidrome.starred_albums["al-09"] = _iso(3)  # Nothing by them was liked or played
    profile = await _profile(service)
    analytics = profile.analytics

    def score(ident: str) -> float:
        return track_affinity_score(profile.library.by_id[ident], analytics)

    assert score(song_id(10, 1)) < score(song_id(9, 1)) < score(song_id(6, 1))
    names = {artist_key(name) for name in profile.top_artists}
    assert artist_key("Juno Tarrant") in names
    assert artist_key("Kasimir Roe") not in names
    weights = {s.track.id: s.weight for s in neighbours.seed_songs(profile, "All", 99, Random(2))}
    assert 0 < weights[song_id(9, 1)] < weights[song_id(6, 1)]
    assert song_id(10, 1) not in weights


async def test_the_pool_leads_with_songs_that_go_with_loved_ones(
    service, program: FakeSongProgram
) -> None:
    await history(service)
    profile = await _profile(service)

    pool = await service.engine.discovery_pool(profile, "All")

    assert 0 < len(program.seeds()) <= neighbours.POOL_SEEDS
    near = [t for t in pool.tracks if t.reason.startswith("Goes with ") and " by " in t.reason]
    assert len(near) >= POOL_ENOUGH and len(pool.tracks) <= POOL_MAX
    assert _per_artist(near) <= 2
    assert not {_key(t) for t in pool.tracks} & service.navidrome.owned_keys()
    assert all(t.id.startswith("ext:song:") for t in near), "the program's own songs"
    for track in near[:5]:
        assert await service.db.get_discovery_track(track.id), "it can be played"


async def test_a_song_several_loved_ones_lead_to_comes_first(
    service, program: FakeSongProgram
) -> None:
    await history(service)

    def lists(artist: str, title: str) -> list[tuple[str, str]]:
        own = [(NEW_ARTISTS[1 + n], f"Only After {title} {n}") for n in range(3)]
        return [*own, (NEW_ARTISTS[20], "Everybody Knows The Way")]

    program.songs_like = lists  # type: ignore[method-assign]

    pool = await service.engine.discovery_pool(await _profile(service), "All")

    assert pool.new[0].title == "Everybody Knows The Way"


def test_songs_offered_and_never_played_make_room() -> None:
    first, second, third = (catalog_track(NEW_ARTISTS[n], f"Song {n}") for n in range(3))
    seed = neighbours.Seed(catalog_track("Somebody", "Seed"), 1.0)
    strand = neighbours.Strand(seed=seed, songs=[first, second, third])
    profile = TasteProfile(username="tester", library=None, analytics=None)  # type: ignore[arg-type]

    assert neighbours.tally(profile, [strand]) == [first, second, third]
    profile.impressions = {_key(first): 2, _key(second): 6}
    assert neighbours.tally(profile, [strand]) == [third, first], "shown six times: left out"


async def test_without_a_program_the_pool_is_full_and_looks_past_the_biggest_hit(service) -> None:
    await history(service)

    pool = await service.engine.discovery_pool(await _profile(service), "All")
    await settle(service)

    assert POOL_ENOUGH <= len(pool.tracks) <= POOL_MAX
    artists = {t.artist for t in pool.new}
    hits = {normalize_key(a, service.catalog._fresh_titles(a)[0]) for a in artists}
    assert len(hits & {_key(t) for t in pool.new}) < len(artists) / 2


async def test_a_program_that_is_down_leaves_the_pool_as_full(
    service, program: FakeSongProgram
) -> None:
    await history(service)
    program.failing = True

    pool = await service.engine.discovery_pool(await _profile(service), "All")

    assert len(pool.tracks) >= POOL_ENOUGH


def test_a_playlist_named_after_an_artist_starts_with_what_is_close_to_them() -> None:
    def strand(artist: str, *others: str) -> neighbours.Strand:
        seed = neighbours.Seed(track=catalog_track(artist, f"{artist} song"), weight=1.0)
        return neighbours.Strand(seed=seed, artists={artist_key(name) for name in others})

    own = strand("Mira", "Nils", "Oda")
    alike = strand("Nils", "Mira", "Nils", "Oda")
    stray = strand("Pike", "Quill")

    near, rest = neighbours.closest_to([stray, own, alike], "Mira")

    assert near == [own, alike]
    assert rest == [stray]


@pytest.mark.parametrize(
    ("songs", "missing", "late", "settles"),
    [
        (1, 1, False, False),
        (2, 1, False, True),
        (4, 1, False, True),
        (4, 2, False, False),
        (10, 2, False, True),
        (10, 3, False, False),
        (4, 1, True, False),
        (4, 0, True, True),
    ],
)
async def test_one_song_the_program_never_knows_does_not_hold_up_a_mix(
    songs: int, missing: int, late: bool, settles: bool
) -> None:
    strands = [
        neighbours.Strand(
            seed=neighbours.Seed(catalog_track("Somebody", f"Seed {n}"), 1.0),
            songs=[],
            answered=n >= missing,
        )
        for n in range(songs)
    ]
    waiting = [asyncio.ensure_future(asyncio.sleep(0))] if late else []

    assert neighbours.well_answered(strands, waiting) is settles
    await asyncio.gather(*waiting)
