"""Tests for auth, capabilities, search, suggest, lyrics, proxy headers, and Range streaming."""

import asyncio
import gzip
from pathlib import Path

import httpx
from fastapi.testclient import TestClient

from cadence.models import TrackDTO
from cadence.providers.base import ResolvedAudio
from cadence.providers.command import CommandAudioProvider


def _login(client: TestClient) -> str:
    resp = client.post("/api/v1/auth/login", json={"username": "tester", "password": "secret123"})
    assert resp.status_code == 200
    data = resp.json()
    assert data["capabilities"]["full_discovery_streaming"] is True
    return data["token"]


def test_health_and_capabilities_unauthenticated(test_client: TestClient) -> None:
    health = test_client.get("/health")
    assert health.status_code == 200
    assert health.json()["navidrome_reachable"] is True

    caps = test_client.get("/api/v1/capabilities")
    assert caps.status_code == 200
    assert caps.json()["discovery_enabled"] is True

    # Protected routes reject missing token
    home_unauth = test_client.get("/api/v1/home")
    assert home_unauth.status_code == 401


def test_login_rejects_bad_credentials(test_client: TestClient) -> None:
    resp = test_client.post("/api/v1/auth/login", json={"username": "tester", "password": "wrong"})
    assert resp.status_code == 401


def test_search_and_lyrics_and_range_streaming(test_client: TestClient) -> None:
    token = _login(test_client)
    headers = {"Authorization": f"Bearer {token}"}

    # Populate discovery DB via home
    home = test_client.get("/api/v1/home", headers=headers)
    assert home.status_code == 200

    # Unified search separates library vs discovery
    search = test_client.get("/api/v1/search?q=Zaho", headers=headers)
    assert search.status_code == 200
    sdata = search.json()
    assert len(sdata["library_tracks"]) >= 1
    assert len(sdata["discovery_tracks"]) >= 1
    assert any(a["name"] == "Zaho" for a in sdata["artists"])

    # Live search suggestions
    suggest = test_client.get("/api/v1/search/suggest?q=Zaho", headers=headers)
    assert suggest.status_code == 200
    sg = suggest.json()
    assert len(sg["suggestions"]) >= 1
    assert len(sg["top_tracks"]) >= 1
    assert len(sg["top_artists"]) >= 1

    # Synced lyrics lookup
    lyrics = test_client.get("/api/v1/lyrics?artist=Zaho&title=Iceberg", headers=headers)
    assert lyrics.status_code == 200
    ldata = lyrics.json()
    assert ldata["synced"] is True
    assert len(ldata["lines"]) == 2

    # HTTP Range streaming for AVPlayer on discovery track
    stream_resp = test_client.get(
        "/api/v1/stream/ext:deezer:2001",
        headers={**headers, "Range": "bytes=0-127"},
    )
    assert stream_resp.status_code == 206
    assert stream_resp.headers["content-range"].startswith("bytes 0-127/")
    assert len(stream_resp.content) == 128


def test_subsonic_proxy_strips_gzip_headers_after_decompression(test_client: TestClient) -> None:
    payload = b'{"subsonic-response":{"status":"ok","version":"1.16.1"}}'
    gz_body = gzip.compress(payload)
    seen_req_headers: dict[str, str] = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen_req_headers.update(dict(request.headers))
        return httpx.Response(
            200,
            headers={
                "Content-Type": "application/json",
                "Content-Encoding": "gzip",
                "Content-Length": str(len(gz_body)),
            },
            content=gz_body,
        )

    transport = httpx.MockTransport(handler)
    orig_client = test_client.app.state.http_client  # type: ignore[attr-defined]
    test_client.app.state.http_client = httpx.AsyncClient(transport=transport)  # type: ignore[attr-defined]
    try:
        resp = test_client.get(
            "/rest/ping.view?v=1.16.1&c=Cadence&f=json",
            headers={"Accept-Encoding": "gzip, deflate"},
        )
    finally:
        test_client.app.state.http_client = orig_client  # type: ignore[attr-defined]

    assert resp.status_code == 200
    assert seen_req_headers.get("accept-encoding") == "identity"
    assert "content-encoding" not in {k.lower() for k in resp.headers}
    assert resp.json()["subsonic-response"]["status"] == "ok"


def test_track_dto_import_clean() -> None:
    assert TrackDTO(id="1", title="T", artist="A").in_library is True


