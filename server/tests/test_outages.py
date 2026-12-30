"""What happens when the catalog, the library or the server itself stops half-way.

A failed lookup is not the same as "nothing found". Storing one as the other left a listener
with an empty Discover Mix for a day, or an artist without a genre for weeks.
"""

import asyncio
import logging
from collections.abc import Callable
from datetime import timedelta
from pathlib import Path
from typing import Any

import httpx
import pytest
from conftest import (
    LIBRARY_ARTISTS,
    NEW_ARTISTS,
    TESTER,
    FakeCatalogClient,
    catalog_track,
    history,
    settle,
    song_id,
)

from cadence.clients import catalog as catalog_module
from cadence.clients.catalog import ExternalCatalogClient, count_lookups, without_hurry
from cadence.clients.navidrome import NavidromeError
from cadence.db import Database
from cadence.engine import radio as radio_module
from cadence.engine.plays import build_plays
from cadence.loudness import LoudnessMeter
from cadence.providers.preview import PreviewAudioProvider

pytestmark = pytest.mark.anyio


class FlakyCatalog(FakeCatalogClient):
    """Fails for the artists ``down`` picks, and says so the way the real client does."""

    down: Callable[[str], bool] = staticmethod(lambda name: False)

    def _resolve(self, ident: str) -> str | None:
        counted = catalog_module._lookups.get()
        name = super()._resolve(ident)
        failed = name is not None and self.down(name)
        if counted is not None:
            counted.asked += 1
            counted.failed += failed
        return None if failed else name


@pytest.fixture
def catalog() -> FlakyCatalog:
    return FlakyCatalog()


# Telling a failure from an answer


async def _asked(db: Database, reply: Callable[[httpx.Request], httpx.Response]) -> Any:
    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(db, http)
        with count_lookups() as lookups:
            found = await client.find_artist("Amber Vessel")
        await client.aclose()
    return found, lookups


def _timeout(request: httpx.Request) -> httpx.Response:
    raise httpx.ReadTimeout("Too slow", request=request)


@pytest.mark.parametrize(
    ("reply", "failed"),
    [
        (lambda r: httpx.Response(200, json={"data": []}), 0),
        (lambda r: httpx.Response(200, json={"error": {"code": 800, "message": "no data"}}), 0),
        (lambda r: httpx.Response(404), 0),
        (lambda r: httpx.Response(200, json={"error": {"code": 4, "message": "Quota"}}), 1),
        (lambda r: httpx.Response(200, json={"error": {"code": 700, "message": "Busy"}}), 1),
        (lambda r: httpx.Response(503), 1),
        (lambda r: httpx.Response(200, text="<html>Maintenance</html>"), 1),
        (_timeout, 1),
    ],
)
async def test_only_a_missing_answer_counts_as_a_failure(service, reply, failed: int) -> None:
    found, lookups = await _asked(service.db, reply)
    assert found is None
    assert (lookups.asked, lookups.failed) == (1, failed)


async def test_lookups_made_together_are_all_counted(service) -> None:
    def reply(request: httpx.Request) -> httpx.Response:
        if "q=down" in str(request.url):
            return httpx.Response(500)
        return httpx.Response(200, json={"data": []})

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        with count_lookups() as lookups:
            await asyncio.gather(*(client.find_artist(n) for n in ("up", "down", "down too")))
        await client.find_artist("outside")
    assert (lookups.asked, lookups.failed) == (3, 2)
    assert not lookups.reliable


async def test_background_lookups_let_a_waiting_page_go_first(service, monkeypatch) -> None:
    monkeypatch.setattr(catalog_module, "asyncio", asyncio)
    monkeypatch.setattr(catalog_module, "_DEEZER_WINDOW_SEC", 0.4)
    asked: list[str] = []

    def reply(request: httpx.Request) -> httpx.Response:
        asked.append(request.url.params["q"])
        return httpx.Response(200, json={"data": []})

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        with without_hurry():
            later = [asyncio.create_task(client.find_artist(f"later {n}")) for n in range(40)]
        await asyncio.sleep(0.1)
        assert len(asked) == 22, "background work keeps half of the allowance free"
        await asyncio.gather(*(client.find_artist(f"now {n}") for n in range(20)))
        assert [name for name in asked[22:]] == [f"now {n}" for n in range(20)]
        await asyncio.gather(*later)
    assert len(asked) == 60


