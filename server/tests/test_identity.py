"""Artists who share a name, or nearly do, are never mixed up."""

from collections.abc import AsyncIterator
from pathlib import Path

import httpx
import pytest
from conftest import NEW_ARTISTS, TESTER, history, settle

from cadence.clients.catalog import ExternalCatalogClient, artist_key
from cadence.db import Database
from cadence.services import CadenceService

STAR = {"id": 1, "name": "Marto", "nb_fan": 4_000_000}


class Deezer:
    """Just enough of the catalog's answers, with every request written down."""

    def __init__(self) -> None:
        self.artists: list[dict] = []
        self.songs: list[tuple[str, int, str]] = []  # title, artist id, artist name
        self.asked: list[str] = []

    def reply(self, request: httpx.Request) -> httpx.Response:
        path, query = request.url.path, request.url.params.get("q", "")
        self.asked.append(path)
        if path == "/search/artist":
            return httpx.Response(200, json={"data": self.artists})
        if path == "/search":
            rows = [
                {"title": title, "artist": {"id": ident, "name": name}}
                for title, ident, name in self.songs
                if title.casefold() in query.casefold()
            ]
            return httpx.Response(200, json={"data": rows})
        if path.startswith("/artist/") and path.count("/") == 2:
            ident = int(path.rsplit("/", 1)[1])
            return httpx.Response(200, json={"id": ident, "name": "RK", "nb_fan": 7})
        return httpx.Response(200, json={"data": []})


@pytest.fixture
def deezer() -> Deezer:
    return Deezer()


@pytest.fixture
async def catalog_client(tmp_path: Path, deezer: Deezer) -> AsyncIterator[ExternalCatalogClient]:
    db = Database(tmp_path / "catalog.db")
    await db.connect()
    async with httpx.AsyncClient(transport=httpx.MockTransport(deezer.reply)) as http:
        client = ExternalCatalogClient(db, http)
        yield client
        await client.aclose()
    await db.close()


async def test_a_small_artist_is_never_taken_for_a_star(catalog_client, deezer) -> None:
    deezer.artists = [STAR]

    assert artist_key("Mårtø") != artist_key("Marto")
    assert await catalog_client.find_artist("Mårtø") is None
    assert await catalog_client.get_artist_radio("Mårtø") == []
    assert await catalog_client.get_artist_facts("Mårtø") is None
    assert not [path for path in deezer.asked if path.startswith("/artist/")]


async def test_a_song_tells_apart_artists_of_one_name(catalog_client, deezer) -> None:
    deezer.artists = [
        {"id": 10, "name": "RK", "nb_fan": 500_000},
        {"id": 11, "name": "RK", "nb_fan": 40},
        {"id": 13, "name": "RKO", "nb_fan": 9_000_000},
    ]
    deezer.songs = [("Night Bus", 13, "RKO"), ("Night Bus", 11, "RK")]

    assert (await catalog_client.find_artist("RK"))["id"] == 10, "the well-known one"
    assert (await catalog_client.find_artist("RK", ["Night Bus"]))["id"] == 11
    await catalog_client.get_artist_radio("RK", titles=["Night Bus"])
    assert deezer.asked[-1] == "/artist/11/radio"


async def test_an_artist_the_search_misses_is_found_through_a_song(catalog_client, deezer) -> None:
    deezer.songs = [("Night Bus", 13, "RKO"), ("Night Bus", 12, "RK")]

    assert await catalog_client.find_artist("RK") is None, "nothing to go by"
    assert (await catalog_client.find_artist("RK", ["Night Bus"]))["id"] == 12


async def test_somebody_elses_song_is_no_proof(catalog_client, deezer) -> None:
    deezer.artists = [{"id": 10, "name": "RK"}, {"id": 11, "name": "RK"}]
    deezer.songs = [("Night Bus", 13, "RKO")]

    assert await catalog_client.find_artist("RK", ["Night Bus"]) is None


async def test_the_engine_says_which_songs_it_knows_an_artist_by(
    service: CadenceService,
) -> None:
    await history(service)
    await service.home(TESTER)
    await settle(service)

    told: dict[str, set[str]] = {}
    for _, name, titles in service.catalog.titles_told:
        told.setdefault(artist_key(name), set()).update(titles)
    assert "Été indien" in told[artist_key("Amélie Korso")], "an owned song"
    assert "Lantern Fields" in told[artist_key(NEW_ARTISTS[0])], "a song only played"


async def test_known_titles_lists_owned_songs_first(service: CadenceService) -> None:
    await history(service)
    profile = await service.engine.profile(TESTER.username, TESTER.password)

    assert profile.known_titles("Amélie Korso")[0] == "Été indien", "the most played"
    assert len(profile.known_titles("Amélie Korso")) <= 5
    assert profile.known_titles(NEW_ARTISTS[0]) == ["Lantern Fields"]
    assert profile.known_titles("Nobody Atall") == []
