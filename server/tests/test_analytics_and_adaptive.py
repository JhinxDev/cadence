"""Tests for live analytics, adaptive Speed Dial, Worth Saving, dynamic mixes, and Smart Search."""

from fastapi.testclient import TestClient


def _auth_headers(client: TestClient) -> dict[str, str]:
    resp = client.post("/api/v1/auth/login", json={"username": "tester", "password": "secret123"})
    assert resp.status_code == 200
    return {"Authorization": f"Bearer {resp.json()['token']}"}


def test_live_playback_events_update_speed_dial_worth_saving_and_pulse(
    test_client: TestClient,
) -> None:
    headers = _auth_headers(test_client)

    # Record completion events on a discovery track ("Nuit Blanche" by Shay)
    disc_track = {
        "id": "ext:deezer:2001",
        "title": "Nuit Blanche",
        "artist": "Shay",
        "album": "Pourvu qu'il pleuve",
        "duration_sec": 190,
        "artwork_url": "https://cdn.example/nuit.jpg",
        "source": "discovery",
        "in_library": False,
        "is_preview": True,
        "genre": "Rap",
    }
    for _ in range(2):
        ev = test_client.post(
            "/api/v1/events/play",
            headers=headers,
            json={
                "track": disc_track,
                "event_type": "play_complete",
                "listened_sec": 182,
                "duration_sec": 190,
                "local_hour": 23,
                "mood": "All",
            },
        )
        assert ev.status_code == 200
        assert ev.json()["status"] == "recorded"

    # Record a recent library play + skip on another track
    lib_play = test_client.post(
        "/api/v1/events/play",
        headers=headers,
        json={
            "track": {
                "id": "lib-4",
                "title": "Bâtiment",
                "artist": "Niska",
                "album": "Mr Sal",
                "duration_sec": 210,
                "source": "library",
                "in_library": True,
                "navidrome_id": "lib-4",
                "genre": "Rap",
            },
            "event_type": "play_start",
            "listened_sec": 35,
            "duration_sec": 210,
            "local_hour": 23,
        },
    )
    assert lib_play.status_code == 200

    skip_resp = test_client.post(
        "/api/v1/events/play",
        headers=headers,
        json={
            "track": {
                "id": "lib-3",
                "title": "Fairytale",
                "artist": "Alexander Rybak",
                "album": "Fairytales",
                "duration_sec": 182,
                "source": "library",
                "in_library": True,
                "navidrome_id": "lib-3",
                "genre": "Pop",
            },
            "event_type": "skip",
            "listened_sec": 12,
            "duration_sec": 182,
            "local_hour": 23,
        },
    )
    assert skip_resp.status_code == 200

    home = test_client.get("/api/v1/home?mood=All&local_hour=23", headers=headers)
    assert home.status_code == 200
    data = home.json()

    assert data["time_bucket"] == "late_night"
    assert len(data["speed_dial"]) >= 4
    # Recent track ("Bâtiment") bubbles into the top of Speed Dial; skipped track is excluded
    dial_titles = [item["title"] for item in data["speed_dial"]]
    assert "Bâtiment" in dial_titles[:3]
    assert "Fairytale" not in dial_titles
    assert data["speed_dial"][0]["badge"] is not None

    # Worth Saving surfaces completed discovery track at the front
    worth_ids = [t["id"] for t in data["worth_saving"]]
    assert "ext:deezer:2001" in worth_ids
    top_worth = next(t for t in data["worth_saving"] if t["id"] == "ext:deezer:2001")
    assert top_worth["match_score"] >= 88
    assert "Finished" in (top_worth["affinity_label"] or "")

    # Listening Pulse reflects 7-day stats and insights endpoint matches
    pulse = data["listening_pulse"]
    assert pulse is not None
    assert pulse["time_bucket"] == "late_night"
    assert pulse["minutes_listened_7d"] >= 1
    assert len(pulse["top_artists"]) >= 1

    insights = test_client.get("/api/v1/insights?local_hour=23", headers=headers)
    assert insights.status_code == 200
    assert insights.json()["time_bucket"] == "late_night"


