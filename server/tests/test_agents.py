"""The same features for agents and the terminal: MCP over HTTP, over stdio, and `cadence`."""

import asyncio
import io
import json
import os
import stat
import sys
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

import httpx
import pytest
from conftest import (
    AGENT_KEY,
    CADENCE_URL,
    TESTER,
    FakeCatalogClient,
    ServiceFactory,
    as_json,
    catalog_track,
    login,
    make_settings,
    song_id,
)
from fastapi.testclient import TestClient

from cadence import __version__, cli
from cadence.main import create_app
from cadence.mcp import PROTOCOL_VERSIONS
from cadence.tools import TOOLS, TOOLS_BY_NAME, call_tool


def _message(method: str, params: Any = None, ident: Any = 1) -> dict:
    message = {"jsonrpc": "2.0", "id": ident, "method": method}
    return message if params is None else {**message, "params": params}


def _call(name: str, arguments: Any = None, ident: Any = 1) -> dict:
    return _message("tools/call", {"name": name, "arguments": arguments or {}}, ident)


async def _rpc(client, payload: Any, headers: dict | None = None) -> Any:
    answer = await client.post("/mcp", json=payload, headers=headers or {})
    assert answer.status_code == 200, answer.text
    return answer.json()


async def _tool(client, headers, name: str, arguments: dict | None = None) -> tuple[bool, Any]:
    """(failed, result) of one tool call."""
    result = (await _rpc(client, _call(name, arguments), headers))["result"]
    [content] = result["content"]
    failed = result.get("isError", False)
    return failed, content["text"] if failed else json.loads(content["text"])


# The protocol


@pytest.mark.parametrize(
    ("asked", "given"),
    [*((v, v) for v in PROTOCOL_VERSIONS), ("1999-01-01", PROTOCOL_VERSIONS[0]), (None, None)],
)
async def test_the_protocol_version_is_agreed(client, asked, given) -> None:
    params = {} if asked is None else {"protocolVersion": asked}
    result = (await _rpc(client, _message("initialize", params)))["result"]
    assert result["protocolVersion"] == (given or PROTOCOL_VERSIONS[0])
    assert result["serverInfo"] == {"name": "cadence", "version": __version__}
    assert result["capabilities"] == {"tools": {}}


async def test_listing_the_tools_needs_no_sign_in(client) -> None:
    listed = (await _rpc(client, _message("tools/list")))["result"]["tools"]

    assert [t["name"] for t in listed] == [t.name for t in TOOLS]
    for tool in listed:
        assert tool["description"]
        schema = tool["inputSchema"]
        assert schema["type"] == "object" and schema["additionalProperties"] is False
        assert "anyOf" not in json.dumps(schema)
        assert tool["annotations"]["readOnlyHint"] is not TOOLS_BY_NAME[tool["name"]].writes
        assert tool["annotations"]["destructiveHint"] is False
    assert await _rpc(client, _message("ping")) == {"jsonrpc": "2.0", "id": 1, "result": {}}


@pytest.mark.parametrize(
    ("payload", "code"),
    [
        ({"id": 1, "method": "ping"}, -32600),
        ({"jsonrpc": "1.0", "id": 1, "method": "ping"}, -32600),
        ("ping", -32600),
        (7, -32600),
        (_message("resources/list"), -32601),
        (_message("tools/call", {"name": "cadence_nope"}), -32602),
        (_message("tools/call"), -32602),
        (_message("tools/call", {"name": ["cadence_health"]}), -32602),
        (_message("tools/call", {"name": {"a": 1}}), -32602),
        (_message("tools/call", {"name": "cadence_health", "arguments": [1]}), -32602),
        (_message("tools/call", {"name": "cadence_health", "arguments": "x"}), -32602),
    ],
)
async def test_bad_messages_get_an_error_code(client, payload, code) -> None:
    assert (await _rpc(client, payload))["error"]["code"] == code


async def test_notifications_are_accepted_without_an_answer(client) -> None:
    note = {"jsonrpc": "2.0", "method": "notifications/initialized"}
    for payload in (note, [note, note], []):
        answer = await client.post("/mcp", json=payload)
        assert (answer.status_code, answer.content) == (202, b"")


