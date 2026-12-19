"""Tests for Cadence Streamable HTTP /mcp endpoint, stdio MCP helpers, and CLI."""

from __future__ import annotations

import json

from fastapi.testclient import TestClient

from cadence import __version__
from cadence.cli import main as cli_main


def _login(client: TestClient) -> str:
    resp = client.post(
        "/api/v1/auth/login",
        json={"username": "tester", "password": "secret123"},
    )
    assert resp.status_code == 200
    return str(resp.json()["token"])


def _rpc(
    client: TestClient,
    payload: dict | list,
    *,
    token: str | None = None,
) -> dict | list | None:
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    resp = client.post("/mcp", json=payload, headers=headers)
    if resp.status_code == 202:
        return None
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_health_and_api_health_aliases(test_client: TestClient) -> None:
    for path in ("/health", "/api/health"):
        resp = test_client.get(path)
        assert resp.status_code == 200
        body = resp.json()
        assert body["status"] == "ok"
        assert body["service"] == "cadence"
        assert body["version"] == __version__
        assert body["mcp_enabled"] is True


def test_mcp_http_methods_and_initialize(test_client: TestClient) -> None:
    get_resp = test_client.get("/mcp")
    assert get_resp.status_code == 405

    del_resp = test_client.delete("/mcp")
    assert del_resp.status_code == 204

    init_resp = _rpc(
        test_client,
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {"protocolVersion": "2025-03-26"},
        },
    )
    assert isinstance(init_resp, dict)
    assert init_resp["result"]["protocolVersion"] == "2025-03-26"
    assert init_resp["result"]["serverInfo"] == {"name": "cadence", "version": __version__}

    notif = _rpc(test_client, {"jsonrpc": "2.0", "method": "notifications/initialized"})
    assert notif is None

    ping = _rpc(test_client, {"jsonrpc": "2.0", "id": 2, "method": "ping"})
    assert isinstance(ping, dict)
    assert ping["result"] == {}


def test_mcp_tools_list_and_unauthenticated_tools(test_client: TestClient) -> None:
    listed = _rpc(test_client, {"jsonrpc": "2.0", "id": 3, "method": "tools/list"})
    assert isinstance(listed, dict)
    names = {t["name"] for t in listed["result"]["tools"]}
    expected = {
        "cadence_health",
        "cadence_capabilities",
        "cadence_discovery_recent",
        "cadence_home",
        "cadence_list_mixes",
        "cadence_get_mix",
        "cadence_search",
        "cadence_search_suggest",
        "cadence_listening_pulse",
        "cadence_worth_saving",
        "cadence_playback_history",
        "cadence_lyrics",
        "cadence_star_track",
        "cadence_save_track",
    }
    assert expected.issubset(names)

    health = _rpc(
        test_client,
        {
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": {"name": "cadence_health", "arguments": {}},
        },
    )
    assert isinstance(health, dict)
    payload = json.loads(health["result"]["content"][0]["text"])
    assert payload["service"] == "cadence"
    assert payload["mcp_enabled"] is True

    # User-scoped tool without auth returns isError cleanly instead of HTTP 500
    unauth = _rpc(
        test_client,
        {
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": {"name": "cadence_home", "arguments": {}},
        },
    )
    assert isinstance(unauth, dict)
    assert unauth["result"]["isError"] is True
    assert "Authentication required" in unauth["result"]["content"][0]["text"]


def test_mcp_authenticated_core_tools_and_history(test_client: TestClient) -> None:
    token = _login(test_client)

    # Seed play_start + play_complete events so listening pulse and history have live rows
    for ev_type in ("play_start", "play_complete"):
        ev = test_client.post(
            "/api/v1/events/play",
            headers={"Authorization": f"Bearer {token}"},
            json={
                "track": {
                    "id": "lib-1",
                    "title": "Iceberg",
                    "artist": "Zaho",
                    "album": "Resilience",
                    "duration_sec": 204,
                    "source": "library",
                    "in_library": True,
                    "is_preview": False,
                    "navidrome_id": "lib-1",
                    "genre": "Pop",
                },
                "event_type": ev_type,
                "listened_sec": 204 if ev_type == "play_complete" else 0,
                "duration_sec": 204,
                "local_hour": 21,
            },
        )
        assert ev.status_code == 200

    # Batch request covering home, mixes, search, pulse, worth-saving, history, lyrics, star
    batch = _rpc(
        test_client,
        [
            {
                "jsonrpc": "2.0",
                "id": 10,
                "method": "tools/call",
                "params": {"name": "cadence_list_mixes", "arguments": {"mood": "All"}},
            },
            {
                "jsonrpc": "2.0",
                "id": 11,
                "method": "tools/call",
                "params": {"name": "cadence_get_mix", "arguments": {"mix_id": "supermix"}},
            },
            {
                "jsonrpc": "2.0",
                "id": 12,
                "method": "tools/call",
                "params": {"name": "cadence_search", "arguments": {"query": "Zaho"}},
            },
            {
                "jsonrpc": "2.0",
                "id": 13,
                "method": "tools/call",
                "params": {"name": "cadence_listening_pulse", "arguments": {"local_hour": 21}},
            },
            {
                "jsonrpc": "2.0",
                "id": 14,
                "method": "tools/call",
                "params": {"name": "cadence_worth_saving", "arguments": {"limit": 10}},
            },
            {
                "jsonrpc": "2.0",
                "id": 15,
                "method": "tools/call",
                "params": {
                    "name": "cadence_playback_history",
                    "arguments": {"limit": 10, "event_type": "play_complete"},
                },
            },
            {
                "jsonrpc": "2.0",
                "id": 16,
                "method": "tools/call",
                "params": {
                    "name": "cadence_lyrics",
                    "arguments": {"artist": "Zaho", "title": "Iceberg"},
                },
            },
            {
                "jsonrpc": "2.0",
                "id": 17,
                "method": "tools/call",
                "params": {
                    "name": "cadence_star_track",
                    "arguments": {"track_id": "lib-1", "starred": True},
                },
            },
        ],
        token=token,
    )
    assert isinstance(batch, list)
    by_id = {item["id"]: json.loads(item["result"]["content"][0]["text"]) for item in batch}

    assert by_id[10]["count"] >= 1
    assert by_id[11]["mix"]["id"] == "supermix"
    assert len(by_id[11]["tracks"]) >= 1
    assert len(by_id[12]["library_tracks"]) >= 1
    assert by_id[13]["total_plays_7d"] >= 1
    assert "tracks" in by_id[14]
    assert by_id[15]["count"] == 1
    assert by_id[15]["events"][0]["title"] == "Iceberg"
    assert by_id[16]["source"] == "lrclib"
    assert by_id[17]["starred"] is True


def test_mcp_unknown_method_and_tool(test_client: TestClient) -> None:
    bad_method = _rpc(test_client, {"jsonrpc": "2.0", "id": 99, "method": "nope/unknown"})
    assert isinstance(bad_method, dict)
    assert bad_method["error"]["code"] == -32601

    bad_tool = _rpc(
        test_client,
        {
            "jsonrpc": "2.0",
            "id": 100,
            "method": "tools/call",
            "params": {"name": "cadence_nonexistent", "arguments": {}},
        },
    )
    assert isinstance(bad_tool, dict)
    assert bad_tool["error"]["code"] == -32601


def test_cli_version_and_json_help(capsys) -> None:
    try:
        cli_main(["--version"])
    except SystemExit as exc:
        assert exc.code == 0
    out = capsys.readouterr().out
    assert __version__ in out
