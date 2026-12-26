"""Who may see what, and what must never be written down."""

import io
import logging
import re
from collections.abc import Iterator
from typing import Any
from urllib.parse import quote

import httpx
import pytest
from conftest import (
    OTHER,
    SECRET_KEY,
    TESTER,
    Clock,
    as_json,
    catalog_track,
    history,
    make_settings,
    song_id,
)
from uvicorn.protocols.utils import get_path_with_query_string

from cadence.auth import (
    seal_password,
    sign_session_token,
    unseal_password,
    verify_session_token,
)
from cadence.clients.catalog import normalize_key
from cadence.logs import AccessLogFilter, install_access_log_filter, redact_url
from cadence.services import CadenceService
from cadence.tools import call_tool

# Every route asks who is there

_OPEN_TO_ALL = {("GET", "/api/v1/capabilities"), ("POST", "/api/v1/auth/login")}


def _routes(routes: list, prefix: str = "") -> Iterator[tuple[str, str]]:
    """Every (method, path) the application serves, however the routers are nested."""
    for route in routes:
        if inner := getattr(route, "original_router", None):
            yield from _routes(inner.routes, prefix + route.include_context.prefix)
        else:
            for method in sorted(getattr(route, "methods", None) or ()):
                if method != "HEAD":
                    yield method, prefix + route.path


def _address(path: str) -> str:
    return re.sub(r"\{[^}]+\}", "x", path)


@pytest.mark.filterwarnings("ignore:Duplicate Operation ID")
async def test_every_api_route_needs_a_sign_in(client, app) -> None:
    routes = [(m, p) for m, p in _routes(app.routes) if p.startswith("/api/v1")]
    documented = {
        (method.upper(), path)
        for path, methods in app.openapi()["paths"].items()
        for method in methods
        if path.startswith("/api/v1")
    }
    assert set(routes) >= documented and len(documented) > 30, "no route may be missed"

    for method, path in routes:
        if (method, path) in _OPEN_TO_ALL:
            continue
        answer = await client.request(method, _address(path))
        assert answer.status_code == 401, f"{method} {path} answered {answer.status_code}"


def _bad_tokens(good: str) -> dict[str, str]:
    session, signature = good.split(".")
    flipped = signature[:-1] + ("0" if signature[-1] != "0" else "1")
    return {
        "tampered signature": f"{session}.{flipped}",
        "tampered session": f"x{session[1:]}.{signature}",
        "another server's key": sign_session_token("another-key" * 4, session),
        "signed but never issued": sign_session_token(SECRET_KEY, "never-issued"),
        "no signature": session,
        "empty signature": f"{session}.",
        "not ascii": f"{session}.sïgnature",
        "nonsense": "x.y.z",
    }


@pytest.mark.parametrize("problem", sorted(_bad_tokens("a.0")))
async def test_a_bad_token_is_refused(client, auth, problem: str) -> None:
    good = auth["Authorization"].removeprefix("Bearer ")
    bad = _bad_tokens(good)[problem]
    path = "/api/v1/stats"

    by_header = await client.get(path, headers={"Authorization": f"Bearer {bad}".encode()})
    by_query = await client.get(path, params={"token": bad})

    assert (by_header.status_code, by_query.status_code) == (401, 401)


@pytest.mark.parametrize("header", ["Basic dXNlcjpwYXNz", "Bearer", "Bearer    ", "token abc", ""])
async def test_other_kinds_of_authorisation_are_refused(client, header: str) -> None:
    answer = await client.get("/api/v1/stats", headers={"Authorization": header})
    assert answer.status_code == 401


async def test_the_word_bearer_may_be_written_either_way(client, auth) -> None:
    token = auth["Authorization"].removeprefix("Bearer ")
    for scheme in ("bearer", "BEARER"):
        answer = await client.get("/api/v1/stats", headers={"Authorization": f"{scheme} {token}"})
        assert answer.status_code == 200, scheme


