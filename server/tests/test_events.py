"""What the players report, what the server notes itself, and what becomes Worth Saving."""

import time

import pytest
from conftest import (
    DAY,
    TESTER,
    Clock,
    as_json,
    catalog_track,
    event,
    listen,
    settle,
    song_id,
)

from cadence.services import CadenceService


async def _rows(service: CadenceService) -> list[dict]:
    """Stored events, oldest first."""
    return list(reversed(await service.db.get_listening_events("tester", limit=500)))


async def _kinds(service: CadenceService) -> list[str]:
    return [r["event_type"] for r in await _rows(service)]


async def _worth_saving(client, auth) -> list[dict]:
    return (await client.get("/api/v1/home", headers=auth)).json()["worth_saving"]


async def _send(client, auth, **body) -> int:
    answer = await client.post("/api/v1/events/play", json=body, headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()["event_id"]


async def test_the_documented_event_is_accepted(client, auth, service) -> None:
    stored = await _send(
        client,
        auth,
        track={"id": "s00-1", "title": "Été indien", "artist": "Amélie Korso"},
        event_type="play_start",
        listened_sec=0,
        duration_sec=213.7,
        local_hour=21,
        mood="Chill",
        event_id="a unique id made by the client",
        occurred_at=int(time.time()) - 30,
        device="iPhone",
    )
    assert stored > 0
    [row] = await _rows(service)
    assert (row["hour_of_day"], row["mood"], row["device"]) == (21, "Chill", "iPhone")
    assert (row["duration_sec"], row["source"]) == (214, "library"), "fractions are rounded"


@pytest.mark.parametrize(
    "body",
    [
        {"event_type": "play"},
        {"event_type": "play_start", "local_hour": 24},
        {"event_type": "play_start", "event_id": "x" * 65},
        {"event_type": "play_start", "listened_sec": -1},
    ],
)
async def test_malformed_events_are_refused(client, auth, service, body) -> None:
    track = {"id": "s00-1", "title": "T", "artist": "A"}
    answer = await client.post("/api/v1/events/play", json={"track": track, **body}, headers=auth)
    assert answer.status_code == 422
    assert await _rows(service) == []


async def test_a_batch_is_stored_in_order(client, auth, service) -> None:
    now = int(time.time())
    events = [
        {
            "track": as_json(service.navidrome.track(song_id(0, n))),
            "event_type": kind,
            "occurred_at": now - 600 + n * 100 + extra,
        }
        for n in (1, 2, 3)
        for extra, kind in enumerate(("play_start", "skip"))
    ]
    answer = await client.post("/api/v1/events/batch", json={"events": events}, headers=auth)
    assert answer.json() == {"recorded": 6}
    rows = await _rows(service)
    assert [(r["track_id"], r["event_type"]) for r in rows] == [
        (song_id(0, n), kind) for n in (1, 2, 3) for kind in ("play_start", "skip")
    ]


async def test_a_batch_has_a_limit(client, auth) -> None:
    one = {"track": {"id": "s", "title": "T", "artist": "A"}, "event_type": "play_start"}
    for count, status in ((0, 422), (10_000, 422)):
        answer = await client.post(
            "/api/v1/events/batch", json={"events": [one] * count}, headers=auth
        )
        assert answer.status_code == status, count


async def test_a_library_action_the_app_reports_too_is_noted_once(client, auth, service) -> None:
    track = as_json(service.navidrome.track(song_id(0, 4)))
    await client.post("/api/v1/library/star", json={"track_id": track["id"]}, headers=auth)

    assert await _send(client, auth, track=track, event_type="star") == 0

    assert await _kinds(service) == ["star"]


async def test_like_unlike_like_again_within_minutes_keeps_every_step(
    client, auth, service
) -> None:
    track = as_json(service.navidrome.track(song_id(0, 4)))
    for starred in (True, False, True):
        await client.post(
            "/api/v1/library/star",
            json={"track_id": track["id"], "starred": starred},
            headers=auth,
        )
        await _send(client, auth, track=track, event_type="star" if starred else "unstar")

    assert await _kinds(service) == ["star", "unstar", "star"]
    assert service.navidrome.stars == [(track["id"], v) for v in (True, False, True)]


async def test_the_same_action_much_later_is_a_new_one(client, auth, service, clock: Clock) -> None:
    track = as_json(service.navidrome.track(song_id(0, 4)))
    await _send(client, auth, track=track, event_type="save")
    assert await _send(client, auth, track=track, event_type="save") == 0
    clock.advance(seconds=601)
    assert await _send(client, auth, track=track, event_type="save") > 0
    assert await _kinds(service) == ["save", "save"]


async def test_repeated_plays_are_never_merged_like_that(client, auth, service) -> None:
    track = as_json(service.navidrome.track(song_id(0, 4)))
    for _ in range(3):
        assert await _send(client, auth, track=track, event_type="play_start") > 0


# Worth Saving


async def test_a_new_song_finished_twice_is_worth_saving(client, auth, service) -> None:
    track = catalog_track("Amber Vessel", "Kite String")
    await listen(service, track, ago=3 * DAY)
    assert await _worth_saving(client, auth) == []

    await listen(service, track, ago=DAY)

    [found] = await _worth_saving(client, auth)
    assert (found["title"], found["affinity_label"]) == ("Kite String", "Finished 2 times")


async def test_a_song_sent_with_only_its_name_is_still_a_discovery(client, auth, service) -> None:
    """The contract's example track has an id, a title and an artist, and no source."""
    track = {"id": "ext:deezer:4242", "title": "Bare Bones", "artist": "Amber Vessel"}
    now = int(time.time())
    for n, days in enumerate((3, 1)):
        for part, kind, heard in (("start", "play_start", 0), ("end", "play_complete", 200)):
            await _send(
                client,
                auth,
                track=track,
                event_type=kind,
                listened_sec=heard,
                duration_sec=200,
                event_id=f"{n}:{part}",
                occurred_at=now - days * DAY + heard,
            )

    assert [t["title"] for t in await _worth_saving(client, auth)] == ["Bare Bones"]
    assert {r["source"] for r in await _rows(service)} == {"discovery"}


async def test_a_new_song_that_was_liked_leads_worth_saving(client, auth, service) -> None:
    often, liked = catalog_track("Amber Vessel", "Often"), catalog_track("Ember Tundra", "Liked")
    await service.db.upsert_discovery_tracks([liked])
    for days in (4, 3, 2):
        await listen(service, often, ago=days * DAY)

    answer = await client.post("/api/v1/library/star", json={"track_id": liked.id}, headers=auth)

    assert answer.json()["saved_navidrome_id"] is None
    found = await _worth_saving(client, auth)
    assert [t["title"] for t in found] == ["Liked", "Often"]
    assert found[0]["reason"] == "You liked it" and found[0]["is_starred"]


async def test_taking_the_like_back_removes_it(client, auth, service) -> None:
    liked = catalog_track("Ember Tundra", "Liked")
    await service.db.upsert_discovery_tracks([liked])
    for starred in (True, False):
        await client.post(
            "/api/v1/library/star",
            json={"track_id": liked.id, "starred": starred},
            headers=auth,
        )
    assert await _worth_saving(client, auth) == []


async def test_a_saved_song_leaves_worth_saving(client, auth, service, provider) -> None:
    track = catalog_track("Amber Vessel", "Kite String")
    await service.db.upsert_discovery_tracks([track])
    for days in (3, 1):
        await listen(service, track, ago=days * DAY)
    assert await _worth_saving(client, auth)

    saved = await client.post("/api/v1/library/save", json={"track_id": track.id}, headers=auth)

    assert saved.status_code == 200, saved.text
    assert await _worth_saving(client, auth) == []
    await settle(service)


async def test_a_song_finished_and_skipped_as_often_is_not_worth_saving(
    client, auth, service
) -> None:
    track = catalog_track("Amber Vessel", "Kite String")
    for days, finished in ((9, True), (7, True), (6, False), (5, False)):
        await listen(service, track, ago=days * DAY, finished=finished)
    assert await _worth_saving(client, auth) == []


async def test_history_lists_the_latest_first(client, auth, service) -> None:
    for n, days in ((1, 3), (2, 2), (3, 1)):
        await listen(service, service.navidrome.track(song_id(0, n)), ago=days * DAY)
    rows = await service.history(TESTER, limit=3)
    assert [(r["track_id"], r["event_type"]) for r in rows][:2] == [
        (song_id(0, 3), "play_complete"),
        (song_id(0, 3), "play_start"),
    ]
    starts = await service.history(TESTER, event_type="play_start", limit=2)
    assert [r["track_id"] for r in starts] == [song_id(0, 3), song_id(0, 2)]
    recent = await service.history(TESTER, since_hours=30)
    assert {r["track_id"] for r in recent} == {song_id(0, 3)}


async def test_recording_nothing_is_fine(service) -> None:
    assert await service.record_events(TESTER, []) == []


async def test_a_play_reported_as_it_happens_counts_at_once(client, auth, service) -> None:
    before = (await client.get("/api/v1/insights", headers=auth)).json()
    track = service.navidrome.track(song_id(9, 2))
    await service.record_events(
        TESTER, [event(track, "play_complete", listened_sec=200, duration_sec=200)]
    )
    after = (await client.get("/api/v1/insights", headers=auth)).json()
    assert (before["total_plays_7d"], after["total_plays_7d"]) == (0, 1)
