"""The operator's own source for songs that go together."""

import asyncio
import json
import sys
import textwrap
from pathlib import Path
from typing import Any

import pytest
from conftest import catalog_track

from cadence.clients import similar
from cadence.clients.catalog import normalize_key
from cadence.clients.similar import SimilarSong, SimilarSongs

PROGRAM = textwrap.dedent(
    """
    import json, sys, time
    from pathlib import Path

    here = Path(__file__).parent
    question = json.load(sys.stdin)
    with open(here / "runs.jsonl", "a", encoding="utf-8") as log:
        log.write(json.dumps(question) + "\\n")
    asked = question.get("title") or question["artist"]
    if asked == "Crash":
        sys.exit("it fell over")
    if asked == "Hang":
        time.sleep(30)
    if asked == "Gibberish":
        print("done!")
        sys.exit(0)
    if asked == "List":
        print("[]")
        sys.exit(0)
    if asked == "Nothing":
        print(json.dumps({"songs": []}))
        sys.exit(0)
    print(json.dumps({"songs": [
        {"artist": question["artist"], "title": asked},
        {"artist": "Nørre Vind", "title": "Første", "album": "Kyst", "duration_sec": 181,
         "artwork_url": "https://covers.test/1.jpg", "year": 2025, "extra": 1},
        {"artist": "Plain Http", "title": "Cover", "artwork_url": "http://covers.test/2.jpg",
         "album": None, "duration_sec": None},
        {"artist": "", "title": "Nobody"},
        "not a song",
    ]}))
    """
)


class _Asyncio:
    def __getattr__(self, name: str) -> Any:
        return getattr(asyncio, name)

    async def create_subprocess_exec(self, program: str, **kwargs: Any):
        return await asyncio.create_subprocess_exec(sys.executable, program, **kwargs)


@pytest.fixture
async def source(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, service):
    path = tmp_path / "program" / "songs.py"
    path.parent.mkdir()
    path.write_text(PROGRAM, encoding="utf-8")
    monkeypatch.setattr(similar, "asyncio", _Asyncio())
    source = SimilarSongs(service.db, service.catalog, str(path), plays_anything=True)
    yield source
    await source.aclose()


def _runs(source: SimilarSongs) -> list[dict]:
    log = Path(source.script).parent / "runs.jsonl"
    return [json.loads(x) for x in log.read_text("utf-8").splitlines()] if log.exists() else []


async def test_without_a_program_nothing_is_asked(service) -> None:
    source = SimilarSongs(service.db, service.catalog, "  ")
    assert not source.is_enabled
    assert await source.similar("Amber Vessel", "Kite") == []
    assert await source.artist_songs("Amber Vessel") == []


async def test_answers_are_read_and_odd_rows_left_out(source) -> None:
    songs = await source.similar("Amber Vessel", "Kite", duration_sec=200)
    assert [(s.artist, s.title) for s in songs] == [
        ("Nørre Vind", "Første"),
        ("Plain Http", "Cover"),
    ]
    assert songs[0].album == "Kyst" and songs[0].duration_sec == 181 and songs[0].year == 2025
    assert songs[0].artwork_url == "https://covers.test/1.jpg"
    assert songs[1].artwork_url is None and songs[1].album == "" and songs[1].duration_sec == 0


async def test_the_same_question_runs_once(source) -> None:
    first, second = await asyncio.gather(
        source.similar("Amber Vessel", "Kite"), source.similar("AMBER VESSEL", "Kite")
    )
    assert first == second == await source.similar("Amber Vessel", "Kite")
    assert len(_runs(source)) == 1


async def test_nothing_found_is_an_answer_too(source) -> None:
    assert await source.similar("Amber Vessel", "Nothing") == []
    assert await source.similar("Amber Vessel", "Nothing") == []
    assert len(_runs(source)) == 1


@pytest.mark.parametrize("title", ["Crash", "Gibberish", "List", "Hang"])
async def test_a_program_that_fails_says_so(source, monkeypatch, title) -> None:
    if title == "Hang":
        monkeypatch.setattr(similar, "_TIMEOUT_SEC", 0.5)
    assert await source.similar("Amber Vessel", title) is None, "not the same as nothing"


async def test_a_broken_program_gets_a_rest(source) -> None:
    for number in range(5):
        assert await source.similar(f"Artist {number}", "Crash") is None
    assert await source.artist_songs("Amber Vessel") is None, "resting"
    assert len(_runs(source)) == 3


async def test_a_missing_program_counts_as_failed(service, tmp_path) -> None:
    source = SimilarSongs(service.db, service.catalog, str(tmp_path / "missing"))
    assert await source.similar("Amber Vessel", "Kite") is None


async def test_every_song_by_an_artist(source) -> None:
    songs = await source.artist_songs("Amber Vessel", ["Kite", "Lamp"], limit=50)
    assert len(songs) == 3
    asked = _runs(source)[0]
    assert asked["action"] == "artist_songs" and asked["titles"] == ["Kite", "Lamp"]


async def test_songs_become_tracks_a_stream_request_finds_again(source, service) -> None:
    song = SimilarSong(artist="Nørre Vind", title="Første", duration_sec=181, year=2025)
    again = SimilarSong(artist="nørre vind", title="Første (Official Audio)")
    [track] = await source.to_tracks([song, again])
    assert track.id.startswith("ext:song:") and track.source == "discovery"
    assert track.id == again.to_track().id
    stored = await service.db.get_discovery_track(track.id)
    assert stored is not None and stored.title == "Første" and stored.duration_sec == 181


async def test_a_preview_server_only_offers_songs_the_catalog_has(service, monkeypatch) -> None:
    async def search(query: str, limit: int = 12):
        return [catalog_track("Somebody Else", "Kite"), catalog_track("Amber Vessel", "Kite")]

    monkeypatch.setattr(service.catalog, "search_tracks", search)
    source = SimilarSongs(service.db, service.catalog, "songs")
    tracks = await source.to_tracks(
        [SimilarSong(artist="Amber Vessel", title="Kite"), SimilarSong(artist="No", title="One")]
    )
    assert [normalize_key(t.artist, t.title) for t in tracks] == ["amber vessel::kite"]
    assert tracks[0].id.startswith("ext:deezer:")
