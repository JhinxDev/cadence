"""Tests for Home feed, Mood filtering, Mixes, and Infinite Radio deduplication."""

import pytest
from fastapi.testclient import TestClient

from cadence.clients.catalog import ExternalCatalogClient


def _auth_headers(client: TestClient) -> dict[str, str]:
    resp = client.post("/api/v1/auth/login", json={"username": "tester", "password": "secret123"})
    return {"Authorization": f"Bearer {resp.json()['token']}"}


def test_home_feed_dedupes_library_tracks_and_builds_mixes(test_client: TestClient) -> None:
    headers = _auth_headers(test_client)
    resp = test_client.get("/api/v1/home?mood=All", headers=headers)
    assert resp.status_code == 200
    data = resp.json()

    assert "Energize" in data["moods"]
    assert len(data["speed_dial"]) >= 2
    assert len(data["made_for_you"]) == 5

    # Ensure ext:deezer:1001 ("Zaho - Iceberg", already in library) was filtered from discovery!
    quick_ids = [t["id"] for t in data["quick_picks"]]
    assert "ext:deezer:1001" not in quick_ids
    assert "ext:deezer:2001" in quick_ids

    mix = test_client.get("/api/v1/mixes/discover-mix", headers=headers)
    assert mix.status_code == 200
    assert len(mix.json()["tracks"]) >= 2

    # Moods must visibly reshape Speed Dial, Quick Picks, and Mixes
    chill = test_client.get("/api/v1/home?mood=Chill", headers=headers).json()
    energize = test_client.get("/api/v1/home?mood=Energize", headers=headers).json()
    discover = test_client.get("/api/v1/home?mood=Discover", headers=headers).json()
    assert chill["speed_dial"][0]["title"] != energize["speed_dial"][0]["title"]
    assert chill["made_for_you"][0]["title"].startswith("Chill")
    assert energize["made_for_you"][0]["title"].startswith("Energize")
    assert discover["made_for_you"][0]["id"] == "discover-mix"
    assert all(not t["in_library"] for t in discover["quick_picks"][:2])


def test_infinite_radio_modes_and_no_repeats(test_client: TestClient) -> None:
    headers = _auth_headers(test_client)
    start = test_client.post(
        "/api/v1/radio/start",
        headers=headers,
        json={
            "seed_track": {
                "id": "lib-1",
                "title": "Iceberg",
                "artist": "Zaho",
                "album": "Résilience",
                "duration_sec": 204,
                "source": "library",
                "in_library": True,
                "navidrome_id": "lib-1",
            },
            "mode": "discover",
            "count": 5,
        },
    )
    assert start.status_code == 200
    sdata = start.json()
    assert sdata["mode"] == "discover"
    first_ids = {t["id"] for t in sdata["tracks"]}
    assert "lib-1" not in first_ids
    assert len(first_ids) >= 3

    nxt = test_client.post(
        "/api/v1/radio/next",
        headers=headers,
        json={"session_id": sdata["session_id"], "count": 5},
    )
    assert nxt.status_code == 200
    next_ids = {t["id"] for t in nxt.json()["tracks"]}
    assert first_ids.isdisjoint(next_ids)

    mood_radio = test_client.post(
        "/api/v1/radio/start",
        headers=headers,
        json={"mood": "Chill", "mode": "balanced", "count": 5},
    )
    assert mood_radio.status_code == 200
    mdata = mood_radio.json()
    assert mdata["seed_label"] == "Chill Radio"
    assert len(mdata["tracks"]) >= 3


def test_lrc_parser() -> None:
    parsed = ExternalCatalogClient.parse_lrc("[00:12.34] Hello\n[01:05.5] World\ninvalid")
    assert len(parsed) == 2
    assert parsed[0].time_ms == 12340
    assert parsed[0].text == "Hello"
    assert parsed[1].time_ms == 65500