async def test_a_page_can_hurry_up_a_background_lookup_it_waits_for(service, monkeypatch) -> None:
    monkeypatch.setattr(catalog_module, "asyncio", asyncio)
    monkeypatch.setattr(catalog_module, "_DEEZER_WINDOW_SEC", 2.0)
    asked: list[str] = []

    def reply(request: httpx.Request) -> httpx.Response:
        asked.append(request.url.params["q"])
        return httpx.Response(200, json={"data": []})

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        with without_hurry() as pace:
            lookups = [asyncio.create_task(client.find_artist(f"artist {n}")) for n in range(40)]
        await asyncio.sleep(0.1)
        assert len(asked) == 22
        pace.can_wait = False
        await asyncio.wait_for(asyncio.gather(*lookups), 1.5)
    assert client._in_a_hurry == 0


async def test_a_page_hurries_a_lookup_it_joins(service, monkeypatch) -> None:
    monkeypatch.setattr(catalog_module, "asyncio", asyncio)
    monkeypatch.setattr(catalog_module, "_DEEZER_WINDOW_SEC", 2.0)
    asked: list[str] = []

    def reply(request: httpx.Request) -> httpx.Response:
        asked.append(request.url.params["q"])
        return httpx.Response(200, json={"data": []})

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        with without_hurry():
            behind = [asyncio.create_task(client.find_artist(f"artist {n}")) for n in range(40)]
        await asyncio.sleep(0.1)
        assert "artist 39" not in asked
        await asyncio.wait_for(client.find_artist("artist 39"), 1.5)  # The same lookup
        assert asked.count("artist 39") == 1
        await asyncio.wait_for(asyncio.gather(*behind), 3)


async def test_a_server_that_hangs_is_left_alone_for_a_minute(service, monkeypatch) -> None:
    now = 1000.0
    monkeypatch.setattr(catalog_module.time, "monotonic", lambda: now)
    asked: list[str] = []
    is_down = True

    def reply(request: httpx.Request) -> httpx.Response:
        asked.append(request.url.host)
        if is_down and "deezer" in request.url.host:
            return _timeout(request)
        return httpx.Response(200, json={"data": []})

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        with count_lookups() as lookups:
            await asyncio.gather(*(client.find_artist(f"artist {n}") for n in range(40)))
        assert len(asked) <= 12, "the waiting lookups give up together with the first ones"
        assert lookups.failed == 40, "a lookup that was not made is not an answer"

        await client._get_json(client.LRCLIB_GET, {"track_name": "Lantern"})
        assert asked[-1] == "lrclib.net", "the other server is still asked"

        asked.clear()
        now += 59
        await client.find_artist("too early")
        assert not asked
        now += 2
        await client.find_artist("still down")
        await client.find_artist("so wait again")
        assert len(asked) == 1

        now += 61
        is_down = False
        for n in range(3):
            await client.find_artist(f"back {n}")
        assert len(asked) == 4


async def test_a_band_named_with_a_number_is_searched_by_name(service) -> None:
    asked: list[str] = []

    def reply(request: httpx.Request) -> httpx.Response:
        asked.append(request.url.path)
        return httpx.Response(200, json={"data": [{"id": 77, "name": "311", "nb_fan": 5}]})

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        await client.get_artist_top_tracks("311")
        await client.get_artist_top_tracks("ext:deezer-artist:311")
    assert asked == ["/search/artist", "/artist/77/top", "/artist/311/top"]


# Nothing half-found is kept


