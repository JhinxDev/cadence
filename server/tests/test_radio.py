"""Radio: it keeps to its seed, never repeats itself and follows what the listener does."""

from collections import Counter
from typing import Any

import pytest
from conftest import (
    TRAP_MARKS,
    UNWANTED,
    Clock,
    as_json,
    catalog_track,
    history,
    listen,
    song_id,
)

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.services import CadenceService

SEED = "Elio Varga"


async def _start(client, auth, **body: Any) -> dict:
    answer = await client.post("/api/v1/radio/start", json=body, headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()


async def _next(client, auth, session: str, **body: Any) -> dict:
    answer = await client.post(
        "/api/v1/radio/next", json={"session_id": session, **body}, headers=auth
    )
    assert answer.status_code == 200, answer.text
    return answer.json()


def _keys(tracks: list[dict]) -> list[str]:
    return [normalize_key(t["artist"], t["title"]) for t in tracks]


def _lead(track: Any) -> str:
    artist = track["artist"] if isinstance(track, dict) else track.artist
    return artist_key(lead_artist(artist))


async def test_a_radio_starts_with_a_queue_for_each_mode(client, auth, service) -> None:
    # The balance of a mode needs enough of the listener's songs that belong to the seed
    for artist in ("Juno Ashby", "Kestrel Row", "Lio Marsh"):
        for number in range(4):
            song = {"id": f"{artist[:3]}-{number}", "title": f"Gravel {artist} {number}"}
            service.navidrome.add_song({**song, "artist": artist, "genre": "Rock"})
    await history(service)
    radio = await _start(client, auth, seed_artist=SEED, count=20)

    assert radio["seed_label"] == f"{SEED} Radio"
    assert radio["mode"] == "balanced"
    assert len(radio["tracks"]) == 20
    assert set(radio["mode_tracks"]) == {"familiar", "balanced", "discover"}
    assert radio["mode_tracks"]["balanced"] == radio["tracks"]
    owned = {
        mode: sum(t["in_library"] for t in tracks) / len(tracks)
        for mode, tracks in radio["mode_tracks"].items()
    }
    assert owned["discover"] == 0
    assert 0.35 <= owned["balanced"] <= 0.45
    assert owned["familiar"] >= 0.7


async def test_a_song_seed_doesnt_play_the_song_again(client, auth, service) -> None:
    track = service.navidrome.track(song_id(4, 1))
    radio = await _start(client, auth, seed_track=as_json(track), count=30)

    assert radio["seed_label"] == f"{track.title} Radio"
    for tracks in radio["mode_tracks"].values():
        assert normalize_key(track.artist, track.title) not in _keys(tracks)
        assert _lead(tracks[0]) != artist_key(SEED), "not the same voice straight away"
    assert service.navidrome.called("getSimilarSongs2"), "Navidrome is asked what goes with it"


async def test_a_radio_keeps_to_its_seed(client, auth, service) -> None:
    radio = await _start(client, auth, seed_artist=SEED, count=50)
    near = {artist_key(c.name) for c in await service.catalog.get_related_artists(SEED, limit=12)}
    near |= {artist_key(SEED)}
    new = [t for t in radio["mode_tracks"]["discover"] if not t["in_library"]]
    orbit = [t for t in new if _lead(t) in near]
    assert len(orbit) >= 0.6 * len(new)


async def test_a_mood_radio_needs_no_seed(client, auth, service) -> None:
    await history(service)
    assert (await _start(client, auth))["seed_label"] == "Your Radio"
    radio = await _start(client, auth, mood="Chill")
    assert radio["seed_label"] == "Chill Radio" and radio["tracks"]


async def test_a_radio_never_repeats_a_song(client, auth, service) -> None:
    await history(service)
    radio = await _start(client, auth, seed_artist=SEED, count=20)
    heard = _keys(radio["tracks"])
    for _ in range(6):
        more = await _next(client, auth, radio["session_id"], count=15)
        assert more["session_id"] == radio["session_id"]
        assert more["seed_label"] == radio["seed_label"]
        heard += _keys(more["tracks"])

    assert len(heard) >= 60
    assert len(heard) == len(set(heard))


async def test_a_radio_offers_no_altered_owned_or_hidden_songs_as_new(
    client, auth, service
) -> None:
    await client.post("/api/v1/feedback", json={"kind": "artist", "artist": UNWANTED}, headers=auth)
    radio = await _start(client, auth, seed_artist=SEED, count=50)
    tracks = list(radio["tracks"])
    for _ in range(3):
        tracks += (await _next(client, auth, radio["session_id"], count=50))["tracks"]

    for track in tracks:
        assert track["artist"] != UNWANTED
        if not track["in_library"]:
            assert not [m for m in TRAP_MARKS if m in track["title"]]
            assert track["duration_sec"] >= 75
            assert (
                normalize_key(track["artist"], track["title"]) not in service.navidrome.owned_keys()
            )


async def test_a_radio_drops_an_artist_that_keeps_being_skipped(
    client, auth, service, clock: Clock
) -> None:
    radio = await _start(client, auth, seed_artist=SEED, count=10)
    clock.advance(seconds=300)
    pool = service.engine._radio_pools[radio["session_id"]]
    served = set(_keys(radio["tracks"]))
    waiting = Counter(
        _lead(t)
        for t in [*pool.known, *pool.fresh]
        if normalize_key(t.artist, t.title) not in served and _lead(t) != artist_key(SEED)
    )
    unwanted, _ = waiting.most_common(1)[0]
    songs = [t for t in [*pool.known, *pool.fresh] if _lead(t) == unwanted]
    assert len(songs) >= 3, "there must be something left that could play"
    for song in songs[:2]:
        await listen(service, song, finished=False)

    for _ in range(3):
        more = await _next(client, auth, radio["session_id"], count=30)
        assert unwanted not in [_lead(t) for t in more["tracks"]]

    changed = await _next(client, auth, radio["session_id"], mode="discover", replace=True)
    for tracks in changed["mode_tracks"].values():
        assert unwanted not in [_lead(t) for t in tracks], "changing the mode keeps that"


async def test_changing_the_mode_replaces_the_queue(client, auth, service, clock: Clock) -> None:
    await history(service)
    radio = await _start(client, auth, seed_artist=SEED, count=20)
    clock.advance(seconds=1800)
    heard = radio["tracks"][:3]
    for track in heard:
        found = await service.db.get_discovery_track(track["id"])
        await listen(service, found or service.navidrome.track(track["id"]))

    changed = await _next(
        client, auth, radio["session_id"], mode="discover", replace=True, count=15
    )

    assert changed["mode"] == "discover"
    assert len(changed["tracks"]) == 20, "a full queue, whatever the refill size"
    assert not any(t["in_library"] for t in changed["tracks"])
    assert not set(_keys(changed["tracks"])) & set(_keys(heard))
    assert set(changed["mode_tracks"]) == {"familiar", "balanced", "discover"}

    after = await _next(client, auth, radio["session_id"])
    assert after["mode"] == "discover"
    assert not set(_keys(after["tracks"])) & set(_keys(changed["tracks"] + heard))


async def test_a_radio_carries_on_after_a_restart(client, app, auth, make_service) -> None:
    radio = await _start(client, auth, seed_artist=SEED, count=20)
    before = _keys(radio["tracks"])
    before += _keys((await _next(client, auth, radio["session_id"], mode="familiar"))["tracks"])

    app.state.service = await make_service()
    more = await _next(client, auth, radio["session_id"], count=20)

    assert more["session_id"] == radio["session_id"]
    assert more["seed_label"] == f"{SEED} Radio"
    assert more["mode"] == "familiar"
    assert more["tracks"] and not set(_keys(more["tracks"])) & set(before)


async def test_an_unknown_session_starts_a_new_radio(client, auth) -> None:
    radio = await _next(client, auth, "no-such-session", mode="discover", count=10)
    assert radio["session_id"] != "no-such-session"
    assert radio["mode"] == "discover" and radio["seed_label"] == "Your Radio"
    assert radio["tracks"]


@pytest.mark.parametrize("seed", [{"seed_artist": "Nobody Anyone"}, {"seed_track": True}])
async def test_a_seed_the_catalog_doesnt_know_still_plays(client, auth, service, seed) -> None:
    await history(service)
    service.catalog.unknown.add("Nobody Anyone")
    if seed.get("seed_track"):
        seed = {"seed_track": as_json(catalog_track("Nobody Anyone", "Obscure Thing"))}

    radio = await _start(client, auth, count=20, **seed)

    assert len(radio["tracks"]) == 20
    assert "Nobody Anyone" not in [t["artist"] for t in radio["tracks"]]


async def test_a_radio_works_without_the_catalog(client, auth, service) -> None:
    service.catalog.offline = True
    radio = await _start(client, auth, seed_artist=SEED, count=20)
    assert radio["tracks"] and all(t["in_library"] for t in radio["tracks"])


async def test_familiar_mode_with_a_tiny_library_fills_up_with_new_songs(
    client, auth, service: CadenceService
) -> None:
    keep = [song_id(4, 1), song_id(4, 2), song_id(0, 1)]
    service.navidrome.songs = {k: service.navidrome.songs[k] for k in keep}
    radio = await _start(client, auth, seed_artist=SEED, mode="familiar", count=25)
    heard = _keys(radio["tracks"])
    assert len(heard) == 25
    assert sum(t["in_library"] for t in radio["tracks"]) <= len(keep)
    for _ in range(3):
        heard += _keys((await _next(client, auth, radio["session_id"], count=15))["tracks"])
    assert len(heard) == len(set(heard)) >= 60


async def test_the_songs_of_a_new_radio_can_be_saved_and_streamed_by_id(
    client, auth, service
) -> None:
    radio = await _start(client, auth, seed_artist=SEED, mode="discover")
    for track in radio["tracks"]:
        stored = await service.db.get_discovery_track(track["id"])
        assert stored is not None and stored.title == track["title"]


@pytest.mark.parametrize("body", [{"count": 4}, {"count": 51}, {"mode": "random"}])
async def test_bad_radio_requests_are_refused(client, auth, body) -> None:
    answer = await client.post("/api/v1/radio/start", json=body, headers=auth)
    assert answer.status_code == 422
