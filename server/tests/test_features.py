"""Playlists, hidden music, carrying on elsewhere, releases, albums, artists, search, covers."""

import asyncio
import logging
import os
import time
from pathlib import Path

import httpx
import pytest
from conftest import (
    DAY,
    FFMPEG,
    TESTER,
    Clock,
    FakeUpstream,
    as_json,
    catalog_track,
    history,
    login,
    make_settings,
    settle,
    song_id,
)

from cadence import artwork as artwork_module
from cadence import loudness as loudness_module
from cadence.clients.catalog import ExternalCatalogClient, clean_display_title
from cadence.clients.navidrome import NavidromeClient
from cadence.levels import gain_from_tags, level_change
from cadence.loudness import LoudnessMeter, parse_summary
from cadence.providers.preview import PreviewAudioProvider
from cadence.services import CadenceService

SONG = song_id(0, 1)


async def _ok(client, auth, method: str, path: str, **kwargs):
    answer = await client.request(method, f"/api/v1{path}", headers=auth, **kwargs)
    assert answer.status_code == 200, f"{path}: {answer.status_code} {answer.text}"
    return answer.json()


async def _discovery(service: CadenceService, title: str = "Kite String", artist="Amber Vessel"):
    track = catalog_track(artist, title)
    await service.db.upsert_discovery_tracks([track])
    return track


# Playlists


def _ids_in(service: CadenceService, playlist_id: str) -> list[str]:
    return service.navidrome.playlists[playlist_id]["song_ids"]


async def test_playlists_are_listed_with_their_size(service) -> None:
    rows = await service.playlists(TESTER)
    assert [r["name"] for r in rows] == [
        "Chill Evenings",
        "Gym Energy",
        "Rap Street Heat",
        "Liked Music",
    ]
    assert rows[0]["song_count"] == 9 and rows[0]["duration_sec"] > 0
    assert rows[0]["changed_at"] is None
    assert rows[0]["artwork_url"] == "/api/v1/artwork/al-06_6a1b2c3d"


async def test_playlists_changed_last_come_first(client, auth, service) -> None:
    playlists = service.navidrome.playlists
    playlists["pl-chill"].update(changed="2026-03-01T10:00:00Z", created="2026-09-01T10:00:00Z")
    playlists["pl-gym"]["changed"] = "2026-05-01T10:00:00Z"
    playlists["pl-rap"]["created"] = "2026-04-01T10:00:00Z"
    by_change = ["pl-gym", "pl-rap", "pl-chill", "pl-liked"]

    rows = await service.playlists(TESTER)
    library = await service.engine.library("tester", "secret123")
    proxied = await client.get(
        "/rest/getPlaylists.view", params={"u": "tester", "p": "secret123", "f": "json"}
    )

    assert [r["id"] for r in rows] == by_change
    assert [p["id"] for p in library.playlists] == by_change
    assert rows[0]["changed_at"] == 1777629600 and rows[-1]["changed_at"] is None
    theirs = proxied.json()["subsonic-response"]["playlists"]["playlist"]
    assert [p["id"] for p in theirs] == list(playlists), "other apps get Navidrome's order"


async def test_a_new_playlist_takes_library_songs_and_saves_new_ones(client, auth, service) -> None:
    new = await _discovery(service)
    body = await _ok(
        client,
        auth,
        "POST",
        "/playlists",
        json={"name": "  Road Trip ", "track_ids": [SONG, new.id, SONG]},
    )

    assert (body["added"], body["failed"]) == (2, [])
    playlist = service.navidrome.playlists[body["playlist_id"]]
    assert playlist["name"] == "Road Trip"
    assert playlist["song_ids"][0] == SONG
    assert service.navidrome.songs[playlist["song_ids"][1]]["title"] == "Kite String"


async def test_songs_that_cannot_be_saved_are_named(client, auth, service, provider) -> None:
    gone = await _discovery(service)
    provider.unavailable.add(gone.id)
    body = await _ok(
        client,
        auth,
        "POST",
        "/playlists",
        json={"name": "Mix", "track_ids": [SONG, gone.id, "ext:deezer:404"]},
    )
    assert body["failed"] == [gone.id, "ext:deezer:404"]
    assert _ids_in(service, body["playlist_id"]) == [SONG]