async def test_genres_are_not_stored_during_an_outage(service, catalog: FlakyCatalog) -> None:
    catalog.down = lambda name: True
    await service.engine._learn_artists([*LIBRARY_ARTISTS])
    assert await service.db.get_artist_facts() == {}
    asked = [name for kind, name in catalog.calls if kind == "facts"]
    assert len(asked) == 3, "after a few failures in a row it stops asking"

    catalog.down = lambda name: name == LIBRARY_ARTISTS[0]
    await service.engine._learn_artists([*LIBRARY_ARTISTS])
    known = {row["name"] for row in (await service.db.get_artist_facts()).values()}
    assert known == set(LIBRARY_ARTISTS[1:])


async def test_an_artist_the_catalog_does_not_know_is_not_asked_for_again(service, catalog) -> None:
    catalog.unknown.add("Amber Vessel")
    await service.engine._learn_artists(["Amber Vessel"])
    await service.engine._learn_artists(["Amber Vessel"])
    assert [n for kind, n in catalog.calls if kind == "facts"] == ["Amber Vessel"]


async def test_discover_mix_recovers_the_same_day(service, catalog, clock) -> None:
    await history(service)
    catalog.down = lambda name: name in NEW_ARTISTS[6:] or name in LIBRARY_ARTISTS[4:]
    await service.mix(TESTER, "discover-mix")
    thin = await service.mix(TESTER, "discover-mix", refresh=True)

    catalog.down = lambda name: False
    clock.advance(seconds=700)
    full = await service.mix(TESTER, "discover-mix")
    assert len(full.tracks) > len(thin.tracks)

    again = await service.mix(TESTER, "discover-mix")
    assert [t.id for t in again.tracks] == [t.id for t in full.tracks]


async def test_the_catalog_gets_a_break_during_an_outage(service, catalog, clock) -> None:
    await history(service)
    catalog.down = lambda name: True
    await service.home(TESTER)
    await settle(service)
    catalog.calls.clear()
    await service.home(TESTER)
    assert not [call for call in catalog.calls if call[0] in ("related", "top")]


async def test_the_last_releases_stay_during_an_outage(service, catalog, clock) -> None:
    await history(service)
    before = await service.releases(TESTER)
    assert before.releases

    clock.advance(days=1)
    catalog.down = lambda name: True
    during = await service.releases(TESTER)
    assert [r.id for r in during.releases] == [r.id for r in before.releases]

    catalog.down = lambda name: False
    catalog.calls.clear()
    await service.releases(TESTER)
    assert [c for c in catalog.calls if c[0] == "releases"], "the same day it asks again"


async def test_home_does_not_wait_for_releases(service, catalog) -> None:
    await history(service)
    gate = asyncio.Event()
    lookup = catalog.get_artist_releases

    async def slow(name: str, **kwargs: Any) -> Any:
        await gate.wait()
        return await lookup(name, **kwargs)

    catalog.get_artist_releases = slow
    home = await asyncio.wait_for(service.home(TESTER), 10)
    assert home.made_for_you and home.quick_picks

    pace = service.engine._release_paces[TESTER.username]
    assert pace.can_wait
    page = asyncio.create_task(service.releases(TESTER))
    async with asyncio.timeout(5):
        while pace.can_wait:
            await asyncio.sleep(0.01)

    gate.set()
    assert (await page).releases
    await settle(service)
    assert not service.engine._release_paces
    mix = await service.mix(TESTER, "new-releases")
    assert mix.tracks, "the empty mix from before the lookup was not kept"


async def test_songs_prepared_for_a_day_off_are_used_at_the_next_visit(
    service, catalog, clock
) -> None:
    await history(service)
    await service.home(TESTER)
    await settle(service)  # Tomorrow's songs are prepared now
    first_day = service.engine.listener_day(TESTER.username)
    prepared = await service.db.get_mix_snapshot(
        TESTER.username, f"pool:All:{(first_day + timedelta(days=1)).isoformat()}"
    )

    clock.advance(days=4)
    catalog.down = lambda name: True  # Nothing has to be looked up
    home = await service.home(TESTER)
    day = service.engine.listener_day(TESTER.username)
    assert await service.db.get_mix_snapshot(TESTER.username, f"pool:All:{day}") == prepared
    assert [t for t in home.quick_picks if not t.in_library]


