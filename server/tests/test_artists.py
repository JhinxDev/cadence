"""Every song by an artist, and an artist page that answers quickly."""

import asyncio
from pathlib import Path

import httpx
import pytest
from conftest import LIBRARY, TESTER, Clock, catalog_track, settle, song_id

from cadence import services as services_module
from cadence.clients.catalog import ExternalCatalogClient, normalize_key
from cadence.clients.similar import SimilarSong
from cadence.db import Database
from cadence.engine import artist_songs as artist_songs_module
from cadence.models import AlbumDetailResponse, ReleaseDTO
from cadence.services import CadenceService

OWNED = "Amélie Korso"
NEW = "Amber Vessel"


async def _ok(client, auth, path: str, name: str) -> dict:
    answer = await client.get(f"/api/v1/artists/{path}", params={"name": name}, headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()


async def _songs(client, auth, name: str = OWNED) -> dict:
    return await _ok(client, auth, "songs", name)


def _key(song: dict) -> str:
    return normalize_key(song["artist"], song["title"])


def _asked(service: CadenceService, what: str) -> int:
    return sum(1 for kind, _ in service.catalog.calls if kind == what)


def _elsewhere(monkeypatch, service: CadenceService, *songs: tuple[str, str]) -> list:
    """The operator's own source answers with these (artist, title) pairs."""
    asked: list = []

    async def _artist_songs(artist, titles=(), *, limit=300):
        asked.append((artist, list(titles), limit))
        return [SimilarSong(artist=a, title=t, year=2019) for a, t in songs]

    monkeypatch.setattr(service.similar, "artist_songs", _artist_songs)
    return asked


# Every song


async def test_every_song_is_listed_once_popular_first_then_newest(client, auth, service) -> None:
    body = await _songs(client, auth, "amelie korso")

    top = service.catalog.songs_of(OWNED)
    releases = await service.catalog.get_artist_releases(OWNED)
    albums = [await service.catalog.get_release(r.id) for r in releases]
    owned = [normalize_key(OWNED, title) for title in LIBRARY[0][3]]
    expected = list(
        dict.fromkeys(
            normalize_key(t.artist, t.title)
            for t in [*top, *(t for album in albums for t in album.tracks)]
        )
    )
    assert set(owned) <= set(expected)

    assert [_key(s) for s in body["songs"]] == expected
    assert (body["name"], body["total"], body["complete"]) == (OWNED, len(expected), True)
    mine = {s["id"]: s for s in body["songs"] if s["in_library"]}
    assert set(mine) == {song_id(0, n) for n in range(1, 6)}
    assert mine[song_id(0, 1)]["is_starred"]
    assert body["songs"][0]["id"] == song_id(0, 1)


async def test_a_listed_song_can_be_played_at_once(client, auth, service) -> None:
    body = await _songs(client, auth, NEW)

    assert len(body["songs"]) > 30
    for song in body["songs"]:
        assert await service.db.get_discovery_track(song["id"]), song["title"]


async def test_the_operators_source_adds_what_the_catalog_lacks(
    client, auth, service, monkeypatch
) -> None:
    catalog_song = service.catalog.songs_of(OWNED)[-1]
    asked = _elsewhere(
        monkeypatch,
        service,
        (OWNED.upper(), catalog_song.title),
        (OWNED, "Slow Tide"),
        (OWNED, "Only Elsewhere"),
        ("Nova Reed", "Borrowed Voice (feat. Amélie Korso)"),
        ("Amélie Korsova", "Wrong Person"),
    )

    body = await _songs(client, auth)
    by_title = {s["title"]: s for s in body["songs"]}

    assert "Only Elsewhere" in by_title
    assert "Borrowed Voice (feat. Amélie Korso)" in by_title
    assert "Wrong Person" not in by_title
    assert by_title[catalog_song.title]["id"] == catalog_song.id, "the catalog's own id"
    assert by_title["Slow Tide"]["id"] == song_id(0, 4), "the owned copy"
    assert len({_key(s) for s in body["songs"]}) == body["total"]
    [(artist, titles, limit)] = asked
    assert artist == OWNED and "Été indien" in titles and limit >= 300


async def test_copies_are_left_out_but_other_recordings_stay(
    client, auth, service, monkeypatch
) -> None:
    base = service.catalog.songs_of(OWNED)[-1].title
    kept = (f"{base} (Live)", f"{base} (Amber Remix)", "Sped Up Only Here (Sped Up)")
    dropped = (
        f"{base} (Sped Up)",
        f"{base} (Karaoke Version)",
        f"{base} - Slowed",
        f"{base} [Nightcore]",
        f"{base} (Remastered 2011)",
        "Slow Tide - Remastered",
    )
    _elsewhere(monkeypatch, service, *((OWNED, title) for title in (*kept, *dropped)))

    titles = [s["title"] for s in (await _songs(client, auth))["songs"]]

    assert set(kept) <= set(titles)
    assert not set(dropped) & set(titles)


async def test_a_compilation_only_gives_the_artists_own_songs(client, auth, service) -> None:
    release = ReleaseDTO(
        id="ext:deezer-album:777", title="Summer Sampler", artist=NEW, release_date="2020-06-01"
    )
    service.catalog.extra_releases[NEW] = [release]
    service.catalog._albums[release.id] = AlbumDetailResponse(
        id=release.id,
        title=release.title,
        artist="Various Artists",
        release_date=release.release_date,
        tracks=[
            catalog_track(NEW, "Sampler Song"),
            catalog_track("Amber Vessels", "Lookalike Song"),
            catalog_track("Somebody Else", "Their Song"),
        ],
    )

    titles = [s["title"] for s in (await _songs(client, auth, NEW))["songs"]]

    assert "Sampler Song" in titles
    assert "Lookalike Song" not in titles and "Their Song" not in titles


async def test_a_slow_discography_comes_in_over_several_requests(
    client, auth, service, monkeypatch
) -> None:
    monkeypatch.setattr(artist_songs_module, "_WAIT_SEC", 0.2)
    gate = asyncio.Event()
    fetch = service.catalog.get_release

    async def _slow(release_id: str):
        await gate.wait()
        return await fetch(release_id)

    monkeypatch.setattr(service.catalog, "get_release", _slow)

    first, together = await asyncio.gather(_songs(client, auth), _songs(client, auth))
    again = await _songs(client, auth)

    assert first["complete"] is False and again["complete"] is False
    assert first == together and first["total"] >= 15
    assert _asked(service, "discography") == 1, "one reading for all of them"

    gate.set()
    await settle(service)
    done = await _songs(client, auth)

    assert done["complete"] is True and done["total"] > first["total"]
    asked = len(service.catalog.calls)
    assert await _songs(client, auth) == done
    assert len(service.catalog.calls) == asked, "answered from what was kept"


async def test_likes_and_ownership_are_fresh_on_a_kept_list(client, auth, service) -> None:
    before = await _songs(client, auth, NEW)
    liked, saved = before["songs"][3], before["songs"][4]
    assert not liked["is_starred"] and not saved["in_library"]

    await client.post("/api/v1/library/star", json={"track_id": liked["id"]}, headers=auth)
    service.navidrome.add_song(
        {"id": "new-1", "title": saved["title"], "artist": NEW, "album": "Saved"}
    )
    service.engine.library_changed("tester")
    after = {_key(s): s for s in (await _songs(client, auth, NEW))["songs"]}

    assert after[_key(liked)]["is_starred"]
    assert after[_key(saved)]["id"] == "new-1" and after[_key(saved)]["in_library"]
    assert _asked(service, "discography") == 1


async def test_a_list_with_a_part_missing_is_not_kept(client, auth, service, monkeypatch) -> None:
    fetch = service.catalog.get_release

    async def _broken(release_id: str):
        raise ValueError("an odd album")

    monkeypatch.setattr(service.catalog, "get_release", _broken)
    short = await _songs(client, auth)
    assert short["complete"] is True and short["total"] > 5

    monkeypatch.setattr(service.catalog, "get_release", fetch)
    full = await _songs(client, auth)

    assert full["total"] > short["total"] and _asked(service, "discography") == 2


async def test_an_artist_only_the_library_knows(client, auth, service) -> None:
    service.catalog.unknown.add(OWNED)

    body = await _songs(client, auth)

    assert {s["id"] for s in body["songs"]} == {song_id(0, n) for n in range(1, 6)}
    assert body["complete"] is True and _asked(service, "discography") == 0


async def test_nobody_by_that_name_is_a_404(client, auth, service) -> None:
    service.catalog.unknown.add("Zzz Nobody")
    answer = await client.get("/api/v1/artists/songs", params={"name": "Zzz Nobody"}, headers=auth)
    assert answer.status_code == 404


async def test_closing_stops_a_reading(service, monkeypatch) -> None:
    monkeypatch.setattr(artist_songs_module, "_WAIT_SEC", 0.05)

    async def _never(release_id: str):
        await asyncio.Event().wait()

    monkeypatch.setattr(service.catalog, "get_release", _never)
    assert (await service.artist_songs(TESTER, NEW)).complete is False

    await asyncio.wait_for(service.aclose(), 2)
    await settle(service)


@pytest.mark.parametrize(("limit", "asked"), [(300, [(100, 0), (100, 100)]), (120, None)])
async def test_the_catalog_pages_through_a_discography(tmp_path: Path, limit, asked) -> None:
    pages: list[tuple[int, int]] = []

    def _page(request: httpx.Request) -> httpx.Response:
        size, start = int(request.url.params["limit"]), int(request.url.params["index"])
        pages.append((size, start))
        rows = [
            {"id": n + 1, "title": f"Record {n}", "release_date": f"{1900 + n}-01-01"}
            for n in range(start, min(start + size, 150))
        ]
        more = {"next": "more"} if start + size < 150 else {}
        return httpx.Response(200, json={"data": rows, **more})

    db = Database(tmp_path / "cadence.db")
    await db.connect()
    async with httpx.AsyncClient(transport=httpx.MockTransport(_page)) as http:
        catalog = ExternalCatalogClient(db, http)
        releases = await catalog.get_discography({"id": 7, "name": NEW}, limit=limit)
    await db.close()

    assert pages == (asked or [(100, 0), (20, 100)])
    assert len(releases) == min(limit, 150)
    assert releases[0].title == f"Record {len(releases) - 1}" and releases[0].artist == NEW


# The artist page


async def test_the_page_is_kept_while_personal_parts_stay_fresh(
    client, auth, service, clock: Clock
) -> None:
    first = await _ok(client, auth, "profile", NEW)
    asked = len(service.catalog.calls)

    service.navidrome.add_song({"id": "new-1", "title": "Owned Now", "artist": NEW})
    service.engine.library_changed("tester")
    again = await _ok(client, auth, "profile", NEW)

    assert len(service.catalog.calls) == asked
    assert first["in_library"] is False and again["in_library"] is True
    assert [t["id"] for t in again["library_tracks"]] == ["new-1"]
    assert again["releases"] == first["releases"]

    clock.advance(seconds=601)
    await _ok(client, auth, "profile", NEW)
    assert len(service.catalog.calls) > asked


async def test_the_page_looks_the_artist_up_once_and_the_rest_together(
    service, monkeypatch
) -> None:
    all_started = asyncio.Barrier(4)
    looked_up: list[str] = []
    find = service.catalog.find_exact_artist

    async def _find(name: str, **kwargs):
        looked_up.append(name)
        return await find(name, **kwargs)

    monkeypatch.setattr(service.catalog, "find_exact_artist", _find)
    for part in (
        "get_artist_facts",
        "get_artist_top_tracks",
        "get_artist_releases",
        "get_related_artists",
    ):
        real = getattr(service.catalog, part)

        async def _wait(*args, _real=real, **kwargs):
            await all_started.wait()
            return await _real(*args, **kwargs)

        monkeypatch.setattr(service.catalog, part, _wait)

    page = await asyncio.wait_for(service.artist(TESTER, NEW), 3)

    assert page.top_tracks and page.releases and page.related_artists
    assert [kind for kind, ident in service.catalog.calls if ident.startswith("ext:")] == ["top"]
    assert looked_up.count(NEW) == 1


@pytest.mark.parametrize(
    ("part", "field"),
    [("get_related_artists", "related_artists"), ("get_artist_releases", "releases")],
)
async def test_a_part_that_hangs_is_left_out_and_asked_again(
    service, monkeypatch, part, field
) -> None:
    monkeypatch.setattr(services_module, "_ARTIST_PAGE_WAIT_SEC", 0.2)
    real = getattr(service.catalog, part)

    async def _hang(*args, **kwargs):
        await asyncio.Event().wait()

    monkeypatch.setattr(service.catalog, part, _hang)
    short = await asyncio.wait_for(service.artist(TESTER, NEW), 3)
    assert getattr(short, field) == [] and short.top_tracks

    monkeypatch.setattr(service.catalog, part, real)
    assert getattr(await service.artist(TESTER, NEW), field)


async def test_a_hanging_identity_lookup_still_shows_the_library(service, monkeypatch) -> None:
    monkeypatch.setattr(services_module, "_ARTIST_PAGE_WAIT_SEC", 0.2)

    async def _hang(name: str, **kwargs):
        await asyncio.Event().wait()

    monkeypatch.setattr(service.catalog, "find_exact_artist", _hang)
    page = await asyncio.wait_for(service.artist(TESTER, OWNED), 3)

    assert page.library_tracks and page.top_tracks == [] and page.releases == []