async def test_without_a_full_provider_new_songs_cant_go_into_playlists(
    client, app, make_service
) -> None:
    app.state.service = service = await make_service(provider=PreviewAudioProvider())
    auth = await login(client)
    new = await _discovery(service)
    answer = await client.post(
        "/api/v1/playlists", json={"name": "Mix", "track_ids": [new.id]}, headers=auth
    )
    assert answer.status_code == 501
    assert len(service.navidrome.playlists) == 4


async def test_adding_to_a_playlist_skips_what_is_there(client, auth, service) -> None:
    there = _ids_in(service, "pl-chill")[0]
    body = await _ok(
        client, auth, "POST", "/playlists/pl-chill/tracks", json={"track_ids": [there, SONG]}
    )
    assert (body["added"], body["already_there"]) == (1, 1)
    assert _ids_in(service, "pl-chill")[-1] == SONG
    assert len(_ids_in(service, "pl-chill")) == 10


@pytest.mark.parametrize(
    ("path", "body", "status"),
    [
        ("/playlists", {"name": "   "}, 422),
        ("/playlists", {"name": ""}, 422),
        ("/playlists/nope/tracks", {"track_ids": [SONG]}, 404),
        ("/playlists/pl-chill/tracks", {"track_ids": []}, 422),
    ],
)
async def test_bad_playlist_requests_are_refused(client, auth, path, body, status) -> None:
    answer = await client.post(f"/api/v1{path}", json=body, headers=auth)
    assert answer.status_code == status, answer.text


async def test_mixes_can_be_copied_into_playlists_for_other_players(client, auth, service) -> None:
    await history(service)
    first = await _ok(client, auth, "POST", "/playlists/sync-to-navidrome")
    names = [p["name"] for p in service.navidrome.playlists.values()]
    again = await _ok(client, auth, "POST", "/playlists/sync-to-navidrome")

    assert first == again == {"synced_playlists": 3}
    assert [p["name"] for p in service.navidrome.playlists.values()] == names
    ours = [n for n in names if n.startswith("Cadence · ")]
    assert "Cadence · My Supermix" in ours and len(ours) == 3
    for playlist in service.navidrome.playlists.values():
        assert playlist["song_ids"] and set(playlist["song_ids"]) <= set(service.navidrome.songs)

    home = await _ok(client, auth, "GET", "/home", params={"refresh": True})
    assert not [t for t in home["speed_dial"] if t["title"].startswith("Cadence ·")]


async def test_copying_mixes_can_be_switched_off(client, app, make_service, tmp_path: Path) -> None:
    settings = make_settings(tmp_path, CADENCE_SYNC_PLAYLISTS=False)
    app.state.service = await make_service(settings=settings)
    auth = await login(client)
    assert await _ok(client, auth, "POST", "/playlists/sync-to-navidrome") == {
        "synced_playlists": 0
    }


# "Don't play this again"


async def test_hidden_music_is_listed_and_can_be_allowed_again(client, auth, service) -> None:
    track = service.navidrome.track(SONG)
    await _ok(client, auth, "POST", "/feedback", json={"kind": "track", "track": as_json(track)})
    for _ in range(2):
        body = await _ok(
            client, auth, "POST", "/feedback", json={"kind": "artist", "artist": " Elio Varga "}
        )

    items = {i["kind"]: i for i in body["items"]}
    assert len(body["items"]) == 2
    assert (items["artist"]["label"], items["artist"]["key"]) == ("Elio Varga", "elio varga")
    assert (items["track"]["label"], items["track"]["subtitle"]) == (track.title, track.artist)
    assert await _ok(client, auth, "GET", "/feedback") == body

    left = await _ok(
        client, auth, "DELETE", "/feedback/track", params={"key": items["track"]["key"]}
    )
    assert [i["kind"] for i in left["items"]] == ["artist"]


@pytest.mark.parametrize(
    "body",
    [
        {"kind": "track"},
        {"kind": "artist"},
        {"kind": "artist", "artist": "!!!"},
        {"kind": "album", "artist": "X"},
    ],
)
async def test_unclear_requests_to_hide_are_refused(client, auth, body) -> None:
    answer = await client.post("/api/v1/feedback", json=body, headers=auth)
    assert answer.status_code == 422


# Carry on from another device