def test_dynamic_time_and_artist_mixes_and_smart_search_hub(test_client: TestClient) -> None:
    headers = _auth_headers(test_client)

    home = test_client.get("/api/v1/home?mood=All&local_hour=9", headers=headers)
    assert home.status_code == 200
    data = home.json()
    mix_ids = [m["id"] for m in data["made_for_you"]]
    assert "time-mix" in mix_ids
    assert any(mid.startswith("artist-mix-") for mid in mix_ids)

    time_mix = test_client.get("/api/v1/mixes/time-mix?local_hour=9", headers=headers)
    assert time_mix.status_code == 200
    tm = time_mix.json()
    assert tm["mix"]["title"] == "Morning Momentum"
    assert len(tm["tracks"]) >= 2

    art_mix = test_client.get("/api/v1/mixes/artist-mix-0?local_hour=9", headers=headers)
    assert art_mix.status_code == 200
    assert len(art_mix.json()["tracks"]) >= 1

    # Running a search stores history and smart search home surfaces recent + personalized tiles
    search = test_client.get("/api/v1/search?q=Zaho", headers=headers)
    assert search.status_code == 200

    sh = test_client.get("/api/v1/search/home?local_hour=9", headers=headers)
    assert sh.status_code == 200
    sh_data = sh.json()
    assert any(r["query"] == "Zaho" for r in sh_data["recent_searches"])
    assert len(sh_data["for_you_artists"]) >= 1
    assert len(sh_data["suggested_queries"]) >= 2
    assert len(sh_data["vibe_tiles"]) >= 4

    # Deleting a single search entry and clearing remaining history works cleanly
    del_one = test_client.delete("/api/v1/search/history?q=Zaho", headers=headers)
    assert del_one.status_code == 200
    assert del_one.json()["deleted"] == 1


def test_natural_mix_sequencing_modes_styles_and_refresh_variety(
    test_client: TestClient,
) -> None:
    headers = _auth_headers(test_client)

    # Familiar vs Balanced vs Discover change mix composition & library_ratio
    familiar = test_client.get(
        "/api/v1/mixes/supermix?mode=familiar&style=deep_cuts&local_hour=20",
        headers=headers,
    )
    assert familiar.status_code == 200
    f_data = familiar.json()
    assert f_data["mode"] == "familiar"
    assert f_data["style"] == "deep_cuts"
    assert f_data["library_ratio"] >= 0.5
    assert "Deep cuts" in (f_data["insights_note"] or "")
    assert f_data["generated_at"] is not None

    discover = test_client.get(
        "/api/v1/mixes/supermix?mode=discover&style=upbeat&local_hour=20",
        headers=headers,
    )
    assert discover.status_code == 200
    d_data = discover.json()
    assert d_data["mode"] == "discover"
    assert d_data["style"] == "upbeat"
    assert d_data["library_ratio"] == 0.0
    assert all(not t["in_library"] for t in d_data["tracks"])

    # Chill style works and returns non-empty mix
    chill = test_client.get(
        "/api/v1/mixes/supermix?mode=balanced&style=chill&local_hour=22",
        headers=headers,
    )
    assert chill.status_code == 200
    assert chill.json()["style"] == "chill"
    assert len(chill.json()["tracks"]) >= 2

    # Zero back-to-back artist clumping when distinct artists are present across multiple seeds
    for mix_id in ("supermix", "artist-mix-0"):
        for s in range(1, 6):
            res = test_client.get(f"/api/v1/mixes/{mix_id}?seed={s}&local_hour=20", headers=headers)
            assert res.status_code == 200
            tracks = res.json()["tracks"]
            distinct = {t["artist"].strip().lower() for t in tracks if t["artist"]}
            if len(distinct) >= 3:
                for prev_t, cur_t in zip(tracks, tracks[1:], strict=False):
                    assert prev_t["artist"].strip().lower() != cur_t["artist"].strip().lower()

    # Forced refreshes vary the natural track order across spins
    sequences: set[tuple[str, ...]] = set()
    for _ in range(5):
        r = test_client.get("/api/v1/mixes/supermix?refresh=true&local_hour=20", headers=headers)
        assert r.status_code == 200
        sequences.add(tuple(t["id"] for t in r.json()["tracks"]))
    assert len(sequences) >= 2


def test_skipped_tracks_are_filtered_from_mixes(test_client: TestClient) -> None:
    headers = _auth_headers(test_client)
    skip_resp = test_client.post(
        "/api/v1/events/play",
        headers=headers,
        json={
            "track": {
                "id": "lib-3",
                "title": "Fairytale",
                "artist": "Alexander Rybak",
                "album": "Fairytales",
                "duration_sec": 182,
                "source": "library",
                "in_library": True,
                "navidrome_id": "lib-3",
                "genre": "Pop",
            },
            "event_type": "skip",
            "listened_sec": 8,
            "duration_sec": 182,
            "local_hour": 21,
        },
    )
    assert skip_resp.status_code == 200

    res = test_client.get("/api/v1/mixes/supermix?refresh=true&local_hour=21", headers=headers)
    assert res.status_code == 200
    track_ids = [t["id"] for t in res.json()["tracks"]]
    assert "lib-3" not in track_ids