async def test_a_batch_is_answered_in_order_without_the_notifications(client) -> None:
    note = {"jsonrpc": "2.0", "method": "notifications/initialized"}
    batch = [_message("ping", ident=1), note, _call("cadence_health", ident="two"), 3]
    answers = await _rpc(client, batch)
    assert [a["id"] for a in answers] == [1, "two", None]
    assert answers[2]["error"]["code"] == -32600

    too_many = await client.post("/mcp", json=[_message("ping")] * 51)
    assert too_many.status_code == 400


async def test_other_http_methods(client) -> None:
    assert (await client.get("/mcp")).status_code == 405
    assert (await client.delete("/mcp")).status_code == 204


@pytest.mark.parametrize("body", [b"{oops", b"", b"\xff\xfe"])
async def test_a_body_that_is_not_json_is_refused(client, body: bytes) -> None:
    answer = await client.post("/mcp", content=body, headers={"content-type": "application/json"})
    assert answer.status_code == 400
    assert answer.json()["error"]["code"] == -32700


# Signing in


@pytest.fixture
def keyed(app, tmp_path: Path):
    """A server with its own agent key and account."""

    def _set(**overrides: str) -> None:
        values = {
            "CADENCE_MCP_TOKEN": AGENT_KEY,
            "CADENCE_MCP_USERNAME": "tester",
            "CADENCE_MCP_PASSWORD": "secret123",
            **overrides,
        }
        app.state.settings = make_settings(tmp_path, **values)

    _set()
    return _set


_PRIVATE_TOOLS = [t.name for t in TOOLS if t.name != "cadence_health"]


@pytest.mark.parametrize("name", _PRIVATE_TOOLS)
async def test_every_tool_needs_a_sign_in(client, keyed, service, name: str) -> None:
    """Even though the server has an account of its own configured."""
    for headers in ({}, {"Authorization": "Bearer wrong"}, {"X-Cadence-Token": ""}):
        failed, text = await _tool(client, headers, name)
        assert failed and text.startswith("This needs a valid sign-in."), headers
    assert service.navidrome.calls == []


async def test_health_needs_no_sign_in_and_says_nothing_private(client, keyed) -> None:
    failed, health = await _tool(client, {}, "cadence_health")
    assert not failed and health["status"] == "ok"
    assert "tester" not in json.dumps(health)


@pytest.mark.parametrize("header", ["Authorization", "X-Cadence-Token"])
async def test_the_agent_key_acts_for_the_servers_account(client, keyed, header: str) -> None:
    value = f"Bearer {AGENT_KEY}" if header == "Authorization" else AGENT_KEY
    failed, body = await _tool(client, {header: value}, "cadence_playback_history")
    assert not failed and body["username"] == "tester"


@pytest.mark.parametrize("token", [AGENT_KEY[:-1], AGENT_KEY + "x", AGENT_KEY.upper(), "é" * 30])
async def test_a_wrong_agent_key_is_refused(client, keyed, token: str) -> None:
    headers = {"Authorization": f"Bearer {token}".encode()}
    failed, _ = await _tool(client, headers, "cadence_capabilities")
    assert failed


@pytest.mark.parametrize(
    "overrides",
    [
        {"CADENCE_MCP_TOKEN": "short-key"},
        {"CADENCE_MCP_TOKEN": "x" * 23},
        {"CADENCE_MCP_TOKEN": ""},
        {"CADENCE_MCP_USERNAME": ""},
        {"CADENCE_MCP_PASSWORD": ""},
    ],
)
async def test_a_short_or_half_configured_key_does_nothing(client, keyed, overrides) -> None:
    keyed(**overrides)
    key = overrides.get("CADENCE_MCP_TOKEN", AGENT_KEY)
    failed, _ = await _tool(client, {"X-Cadence-Token": key}, "cadence_capabilities")
    assert failed


async def test_the_agent_key_opens_nothing_on_the_app_api(client, keyed) -> None:
    for headers in ({"Authorization": f"Bearer {AGENT_KEY}"}, {"X-Cadence-Token": AGENT_KEY}):
        assert (await client.get("/api/v1/home", headers=headers)).status_code == 401


# The tools


