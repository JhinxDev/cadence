"""Sending audio to players: finished files, passed-on streams, ranges and honest errors."""

import asyncio

import httpx
import pytest
from conftest import (
    FakeProvider,
    FakeUpstream,
    catalog_track,
    login,
    settle,
    song_id,
)

from cadence.providers.preview import PreviewAudioProvider
from cadence.services import CadenceService

SONG = song_id(0, 1)


async def _discovery(service: CadenceService, title: str = "Kite String", **extra):
    track = catalog_track("Amber Vessel", title, **extra)
    await service.db.upsert_discovery_tracks([track])
    return track


async def _stream(client, auth, track_id: str, byte_range: str = "", **params) -> httpx.Response:
    headers = {**auth, **({"Range": byte_range} if byte_range else {})}
    return await client.get(f"/api/v1/stream/{track_id}", params=params, headers=headers)


def _unavailable(answer: httpx.Response) -> None:
    assert answer.status_code == 404
    assert answer.json() == {
        "detail": "This track isn't available right now.",
        "code": "track_unavailable",
    }


# Ranges, for a file on disk and for a stream passed on from Navidrome


@pytest.fixture(params=["library", "discovery"])
async def playable(request, service, provider: FakeProvider):
    """An id that streams, and the bytes it should give."""
    data = provider.sample.read_bytes()
    if request.param == "library":
        return SONG, data
    return (await _discovery(service)).id, data


@pytest.mark.parametrize(
    ("byte_range", "start", "end"),
    [
        ("bytes=0-99", 0, 100),
        ("bytes=100-299", 100, 300),
        ("bytes=-50", -50, None),
        ("bytes=200-", 200, None),
        ("bytes=10-999999999", 10, None),
    ],
)
async def test_a_part_of_the_audio_can_be_asked_for(
    client, auth, playable, byte_range, start, end
) -> None:
    track_id, data = playable
    answer = await _stream(client, auth, track_id, byte_range)

    part = data[start:end]
    first = start % len(data)
    assert answer.status_code == 206
    assert answer.content == part
    assert answer.headers["content-range"] == f"bytes {first}-{first + len(part) - 1}/{len(data)}"
    assert int(answer.headers["content-length"]) == len(part)
    assert answer.headers["content-type"] == "audio/mpeg"


async def test_the_whole_song_without_a_range(client, auth, playable) -> None:
    track_id, data = playable
    answer = await _stream(client, auth, track_id)
    assert answer.status_code == 200
    assert answer.content == data
    assert answer.headers["accept-ranges"] == "bytes"
    assert int(answer.headers["content-length"]) == len(data)
    assert "x-cadence-preview" not in answer.headers


async def test_a_range_past_the_end_is_refused_with_the_size(client, auth, playable) -> None:
    track_id, data = playable
    answer = await _stream(client, auth, track_id, f"bytes={len(data) + 10}-")
    assert answer.status_code == 416
    assert answer.headers["content-range"].endswith(f"*/{len(data)}")


# Library songs


async def test_a_library_stream_asks_navidrome_for_the_same_part(
    client, auth, upstream: FakeUpstream
) -> None:
    await _stream(client, auth, SONG, "bytes=5-9")
    [asked] = upstream.seen("stream.view")
    assert asked.headers["range"] == "bytes=5-9"
    assert asked.headers["accept-encoding"] == "identity"
    assert asked.url.params["id"] == SONG
    assert asked.url.params["u"] == "tester"
    assert "maxBitRate" not in asked.url.params and "password" not in str(asked.url)
    assert "secret123" not in str(asked.url)


async def test_a_bitrate_limit_is_passed_to_navidrome(client, auth, upstream: FakeUpstream) -> None:
    answer = await _stream(client, auth, SONG, max_bitrate=128)
    assert answer.status_code == 200
    asked = upstream.seen("stream.view")[0].url.params
    assert asked["maxBitRate"] == "128" and asked["format"] == "mp3"


@pytest.mark.parametrize("value", [31, 321, "high"])
async def test_an_impossible_bitrate_is_refused(client, auth, value) -> None:
    assert (await _stream(client, auth, SONG, max_bitrate=value)).status_code == 422


async def test_a_token_in_the_address_works_for_audio_elements(client, auth) -> None:
    token = auth["Authorization"].removeprefix("Bearer ")
    answer = await client.get(f"/api/v1/stream/{SONG}", params={"token": token})
    assert answer.status_code == 200 and answer.content


async def test_a_song_navidrome_doesnt_have_is_unavailable(client, auth) -> None:
    _unavailable(await _stream(client, auth, "no-such-song"))


async def test_navidrome_being_down_is_not_the_songs_fault(client, auth, service) -> None:
    service.navidrome.offline = True
    answer = await _stream(client, auth, SONG)
    assert answer.status_code == 503
    assert answer.json()["code"] == "library_offline"


