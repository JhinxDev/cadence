"""A page never waits long: it shows what there is, and the rest is there on the next visit."""

import asyncio
import time

import pytest
from conftest import TESTER, FakeSongProgram, history, settle, song_id

from cadence.clients.catalog import current_pace, without_hurry
from cadence.engine import waiting
from cadence.models import RadioStartRequest
from cadence.services import CadenceService

PAGE_SEC = waiting.PAGE_SEC  # The real one: conftest gives every other test more time
_SLOW_SEC = 0.4
# Facts are learned one by one in the background, so slowing them only makes the test slow
_SLOWED = (
    "search_tracks",
    "get_related_artists",
    "get_artist_top_tracks",
    "get_artist_radio",
    "get_artist_releases",
    "get_release",
)


def _slow_catalog(monkeypatch, service: CadenceService, seconds: float = _SLOW_SEC) -> None:
    for name in _SLOWED:
        real = getattr(service.catalog, name)

        async def _later(*args, _real=real, **kwargs):
            await asyncio.sleep(seconds)
            return await _real(*args, **kwargs)

        monkeypatch.setattr(service.catalog, name, _later)


async def _timed(work) -> tuple[float, object]:
    started = time.monotonic()
    result = await work
    return time.monotonic() - started, result


def _cards(home) -> set[str]:
    return {card.id for card in home.made_for_you}


async def test_a_cold_home_is_quick_and_the_next_one_is_complete(
    service: CadenceService, program: FakeSongProgram, monkeypatch
) -> None:
    await history(service)
    monkeypatch.setattr(waiting, "PAGE_SEC", PAGE_SEC)
    _slow_catalog(monkeypatch, service)
    program.gate = asyncio.Event()  # It doesn't answer until this is set

    took, first = await _timed(service.home(TESTER))

    assert took < 5.0
    assert first.speed_dial and first.quick_picks, "what the library holds is there"
    assert "replay-mix" in _cards(first)

    program.gate.set()
    await settle(service)
    took, second = await _timed(service.home(TESTER))

    assert took < 5.0
    wanted = {"weekly-finds", "around-0", "supermix", "discover-mix", "artist-mix-0", "genre-mix-0"}
    assert wanted <= _cards(second)
    assert _cards(second) >= _cards(first)


async def test_mixes_radio_and_artists_answer_while_the_program_hangs(
    service: CadenceService, program: FakeSongProgram, monkeypatch
) -> None:
    await history(service)
    monkeypatch.setattr(waiting, "PAGE_SEC", 1.2)
    monkeypatch.setattr(waiting, "PROGRAM_SEC", 0.2)
    monkeypatch.setattr("cadence.engine.radio._PATIENCE_SEC", 0.2)
    monkeypatch.setattr("cadence.engine.artist_songs._WAIT_SEC", 0.2)
    program.gate = asyncio.Event()

    for mix_id in ("genre-mix-0", "artist-mix-0", "supermix", "weekly-finds"):
        took, mix = await _timed(service.mix(TESTER, mix_id))
        assert took < 3.0, mix_id
        assert mix.tracks, mix_id
    seed = service.navidrome.track(song_id(1, 1))
    took, radio = await _timed(service.start_radio(TESTER, RadioStartRequest(seed_track=seed)))
    assert took < 3.0 and radio.tracks
    took, page = await _timed(service.artist(TESTER, "Elio Varga"))
    assert took < 3.0 and page.top_tracks
    took, songs = await _timed(service.artist_songs(TESTER, "Elio Varga"))
    assert took < 3.0 and songs.songs and not songs.complete

    assert program.asked, "it was asked, and nobody waited"
    program.gate.set()
    await settle(service)
    assert (await service.artist_songs(TESTER, "Elio Varga")).complete


async def test_the_new_release_mix_doesnt_wait_for_the_first_lookup(
    service: CadenceService, monkeypatch
) -> None:
    await history(service)
    monkeypatch.setattr(waiting, "PAGE_SEC", 1.0)
    _slow_catalog(monkeypatch, service, 3.0)

    took, mix = await _timed(service.mix(TESTER, "new-releases"))

    assert took < 2.5 and mix.tracks, "made from what the library holds"
    await settle(service)


async def test_work_that_no_page_waits_for_takes_its_time(service: CadenceService) -> None:
    with waiting.page():
        assert 0 < waiting.time_left() <= waiting.PAGE_SEC
        assert waiting.program_patience() <= waiting.PROGRAM_SEC

        async def _behind() -> tuple:
            waiting.own_time()
            return waiting.time_left(), waiting.program_patience()

        assert await asyncio.create_task(_behind()) == (None, None)
        assert waiting.time_left() is not None, "the page keeps its own deadline"


async def test_a_page_hurries_background_work_it_joins(service: CadenceService) -> None:
    release = asyncio.Event()

    async def _work() -> str:
        await release.wait()
        return "done"

    with without_hurry() as pace:
        behind = service.engine._share(("tester", "slow"), _work)
    assert pace.can_wait and current_pace() is None

    assert service.engine._share(("tester", "slow"), _work) is behind
    assert not pace.can_wait, "a page waits for it now"
    release.set()
    assert await behind == "done"


@pytest.mark.parametrize("mix_id", ["weekly-finds", "genre-mix-0"])
async def test_the_same_list_is_never_built_twice_at_once(
    service: CadenceService, program: FakeSongProgram, monkeypatch, mix_id: str
) -> None:
    await history(service)
    _slow_catalog(monkeypatch, service, 0.05)

    first, second = await asyncio.gather(service.mix(TESTER, mix_id), service.mix(TESTER, mix_id))
    await settle(service)

    assert [t.id for t in first.tracks] == [t.id for t in second.tracks]
    asked = program.seeds()
    assert len(asked) == len(set(asked))