async def test_every_tool_runs_for_a_signed_in_listener(client, auth, service) -> None:
    new = catalog_track("Amber Vessel", "Kite String")
    await service.db.upsert_discovery_tracks([new])
    calls: dict[str, dict] = {
        "cadence_health": {},
        "cadence_capabilities": {},
        "cadence_home": {"mood": "chill", "local_hour": 9},
        "cadence_list_mixes": {},
        "cadence_get_mix": {"mix_id": "supermix", "mode": "familiar", "style": "upbeat"},
        "cadence_start_radio": {"artist": "Elio Varga", "count": 10},
        "cadence_continue_radio": {"session_id": "filled in below", "count": 5},
        "cadence_search": {"query": "  elio  ", "limit": 5},
        "cadence_search_suggest": {"query": "el"},
        "cadence_releases": {"days": 90},
        "cadence_album": {"album_id": "al-00"},
        "cadence_artist": {"name": "Elio Varga"},
        "cadence_artist_songs": {"name": "Elio Varga"},
        "cadence_listening_pulse": {"local_hour": 22},
        "cadence_stats": {"range": "week"},
        "cadence_worth_saving": {"limit": 3},
        "cadence_playback_history": {"limit": 5, "event_type": "star", "since_hours": 1},
        "cadence_discovery_recent": {"limit": 5},
        "cadence_playback_state": {},
        "cadence_lyrics": {"artist": "Elio Varga", "title": "Wolf Hour", "duration_sec": 200},
        "cadence_star_track": {"track_id": song_id(0, 1)},
        "cadence_save_track": {"track_id": new.id},
        "cadence_star_album": {"album_id": "al-03"},
        "cadence_likes": {},
        "cadence_playlists": {},
        "cadence_create_playlist": {"name": "Agent Mix", "track_ids": [song_id(0, 1)]},
        "cadence_add_to_playlist": {"playlist_id": "pl-chill", "track_ids": [song_id(0, 2)]},
        "cadence_hidden": {},
        "cadence_hide": {"artist": "Amber Tundra"},
        "cadence_unhide": {"kind": "artist", "key": "amber tundra"},
    }
    assert set(calls) == set(TOOLS_BY_NAME), "cover each new tool here"

    results: dict[str, Any] = {}
    for name, arguments in calls.items():
        if name == "cadence_continue_radio":
            arguments["session_id"] = results["cadence_start_radio"]["session_id"]
        failed, result = await _tool(client, auth, name, arguments)
        assert not failed, f"{name}: {result}"
        results[name] = result

    assert results["cadence_home"]["mood"] == "Chill"
    assert results["cadence_list_mixes"]["count"] == len(results["cadence_list_mixes"]["mixes"])
    assert results["cadence_get_mix"]["tracks"]
    assert "mode_tracks" not in results["cadence_start_radio"], "kept short for agents"
    assert len(results["cadence_continue_radio"]["tracks"]) == 5
    assert results["cadence_album"]["title"] == "Cartes postales"
    assert results["cadence_playback_history"]["events"] == []
    assert results["cadence_playback_state"] == {"state": None}
    assert results["cadence_save_track"]["status"] == "saved"
    assert results["cadence_create_playlist"]["added"] == 1
    assert [i["key"] for i in results["cadence_hide"]["items"]] == ["amber tundra"]
    assert results["cadence_unhide"]["items"] == []
    assert service.navidrome.stars == [(song_id(0, 1), True)]
    assert results["cadence_star_album"] == {"album_id": "al-03", "starred": True}
    assert [a["id"] for a in results["cadence_likes"]["albums"]] == ["al-03"]
    assert results["cadence_likes"]["songs"][0]["liked_at"]
    assert results["cadence_artist_songs"]["complete"] is True
    assert results["cadence_artist_songs"]["total"] == len(results["cadence_artist_songs"]["songs"])


async def test_what_is_playing_is_summarised_for_an_agent(client, auth, service) -> None:
    queue = [as_json(service.navidrome.track(song_id(a, 1))) for a in range(12)]
    state = {"device_id": "d", "device_name": "Desk", "queue": queue, "index": 1, "updated_at": 1}
    await client.put("/api/v1/playback/state", json=state, headers=auth)

    _, body = await _tool(client, auth, "cadence_playback_state")

    assert body["state"]["current"]["id"] == song_id(1, 1)
    assert len(body["state"]["up_next"]) == 10 and "queue" not in body["state"]