def _state(service, **changes) -> dict:
    return {
        "device_id": "phone-1",
        "device_name": "Phone",
        "queue": [as_json(service.navidrome.track(song_id(0, n))) for n in (1, 2, 3)],
        "index": 1,
        "position_sec": 42.5,
        "is_playing": True,
        "context_label": "Supermix",
        "updated_at": int(time.time()),
        **changes,
    }


async def test_another_device_can_carry_on(client, auth, service) -> None:
    assert await _ok(client, auth, "GET", "/playback/state") == {"state": None}
    sent = _state(service)

    stored = await _ok(client, auth, "PUT", "/playback/state", json=sent)
    found = (await _ok(client, auth, "GET", "/playback/state"))["state"]

    assert stored["state"] == found
    assert (found["device_name"], found["index"], found["position_sec"]) == ("Phone", 1, 42.5)
    assert [t["id"] for t in found["queue"]] == [t["id"] for t in sent["queue"]]


async def test_the_newest_report_wins(client, auth, service) -> None:
    now = int(time.time())
    await _ok(client, auth, "PUT", "/playback/state", json=_state(service, updated_at=now))
    older = _state(service, device_id="desk", device_name="Desk", updated_at=now - 100)
    answer = await _ok(client, auth, "PUT", "/playback/state", json=older)
    assert answer["state"]["device_id"] == "phone-1"


async def test_a_device_with_a_fast_clock_cannot_lock_the_others_out(
    client, auth, service, clock: Clock
) -> None:
    now = int(time.time())
    wrong = _state(service, updated_at=now + 10 * DAY, index=99)
    answer = (await _ok(client, auth, "PUT", "/playback/state", json=wrong))["state"]
    assert answer["updated_at"] <= now + 61 and answer["index"] == 2

    clock.advance(seconds=120)
    later = _state(service, device_id="desk", device_name="Desk")
    answer = await _ok(client, auth, "PUT", "/playback/state", json=later)
    assert answer["state"]["device_id"] == "desk"


async def test_an_overlong_queue_is_refused(client, auth, service) -> None:
    one = as_json(service.navidrome.track(SONG))
    body = _state(service, queue=[one] * 201)
    answer = await client.put("/api/v1/playback/state", json=body, headers=auth)
    assert answer.status_code == 422


# Albums and artists


async def test_a_library_album_is_in_playing_order(client, auth, service) -> None:
    service.navidrome.songs = dict(reversed(service.navidrome.songs.items()))
    album = await _ok(client, auth, "GET", "/albums/al-00")

    assert (album["title"], album["artist"], album["kind"]) == (
        "Cartes postales",
        "Amélie Korso",
        "album",
    )
    assert [t["track_number"] for t in album["tracks"]] == [1, 2, 3, 4, 5]
    assert album["genre"] == "Pop" and album["in_library"] is True


async def test_a_catalog_album_shows_which_songs_are_owned(client, auth, service) -> None:
    releases = await service.catalog.get_artist_releases("Amélie Korso")
    owned = next(r for r in releases if r.title == "Cartes postales")
    new = next(r for r in releases if r.kind == "ep")

    have = await _ok(client, auth, "GET", f"/albums/{owned.id}")
    lack = await _ok(client, auth, "GET", f"/albums/{new.id}")

    assert have["in_library"] is True
    assert [t["id"] for t in have["tracks"]] == [song_id(0, n) for n in range(1, 6)]
    assert lack["in_library"] is False
    assert [t["track_number"] for t in lack["tracks"]] == [1, 2, 3, 4]
    assert await service.db.get_discovery_track(lack["tracks"][0]["id"])


@pytest.mark.parametrize("album", ["al-nope", "ext:deezer-album:0"])
async def test_an_unknown_album_is_a_404(client, auth, album) -> None:
    answer = await client.get(f"/api/v1/albums/{album}", headers=auth)
    assert answer.status_code == 404


async def test_the_page_of_an_artist_the_listener_owns(client, auth, service) -> None:
    await history(service)
    page = await _ok(client, auth, "GET", "/artists/profile", params={"name": "amelie korso"})

    assert page["in_library"] is True and page["blocked"] is False
    assert page["plays"] >= 6
    assert page["genres"] == ["Pop"] and page["fans"] > 0
    assert [t["title"] for t in page["library_tracks"]][:2] == ["Été indien", "Paper Lanterns"]
    assert page["top_tracks"] and page["releases"]
    assert any(r["in_library"] for r in page["releases"])
    assert all(a["reason"].startswith("Fans of ") for a in page["related_artists"])