async def test_songs_already_seen_do_not_come_back_the_next_day(service, catalog, clock) -> None:
    await history(service)
    pool = service.engine._pool_for
    today = service.engine.listener_day(TESTER.username)

    async def only_today(profile, mood, day, **kwargs):
        if day > today:
            raise RuntimeError("The server was restarted")
        return await pool(profile, mood, day, **kwargs)

    service.engine._pool_for = only_today
    await service.home(TESTER)
    await settle(service)
    service.engine._pool_for = pool
    clock.advance(days=1)
    catalog.calls.clear()
    await service.home(TESTER)
    assert [call for call in catalog.calls if call[0] == "related"], "a fresh choice was made"


async def test_closing_the_server_stops_running_lookups(service) -> None:
    started = asyncio.Event()

    async def reply(request: httpx.Request) -> httpx.Response:
        started.set()
        await asyncio.Event().wait()
        raise AssertionError

    async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as http:
        client = ExternalCatalogClient(service.db, http)
        waiting = asyncio.create_task(client.find_artist("Amber Vessel"))
        await started.wait()
        await asyncio.wait_for(client.aclose(), 5)
        with pytest.raises(asyncio.CancelledError):
            await waiting
        assert not client._inflight


# A previewed song that turns out to be gone


async def test_a_dead_preview_is_left_out_but_a_dead_server_is_not(make_service, upstream) -> None:
    service = await make_service(provider=PreviewAudioProvider())
    tracks = [catalog_track(name, "Lantern Fields") for name in NEW_ARTISTS[:4]]
    await service.db.upsert_discovery_tracks(tracks)

    await service.note_stream(tracks[0].id, works=False)
    assert await service.db.get_unplayable_ids() == {tracks[0].id}
    await service.note_stream(tracks[0].id, works=True)
    assert await service.db.get_unplayable_ids() == set()

    for track in tracks:
        await service.note_stream(track.id, works=False)
    assert await service.db.get_unplayable_ids() == set(), "all of them failing is an outage"


async def test_streaming_a_dead_preview_marks_it(make_service, upstream, settings) -> None:
    from conftest import CADENCE_URL, attach, login

    from cadence.main import create_app

    service = await make_service(provider=PreviewAudioProvider())
    track = catalog_track(NEW_ARTISTS[0], "Lantern Fields")
    await service.db.upsert_discovery_tracks([track])
    app = create_app(settings)
    attach(app, service)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app), base_url=CADENCE_URL
    ) as client:
        auth = await login(client)
        upstream.answer = lambda request: httpx.Response(403, text="Expired")
        answer = await client.get(f"/api/v1/stream/{track.id}", headers=auth)
        assert answer.status_code == 404
        assert await service.db.get_unplayable_ids() == {track.id}

        upstream.answer = None
        answer = await client.get(f"/api/v1/stream/{track.id}", headers=auth)
        assert answer.status_code == 200
        assert await service.db.get_unplayable_ids() == set()


# Memory, impressions and plays


async def test_a_radio_keeps_only_part_of_a_big_library(service, monkeypatch) -> None:
    monkeypatch.setattr(radio_module, "_KNOWN_SONGS", 15)
    await history(service)
    for seed in ({"mood": "All"}, {"seed_artist": LIBRARY_ARTISTS[0]}):
        await service.engine.start_radio(
            TESTER.username,
            TESTER.password,
            seed_track=None,
            seed_artist=seed.get("seed_artist"),
            mood=seed.get("mood"),
            mode="balanced",
            count=20,
        )
    pools = list(service.engine._radio_pools.values())
    assert len(pools) == 2 and all(0 < len(pool.known) <= 15 for pool in pools)