async def test_a_radio_can_start_from_a_song_or_a_mood(client, auth, service) -> None:
    _, from_song = await _tool(client, auth, "cadence_start_radio", {"track_id": song_id(4, 1)})
    _, from_mood = await _tool(client, auth, "cadence_start_radio", {"mood": "Chill"})
    assert from_song["seed_label"] == "Rust and Roses Radio"
    assert from_mood["seed_label"] == "Chill Radio"

    _, hidden = await _tool(client, auth, "cadence_hide", {"track_id": song_id(4, 1)})
    assert hidden["items"][0]["label"] == "Rust and Roses"


@pytest.mark.parametrize(
    ("name", "arguments", "says"),
    [
        ("cadence_get_mix", {}, "mix_id: Field required"),
        ("cadence_get_mix", {"mix_id": "  "}, "mix_id:"),
        ("cadence_get_mix", {"mix_id": "x", "mode": "loud"}, "mode:"),
        ("cadence_home", {"moood": "Chill"}, "moood: Extra inputs are not permitted"),
        ("cadence_home", {"local_hour": 24}, "local_hour:"),
        ("cadence_search", {"query": "a", "limit": 0}, "limit:"),
        ("cadence_start_radio", {}, "Start a radio from one thing"),
        ("cadence_start_radio", {"artist": "a", "mood": "Chill"}, "one thing"),
        ("cadence_hide", {}, "Give either a track_id or an artist"),
        ("cadence_hide", {"artist": "a", "track_id": "b"}, "either"),
        ("cadence_album", {"album_id": "nope"}, "Album not found"),
        ("cadence_star_track", {"track_id": "nope"}, "Song not found"),
        ("cadence_save_track", {"track_id": "ext:deezer:404"}, "doesn't know this track"),
        ("cadence_create_playlist", {"name": "n", "track_ids": [""]}, "track_ids.0:"),
    ],
)
async def test_mistakes_are_explained(client, auth, name, arguments, says) -> None:
    failed, text = await _tool(client, auth, name, arguments)
    assert failed and says in text, text


async def test_an_unreachable_library_is_explained(client, auth, service) -> None:
    service.navidrome.offline = True
    failed, text = await _tool(client, auth, "cadence_playlists")
    assert failed and text == "Your music library isn't answering right now."


async def test_an_unexpected_failure_keeps_its_details_to_the_log(
    client, auth, service, monkeypatch, caplog
) -> None:
    async def _boom(*args, **kwargs):
        raise ValueError("internal detail /data/cadence.db")

    monkeypatch.setattr(service, "playlists", _boom)
    failed, text = await _tool(client, auth, "cadence_playlists")

    assert failed and "internal detail" not in text
    assert text == "Something went wrong on the server. Its log has more."
    assert "internal detail" in caplog.text


# The terminal, against a real server


class _Bridge(httpx.AsyncBaseTransport):
    """Carries the command line's requests to the server under test, whatever its address."""

    def __init__(self, server: "_Server") -> None:
        self.server = server

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        body = await request.aread()
        return await asyncio.to_thread(self.server.answer, request, body)


class _Server:
    def __init__(self, http: TestClient) -> None:
        self.http = http
        self.requests: list[httpx.Request] = []
        self.pretend: Any = None

    def answer(self, request: httpx.Request, body: bytes) -> httpx.Response:
        self.requests.append(request)
        if request.url.host == "down.example":
            raise httpx.ConnectError("nobody home", request=request)
        if self.pretend is not None:
            return self.pretend(request)
        reply = self.http.request(
            request.method, request.url.path, content=body, headers=dict(request.headers)
        )
        return httpx.Response(reply.status_code, headers=reply.headers, content=reply.content)


@pytest.fixture
def factory(settings, navidrome, provider, upstream) -> ServiceFactory:
    return ServiceFactory(settings, navidrome, FakeCatalogClient(), provider, upstream)


@pytest.fixture
def opener(factory: ServiceFactory):
    @asynccontextmanager
    async def _open(settings):
        service = await factory(settings=settings)
        try:
            yield service
        finally:
            await factory.close(service)

    return _open