async def test_prefetch_endpoint_and_inflight_dedupe(
    test_client: TestClient, tmp_path: Path, sample_audio_file: Path
) -> None:
    token = _login(test_client)
    headers = {"Authorization": f"Bearer {token}"}

    # Warm DB via home
    home = test_client.get("/api/v1/home", headers=headers)
    assert home.status_code == 200

    prefetch = test_client.post(
        "/api/v1/stream/prefetch",
        headers=headers,
        json={"track_ids": ["ext:deezer:2001", "lib-1"]},
    )
    assert prefetch.status_code == 200
    assert "queued" in prefetch.json()

    # CommandAudioProvider deduplicates concurrent resolve_stream calls for one track
    provider = CommandAudioProvider(script_path="/nonexistent", cache_dir=tmp_path / "stream-cache")
    calls = 0

    async def fake_invoke(action: str, track: TrackDTO, output_stem: Path) -> ResolvedAudio:
        nonlocal calls
        calls += 1
        await asyncio.sleep(0.05)
        dest = output_stem.with_suffix(".m4a")
        dest.write_bytes(sample_audio_file.read_bytes())
        return ResolvedAudio(
            file_path=dest,
            mime_type="audio/mp4",
            is_preview=False,
            source_label="fake-cmd",
        )

    provider._invoke = fake_invoke  # type: ignore[method-assign]
    dto = TrackDTO(
        id="ext:deezer:9999", title="Jolie", artist="Shay", source="discovery", in_library=False
    )
    r1, r2 = await asyncio.gather(provider.resolve_stream(dto), provider.resolve_stream(dto))
    assert calls == 1
    assert r1.file_path == r2.file_path
    assert provider.is_cached("ext:deezer:9999") is True


def test_cors_headers_for_desktop_clients(test_client: TestClient) -> None:
    preflight = test_client.options(
        "/api/v1/capabilities",
        headers={
            "Origin": "http://tauri.localhost",
            "Access-Control-Request-Method": "GET",
            "Access-Control-Request-Headers": "authorization,range",
        },
    )
    assert preflight.status_code == 200
    assert preflight.headers.get("access-control-allow-origin") == "*"

    resp = test_client.get("/api/v1/capabilities", headers={"Origin": "http://tauri.localhost"})
    assert resp.status_code == 200
    assert resp.headers.get("access-control-allow-origin") == "*"
    assert resp.headers.get("x-content-type-options") == "nosniff"
    exposed = resp.headers.get("access-control-expose-headers", "").lower()
    assert "content-range" in exposed
    assert "accept-ranges" in exposed


def test_capabilities_and_health_preview_fallback_without_script(tmp_path: Path) -> None:
    from conftest import FakeCatalogClient, FakeNavidromeClient

    from cadence.config import Settings
    from cadence.main import create_app

    data_dir = tmp_path / "data"
    music_dir = tmp_path / "music"
    data_dir.mkdir()
    music_dir.mkdir()

    # CADENCE_PROVIDER=command without CADENCE_PROVIDER_SCRIPT must fall back to preview honestly
    settings = Settings(
        NAVIDROME_URL="http://fake-navidrome:4533",
        CADENCE_DATA_DIR=data_dir,
        CADENCE_MUSIC_DIR=music_dir,
        CADENCE_SECRET_KEY="unit-test-secret-key-32-bytes-minimum",
        CADENCE_PROVIDER="command",
        CADENCE_PROVIDER_SCRIPT="",
    )
    app = create_app(settings=settings)
    with TestClient(app) as client:
        fake_nav = FakeNavidromeClient()
        fake_cat = FakeCatalogClient(db=app.state.db, http_client=None)
        app.state.navidrome = fake_nav
        app.state.catalog = fake_cat
        app.state.engine.navidrome = fake_nav
        app.state.engine.catalog = fake_cat

        caps = client.get("/api/v1/capabilities").json()
        assert caps["mode"] == "companion"
        assert caps["provider"] == "preview"
        assert caps["discovery_enabled"] is True
        assert caps["full_discovery_streaming"] is False
        assert caps["save_to_library_enabled"] is False
        assert caps["library_delete_enabled"] is True

        health = client.get("/health").json()
        assert health["status"] == "ok"
        assert health["mode"] == "companion"
        assert health["provider"] == "preview"
        assert health["discovery_enabled"] is True
        assert health["full_discovery_streaming"] is False
        assert health["navidrome_reachable"] is True

        token = client.post(
            "/api/v1/auth/login", json={"username": "tester", "password": "secret123"}
        ).json()["token"]
        headers = {"Authorization": f"Bearer {token}"}
        assert client.get("/api/v1/home", headers=headers).status_code == 200
        save_resp = client.post(
            "/api/v1/library/save",
            headers=headers,
            json={"track_id": "ext:deezer:2001", "star": False},
        )
        assert save_resp.status_code == 501