async def test_old_radios_leave_the_memory(service, clock) -> None:
    async def start() -> None:
        await service.engine.start_radio(
            TESTER.username,
            TESTER.password,
            seed_track=None,
            seed_artist=None,
            mood=None,
            mode="balanced",
            count=5,
        )

    await start()
    await start()
    clock.advance(hours=2)
    await start()
    assert len(service.engine._radio_pools) == 1


async def test_a_song_counts_as_shown_once_in_twelve_hours(service, clock) -> None:
    for _ in range(3):
        await service.db.record_impressions("tester", ["a::b"])
    assert await service.db.get_impressions("tester", 0) == {"a::b": 1}
    clock.advance(hours=13)
    await service.db.record_impressions("tester", ["a::b", "c::d"])
    assert await service.db.get_impressions("tester", 0) == {"a::b": 2, "c::d": 1}


async def test_refreshing_home_wears_out_no_songs(service) -> None:
    await history(service)
    await service.home(TESTER)
    await settle(service)
    await service.home(TESTER)  # Now with the New Release Mix
    shown = await service.db.get_impressions(TESTER.username, 0)
    assert shown
    for _ in range(8):
        await service.home(TESTER, refresh=True)
    assert await service.db.get_impressions(TESTER.username, 0) == shown


def _start(title: str, at: int, duration: int = 200) -> dict[str, Any]:
    return {
        "event_type": "play_start",
        "artist": "Amber Vessel",
        "title": title,
        "created_at": at,
        "duration_sec": duration,
        "listened_sec": 0,
    }


def test_a_song_left_when_the_app_was_closed_is_neither_finished_nor_skipped() -> None:
    first, second, third = build_plays(
        [_start("One", 1000), _start("Two", 1200), _start("Three", 1200 + 5 * 3600)]
    )
    assert first.finished, "the next song started right after it"
    assert second.finished is None and not second.skipped and second.listened_sec == 0
    assert third.finished is None


# The library refuses


async def test_saving_and_deleting_work_for_someone_who_may_not_start_a_scan(
    service, navidrome, settings
) -> None:
    track = catalog_track(NEW_ARTISTS[0], "Lantern Fields")
    await service.db.upsert_discovery_tracks([track])

    async def refused(username: str, password: str) -> None:
        raise NavidromeError("User is not authorized for the given operation", 50)

    navidrome.start_scan = refused
    saved = await service.save(TESTER, track.id)
    assert saved.status == "saved" and Path(saved.file_path).is_file()

    song = song_id(0, 1)
    on_disk = settings.cadence_music_dir / navidrome.songs[song]["path"]
    on_disk.parent.mkdir(parents=True, exist_ok=True)
    on_disk.write_bytes(b"audio")
    gone = await service.delete(TESTER, song)
    assert gone.status == "deleted" and not on_disk.exists()


async def test_a_loudness_failure_never_logs_the_address(service, tmp_path, caplog) -> None:
    meter = LoudnessMeter(service.db, tmp_path, ffmpeg="ffmpeg")

    async def fetch(track_id: str, path: Path) -> bool:
        raise httpx.ConnectError("http://navidrome/rest/stream.view?u=me&t=secret&s=salt")

    with caplog.at_level(logging.INFO):
        await meter._run_library(["one"], fetch)
    assert "Could not measure one: ConnectError" in caplog.text
    assert "secret" not in caplog.text


async def test_recent_finds_are_the_listeners_own(service) -> None:
    mine = catalog_track(NEW_ARTISTS[0], "Lantern Fields")
    other = catalog_track(NEW_ARTISTS[1], "Paper Harbor")
    await service.db.upsert_discovery_tracks([mine, other])
    await service.engine._remember_shown(TESTER.username, [mine])
    await service.engine._remember_shown("other", [other])
    found = await service.engine.recently_offered(TESTER.username, 50)
    assert [t.id for t in found] == [mine.id]