async def test_a_token_stops_working_when_it_expires(client, auth, clock: Clock) -> None:
    assert (await client.get("/api/v1/stats", headers=auth)).status_code == 200
    clock.advance(days=30, seconds=1)
    answer = await client.get("/api/v1/stats", headers=auth)
    assert answer.status_code == 401
    assert answer.json()["detail"] == "Session expired or unknown"


async def test_a_token_from_before_the_key_changed_is_refused(client, app, auth, tmp_path) -> None:
    app.state.settings = make_settings(tmp_path, CADENCE_SECRET_KEY="a-new-key-" * 4)
    assert (await client.get("/api/v1/stats", headers=auth)).status_code == 401


# Signing in


async def _login(client, username: str, password: str) -> httpx.Response:
    return await client.post(
        "/api/v1/auth/login", json={"username": username, "password": password}
    )


async def test_signing_in_checks_the_password_with_navidrome(client, service) -> None:
    good = await _login(client, "tester", "secret123")
    assert good.status_code == 200
    assert good.json()["username"] == "tester"
    assert "secret123" not in good.text

    for username, password in (("tester", "wrong"), ("nobody", "secret123")):
        assert (await _login(client, username, password)).status_code == 401

    service.navidrome.offline = True
    assert (await _login(client, "tester", "secret123")).status_code == 503


async def test_the_password_is_not_stored_as_it_is(client, auth, service: CadenceService) -> None:
    async with service.db.conn.execute("SELECT * FROM auth_sessions") as cursor:
        [row] = await cursor.fetchall()
    assert "secret123" not in str(dict(row))
    assert unseal_password(SECRET_KEY, row["secret_blob"]) == "secret123"
    for path in service.db.db_path.parent.glob("cadence.db*"):
        assert b"secret123" not in path.read_bytes()


def test_a_sealed_password_only_opens_with_its_key() -> None:
    blob = seal_password(SECRET_KEY, "pässword 密码")
    assert unseal_password(SECRET_KEY, blob) == "pässword 密码"
    assert seal_password(SECRET_KEY, "pässword 密码") != blob
    with pytest.raises(ValueError):
        unseal_password("another-key" * 4, blob)
    with pytest.raises(ValueError):
        unseal_password(SECRET_KEY, blob[:-4] + ("AAAA" if blob[-4:] != "AAAA" else "BBBB"))
    for broken in ("", "aGVsbG8="):
        with pytest.raises(ValueError):
            unseal_password(SECRET_KEY, broken)


def test_a_signed_token_names_its_session() -> None:
    token = sign_session_token(SECRET_KEY, "session-1")
    assert verify_session_token(SECRET_KEY, token) == "session-1"
    assert verify_session_token("another-key" * 4, token) is None
    assert verify_session_token(SECRET_KEY, "no-dot") is None
    assert verify_session_token(SECRET_KEY, "session-1.é") is None


# One listener never sees another's


async def test_listening_stays_with_its_listener(
    client, auth, other_auth, service: CadenceService
) -> None:
    await history(service, who=TESTER)

    async def get(path: str) -> Any:
        answer = await client.get(f"/api/v1{path}", headers=other_auth)
        assert answer.status_code == 200, answer.text
        return answer.json()

    assert (await get("/stats"))["plays"] == 0
    assert (await get("/stats?range=all"))["top_tracks"] == []
    assert (await get("/insights"))["total_plays_7d"] == 0
    assert (await get("/home"))["worth_saving"] == []
    assert await service.history(OTHER) == []
    assert "Lantern Fields" not in str(await get("/search/home"))


async def test_what_is_playing_stays_with_its_listener(client, auth, other_auth, service) -> None:
    state = {
        "device_id": "d",
        "device_name": "Tester's phone",
        "queue": [as_json(service.navidrome.track(song_id(0, 1)))],
        "index": 0,
        "updated_at": 5,
    }
    await client.put("/api/v1/playback/state", json=state, headers=auth)
    answer = await client.get("/api/v1/playback/state", headers=other_auth)
    assert answer.json() == {"state": None}