async def test_the_page_of_a_new_artist(client, auth, service) -> None:
    await _ok(client, auth, "POST", "/feedback", json={"kind": "artist", "artist": "Amber Vessel"})
    page = await _ok(client, auth, "GET", "/artists/profile", params={"name": "Amber Vessel"})
    assert page["in_library"] is False and page["blocked"] is True
    assert page["library_tracks"] == [] and page["plays"] == 0
    assert page["top_tracks"], "a hidden artist can still be looked up on purpose"


async def test_an_artist_nobody_knows_is_a_404(client, auth, service) -> None:
    service.catalog.unknown.add("Zzz Nobody")
    answer = await client.get(
        "/api/v1/artists/profile", params={"name": "Zzz Nobody"}, headers=auth
    )
    assert answer.status_code == 404


# Search


async def test_search_looks_in_the_library_and_the_catalog(client, auth) -> None:
    body = await _ok(client, auth, "GET", "/search", params={"q": "elio varga"})
    assert {t["artist"] for t in body["library_tracks"]} == {"Elio Varga"}
    assert body["discovery_tracks"]
    assert [a["title"] for a in body["library_albums"]] == ["Iron Garden"]
    first = body["artists"][0]
    assert (first["name"], first["in_library"]) == ("Elio Varga", True)
    names = [a["name"] for a in body["artists"]]
    assert len(names) == len(set(names)) <= 8

    home = await _ok(client, auth, "GET", "/search/home")
    [recent] = home["recent_searches"]
    assert (recent["title"], recent["subtitle"]) == ("elio varga", "Artist")


async def test_a_search_that_finds_nothing_is_not_remembered(client, auth, service) -> None:
    service.catalog.offline = True
    body = await _ok(client, auth, "GET", "/search", params={"q": "qqqqqq"})
    assert body["library_tracks"] == body["discovery_tracks"] == body["artists"] == []
    assert await service.db.get_recent_searches("tester") == []


async def test_search_still_works_with_one_side_down(client, auth, service) -> None:
    service.navidrome.offline = True
    body = await _ok(client, auth, "GET", "/search", params={"q": "elio"})
    assert body["library_tracks"] == [] and body["discovery_tracks"]

    service.navidrome.offline, service.catalog.offline = False, True
    body = await _ok(client, auth, "GET", "/search", params={"q": "elio"})
    assert body["library_tracks"] and body["discovery_tracks"] == []


async def test_recent_searches_can_be_added_and_removed(client, auth) -> None:
    for query in ("one", "two", "One"):
        await _ok(client, auth, "POST", "/search/history", json={"query": query})
    home = await _ok(client, auth, "GET", "/search/home")
    assert sorted(r["title"].lower() for r in home["recent_searches"]) == ["one", "two"]

    assert await _ok(client, auth, "DELETE", "/search/history", params={"q": "ONE"}) == {
        "deleted": 1
    }
    assert await _ok(client, auth, "DELETE", "/search/history") == {"deleted": 1}


async def test_suggestions_offer_artists_and_songs_once(client, auth) -> None:
    body = await _ok(client, auth, "GET", "/search/suggest", params={"q": "Slow"})
    assert 0 < len(body["suggestions"]) <= 6
    assert len({s.lower() for s in body["suggestions"]}) == len(body["suggestions"])
    assert 0 < len(body["top_tracks"]) <= 5


@pytest.mark.parametrize("path", ["/search", "/search/suggest"])
@pytest.mark.parametrize("query", ["", "x" * 500])
async def test_empty_and_endless_searches_are_refused(client, auth, path, query) -> None:
    answer = await client.get(f"/api/v1{path}", params={"q": query}, headers=auth)
    assert answer.status_code == 422


async def test_search_ideas_follow_what_the_listener_plays(client, auth, service) -> None:
    await history(service)
    body = await _ok(client, auth, "GET", "/search/home")
    assert body["for_you_artists"][0]["name"] == "Amélie Korso"
    assert body["for_you_artists"][0]["reason"].endswith("this week")
    assert [t["kind"] for t in body["vibe_tiles"]].count("genre") >= 2
    assert body["suggested_queries"]