@pytest.fixture
def server(settings, opener, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr("cadence.main.open_service", opener)
    with TestClient(create_app(settings)) as http:
        server = _Server(http)

        class _Httpx:
            def __getattr__(self, name: str) -> Any:
                return getattr(httpx, name)

            def AsyncClient(self, **kwargs: Any) -> httpx.AsyncClient:
                return httpx.AsyncClient(transport=_Bridge(server), **kwargs)

            def post(self, url: str, **kwargs: Any) -> httpx.Response:
                request = httpx.Request("POST", url, json=kwargs["json"])
                return server.answer(request, request.read())

        monkeypatch.setattr(cli, "httpx", _Httpx())
        monkeypatch.setattr(cli.getpass, "getpass", lambda prompt="": "secret123")
        yield server


def _run(capsys, *argv: str) -> tuple[int, str, str]:
    code = cli.main(list(argv))
    captured = capsys.readouterr()
    return code, captured.out, captured.err


def _sign_in(capsys, url: str = CADENCE_URL) -> str:
    code, out, err = _run(capsys, "--url", url, "login", "--username", "tester")
    assert code == 0, err
    return cli.read_login()["token"]


def test_signing_in_saves_the_token_privately_and_never_shows_it(
    server, capsys, monkeypatch
) -> None:
    opened: list[int] = []
    real_open = os.open

    def _spy(path, flags, mode=0o777, **kwargs):
        if str(path).endswith("login.new"):
            opened.append(mode)
        return real_open(path, flags, mode, **kwargs)

    monkeypatch.setattr(cli.os, "open", _spy)

    code, out, err = _run(capsys, "--url", CADENCE_URL + "/", "login", "--username", "tester")

    saved = json.loads(cli.login_file().read_text(encoding="utf-8"))
    assert code == 0 and "signed in" in out
    assert (saved["url"], saved["username"]) == (CADENCE_URL, "tester")
    assert saved["token"] not in out + err and "secret123" not in out + err
    assert "secret123" not in cli.login_file().read_text(encoding="utf-8")
    assert opened == [0o600]
    if os.name == "posix":
        assert stat.S_IMODE(cli.login_file().stat().st_mode) == 0o600
    assert not cli.login_file().with_suffix(".new").exists()


def test_signing_in_asks_for_what_it_needs(server, capsys, monkeypatch) -> None:
    answers = iter(["cadence.test", "tester"])
    monkeypatch.setattr("builtins.input", lambda prompt="": next(answers))
    code, out, _ = _run(capsys, "--json", "login")
    assert code == 0
    assert json.loads(out)["url"] == "https://cadence.test", "https unless said otherwise"


def test_a_wrong_password_saves_nothing(server, capsys, monkeypatch) -> None:
    monkeypatch.setattr(cli.getpass, "getpass", lambda prompt="": "wrong")
    code, out, err = _run(capsys, "--url", CADENCE_URL, "login", "--username", "tester")
    assert (code, err) == (1, "Error: Wrong username or password.\n")
    assert not cli.login_file().exists()


@pytest.mark.parametrize(
    "reply",
    [
        httpx.Response(200, text="<html>some other site</html>"),
        httpx.Response(200, json={"hello": "world"}),
        httpx.Response(200, json=[1]),
        httpx.Response(502, text="bad gateway"),
    ],
)
def test_signing_in_to_something_else_is_a_plain_error(server, capsys, reply) -> None:
    server.pretend = lambda request: reply
    code, _, err = _run(capsys, "--url", CADENCE_URL, "login", "--username", "tester")
    assert code == 1 and err.startswith("Error: ") and "Traceback" not in err
    assert not cli.login_file().exists()


@pytest.mark.parametrize(
    "reply",
    [
        httpx.Response(200, text="<html>some other site</html>"),
        httpx.Response(200, json={"hello": "world"}),
        httpx.Response(200, json={"error": "nope"}),
        httpx.Response(200, json={"result": {"content": []}}),
        httpx.Response(200, json=[1]),
        httpx.Response(202),
        httpx.Response(500, text="boom"),
    ],
)
def test_a_command_to_something_else_is_a_plain_error(server, capsys, reply) -> None:
    server.pretend = lambda request: reply
    code, out, _ = _run(capsys, "--url", CADENCE_URL, "--json", "capabilities")
    assert code == 1 and json.loads(out)["error"]


def test_a_server_that_doesnt_answer_is_a_plain_error(server, capsys) -> None:
    for argv in (("login", "--username", "tester"), ("home",)):
        code, _, err = _run(capsys, "--url", "http://down.example", *argv)
        assert code == 1 and "answer" in err


def test_commands_print_readable_text_or_json(server, capsys) -> None:
    _sign_in(capsys)

    code, text, _ = _run(capsys, "mixes")
    assert code == 0 and "My Supermix" in text and "[supermix]" in text
    code, out, _ = _run(capsys, "--json", "mixes")
    assert code == 0 and json.loads(out)["mixes"][0]["id"] == "weekly-finds"

    code, text, _ = _run(capsys, "search", "Elio Varga")
    assert code == 0 and "Wolf Hour · Elio Varga" in text


def test_a_refused_command_exits_with_an_error(server, capsys) -> None:
    code, out, err = _run(capsys, "--url", CADENCE_URL, "home")
    assert code == 1 and out == "" and err.startswith("Error: This needs a valid sign-in.")

    code, out, err = _run(capsys, "--url", CADENCE_URL, "--json", "home")
    assert code == 1 and err == ""
    assert json.loads(out)["error"].startswith("This needs a valid sign-in.")

    _sign_in(capsys)
    code, _, err = _run(capsys, "album", "nope")
    assert code == 1 and "Album not found" in err


def test_logging_out_forgets_the_token(server, capsys) -> None:
    _sign_in(capsys)
    assert _run(capsys, "logout")[:2] == (0, "Status: signed out\n")
    assert not cli.login_file().exists()
    assert _run(capsys, "logout")[0] == 0


def test_a_saved_token_only_goes_to_its_own_server(server, capsys) -> None:
    token = _sign_in(capsys)
    server.requests.clear()

    code, _, _ = _run(capsys, "--url", "https://elsewhere.example", "home")

    assert code == 1
    [request] = server.requests
    assert "authorization" not in request.headers
    assert token not in str(request.headers)


def test_a_token_can_be_given_instead_of_saved(server, capsys, monkeypatch) -> None:
    token = _sign_in(capsys)
    _run(capsys, "logout")
    monkeypatch.setenv("CADENCE_URL", CADENCE_URL)
    assert _run(capsys, "capabilities")[0] == 1
    assert _run(capsys, "--token", token, "capabilities")[0] == 0
    monkeypatch.setenv("CADENCE_TOKEN", token)
    assert _run(capsys, "capabilities")[0] == 0


async def test_tokens_and_radio_names_can_be_typed_into_a_command(client) -> None:
    """One in 64 used to start with "-", which the command took for an option."""
    for _ in range(5):
        bearer = (await login(client))["Authorization"].removeprefix("Bearer ")
        assert bearer.replace(".", "").isalnum()
    response = await client.post(
        "/api/v1/radio/start", json={"mood": "Chill"}, headers={"Authorization": f"Bearer {bearer}"}
    )
    assert response.json()["session_id"].isalnum()


def test_a_token_is_checked_before_it_is_saved(server, capsys, monkeypatch) -> None:
    token = _sign_in(capsys)
    _run(capsys, "logout")

    for given, code in (("not-a-token\n", 1), ("\n", 1), (f"{token}\n", 0)):
        monkeypatch.setattr(sys, "stdin", io.StringIO(given))
        result, out, err = _run(capsys, "--url", CADENCE_URL, "login", "--with-token")
        assert result == code, err
        assert token not in out + err
        assert cli.login_file().exists() == (code == 0)
    assert cli.read_login() == {"url": CADENCE_URL, "token": token}


@pytest.mark.parametrize(
    "argv",
    [
        ("login", "--url", CADENCE_URL, "--username", "tester"),
        ("login", "--username", "tester", "--url", CADENCE_URL, "--json"),
    ],
)
def test_the_documented_spellings_work(server, capsys, argv) -> None:
    code, _, err = _run(capsys, *argv)
    assert code == 0, err
    code, out, err = _run(capsys, "stats", "--range", "month", "--json")
    assert code == 0, err
    assert json.loads(out)["range"] == "month"


def test_local_commands_use_this_machines_data(opener, tmp_path: Path, capsys, monkeypatch) -> None:
    settings = make_settings(
        tmp_path, CADENCE_MCP_USERNAME="tester", CADENCE_MCP_PASSWORD="secret123"
    )
    monkeypatch.setattr(cli, "open_service", opener)
    monkeypatch.setattr(cli, "get_settings", lambda: settings)

    for argv in (("--local", "capabilities"), ("capabilities", "--local"), ("capabilities",)):
        code, out, err = _run(capsys, *argv)
        assert code == 0 and "Provider: command" in out, err

    monkeypatch.setattr(cli, "get_settings", lambda: make_settings(tmp_path))
    code, _, err = _run(capsys, "--local", "home")
    assert code == 1 and "sign-in" in err


# Every command maps to its tool

_COMMANDS: list[tuple[str, dict]] = [
    ("health", {}),
    ("capabilities", {}),
    ("home --mood Chill --refresh --local-hour 7", {"mood": "Chill", "refresh": True,
                                                    "local_hour": 7}),
    ("mixes --mood Focus", {"mood": "Focus"}),
    ("mix supermix --mode discover --style chill --seed 3 --refresh",
     {"mix_id": "supermix", "mode": "discover", "style": "chill", "seed": 3, "refresh": True}),
    ("radio --track s1 --count 30", {"track_id": "s1", "count": 30}),
    ("radio --track-id s1", {"track_id": "s1"}),
    ("radio --artist Elio --mode familiar", {"artist": "Elio", "mode": "familiar"}),
    ("radio-next abc --mode balanced", {"session_id": "abc", "mode": "balanced"}),
    ("search hello --limit 3", {"query": "hello", "limit": 3}),
    ("suggest he", {"query": "he"}),
    ("releases --days 30", {"days": 30}),
    ("album al-1", {"album_id": "al-1"}),
    ("artist Elio", {"name": "Elio"}),
    ("artist-songs Elio", {"name": "Elio"}),
    ("likes", {}),
    ("star-album al-1", {"album_id": "al-1"}),
    ("star-album al-1 --unstar", {"album_id": "al-1", "starred": False}),
    ("pulse --hour 5", {"local_hour": 5}),
    ("pulse --local-hour 5", {"local_hour": 5}),
    ("stats --range year", {"range": "year"}),
    ("worth-saving --limit 2", {"limit": 2}),
    ("history --limit 9 --since-hours 4 --event-type skip",
     {"limit": 9, "since_hours": 4, "event_type": "skip"}),
    ("discovery --limit 4", {"limit": 4}),
    ("playing", {}),
    ("lyrics --artist A --title T --duration 90",
     {"artist": "A", "title": "T", "duration_sec": 90}),
    ("lyrics --artist A --title T --duration-sec 90",
     {"artist": "A", "title": "T", "duration_sec": 90}),
    ("star s1", {"track_id": "s1"}),
    ("star s1 --unstar", {"track_id": "s1", "starred": False}),
    ("star s1 --auto-save", {"track_id": "s1", "auto_save": True}),
    ("save ext:deezer:1 --star", {"track_id": "ext:deezer:1", "star": True}),
    ("playlists", {}),
    ("playlist-create Road s1 s2", {"name": "Road", "track_ids": ["s1", "s2"]}),
    ("playlist-create Empty", {"name": "Empty", "track_ids": []}),
    ("playlist-add p1 s1", {"playlist_id": "p1", "track_ids": ["s1"]}),
    ("hidden", {}),
    ("hide --track s1", {"track_id": "s1"}),
    ("hide --artist Elio", {"artist": "Elio"}),
    ("unhide artist elio", {"kind": "artist", "key": "elio"}),
]  # fmt: skip


def test_every_tool_has_a_command() -> None:
    assert {line.split()[0] for line, _ in _COMMANDS} == {t.command for t in TOOLS}


@pytest.mark.parametrize(("line", "arguments"), _COMMANDS, ids=[c[0] for c in _COMMANDS])
def test_a_command_calls_its_tool(line, arguments, monkeypatch, capsys) -> None:
    seen: list[tuple[str, dict]] = []

    async def _record(args, tool, given):
        tool.args.model_validate(given)
        seen.append((tool.command, given))
        return {"ok": True}

    monkeypatch.setattr(cli, "_run_tool", _record)

    assert _run(capsys, "--json", *line.split())[0] == 0

    assert seen == [(line.split()[0], arguments)]


@pytest.mark.parametrize(
    "argv", [[], ["nope"], ["mix"], ["stats", "--range", "decade"], ["lyrics", "--artist", "a"]]
)
def test_a_command_that_makes_no_sense_is_refused(argv, capsys) -> None:
    with pytest.raises(SystemExit) as stop:
        cli.main(argv)
    assert stop.value.code == 2


def test_the_version_is_printed(capsys) -> None:
    with pytest.raises(SystemExit) as stop:
        cli.main(["--version"])
    assert stop.value.code == 0
    assert capsys.readouterr().out == f"cadence {__version__}\n"


def test_text_output_stays_short_and_readable() -> None:
    text = cli.as_text(
        {
            "count": 1,
            "tags": ["a", "b"],
            "empty": [],
            "state": {"device_name": "Desk", "queue": [1]},
            "items": [{"title": "Song", "artist": "Band", "plays": 3, "id": "x"}],
        }
    )
    assert text.splitlines() == [
        "Count: 1",
        "Tags: a, b",
        "State: device_name: Desk",
        "",
        "Items:",
        "  Song · Band · 3 plays  [x]",
    ]
    assert cli.as_text([1]) == "[1]"


# Over stdin and stdout


def _speak(monkeypatch, capsys, argv: list[str], *lines: Any) -> list[dict]:
    text = "".join(f"{x if isinstance(x, str) else json.dumps(x)}\n" for x in lines)
    stdin = io.TextIOWrapper(io.BytesIO(text.encode("utf-8")), encoding="utf-8")
    monkeypatch.setattr(sys, "stdin", stdin)
    code, out, err = _run(capsys, *argv)
    assert code == 0, err
    return [json.loads(line) for line in out.splitlines()]


_HELLO = (
    _message("initialize", {"protocolVersion": "2025-06-18"}, 1),
    {"jsonrpc": "2.0", "method": "notifications/initialized"},
    "",
    "this is not json",
    _call("cadence_search", {"query": "Amélie"}, 2),
)


def _check_conversation(replies: list[dict]) -> None:
    started, bad, found = replies
    assert started["result"]["protocolVersion"] == "2025-06-18"
    assert bad["error"]["code"] == -32700 and bad["id"] is None
    assert found["id"] == 2 and "Amélie Korso" in found["result"]["content"][0]["text"]


def test_stdio_passes_messages_to_the_server(server, capsys, monkeypatch) -> None:
    _sign_in(capsys)
    _check_conversation(_speak(monkeypatch, capsys, ["mcp"], *_HELLO))


@pytest.mark.parametrize("argv", [["mcp", "--local"], ["--local", "mcp"]])
def test_stdio_can_work_on_this_machine(opener, tmp_path: Path, capsys, monkeypatch, argv) -> None:
    settings = make_settings(
        tmp_path, CADENCE_MCP_USERNAME="tester", CADENCE_MCP_PASSWORD="secret123"
    )
    monkeypatch.setattr(cli, "open_service", opener)
    monkeypatch.setattr(cli, "get_settings", lambda: settings)
    _check_conversation(_speak(monkeypatch, capsys, argv, *_HELLO))


def test_stdio_always_answers_when_the_server_is_gone(server, capsys, monkeypatch) -> None:
    replies = _speak(
        monkeypatch,
        capsys,
        ["--url", "http://down.example", "mcp"],
        _message("ping", ident=9),
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
    )
    [reply] = replies
    assert reply["id"] == 9 and reply["error"]["code"] == -32000


def test_a_running_stdio_server_notices_a_new_sign_in(server, capsys, monkeypatch) -> None:
    token = _sign_in(capsys)
    _run(capsys, "logout")
    server.requests.clear()

    async def _talk() -> list[Any]:
        async with cli.httpx.AsyncClient() as client:
            remote = cli.Remote(CADENCE_URL, "", client)
            before = await remote.relay(_call("cadence_capabilities"))
            cli.write_login({"url": CADENCE_URL, "token": token})
            after = await remote.relay(_call("cadence_capabilities"))
        return [before, after]

    before, after = asyncio.run(_talk())

    assert before["result"]["isError"] is True
    assert "isError" not in after["result"]
    assert [("authorization" in r.headers) for r in server.requests] == [False, True]


async def test_a_tool_can_be_called_directly(service) -> None:
    result = await call_tool(service, TESTER, "cadence_playlists", {})
    assert result["count"] == 4