async def test_hidden_music_stays_with_its_listener(client, auth, other_auth) -> None:
    body = {"kind": "artist", "artist": "Elio Varga"}
    await client.post("/api/v1/feedback", json=body, headers=auth)

    assert (await client.get("/api/v1/feedback", headers=other_auth)).json() == {"items": []}
    await client.delete("/api/v1/feedback/artist", params={"key": "elio varga"}, headers=other_auth)
    mine = (await client.get("/api/v1/feedback", headers=auth)).json()
    assert [i["label"] for i in mine["items"]] == ["Elio Varga"]


async def test_searches_stay_with_their_listener(client, auth, other_auth) -> None:
    await client.post("/api/v1/search/history", json={"query": "private"}, headers=auth)

    theirs = await client.get("/api/v1/search/home", headers=other_auth)
    assert theirs.json()["recent_searches"] == []
    wiped = await client.delete("/api/v1/search/history", headers=other_auth)
    assert wiped.json() == {"deleted": 0}
    mine = await client.get("/api/v1/search/home", headers=auth)
    assert [r["title"] for r in mine.json()["recent_searches"]] == ["private"]


async def test_a_radio_session_only_works_for_its_owner(client, auth, other_auth) -> None:
    started = await client.post(
        "/api/v1/radio/start", json={"seed_artist": "Elio Varga"}, headers=auth
    )
    session = started.json()["session_id"]

    theirs = await client.post(
        "/api/v1/radio/next", json={"session_id": session}, headers=other_auth
    )

    assert theirs.json()["session_id"] != session
    assert theirs.json()["seed_label"] == "Your Radio"
    mine = await client.post("/api/v1/radio/next", json={"session_id": session}, headers=auth)
    assert mine.json()["seed_label"] == "Elio Varga Radio"


async def test_mixes_built_for_one_listener_are_not_shown_to_another(
    client, auth, other_auth, service
) -> None:
    await history(service, who=TESTER)
    mine = (await client.get("/api/v1/mixes/replay-mix", headers=auth)).json()
    theirs = (await client.get("/api/v1/mixes/replay-mix", headers=other_auth)).json()
    assert "Lantern Fields" in str(mine)
    assert "Lantern Fields" not in str(theirs)


async def test_songs_one_listener_was_offered_are_not_listed_to_another(service) -> None:
    offered = catalog_track("Amber Vessel", "Private Find")
    await service.db.upsert_discovery_tracks([offered])
    await service.db.record_impressions("tester", [normalize_key(offered.artist, offered.title)])

    async def listed(who) -> list[str]:
        found = await call_tool(service, who, "cadence_discovery_recent", {})
        return [t["title"] for t in found["tracks"]]

    assert await listed(TESTER) == ["Private Find"]
    assert await listed(OTHER) == []


# Nothing secret reaches the log

_SECRET = "Zq7-very-secret-value"


@pytest.mark.parametrize(
    "query",
    [
        "token={s}",
        "size=600&token={s}",
        "token={s}&size=600",
        "u={s}&t={s}&s={s}&v=1.16.1&c=app",
        "v=1.16.1&c=app&s={s}&t={s}&u={s}",
        "p={s}",
        "u=me&p=enc:{s}",
        "apiKey={s}",
        "password={s}",
        "TOKEN={s}",
        "%74oken={s}",
        "tok%65n={s}",
        "%74={s}&%73={s}&%70={s}&%75={s}",
        "id=1&%54oken={s}",
        "token={encoded}",
        "token={s}&token={s}",
    ],
)
def test_sign_in_details_never_reach_the_access_log(query: str) -> None:
    query = query.format(s=_SECRET, encoded=quote(_SECRET, safe="").replace("-", "%2D"))
    path = get_path_with_query_string(
        {"path": "/rest/stream.view", "query_string": query.encode(), "root_path": ""}
    )
    record = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        '%s - "%s %s HTTP/%s" %d',
        ("10.0.0.9:5000", "GET", path, "1.1", 200),
        None,
    )

    assert AccessLogFilter().filter(record)

    line = record.getMessage()
    assert "secret" not in line and "***" in line