# Lyrics


async def _lyrics(client, auth, **params) -> dict:
    return await _ok(client, auth, "GET", "/lyrics", params=params)


async def test_synced_lyrics_come_from_the_catalog(client, auth) -> None:
    body = await _lyrics(client, auth, artist="Elio Varga", title="Wolf Hour", duration_sec=200)
    assert body["synced"] is True and body["lines"][0]["time_ms"] == 1000


@pytest.mark.parametrize("problem", ["nothing", "error"])
async def test_lyrics_fall_back_to_the_library(client, auth, service, problem) -> None:
    service.navidrome.lyrics[("Elio Varga", "Wolf Hour")] = "First line\n\nSecond line\n"
    if problem == "nothing":
        service.catalog.no_lyrics.add("Wolf Hour")
    else:

        async def _down(*args, **kwargs):
            raise httpx.ConnectError("down")

        service.catalog.get_lyrics = _down

    body = await _lyrics(client, auth, artist="Elio Varga", title="Wolf Hour")

    assert (body["source"], body["synced"]) == ("navidrome", False)
    assert [line["text"] for line in body["lines"]] == ["First line", "Second line"]
    assert body["plain_text"].startswith("First line")


async def test_a_song_without_lyrics_has_none(client, auth, service) -> None:
    service.catalog.no_lyrics.add("Wolf Hour")
    body = await _lyrics(client, auth, artist="Elio Varga", title="Wolf Hour")
    assert body["lines"] == [] and body["synced"] is False


# Covers


async def _art(client, auth, art_id: str, **params) -> httpx.Response:
    return await client.get(f"/api/v1/artwork/{art_id}", params=params, headers=auth)


def _fetched(upstream: FakeUpstream) -> int:
    return len(upstream.seen("getCoverArt"))


async def test_a_cover_is_asked_for_once(client, auth, upstream: FakeUpstream) -> None:
    first = await _art(client, auth, "al-00_6a1b2c3d")
    second = await _art(client, auth, "al-00_6a1b2c3d")

    assert first.content == second.content == upstream.PNG
    assert first.headers["content-type"] == second.headers["content-type"] == "image/png"
    assert first.headers["cache-control"] == f"private, max-age={30 * DAY}"
    assert _fetched(upstream) == 1

    await _art(client, auth, "al-00_6a1b2c3d", size=300)
    assert _fetched(upstream) == 2, "each size is its own picture"


async def test_a_cover_without_a_version_is_kept_for_a_day(
    client, auth, service, upstream: FakeUpstream, clock: Clock
) -> None:
    answer = await _art(client, auth, "s00-1")
    assert answer.headers["cache-control"] == f"private, max-age={DAY}"
    [stored] = service.artwork_cache.folder.iterdir()
    os.utime(stored, (time.time(), time.time()))
    await _art(client, auth, "s00-1")
    assert _fetched(upstream) == 1

    clock.advance(days=1, seconds=1)
    await _art(client, auth, "s00-1")
    assert _fetched(upstream) == 2


@pytest.mark.parametrize(
    "bad",
    [
        httpx.Response(200, content=b"<html/>", headers={"content-type": "text/html"}),
        httpx.Response(200, json={"subsonic-response": {"status": "failed"}}),
        httpx.Response(500, content=b"x", headers={"content-type": "image/png"}),
    ],
)
async def test_an_answer_that_is_no_picture_is_a_404_and_not_kept(
    client, auth, service, upstream: FakeUpstream, bad: httpx.Response
) -> None:
    upstream.answer = lambda request: bad
    assert (await _art(client, auth, "al-00")).status_code == 404
    assert not service.artwork_cache.folder.exists() or not list(
        service.artwork_cache.folder.iterdir()
    )


@pytest.mark.parametrize("size", [63, 1201, "big"])
async def test_an_impossible_cover_size_is_refused(client, auth, size) -> None:
    assert (await _art(client, auth, "al-00", size=size)).status_code == 422


