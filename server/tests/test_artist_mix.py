"""An artist mix is made from what goes with the listener's songs, however small the artist."""

from conftest import NEW_ARTISTS, TESTER, FakeSongProgram, history, listen, settle

from cadence.services import CadenceService

SMALL = "Nils Aubert"  # The catalog has never heard of them
_SONGS = ("Paper Harbour", "Low Orchard", "Salt Window", "Cinder Road", "Quiet Signal")
_UNHEARD = "Glass Ferry"  # Theirs, and not in the library


async def _loves_a_small_artist(service: CadenceService) -> None:
    service.catalog.unknown = {SMALL}
    for number, title in enumerate(_SONGS):
        song = {"id": f"small-{number}", "title": title, "artist": SMALL, "genre": "Pop"}
        service.navidrome.add_song(song)
    await history(service)
    for days in (1, 2, 3, 5, 8):
        for number in range(len(_SONGS)):
            track = service.navidrome.track(f"small-{number}")
            await listen(service, track, ago=days * 86400 + number * 600)
    service.engine.library_changed("tester")


def _titled(home, title: str):
    return next((c for c in home.made_for_you if c.title == title), None)


async def test_a_small_artists_mix_holds_songs_that_go_with_theirs(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await _loves_a_small_artist(service)
    near = [(artist, "Night Ledger") for artist in NEW_ARTISTS[:6]]
    program.told[f"{SMALL.lower()}::paper harbour"] = [(SMALL, _UNHEARD), *near]

    await service.home(TESTER)
    await settle(service)
    home = await service.home(TESTER)
    card = _titled(home, f"{SMALL} Mix")

    assert card is not None and card.track_count >= 15
    mix = await service.mix(TESTER, card.id)
    new = [t for t in mix.tracks if not t.in_library]
    assert len(new) >= 10, "the catalog knows nothing, so these come from the program"
    theirs = [t for t in new if t.artist == SMALL]
    assert [t.title for t in theirs] == [_UNHEARD]
    others = [t for t in new if t.artist != SMALL]
    assert all(t.reason.startswith("Goes with ") for t in others)
    assert all(t.reason.endswith(f" by {SMALL}") for t in others)
    assert {t.title for t in mix.tracks if t.in_library} >= set(_SONGS)


async def test_an_artist_with_too_little_gives_way_to_the_next(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await _loves_a_small_artist(service)
    program.songs_like = lambda artist, title: []  # Nothing goes with anything

    first = await service.home(TESTER)
    await settle(service)
    home = await service.home(TESTER)
    subjects = await service.engine._subjects(
        await service.engine.profile(TESTER.username, TESTER.password)
    )

    assert subjects["thin"] == [SMALL] and SMALL not in subjects["artists"]
    for page in (first, home):
        assert _titled(page, f"{SMALL} Mix") is None
        assert all(c.track_count >= 15 for c in page.made_for_you if c.kind == "artist")
    mixes = [c for c in home.made_for_you if c.kind == "artist"]
    assert len(mixes) == 3
    for card in mixes:
        mix = await service.mix(TESTER, card.id)
        assert mix.mix.title == card.title and len(mix.tracks) == card.track_count