def test_everything_else_in_the_address_stays_readable() -> None:
    path = "/rest/search3.view?query=tokens&songCount=5&ts=1&c=app&u=me&nope"
    assert redact_url(path) == "/rest/search3.view?query=tokens&songCount=5&ts=1&c=app&u=***&nope"
    assert redact_url("/api/v1/home") == "/api/v1/home"


@pytest.mark.parametrize(
    ("path", "status", "kept"),
    [
        ("/health", 200, False),
        ("/api/health?x=1", 200, False),
        ("/health", 503, True),
        ("/api/v1/home", 200, True),
    ],
)
def test_healthy_health_checks_stay_out_of_the_log(path: str, status: int, kept: bool) -> None:
    record = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        "%s %s %s %s %d",
        ("c", "GET", path, "1.1", status),
        None,
    )
    assert AccessLogFilter().filter(record) is kept


def test_other_log_records_pass_through() -> None:
    record = logging.LogRecord("x", logging.INFO, "", 0, "started %s", ("now",), None)
    assert AccessLogFilter().filter(record)
    assert record.getMessage() == "started now"


async def test_the_installed_filter_covers_uvicorn_and_quiets_httpx() -> None:
    access, library = logging.getLogger("uvicorn.access"), logging.getLogger("httpx")
    before = list(access.filters), library.level
    access.filters.clear()
    library.setLevel(logging.NOTSET)
    stream = io.StringIO()
    handler = logging.StreamHandler(stream)
    access.addHandler(handler)
    level = access.level
    access.setLevel(logging.INFO)
    try:
        install_access_log_filter()
        install_access_log_filter()
        assert len(access.filters) == 1
        access.info('%s - "%s %s HTTP/%s" %d', "c", "GET", f"/rest/ping?t={_SECRET}", "1.1", 200)
        assert _SECRET not in stream.getvalue() and "t=***" in stream.getvalue()
        assert not library.isEnabledFor(logging.INFO), "httpx logs whole addresses at INFO"
    finally:
        access.removeHandler(handler)
        access.filters[:] = before[0]
        access.setLevel(level)
        library.setLevel(before[1])


async def test_failures_behind_a_signed_address_log_no_secret(
    client, auth, service, upstream, caplog
) -> None:
    def _fail(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("slow", request=request)

    upstream.answer = _fail
    with caplog.at_level(logging.DEBUG, logger="cadence"):
        for path in (f"/api/v1/stream/{song_id(0, 1)}", "/api/v1/artwork/al-00"):
            assert (await client.get(path, headers=auth)).status_code == 503

    signed = [r.url.params for r in upstream.requests]
    text = caplog.text
    assert signed and not [p for p in signed if p["t"] in text or p["s"] in text]


# The server's own web face


async def test_browsers_may_read_the_audio_headers(client, auth) -> None:
    preflight = await client.options(
        "/api/v1/home",
        headers={
            "Origin": "https://player.example",
            "Access-Control-Request-Method": "GET",
            "Access-Control-Request-Headers": "authorization",
        },
    )
    assert preflight.status_code == 200
    assert preflight.headers["access-control-allow-origin"] == "*"
    assert "access-control-allow-credentials" not in preflight.headers

    answer = await client.get(
        f"/api/v1/stream/{song_id(0, 1)}",
        headers={**auth, "Origin": "https://player.example"},
    )
    exposed = answer.headers["access-control-expose-headers"]
    for name in ("Content-Range", "Accept-Ranges", "Content-Length", "X-Cadence-Preview"):
        assert name in exposed
    assert answer.headers["x-content-type-options"] == "nosniff"