async def test_the_cover_cache_stays_within_its_limit(
    client, app, make_service, tmp_path: Path, upstream: FakeUpstream, monkeypatch
) -> None:
    monkeypatch.setattr(artwork_module, "_WRITES_PER_CLEANUP", 1)
    settings = make_settings(tmp_path, CADENCE_ARTWORK_CACHE_MB=1)
    app.state.service = service = await make_service(settings=settings)
    auth = await login(client)
    picture = bytes(400_000)
    upstream.answer = lambda request: httpx.Response(
        200, content=picture, headers={"content-type": "image/jpeg"}
    )

    for n in range(5):
        assert (await _art(client, auth, f"cover-{n}")).content == picture

    kept = list(service.artwork_cache.folder.iterdir())
    assert sum(p.stat().st_size for p in kept) <= 1024 * 1024
    assert 1 <= len(kept) < 5


async def test_a_cover_cache_of_zero_stores_nothing(
    client, app, make_service, tmp_path: Path, upstream: FakeUpstream
) -> None:
    settings = make_settings(tmp_path, CADENCE_ARTWORK_CACHE_MB=0)
    app.state.service = service = await make_service(settings=settings)
    auth = await login(client)
    for _ in range(2):
        assert (await _art(client, auth, "al-00")).content == upstream.PNG
    assert _fetched(upstream) == 2
    assert not service.artwork_cache.folder.exists()


# Even volume

_SUMMARY = """
[Parsed_ebur128_0 @ 0x1] Summary:

  Integrated loudness:
    I:         {loudness} LUFS
    Threshold: -28.0 LUFS

  Loudness range:
    LRA:         5.0 LU

  True peak:
    Peak:       {peak} dBFS
"""


@pytest.mark.parametrize(
    ("output", "found"),
    [
        (_SUMMARY.format(loudness="-9.3", peak="-0.2"), (-9.3, -0.2)),
        (_SUMMARY.format(loudness="-20.0", peak="1.5"), (-20.0, 1.5)),
        (_SUMMARY.format(loudness="-20.0", peak="-inf"), (-20.0, None)),
        (_SUMMARY.format(loudness="-inf", peak="-inf"), None),
        (_SUMMARY.format(loudness="-70.0", peak="-50"), None),
        (_SUMMARY.format(loudness="0.0", peak="-inf"), None),
        ("size=N/A time=00:00:01\n", None),
        ("", None),
        ("I: -5 LUFS\n" + _SUMMARY.format(loudness="-12.0", peak="-1.0"), (-12.0, -1.0)),
    ],
)
def test_ffmpegs_summary_is_read(output: str, found) -> None:
    assert parse_summary(output) == found


@pytest.mark.parametrize(
    ("loudness", "peak", "change"),
    [
        (-8.0, 0.0, -6.0),  # A loud master is turned down
        (-20.0, -10.0, 6.0),  # A quiet one is turned up
        (-20.0, -3.0, 2.0),  # but not until it clips
        (-20.0, 0.5, 0.0),
        (-40.0, None, 9.0),
        (10.0, None, -15.0),
    ],
)
def test_the_volume_change_towards_the_shared_level(loudness, peak, change) -> None:
    assert level_change(loudness, peak) == change


def test_replay_gain_tags_are_used() -> None:
    assert gain_from_tags(None) is None
    assert gain_from_tags({"albumGain": -3}) is None
    assert gain_from_tags({"trackGain": -6.0, "trackPeak": 1.0}) == -2.0


async def _meter(service, tmp_path: Path, **kwargs) -> LoudnessMeter:
    meter = LoudnessMeter(service.db, tmp_path / "work", **kwargs)
    await meter.load()
    return meter


async def test_without_ffmpeg_nothing_is_measured(
    client, app, make_service, tmp_path: Path, monkeypatch, provider
) -> None:
    monkeypatch.setattr(loudness_module.shutil, "which", lambda name: None)
    service = await make_service()
    service.loudness = await _meter(service, tmp_path)
    app.state.service = service
    auth = await login(client)

    assert service.loudness.enabled is False
    assert "loudness" not in (await client.get("/api/v1/capabilities")).json()["features"]
    await _ok(client, auth, "GET", "/home")
    service.loudness.measure_soon("x", provider.sample)
    service.loudness.measure_library(["x"], None)
    await service.loudness.measure_file("x", provider.sample)
    assert await service.db.get_loudness() == {}
    assert service.loudness.gain_for("x") is None


