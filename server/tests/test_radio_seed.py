"""The listener's own songs in a radio belong to its seed, not just to the listener."""

from conftest import (
    LIBRARY,
    TESTER,
    FakeSongProgram,
    catalog_track,
    history,
    settle,
    song_id,
)

from cadence.clients.catalog import artist_key, normalize_key
from cadence.models import RadioStartRequest
from cadence.services import CadenceService

_RAP, _JAZZ = 1, 7  # Baptiste Nord and Halcyon Drift


def _allowed(number: int) -> set[str]:
    """Who the catalog puts around a library artist, the artist included."""
    return {LIBRARY[number][0], LIBRARY[(number + 1) % 12][0]}


async def _radio(service: CadenceService, seed, *, count: int = 30, mode: str = "familiar"):
    request = RadioStartRequest(seed_track=seed, count=count, mode=mode)
    radio = await service.start_radio(TESTER, request)
    await settle(service)
    return radio


def _owned(radio) -> list:
    return [t for t in radio.tracks if t.in_library]


async def test_radios_from_different_genres_share_no_library_song(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)

    found = {}
    for number in (_RAP, _JAZZ):
        radio = await _radio(service, service.navidrome.track(song_id(number, 2)))
        genre = LIBRARY[number][1]
        owned = _owned(radio)
        assert owned, "the seed has songs of its own in the library"
        for track in owned:
            assert track.artist in _allowed(number) or track.genre == genre, track.artist
        found[number] = {normalize_key(t.artist, t.title) for t in owned}

    assert not found[_RAP] & found[_JAZZ]


async def test_a_seed_with_no_library_relatives_gives_new_songs(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)
    service.catalog.unknown = {"Nils Aubert"}

    radio = await _radio(service, catalog_track("Nils Aubert", "Paper Harbour"))

    assert len(radio.tracks) >= 10 and not _owned(radio)
    for tracks in radio.mode_tracks.values():
        assert not [t for t in tracks if t.in_library]


async def test_library_songs_the_program_names_come_first(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)
    seed = service.navidrome.track(song_id(_JAZZ, 2))
    far = service.navidrome.track(song_id(5, 2))  # Another genre, nothing to do with the seed
    program.told[normalize_key(seed.artist, seed.title)] = [
        (far.artist, far.title),
        *program.songs_like(seed.artist, seed.title),
    ]

    radio = await _radio(service, seed)

    assert _owned(radio)[0].id == far.id
    assert {artist_key(t.artist) for t in _owned(radio)} - {artist_key(far.artist)} <= {
        artist_key(name) for name in _allowed(_JAZZ)
    }


async def test_the_next_radio_takes_other_library_songs(
    service: CadenceService, program: FakeSongProgram
) -> None:
    for number in range(30):
        song = {"id": f"more-{number}", "title": f"Side Street {number}", "genre": "Rap"}
        service.navidrome.add_song({**song, "artist": LIBRARY[_RAP][0]})
    await history(service)
    service.engine.library_changed("tester")
    seed = service.navidrome.track(song_id(_RAP, 2))

    first = await _radio(service, seed, count=10)
    second = await _radio(service, seed, count=10)

    assert len(_owned(first)) >= 6 and len(_owned(second)) >= 6
    # The seed's artist has songs to spare. Artists with few may repeat, as two songs by one
    # artist can't follow each other
    of_seed = [{t.id for t in _owned(r) if t.artist == LIBRARY[_RAP][0]} for r in (first, second)]
    assert all(of_seed) and not of_seed[0] & of_seed[1]