async def test_a_server_error_from_navidrome_means_offline(
    client, auth, upstream: FakeUpstream
) -> None:
    upstream.answer = lambda request: httpx.Response(500, text="boom")
    answer = await _stream(client, auth, SONG)
    assert answer.status_code == 503 and answer.json()["code"] == "library_offline"


async def test_a_changed_password_asks_to_sign_in_again(client, auth, service) -> None:
    service.navidrome.users["tester"] = "changed"
    answer = await _stream(client, auth, SONG)
    assert answer.status_code == 401
    assert "sign in again" in answer.json()["detail"]


async def test_the_upstream_connection_is_closed_after_sending(
    client, auth, upstream: FakeUpstream
) -> None:
    closed = []

    class _Body(httpx.AsyncByteStream):
        async def __aiter__(self):
            yield b"audio"

        async def aclose(self) -> None:
            closed.append(True)

    upstream.answer = lambda request: httpx.Response(
        200, stream=_Body(), headers={"content-type": "audio/mpeg"}
    )
    assert (await _stream(client, auth, SONG)).content == b"audio"
    assert closed


async def test_a_catalog_song_that_is_owned_streams_from_the_library(
    client, auth, service, provider: FakeProvider, upstream: FakeUpstream
) -> None:
    track = await _discovery(service, navidrome_id=SONG)
    assert (await _stream(client, auth, track.id)).status_code == 200
    assert upstream.seen("stream.view") and provider.resolved == []


# Catalog songs


async def test_a_track_cadence_never_heard_of_is_unavailable(client, auth) -> None:
    answer = await _stream(client, auth, "ext:deezer:123456789")
    assert answer.status_code == 404 and answer.json()["code"] == "track_unavailable"


async def test_a_track_the_provider_cannot_get_is_left_out_for_a_while(
    client, auth, service, provider: FakeProvider
) -> None:
    track = await _discovery(service)
    provider.unavailable.add(track.id)

    _unavailable(await _stream(client, auth, track.id))

    assert await service.db.get_unplayable_ids() == {track.id}


async def test_four_failures_in_a_row_mean_an_outage_and_nothing_is_left_out(
    client, auth, service, provider: FakeProvider
) -> None:
    tracks = [await _discovery(service, f"Song {n}") for n in range(6)]
    provider.unavailable.update(t.id for t in tracks)

    for count, track in enumerate(tracks, start=1):
        _unavailable(await _stream(client, auth, track.id))
        left_out = await service.db.get_unplayable_ids()
        assert len(left_out) == (count if count < 4 else 0)


async def test_one_broken_song_asked_for_repeatedly_is_not_an_outage(
    client, auth, service, provider: FakeProvider
) -> None:
    track = await _discovery(service)
    provider.unavailable.add(track.id)
    for _ in range(6):
        _unavailable(await _stream(client, auth, track.id))
    assert await service.db.get_unplayable_ids() == {track.id}


async def test_a_song_the_provider_could_not_get_is_refused_at_once_for_half_an_hour(
    client, auth, service, provider: FakeProvider
) -> None:
    track = await _discovery(service)
    provider.unavailable.add(track.id)
    _unavailable(await _stream(client, auth, track.id))
    searches = len(provider.resolved)

    _unavailable(await _stream(client, auth, track.id))
    assert len(provider.resolved) == searches, "a second search is silence between two songs"

    provider.unavailable.clear()
    service._refused[track.id] -= 30 * 60
    assert (await _stream(client, auth, track.id)).status_code == 200


async def test_after_an_outage_every_song_is_looked_for_again(
    client, auth, service, provider: FakeProvider
) -> None:
    tracks = [await _discovery(service, f"Song {n}") for n in range(4)]
    provider.unavailable.update(t.id for t in tracks)
    for track in tracks:
        _unavailable(await _stream(client, auth, track.id))
    provider.unavailable.clear()
    for track in tracks:
        assert (await _stream(client, auth, track.id)).status_code == 200


async def test_a_song_that_plays_resets_the_count_and_is_allowed_again(
    client, auth, service, provider: FakeProvider
) -> None:
    tracks = [await _discovery(service, f"Song {n}") for n in range(7)]
    broken = [t.id for t in (*tracks[:3], *tracks[4:])]
    provider.unavailable.update(broken)
    for track in tracks[:3]:
        await _stream(client, auth, track.id)
    assert (await _stream(client, auth, tracks[3].id)).status_code == 200
    for track in tracks[4:]:
        await _stream(client, auth, track.id)
    assert await service.db.get_unplayable_ids() == set(broken)

    provider.unavailable.discard(tracks[0].id)
    service._refused.clear()  # Half an hour later
    assert (await _stream(client, auth, tracks[0].id)).status_code == 200
    assert tracks[0].id not in await service.db.get_unplayable_ids()


