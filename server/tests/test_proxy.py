"""The /rest proxy: other Subsonic apps talk to Navidrome through Cadence."""

import hashlib
from urllib.parse import urlencode

import httpx
import pytest
from conftest import FakeUpstream, song_id

from cadence.services import CadenceService

SONG = song_id(5, 4)


def signed(**extra: str) -> dict[str, str]:
    """The sign-in parameters a Subsonic app puts on every request."""
    salt = "abc123"
    token = hashlib.md5(f"secret123{salt}".encode()).hexdigest()
    return {"u": "tester", "t": token, "s": salt, "v": "1.16.1", "c": "app", "f": "json", **extra}


async def _starred(client, auth) -> bool:
    album = (await client.get("/api/v1/albums/al-05", headers=auth)).json()
    return next(t["is_starred"] for t in album["tracks"] if t["id"] == SONG)


async def _raw(app, raw_path: str, path: str) -> int:
    """Send a path exactly as given. An HTTP client would tidy it up first."""
    sent: list[dict] = []
    scope = {
        "type": "http",
        "asgi": {"version": "3.0"},
        "http_version": "1.1",
        "method": "GET",
        "scheme": "http",
        "path": path,
        "raw_path": raw_path.encode(),
        "root_path": "",
        "query_string": b"",
        "headers": [(b"host", b"cadence.test")],
        "client": ("127.0.0.1", 1),
        "server": ("cadence.test", 80),
    }

    async def receive() -> dict:
        return {"type": "http.request", "body": b"", "more_body": False}

    async def send(message: dict) -> None:
        sent.append(message)

    await app(scope, receive, send)
    return sent[0]["status"]


async def test_a_request_is_passed_on_and_its_answer_returned(
    client, upstream: FakeUpstream
) -> None:
    answer = await client.get("/rest/ping.view", params=signed())

    assert answer.status_code == 200
    assert answer.json()["subsonic-response"]["status"] == "ok"
    [asked] = upstream.requests
    assert str(asked.url).startswith("http://navidrome.test:4533/rest/ping.view?")
    assert dict(asked.url.params) == signed()
    assert asked.headers["accept-encoding"] == "identity"
    assert asked.headers["host"] == "navidrome.test:4533"
    assert answer.headers["x-content-type-options"] == "nosniff"


async def test_repeated_parameters_all_arrive_in_order(client, service: CadenceService) -> None:
    query = [*signed().items(), ("name", "Trip"), ("songId", "s00-2"), ("songId", "s00-1")]
    answer = await client.get("/rest/createPlaylist.view", params=query)

    playlist = answer.json()["subsonic-response"]["playlist"]
    assert service.navidrome.playlists[playlist["id"]]["song_ids"] == ["s00-2", "s00-1"]


async def test_a_form_post_is_passed_on_whole(
    client, service: CadenceService, upstream: FakeUpstream
) -> None:
    form = [*signed().items(), ("name", "Trip"), ("songId", "s00-2"), ("songId", "s00-1")]
    answer = await client.post(
        "/rest/createPlaylist.view",
        content=urlencode(form),
        headers={"content-type": "application/x-www-form-urlencoded"},
    )

    assert answer.json()["subsonic-response"]["status"] == "ok"
    [asked] = upstream.requests
    assert asked.method == "POST" and asked.url.query == b""
    assert asked.content.decode() == urlencode(form)
    assert service.navidrome.playlists["pl-new-5"]["song_ids"] == ["s00-2", "s00-1"]


@pytest.mark.parametrize(
    "text",
    ["Été indien", "a & b = c", "100% + 1", "semi;colon?#", "عربى 日本語", "trailing space "],
)
async def test_every_value_arrives_as_it_was_sent(
    client, upstream: FakeUpstream, text: str
) -> None:
    await client.get("/rest/search3.view", params=signed(query=text))
    assert upstream.requests[0].url.params["query"] == text


async def test_audio_keeps_its_range_and_headers(client, upstream: FakeUpstream) -> None:
    answer = await client.get(
        "/rest/stream.view", params=signed(id=SONG), headers={"Range": "bytes=10-19"}
    )
    assert answer.status_code == 206
    assert answer.content == upstream.audio[10:20]
    assert answer.headers["content-range"] == f"bytes 10-19/{len(upstream.audio)}"
    assert answer.headers["content-length"] == "10"