async def test_unmeasured_songs_get_the_usual_change_once_enough_are_measured(
    service, tmp_path: Path
) -> None:
    for n in range(19):
        await service.db.set_loudness(f"s{n}", -8.0, 0.0)
    await service.db.set_loudness("silent", None, None)
    meter = await _meter(service, tmp_path, ffmpeg="ffmpeg")
    assert meter.gain_for("s0") == -6.0
    assert meter.gain_for("unknown") is None, "19 songs are too few to guess from"

    await service.db.set_loudness("s19", -20.0, -10.0)
    await meter.load()
    assert meter.gain_for("unknown") == -6.0
    assert meter.gain_for("silent") == -6.0


async def test_a_songs_own_replay_gain_beats_the_usual_change(
    client, app, make_service, tmp_path: Path
) -> None:
    service = await make_service()
    for n in range(20):
        await service.db.set_loudness(f"other{n}", -8.0, 0.0)
    meter = await _meter(service, tmp_path, ffmpeg="ffmpeg")
    meter.measure_library = lambda *args: None
    service = await make_service(loudness=meter)
    service.navidrome.songs[SONG]["replayGain"] = {"trackGain": 2.0, "trackPeak": 0.5}
    app.state.service = service
    auth = await login(client)

    album = await _ok(client, auth, "GET", "/albums/al-00")
    gains = {t["id"]: t["gain_db"] for t in album["tracks"]}

    assert gains[SONG] == gain_from_tags({"trackGain": 2.0, "trackPeak": 0.5})
    assert gains[song_id(0, 2)] == -6.0


async def test_the_library_is_measured_in_the_background(
    client, app, make_service, tmp_path: Path, upstream: FakeUpstream, monkeypatch
) -> None:
    service = await make_service()
    meter = await _meter(service, tmp_path, ffmpeg="ffmpeg")

    async def _measure(path: Path):
        assert path.read_bytes() == upstream.audio
        return -8.0, 0.0

    monkeypatch.setattr(meter, "_measure", _measure)
    service = await make_service(loudness=meter)
    meter.db = service.db  # One connection, as in a running server. Two would lock each other out
    app.state.service = service
    auth = await login(client)

    await _ok(client, auth, "GET", "/home")
    await meter._library_run

    assert set(service.navidrome.songs) <= set(await service.db.get_loudness())
    assert all(r.url.params["format"] == "raw" for r in upstream.seen("stream.view"))
    assert list((tmp_path / "work").iterdir()) == [], "nothing is left on disk"
    mix = await _ok(client, auth, "GET", "/mixes/supermix", params={"refresh": True})
    assert {t["gain_db"] for t in mix["tracks"]} == {-6.0}
    assert "loudness" in (await client.get("/api/v1/capabilities")).json()["features"]


async def test_measuring_gives_up_after_repeated_failures(service, tmp_path: Path) -> None:
    meter = await _meter(service, tmp_path, ffmpeg="ffmpeg")
    tried: list[str] = []

    async def _fetch(song: str, path: Path) -> bool:
        tried.append(song)
        if song == "3":
            return False  # Not audio: skipped, and it breaks the run of failures
        raise OSError("no")

    meter.measure_library([str(n) for n in range(20)], _fetch)
    await meter._library_run

    assert tried == [str(n) for n in range(9)]
    await meter.aclose()


async def test_a_failed_download_is_logged_without_the_sign_in_details(
    client, app, make_service, tmp_path: Path, upstream: FakeUpstream, caplog
) -> None:
    service = await make_service()
    service = await make_service(loudness=await _meter(service, tmp_path, ffmpeg="ffmpeg"))
    app.state.service = service
    auth = await login(client)
    upstream.answer = lambda request: httpx.Response(500, text="boom")

    with caplog.at_level(logging.DEBUG, logger="cadence"):
        await _ok(client, auth, "GET", "/home")
        await service.loudness._library_run

    messages = [r.getMessage() for r in caplog.records]
    assert any("Could not measure" in m for m in messages)
    for request in upstream.seen("stream.view"):
        for name in ("t", "s"):
            secret = request.url.params[name]
            assert not [m for m in messages if secret in m], name