async def test_a_broken_provider_is_a_server_problem_not_the_songs(
    client, auth, service, provider: FakeProvider
) -> None:
    track = await _discovery(service)
    provider.broken = True
    answer = await _stream(client, auth, track.id)
    assert answer.status_code == 502
    assert await service.db.get_unplayable_ids() == set()


async def test_an_unplayable_track_leaves_the_mix_at_once(
    client, auth, provider: FakeProvider
) -> None:
    mix = (await client.get("/api/v1/mixes/discover-mix", headers=auth)).json()
    gone = mix["tracks"][-1]["id"]
    provider.unavailable.add(gone)

    _unavailable(await _stream(client, auth, gone))

    again = (await client.get("/api/v1/mixes/discover-mix", headers=auth)).json()
    assert gone not in [t["id"] for t in again["tracks"]]


# Previews


@pytest.fixture
async def previews(client, app, make_service):
    app.state.service = await make_service(provider=PreviewAudioProvider())
    return app.state.service, await login(client)


async def test_a_preview_says_it_is_one(client, previews, upstream: FakeUpstream) -> None:
    service, auth = previews
    track = await _discovery(service)

    answer = await _stream(client, auth, track.id, "bytes=0-9")

    assert answer.status_code == 206 and len(answer.content) == 10
    assert answer.headers["x-cadence-preview"] == "1"
    [fetched] = upstream.seen("dzcdn.net")
    assert "fresh=1" in str(fetched.url), "preview addresses expire, so a new one is asked for"


async def test_audio_is_only_fetched_from_the_catalogs_own_servers(
    client, previews, upstream: FakeUpstream
) -> None:
    service, auth = previews
    track = catalog_track(
        "Amber Vessel", "Elsewhere", preview_url="http://127.0.0.1:8080/admin", deezer_id=None
    )
    await service.db.upsert_discovery_tracks([track])

    answer = await _stream(client, auth, track.id)

    assert answer.status_code == 404
    assert upstream.requests == []


async def test_a_dead_preview_link_is_unavailable(client, previews, upstream: FakeUpstream) -> None:
    service, auth = previews
    track = await _discovery(service)
    upstream.answer = lambda request: httpx.Response(403, text="expired")
    _unavailable(await _stream(client, auth, track.id))


async def test_previews_are_not_fetched_ahead(client, previews) -> None:
    service, auth = previews
    track = await _discovery(service)
    answer = await client.post(
        "/api/v1/stream/prefetch", json={"track_ids": [track.id]}, headers=auth
    )
    assert answer.json() == {"queued": 0}


# Getting ready ahead of time


async def test_prefetch_prepares_the_next_few_catalog_songs(
    client, auth, service, provider: FakeProvider
) -> None:
    tracks = [await _discovery(service, f"Song {n}") for n in range(5)]
    ids = [SONG, "ext:deezer:999", *(t.id for t in tracks)]

    answer = await client.post("/api/v1/stream/prefetch", json={"track_ids": ids}, headers=auth)
    await settle(service)

    assert answer.json() == {"queued": 3}
    assert provider.resolved == [t.id for t in tracks[:3]]

    again = await client.post("/api/v1/stream/prefetch", json={"track_ids": ids}, headers=auth)
    await settle(service)
    assert again.json() == {"queued": 2}, "what is ready isn't fetched twice"


async def test_a_song_already_being_fetched_is_not_queued_again(
    client, auth, service, provider: FakeProvider
) -> None:
    provider.gate = asyncio.Event()
    track = await _discovery(service)
    body = {"track_ids": [track.id]}
    first = await client.post("/api/v1/stream/prefetch", json=body, headers=auth)
    second = await client.post("/api/v1/stream/prefetch", json=body, headers=auth)
    provider.gate.set()
    await settle(service)
    assert (first.json(), second.json()) == ({"queued": 1}, {"queued": 0})


async def test_a_failed_prefetch_is_quiet_and_marks_the_track(
    client, auth, service, provider: FakeProvider
) -> None:
    track = await _discovery(service)
    provider.unavailable.add(track.id)
    await client.post("/api/v1/stream/prefetch", json={"track_ids": [track.id]}, headers=auth)
    await settle(service)
    assert await service.db.get_unplayable_ids() == {track.id}


async def test_starting_a_radio_prepares_its_first_new_songs(
    client, auth, service, provider: FakeProvider
) -> None:
    radio = await client.post(
        "/api/v1/radio/start", json={"mode": "discover", "seed_artist": "Elio Varga"}, headers=auth
    )
    await settle(service)
    assert provider.resolved == [t["id"] for t in radio.json()["tracks"][:3]]