async def test_an_error_from_navidrome_is_passed_on_as_it_is(
    client, upstream: FakeUpstream
) -> None:
    upstream.answer = lambda request: httpx.Response(
        418, text="short and stout", headers={"x-kind": "teapot", "connection": "close"}
    )
    answer = await client.get("/rest/ping.view", params=signed())
    assert (answer.status_code, answer.text) == (418, "short and stout")
    assert answer.headers["x-kind"] == "teapot"
    assert "connection" not in answer.headers


async def test_a_compression_header_is_not_repeated_over_unpacked_content(
    client, upstream: FakeUpstream
) -> None:
    import gzip

    body = gzip.compress(b'{"ok": true}' * 20)
    upstream.answer = lambda request: httpx.Response(
        200,
        stream=httpx.ByteStream(body),
        headers={"content-encoding": "gzip", "content-length": str(len(body))},
    )
    answer = await client.get("/rest/ping.view", params=signed())
    assert answer.content == b'{"ok": true}' * 20
    assert "content-encoding" not in answer.headers
    assert "content-length" not in answer.headers


@pytest.mark.parametrize("endpoint", ["ping.view", "star.view"])
async def test_navidrome_being_down_is_a_503(client, service, endpoint: str) -> None:
    service.navidrome.offline = True
    answer = await client.get(f"/rest/{endpoint}", params=signed(id=SONG))
    assert answer.status_code == 503
    assert answer.json()["code"] == "library_offline"


@pytest.mark.parametrize(
    "path",
    [
        "%2e%2e/api/user",
        "%2E%2E%2Fapi%2Fuser",
        "getCoverArt.view/%2e%2e/%2e%2e/api",
        "..%2fauth/login",
        "%252e%252e/api/user",
        "%252e%252e%252fapi",
        "..%5capi",
        "ping.view%3fu=x",
        "ping.view%23x",
        "ping.view%00",
        "ping.view%0d%0aX-Evil:1",
        "",
        "%2f",
    ],
)
async def test_path_tricks_are_refused(client, upstream: FakeUpstream, path: str) -> None:
    answer = await client.get(f"/rest/{path}")
    # A line break doesn't even match the route
    assert answer.status_code == (404 if "%0a" in path else 400), path
    assert upstream.requests == []


@pytest.mark.parametrize("path", ["/rest/../api/user", "/rest/a/../../api"])
async def test_literal_dot_segments_are_refused(app, upstream: FakeUpstream, path: str) -> None:
    assert await _raw(app, path, path) == 400
    assert upstream.requests == []


# What the mixes need to hear about


@pytest.mark.parametrize("how", ["get", "form"])
async def test_a_like_through_the_proxy_shows_up_at_once(client, auth, how: str) -> None:
    assert not await _starred(client, auth)

    if how == "get":
        await client.get("/rest/star.view", params=signed(id=SONG))
    else:
        await client.post(
            "/rest/star",
            content=urlencode(signed(id=SONG)),
            headers={"content-type": "application/x-www-form-urlencoded"},
        )

    assert await _starred(client, auth)


async def test_an_album_liked_in_another_app_is_in_the_likes(client, auth) -> None:
    async def _albums() -> list[dict]:
        return (await client.get("/api/v1/library/likes", headers=auth)).json()["albums"]

    assert await _albums() == []
    await client.get("/rest/star.view", params=signed(albumId="al-05"))

    [card] = await _albums()
    assert (card["id"], card["in_library"]) == ("al-05", True) and card["liked_at"]
    assert (await client.get("/api/v1/albums/al-05", headers=auth)).json()["is_starred"]

    await client.get("/rest/unstar.view", params=signed(albumId="al-05"))
    assert await _albums() == []


async def test_a_refused_change_does_not_reload_the_library(client, auth, service) -> None:
    await _starred(client, auth)
    reads = len(service.navidrome.called("search3"))
    wrong = {**signed(id=SONG), "t": "0" * 32}

    answer = await client.get("/rest/star.view", params=wrong)

    assert answer.json()["subsonic-response"]["error"]["code"] == 40
    await _starred(client, auth)
    assert len(service.navidrome.called("search3")) == reads


async def test_a_cadence_sign_in_and_trusted_headers_stay_here(
    client, upstream: FakeUpstream
) -> None:
    await client.get(
        "/rest/ping.view",
        params=signed(),
        headers={
            "Authorization": "Bearer cadence-session",
            "X-Cadence-Token": "cadence-session",
            "Cookie": "session=1",
            "Remote-User": "admin",
            "User-Agent": "Player/1",
        },
    )
    sent = upstream.requests[-1].headers
    assert sent["user-agent"] == "Player/1"
    assert not {"authorization", "x-cadence-token", "cookie", "remote-user"} & set(sent)