def test_home_feed_cache_refresh_and_invalidation(
    test_client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    headers = _auth_headers(test_client)
    nav = test_client.app.state.navidrome  # type: ignore[attr-defined]
    engine = test_client.app.state.engine  # type: ignore[attr-defined]

    starred_calls = 0
    orig_get_starred = nav.get_starred

    async def tracked_get_starred(username: str, password: str):  # type: ignore[no-untyped-def]
        nonlocal starred_calls
        starred_calls += 1
        return await orig_get_starred(username, password)

    monkeypatch.setattr(nav, "get_starred", tracked_get_starred)
    engine.invalidate_user("tester")

    # Cold fetch populates both taste profile and home cache
    r1 = test_client.get("/api/v1/home?mood=Chill", headers=headers)
    assert r1.status_code == 200
    assert starred_calls == 1

    # Second hit within fresh TTL serves directly from cache with zero Navidrome calls
    r2 = test_client.get("/api/v1/home?mood=Chill", headers=headers)
    assert r2.status_code == 200
    assert starred_calls == 1

    # Explicit refresh=true forces a fresh rebuild
    r3 = test_client.get("/api/v1/home?mood=Chill&refresh=true", headers=headers)
    assert r3.status_code == 200
    assert starred_calls == 2

    # Starring a track invalidates the user's cached taste & home feed
    star = test_client.post(
        "/api/v1/library/star",
        headers=headers,
        json={"track_id": "lib-1", "starred": True, "auto_save": False},
    )
    assert star.status_code == 200
    r4 = test_client.get("/api/v1/home?mood=Chill", headers=headers)
    assert r4.status_code == 200
    assert starred_calls == 3


def test_radio_ratios_discover_100pct_and_cached_mode_switch(
    test_client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    headers = _auth_headers(test_client)
    nav = test_client.app.state.navidrome  # type: ignore[attr-defined]
    cat = test_client.app.state.catalog  # type: ignore[attr-defined]
    engine = test_client.app.state.engine  # type: ignore[attr-defined]

    # Add an UNSTARRED library song matching external "A fleur de toi" (accent-folded dedupe check!)
    nav.library_songs.append(
        {
            "id": "lib-5",
            "title": "A fleur de toi",
            "artist": "Vitaa",
            "album": "A fleur de toi",
            "duration": 235,
            "genre": "R&B",
        }
    )
    engine.invalidate_user("tester")

    catalog_calls = 0
    orig_get_artist_top = cat.get_artist_top_tracks

    async def tracked_top_tracks(*args, **kwargs):  # type: ignore[no-untyped-def]
        nonlocal catalog_calls
        catalog_calls += 1
        return await orig_get_artist_top(*args, **kwargs)

    monkeypatch.setattr(cat, "get_artist_top_tracks", tracked_top_tracks)

    start = test_client.post(
        "/api/v1/radio/start",
        headers=headers,
        json={"mode": "balanced", "count": 6},
    )
    assert start.status_code == 200
    sdata = start.json()
    assert set(sdata["mode_tracks"].keys()) == {"familiar", "balanced", "discover"}

    # Discover must be 100% discovery tracks and exclude accent-matched "À fleur de toi"
    discover_tracks = sdata["mode_tracks"]["discover"]
    assert len(discover_tracks) >= 4
    assert all(not t["in_library"] and t["source"] == "discovery" for t in discover_tracks)
    assert all(t["id"] != "ext:deezer:2002" for t in discover_tracks)

    # Balanced splits library and discovery tracks ~50/50
    balanced_tracks = sdata["mode_tracks"]["balanced"]
    bal_lib = sum(1 for t in balanced_tracks if t["in_library"])
    bal_disc = sum(1 for t in balanced_tracks if not t["in_library"])
    assert bal_lib >= 2
    assert bal_disc >= 2

    # Familiar weights heavily (~80%) toward library tracks
    familiar_tracks = sdata["mode_tracks"]["familiar"]
    fam_lib = sum(1 for t in familiar_tracks if t["in_library"])
    assert fam_lib > bal_lib or fam_lib >= 4

    # Switching Balanced -> Discover via replace=True reuses cached radio pool (0 catalog calls!)
    calls_before_switch = catalog_calls
    switched = test_client.post(
        "/api/v1/radio/next",
        headers=headers,
        json={
            "session_id": sdata["session_id"],
            "mode": "discover",
            "count": 6,
            "replace": True,
        },
    )
    assert switched.status_code == 200
    sw_data = switched.json()
    assert catalog_calls == calls_before_switch
    assert sw_data["mode"] == "discover"
    assert len(sw_data["tracks"]) >= 4
    assert all(not t["in_library"] and t["source"] == "discovery" for t in sw_data["tracks"])


def test_mix_detail_swr_cache_hit(test_client: TestClient, monkeypatch: pytest.MonkeyPatch) -> None:
    headers = _auth_headers(test_client)
    nav = test_client.app.state.navidrome  # type: ignore[attr-defined]
    engine = test_client.app.state.engine  # type: ignore[attr-defined]

    starred_calls = 0
    orig_get_starred = nav.get_starred

    async def tracked_get_starred(username: str, password: str):  # type: ignore[no-untyped-def]
        nonlocal starred_calls
        starred_calls += 1
        return await orig_get_starred(username, password)

    monkeypatch.setattr(nav, "get_starred", tracked_get_starred)
    engine.invalidate_user("tester")

    m1 = test_client.get("/api/v1/mixes/supermix?mood=All", headers=headers)
    assert m1.status_code == 200
    assert starred_calls == 1

    # Second hit uses cached mix detail + taste profile with 0 extra Navidrome calls
    m2 = test_client.get("/api/v1/mixes/supermix?mood=All", headers=headers)
    assert m2.status_code == 200
    assert m2.json() == m1.json()
    assert starred_calls == 1


def test_home_mood_normalization_and_unknown_fallback(test_client: TestClient) -> None:
    headers = _auth_headers(test_client)
    lower_chill = test_client.get("/api/v1/home?mood=chill", headers=headers)
    assert lower_chill.status_code == 200
    assert lower_chill.json()["mood"] == "Chill"

    unknown = test_client.get("/api/v1/home?mood=nonexistent-vibe", headers=headers)
    assert unknown.status_code == 200
    assert unknown.json()["mood"] == "All"


def test_radio_next_expands_using_discovered_artists(
    test_client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    headers = _auth_headers(test_client)
    cat = test_client.app.state.catalog  # type: ignore[attr-defined]
    queried_artists: list[str] = []
    orig_top = cat.get_artist_top_tracks

    async def tracked_top(artist_id_or_name: str, limit: int = 10, reason: str | None = None):  # type: ignore[no-untyped-def]
        queried_artists.append(artist_id_or_name)
        return await orig_top(artist_id_or_name, limit=limit, reason=reason)

    monkeypatch.setattr(cat, "get_artist_top_tracks", tracked_top)

    start = test_client.post(
        "/api/v1/radio/start",
        headers=headers,
        json={"mode": "discover", "count": 5},
    )
    assert start.status_code == 200
    sdata = start.json()
    first_ids = {t["id"] for t in sdata["tracks"]}

    nxt = test_client.post(
        "/api/v1/radio/next",
        headers=headers,
        json={"session_id": sdata["session_id"], "count": 5},
    )
    assert nxt.status_code == 200
    next_ids = {t["id"] for t in nxt.json()["tracks"]}
    assert first_ids.isdisjoint(next_ids)
    assert len(queried_artists) >= 1
