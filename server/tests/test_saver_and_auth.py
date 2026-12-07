"""Tests for session password sealing and permanent save-to-Navidrome."""

from pathlib import Path

from fastapi.testclient import TestClient

from cadence.auth import seal_password, sign_session_token, unseal_password, verify_session_token
from cadence.clients.catalog import clean_display_title


def test_clean_display_title_strips_noise_preserves_music_tags() -> None:
    assert clean_display_title('AHOO (From the documentary "Reines")') == "AHOO"
    assert clean_display_title('Track (From the Motion Picture "Dune")') == "Track"
    assert clean_display_title("Song (Official Music Video)") == "Song"
    assert clean_display_title("Song (feat. Zaho)") == "Song (feat. Zaho)"
    assert clean_display_title("Song (Remix)") == "Song (Remix)"


def test_seal_and_token_verification() -> None:
    hmac_key = "unit-fixture-hmac-material"
    blob = seal_password(hmac_key, "fixture-pw-value")
    assert "fixture-pw-value" not in blob
    assert unseal_password(hmac_key, blob) == "fixture-pw-value"

    token = sign_session_token(hmac_key, "sess-123")
    assert verify_session_token(hmac_key, token) == "sess-123"
    assert verify_session_token(hmac_key, token + "tamper") is None


def test_save_and_auto_save_star(test_client: TestClient) -> None:
    login = test_client.post(
        "/api/v1/auth/login", json={"username": "tester", "password": "secret123"}
    )
    headers = {"Authorization": f"Bearer {login.json()['token']}"}

    # Populate discovery track ext:deezer:2001 ("Shay - Nuit Blanche")
    assert test_client.get("/api/v1/home", headers=headers).status_code == 200

    # Auto-save when starring discovery track
    star_resp = test_client.post(
        "/api/v1/library/star",
        headers=headers,
        json={"track_id": "ext:deezer:2001", "starred": True, "auto_save": True},
    )
    assert star_resp.status_code == 200
    sdata = star_resp.json()
    assert sdata["starred"] is True
    assert sdata["saved_navidrome_id"] == "lib-saved-99"

    music_dir: Path = test_client.app.state.settings.cadence_music_dir
    saved_files = list((music_dir / "Cadence").rglob("*.m4a"))
    assert len(saved_files) == 1
    assert "Nuit Blanche" in saved_files[0].name

    # Playlist sync to Navidrome
    sync_resp = test_client.post("/api/v1/playlists/sync-to-navidrome", headers=headers)
    assert sync_resp.status_code == 200
    assert sync_resp.json()["synced_playlists"] >= 1

    # Delete saved library track and prune empty album/artist directories
    del_resp = test_client.delete("/api/v1/library/tracks/lib-saved-99", headers=headers)
    assert del_resp.status_code == 200
    assert del_resp.json()["status"] == "deleted"
    assert not saved_files[0].exists()
    assert not (music_dir / "Cadence" / "Shay").exists()

    # Path traversal in Navidrome song path is rejected with 403
    nav = test_client.app.state.navidrome  # type: ignore[attr-defined]
    nav.library_songs.append(
        {
            "id": "lib-escape",
            "title": "Escape",
            "artist": "Bad",
            "album": "Bad",
            "duration": 100,
            "path": "../../etc/passwd",
        }
    )
    esc_resp = test_client.delete("/api/v1/library/tracks/lib-escape", headers=headers)
    assert esc_resp.status_code == 403

    # External discovery IDs cannot be deleted via library endpoint
    ext_resp = test_client.delete("/api/v1/library/tracks/ext:deezer:2001", headers=headers)
    assert ext_resp.status_code == 400

    # Missing file on disk returns 404 rather than reporting deleted
    nav.library_songs.append(
        {
            "id": "lib-missing-file",
            "title": "Ghost",
            "artist": "Nobody",
            "album": "Nowhere",
            "duration": 100,
            "path": "Cadence/Nobody/Nowhere/Ghost.m4a",
        }
    )
    ghost_resp = test_client.delete("/api/v1/library/tracks/lib-missing-file", headers=headers)
    assert ghost_resp.status_code == 404


def test_bearer_case_insensitive_and_tampered_session(test_client: TestClient) -> None:
    login = test_client.post(
        "/api/v1/auth/login", json={"username": "tester", "password": "secret123"}
    )
    token = login.json()["token"]
    assert (
        test_client.get("/api/v1/home", headers={"Authorization": f"bearer {token}"}).status_code
        == 200
    )
    assert (
        test_client.get("/api/v1/home", headers={"Authorization": f"Bearer {token}x"}).status_code
        == 401
    )

    import pytest

    with pytest.raises(ValueError):
        unseal_password("any-key", "")


async def test_database_concurrent_writes_and_prune(tmp_path: Path) -> None:
    import asyncio

    from cadence.db import Database
    from cadence.models import TrackDTO

    db = Database(tmp_path / "concurrent.db")
    await db.connect()
    try:
        tracks = [
            TrackDTO(
                id=f"ext:deezer:{i}",
                title=f"Track {i}",
                artist="Artist",
                source="discovery",
                in_library=False,
                genre="Pop",
            )
            for i in range(10)
        ]
        await asyncio.gather(
            *(db.set_cache(f"k-{i}", {"v": i}, ttl_seconds=60) for i in range(20)),
            *(db.upsert_discovery_tracks(tracks) for _ in range(5)),
            db.store_auth_session("sess-expired", "u", "blob", expires_at=1),
            db.store_auth_session("sess-valid", "u", "blob", expires_at=9999999999),
        )
        assert await db.get_cache("k-5") == {"v": 5}
        assert await db.get_auth_session("sess-expired") is None
        assert await db.get_auth_session("sess-valid") is not None

        await db.set_cache("expired-key", {"old": True}, ttl_seconds=-10)
        await db.prune_expired()
        assert await db.get_cache("expired-key") is None
    finally:
        await db.close()


async def test_command_provider_safe_stem_and_cleanup(tmp_path: Path) -> None:
    import asyncio

    from cadence.models import TrackDTO
    from cadence.providers.command import CommandAudioProvider

    provider = CommandAudioProvider(script_path="/nonexistent", cache_dir=tmp_path / "cache")
    stem = provider._safe_stem("ext:../../evil/path")
    assert "/" not in stem and "\\" not in stem and ".." not in stem

    async def slow_invoke(action: str, track: TrackDTO, output_stem: Path):  # type: ignore[no-untyped-def]
        await asyncio.sleep(5)
        raise RuntimeError("unreachable")

    provider._invoke = slow_invoke  # type: ignore[method-assign]
    dto = TrackDTO(
        id="ext:deezer:5555", title="Slow", artist="Artist", source="discovery", in_library=False
    )
    task = asyncio.create_task(provider.resolve_stream(dto))
    await asyncio.sleep(0.02)
    task.cancel()
    import contextlib

    with contextlib.suppress(asyncio.CancelledError):
        await task
    # Background shielded task cleans up cleanly without leaking
    inflight = provider._inflight.get(dto.id)
    if inflight is not None:
        inflight.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await inflight
    assert dto.id not in provider._inflight