def test_range_streaming_suffix_and_invalid_ranges(
    test_client: TestClient, sample_audio_file: Path
) -> None:
    token = _login(test_client)
    headers = {"Authorization": f"Bearer {token}"}
    assert test_client.get("/api/v1/home", headers=headers).status_code == 200

    file_bytes = sample_audio_file.read_bytes()
    size = len(file_bytes)

    # Suffix range: last 64 bytes
    suffix = test_client.get(
        "/api/v1/stream/ext:deezer:2001",
        headers={**headers, "Range": "bytes=-64"},
    )
    assert suffix.status_code == 206
    assert suffix.headers["content-range"] == f"bytes {size - 64}-{size - 1}/{size}"
    assert suffix.content == file_bytes[-64:]

    # Open-ended & case-insensitive Range header
    open_end = test_client.get(
        "/api/v1/stream/ext:deezer:2001",
        headers={**headers, "Range": "BYTES=100-"},
    )
    assert open_end.status_code == 206
    assert open_end.headers["content-range"] == f"bytes 100-{size - 1}/{size}"
    assert open_end.content == file_bytes[100:]

    # Malformed & unsatisfiable ranges return 416 with Content-Range: bytes */size
    for bad_range in ("bytes=abc-def", "bytes=100", "bytes=-", "bytes=9999999-"):
        bad = test_client.get(
            "/api/v1/stream/ext:deezer:2001",
            headers={**headers, "Range": bad_range},
        )
        assert bad.status_code == 416, bad_range
        assert bad.headers.get("content-range") == f"bytes */{size}"

    missing = test_client.get("/api/v1/stream/ext:deezer:does-not-exist", headers=headers)
    assert missing.status_code == 404


def test_subsonic_proxy_repeated_params_traversal_and_upstream_error(
    test_client: TestClient,
) -> None:
    seen_urls: list[str] = []

    def ok_handler(request: httpx.Request) -> httpx.Response:
        seen_urls.append(str(request.url))
        return httpx.Response(200, json={"subsonic-response": {"status": "ok"}})

    orig_client = test_client.app.state.http_client  # type: ignore[attr-defined]
    test_client.app.state.http_client = httpx.AsyncClient(  # type: ignore[attr-defined]
        transport=httpx.MockTransport(ok_handler)
    )
    try:
        resp = test_client.get("/rest/createPlaylist.view?name=Test&songId=1&songId=2")
        assert resp.status_code == 200
        assert "songId=1" in seen_urls[0] and "songId=2" in seen_urls[0]

        # Path traversal attempts are rejected
        bad = test_client.get("/rest/..%2Fadmin/users")
        assert bad.status_code == 400
    finally:
        test_client.app.state.http_client = orig_client  # type: ignore[attr-defined]

    def fail_handler(request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("connection refused", request=request)

    test_client.app.state.http_client = httpx.AsyncClient(  # type: ignore[attr-defined]
        transport=httpx.MockTransport(fail_handler)
    )
    try:
        down = test_client.get("/rest/ping.view")
        assert down.status_code == 502
    finally:
        test_client.app.state.http_client = orig_client  # type: ignore[attr-defined]


def test_artwork_rejects_non_image_payload_and_respects_sync_toggle(
    test_client: TestClient,
) -> None:
    token = _login(test_client)
    headers = {"Authorization": f"Bearer {token}"}

    def json_error_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            headers={"Content-Type": "application/json"},
            json={"subsonic-response": {"status": "failed"}},
        )

    orig_client = test_client.app.state.http_client  # type: ignore[attr-defined]
    test_client.app.state.http_client = httpx.AsyncClient(  # type: ignore[attr-defined]
        transport=httpx.MockTransport(json_error_handler)
    )
    try:
        art = test_client.get("/api/v1/artwork/missing-cover", headers=headers)
        assert art.status_code == 404
    finally:
        test_client.app.state.http_client = orig_client  # type: ignore[attr-defined]

    # Disabling CADENCE_SYNC_PLAYLISTS skips Navidrome playlist writes
    orig_sync = test_client.app.state.settings.cadence_sync_playlists  # type: ignore[attr-defined]
    test_client.app.state.settings.cadence_sync_playlists = False  # type: ignore[attr-defined]
    try:
        sync_resp = test_client.post("/api/v1/playlists/sync-to-navidrome", headers=headers)
        assert sync_resp.status_code == 200
        assert sync_resp.json() == {"synced_playlists": 0}
    finally:
        test_client.app.state.settings.cadence_sync_playlists = orig_sync  # type: ignore[attr-defined]