@pytest.mark.parametrize(("code", "found"), [(0, (-9.3, -0.2)), (1, None)])
async def test_a_measurement_only_counts_when_ffmpeg_succeeded(
    service, tmp_path: Path, monkeypatch, code: int, found
) -> None:
    class _Process:
        returncode = code

        async def communicate(self):
            return None, _SUMMARY.format(loudness="-9.3", peak="-0.2").encode()

    async def _start(*command, **kwargs):
        return _Process()

    monkeypatch.setattr(loudness_module.asyncio, "create_subprocess_exec", _start)
    meter = await _meter(service, tmp_path, ffmpeg="ffmpeg")
    assert await meter._measure(tmp_path / "song") == found


@pytest.mark.skipif(FFMPEG is None, reason="ffmpeg is not installed")
async def test_a_real_file_is_measured_with_ffmpeg(service, tmp_path: Path, audio_samples) -> None:
    meter = await _meter(service, tmp_path, ffmpeg=FFMPEG)
    meter.measure_soon("tone", audio_samples[".flac"])
    await asyncio.gather(*meter._single_runs)
    loudness, peak = (await service.db.get_loudness())["tone"]
    assert -40 < loudness < 0 and peak is not None
    assert meter.gain_for("tone") == level_change(loudness, peak)


async def test_a_new_song_is_measured_when_it_is_first_fetched(
    client, app, make_service, tmp_path: Path, monkeypatch
) -> None:
    service = await make_service()
    meter = await _meter(service, tmp_path, ffmpeg="ffmpeg")

    async def _measure(path: Path):
        return -20.0, -10.0

    monkeypatch.setattr(meter, "_measure", _measure)
    meter.measure_library = lambda *args: None
    app.state.service = service = await make_service(loudness=meter)
    auth = await login(client)
    track = await _discovery(service)

    await client.get(f"/api/v1/stream/{track.id}", headers=auth)
    await asyncio.gather(*meter._single_runs)

    assert meter.gain_for(track.id) == 6.0


def test_song_details_from_navidrome_are_mapped() -> None:
    track = NavidromeClient.song_to_dto(
        {"id": "7", "playCount": 0, "replayGain": {}, "starred": "2026-01-01T00:00:00Z"}
    )
    assert (track.title, track.artist) == ("Untitled", "Unknown Artist")
    assert track.play_count is None and track.gain_db is None and track.is_starred
    assert track.artwork_url == "/api/v1/artwork/7"


async def test_capabilities_describe_the_server(client) -> None:
    body = (await client.get("/api/v1/capabilities")).json()
    assert body["provider"] == "command"
    assert body["full_discovery_streaming"] and body["save_to_library_enabled"]
    assert body["library_delete_enabled"] is True
    assert {"likes", "artist_songs"} <= set(body["features"])


@pytest.mark.parametrize("path", ["/health", "/api/health"])
async def test_health_says_whether_navidrome_answers(client, service, path) -> None:
    assert (await client.get(path)).json()["navidrome_reachable"] is True
    service.navidrome.offline = True
    body = (await client.get(path)).json()
    assert (body["status"], body["navidrome_reachable"]) == ("ok", False)


async def test_nothing_runs_on_after_the_service_closes(client, auth, service, provider) -> None:
    provider.gate = asyncio.Event()
    track = await _discovery(service)
    await client.post("/api/v1/stream/prefetch", json={"track_ids": [track.id]}, headers=auth)
    await client.get("/api/v1/home", headers=auth)

    await asyncio.wait_for(service.aclose(), 2)

    assert provider.closed
    await settle(service)


# Reading what the catalog sends


def test_timed_lyrics_are_read_line_by_line() -> None:
    text = "[ar:Someone]\n[00:01.5] one\n[01:02:25] two\n[00:03] three\n[00:04.000]\nplain"
    lines = ExternalCatalogClient.parse_lrc(text)
    assert [(line.time_ms, line.text) for line in lines] == [
        (1500, "one"),
        (62250, "two"),
        (3000, "three"),
    ]


@pytest.mark.parametrize(
    ("raw", "shown"),
    [
        ('AHOO (From the documentary "Reines")', "AHOO"),
        ('Track (From the Motion Picture "Dune")', "Track"),
        ("Song (Official Music Video)", "Song"),
        ("Song (feat. Zaho)", "Song (feat. Zaho)"),
        ("Song (Remix)", "Song (Remix)"),
        ("Song - Live", "Song - Live"),
    ],
)
def test_promotional_tags_leave_the_title_but_musical_ones_stay(raw: str, shown: str) -> None:
    assert clean_display_title(raw) == shown
