"""Turning the raw event log into plays, and plays into honest statistics."""

import time
from datetime import UTC, date, datetime, timedelta
from typing import Any

import pytest
from conftest import (
    DAY,
    TESTER,
    Clock,
    as_json,
    catalog_track,
    event,
    listen,
    song_id,
)

from cadence.engine.plays import build_plays, counts_as_finished
from cadence.services import CadenceService

_NOON = int(datetime(2026, 3, 10, 12, tzinfo=UTC).timestamp())


def _row(kind: str, at: float, *, title: str = "One", artist: str = "A", **extra: Any) -> dict:
    """One stored event, ``at`` seconds after a fixed noon in UTC."""
    created = _NOON + int(at)
    row = {
        "id": extra.pop("id", int(at) + 1),
        "event_type": kind,
        "created_at": created,
        "artist": artist,
        "title": title,
        "track_id": f"{artist}-{title}",
        "duration_sec": 200,
        "listened_sec": 0,
        "hour_of_day": datetime.fromtimestamp(created, UTC).hour,
        "source": "library",
    }
    return {**row, **extra}


# Plays


def test_a_start_and_an_ending_make_one_play() -> None:
    [play] = build_plays([_row("play_start", 0), _row("play_complete", 200, listened_sec=200)])
    assert (play.started_at, play.listened_sec, play.finished, play.skipped) == (
        _NOON,
        200,
        True,
        False,
    )


def test_without_an_ending_the_next_song_tells_how_long_it_played() -> None:
    long_play, short_play, last = build_plays(
        [
            _row("play_start", 0),
            _row("play_start", 500, title="Two"),
            _row("play_start", 530, title="Three"),
        ]
    )
    assert (long_play.listened_sec, long_play.finished) == (200, True)
    assert (short_play.listened_sec, short_play.finished) == (30, False)
    assert (last.listened_sec, last.finished) == (0, None), "nobody knows yet"


def test_a_doubled_ending_counts_once() -> None:
    plays = build_plays(
        [
            _row("play_start", 0),
            _row("play_complete", 150, listened_sec=150),
            _row("play_complete", 200, listened_sec=200),
        ]
    )
    assert [(p.listened_sec, p.finished) for p in plays] == [(200, True)]


def test_a_start_repeated_after_a_pause_is_the_same_play() -> None:
    plays = build_plays(
        [
            _row("play_start", 0),
            _row("play_start", 45),
            _row("play_complete", 260, listened_sec=200),
        ]
    )
    assert len(plays) == 1 and plays[0].started_at == _NOON


def test_the_same_song_twice_in_a_row_is_two_plays() -> None:
    plays = build_plays(
        [
            _row("play_start", 0),
            _row("play_complete", 200, listened_sec=200),
            _row("play_start", 201),
            _row("play_complete", 401, listened_sec=200),
        ]
    )
    assert len(plays) == 2 and all(p.finished for p in plays)


def test_a_late_ending_goes_to_its_own_play() -> None:
    first, second = build_plays(
        [
            _row("play_start", 0),
            _row("play_start", 100, title="Two"),
            _row("skip", 105, listened_sec=100),
        ]
    )
    assert (first.track.title, first.finished) == ("One", True), "half the song was heard"
    assert (second.track.title, second.ended) == ("Two", False)


def test_an_ending_hours_later_is_not_attached() -> None:
    plays = build_plays(
        [_row("play_start", 0), _row("skip", 4 * 3600, listened_sec=5)],
    )
    assert len(plays) == 2
    assert plays[1].skipped and plays[1].started_at == _NOON + 4 * 3600 - 5


def test_an_ending_without_a_start_is_a_play_that_began_earlier() -> None:
    [play] = build_plays([_row("play_complete", 180, listened_sec=180)])
    assert play.started_at == _NOON and play.finished


def test_a_skip_is_a_skip_unless_most_of_the_song_was_heard() -> None:
    skipped, heard = build_plays(
        [
            _row("skip", 10, listened_sec=10),
            _row("skip", 1000, title="Two", listened_sec=120),
        ]
    )
    assert (skipped.skipped, skipped.finished) == (True, False)
    assert (heard.skipped, heard.finished) == (False, True)


def test_a_skip_after_the_ending_does_not_undo_it() -> None:
    [play] = build_plays(
        [
            _row("play_start", 0),
            _row("play_complete", 150, listened_sec=150),
            _row("skip", 160, listened_sec=3),
        ]
    )
    assert play.finished and not play.skipped


def test_events_that_arrive_late_are_put_in_the_order_they_happened() -> None:
    rows = [
        _row("play_start", 1000, title="Two", id=1),
        _row("play_start", 0, id=2),
        _row("play_complete", 200, id=3, listened_sec=200),
    ]
    plays = build_plays(rows)
    assert [(p.track.title, p.finished) for p in plays] == [("One", True), ("Two", None)]


def test_other_events_and_nameless_songs_are_not_plays() -> None:
    rows = [_row(kind, 0) for kind in ("save", "star", "unstar", "radio_seed")]
    rows.append(_row("play_start", 1, title="", artist=""))
    assert build_plays(rows) == []


@pytest.mark.parametrize(
    ("listened", "duration", "finished"),
    [(99, 200, False), (100, 200, True), (240, 3600, True), (239, 3600, False), (500, 0, False)],
)
def test_half_a_song_or_four_minutes_counts(listened, duration, finished) -> None:
    assert counts_as_finished(listened, duration) is finished


@pytest.mark.parametrize(
    ("utc", "local_hour", "day"),
    [
        ("2026-03-11T04:30", 23, date(2026, 3, 10)),  # Toronto, before midnight
        ("2026-03-11T05:30", 0, date(2026, 3, 11)),  # Toronto, just after
        ("2026-03-10T22:30", 0, date(2026, 3, 11)),  # Central Europe, just after midnight
        ("2026-03-10T12:00", 12, date(2026, 3, 10)),
        ("2026-03-11T08:00", 22, date(2026, 3, 10)),  # Hawaii
        ("2026-03-10T23:30", 12, date(2026, 3, 11)),  # New Zealand in summer, UTC+13
    ],
)
def test_a_play_belongs_to_the_day_where_the_listener_was(utc, local_hour, day) -> None:
    at = int(datetime.fromisoformat(utc).replace(tzinfo=UTC).timestamp())
    [play] = build_plays([{**_row("play_start", 0), "created_at": at, "hour_of_day": local_hour}])
    assert play.local_date == day


# Events as the server stores them


async def _hours(service: CadenceService) -> list[int]:
    rows = await service.db.get_listening_events("tester")
    return [r["hour_of_day"] for r in rows]


async def test_an_offline_event_keeps_the_hour_it_happened(
    service: CadenceService, clock: Clock
) -> None:
    track = service.navidrome.track(song_id(0, 1))
    earlier = int(time.time()) - 6 * 3600
    await service.record_events(TESTER, [event(track, "play_start", occurred_at=earlier)])
    assert await _hours(service) == [(clock.now().hour - 6) % 24]


async def test_an_offline_event_uses_the_listeners_hour_not_the_servers(
    service: CadenceService,
) -> None:
    utc = datetime.fromtimestamp(time.time(), UTC)
    service.engine.local_now("tester", (utc.hour + 9) % 24)  # A listener in Japan
    track = service.navidrome.track(song_id(0, 1))
    at = int(time.time()) - 5 * 3600
    await service.record_events(TESTER, [event(track, "play_start", occurred_at=at)])
    assert await _hours(service) == [(datetime.fromtimestamp(at, UTC).hour + 9) % 24]


async def test_the_time_of_an_event_is_kept_within_sixty_days_and_not_in_the_future(
    service: CadenceService,
) -> None:
    track = service.navidrome.track(song_id(0, 1))
    now = int(time.time())
    await service.record_events(
        TESTER,
        [
            event(track, "play_start", occurred_at=now - 400 * DAY),
            event(track, "play_start", occurred_at=now + 400 * DAY),
            event(track, "play_start"),
        ],
    )
    times = sorted(r["created_at"] for r in await service.db.get_listening_events("tester"))
    assert times[0] == pytest.approx(now - 60 * DAY, abs=5)
    assert times[1] == pytest.approx(now, abs=5) and times[2] == pytest.approx(now, abs=5)


# Statistics


async def _stats(client, auth, wanted: str = "week", **params: Any) -> dict:
    answer = await client.get("/api/v1/stats", params={"range": wanted, **params}, headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()


@pytest.mark.parametrize(("wanted", "days"), [("week", 7), ("month", 30), ("all", 0)])
async def test_with_no_history_there_are_no_numbers_to_invent(client, auth, wanted, days) -> None:
    body = await _stats(client, auth, wanted)
    assert (body["plays"], body["minutes"], body["streak_days"]) == (0, 0, 0)
    assert (body["distinct_tracks"], body["distinct_artists"], body["new_artists"]) == (0, 0, 0)
    assert body.get("previous_minutes") is None
    assert body.get("finished_share") is None
    assert body["top_artists"] == body["top_tracks"] == body["top_genres"] == []
    assert body["hours"] == [0] * 24
    assert len(body["days"]) == days
    assert all(d["minutes"] == 0 and d["plays"] == 0 for d in body["days"])


async def test_an_empty_year_is_thirteen_quiet_months(client, auth) -> None:
    body = await _stats(client, auth, "year")
    assert 12 <= len(body["days"]) <= 13
    assert all(d["date"].endswith("-01") and d["plays"] == 0 for d in body["days"])


async def test_a_week_is_counted_from_real_plays(
    client, auth, service: CadenceService, clock: Clock
) -> None:
    nav = service.navidrome
    often, other = nav.track(song_id(0, 1)), nav.track(song_id(1, 1))
    for days in (0, 1, 2):
        await listen(service, often, ago=days * DAY + 600)
    await listen(service, other, ago=DAY + 2000)
    await listen(service, nav.track(song_id(2, 1)), ago=DAY + 3000, finished=False)

    body = await _stats(client, auth)

    seconds = 3 * often.duration_sec + other.duration_sec + 8
    assert body["plays"] == 4, "a skip is not a play"
    assert body["minutes"] == round(seconds / 60), "but the time spent on it counts"
    assert (body["distinct_tracks"], body["distinct_artists"], body["new_artists"]) == (2, 2, 2)
    assert body["finished_share"] == 0.8
    assert body["streak_days"] == 3
    assert [(a["name"], a["plays"]) for a in body["top_artists"]] == [
        ("Amélie Korso", 3),
        ("Baptiste Nord", 1),
    ]
    assert body["top_tracks"][0]["track"]["id"] == often.id
    pop = body["top_genres"][0]
    assert (pop["name"], pop["plays"], pop["minutes"]) == (
        "Pop",
        3,
        round(3 * often.duration_sec / 60),
    )
    assert sum(body["hours"]) == 4
    assert [d["plays"] for d in body["days"]][-3:] == [1, 2, 1]
    assert body["days"][-1]["date"] == clock.now().date().isoformat()


async def test_a_play_with_no_ending_yet_has_an_unknown_share(client, auth, service) -> None:
    await service.record_events(
        TESTER, [event(service.navidrome.track(song_id(0, 1)), "play_start")]
    )
    body = await _stats(client, auth)
    assert body["plays"] == 1
    assert body.get("finished_share") is None


async def test_a_song_with_no_known_genre_adds_no_genre(client, auth, service) -> None:
    await listen(service, catalog_track("Nobody Known", "Mystery"), ago=100)
    body = await _stats(client, auth)
    assert body["plays"] == 1 and body["top_genres"] == []


@pytest.mark.parametrize(
    ("ago_days", "expected"),
    [
        ([1], None),  # Nothing older than this week: there is no earlier period to compare
        ([1, 9], "counted"),
        ([1, 30], 0),  # Older history, silent week before
    ],
)
async def test_the_period_before_is_only_reported_when_there_is_history(
    client, auth, service, ago_days, expected
) -> None:
    track = service.navidrome.track(song_id(0, 1))
    for days in ago_days:
        await listen(service, track, ago=days * DAY)
    body = await _stats(client, auth)
    if expected == "counted":
        expected = round(track.duration_sec / 60)
    assert body.get("previous_minutes") == expected


async def test_longer_ranges_reach_further_back(client, auth, service) -> None:
    for number, days in enumerate((1, 20, 200, 500), start=1):
        await listen(service, service.navidrome.track(song_id(0, number)), ago=days * DAY)
    plays = {r: (await _stats(client, auth, r))["plays"] for r in ("week", "month", "year", "all")}
    # Events older than 60 days are stored as 60 days old, so both old ones fall inside a year
    assert plays == {"week": 1, "month": 2, "year": 4, "all": 4}


async def test_older_history_is_grouped_by_month(client, auth, service) -> None:
    for days in (1, 45):
        await listen(service, service.navidrome.track(song_id(0, 1)), ago=days * DAY)
    body = await _stats(client, auth, "all")
    assert all(d["date"].endswith("-01") for d in body["days"])
    assert sum(d["plays"] for d in body["days"]) == 2


@pytest.mark.parametrize(
    ("ago_days", "streak"),
    [
        ([0, 1, 2], 3),
        ([1, 2, 3], 3),  # Today may still be quiet
        ([2, 3, 4], 0),
        ([0, 2, 3], 1),
        ([0, 0, 0], 1),
    ],
)
async def test_a_streak_is_days_in_a_row_up_to_today(
    client, auth, service, ago_days, streak
) -> None:
    for n, days in enumerate(ago_days):
        await listen(service, service.navidrome.track(song_id(0, n + 1)), ago=days * DAY + 60)
    assert (await _stats(client, auth))["streak_days"] == streak


async def test_a_day_with_only_skips_does_not_keep_a_streak(client, auth, service) -> None:
    track = service.navidrome.track(song_id(0, 1))
    await listen(service, track, ago=60)
    await listen(service, track, ago=DAY, finished=False)
    await listen(service, track, ago=2 * DAY)
    assert (await _stats(client, auth))["streak_days"] == 1


async def test_an_artist_heard_before_the_range_is_not_new(client, auth, service) -> None:
    nav = service.navidrome
    await listen(service, nav.track(song_id(0, 1)), ago=20 * DAY)
    await listen(service, nav.track(song_id(0, 2)), ago=DAY)
    await listen(service, nav.track(song_id(1, 1)), ago=DAY + 500)
    assert (await _stats(client, auth))["new_artists"] == 1
    assert (await _stats(client, auth, "month"))["new_artists"] == 2


async def test_hours_and_days_follow_the_listeners_time_zone(
    client, auth, service: CadenceService
) -> None:
    utc = datetime.fromtimestamp(time.time(), UTC)
    local_hour = (utc.hour + 3) % 24
    track = as_json(service.navidrome.track(song_id(0, 1)))
    at = int(time.time()) - 60
    sent = await client.post(
        "/api/v1/events/play",
        headers=auth,
        json={
            "track": track,
            "event_type": "play_complete",
            "listened_sec": 100,
            "duration_sec": 200,
            "local_hour": local_hour,
            "occurred_at": at,
        },
    )
    assert sent.status_code == 200
    body = await _stats(client, auth, local_hour=local_hour)
    there = datetime.fromtimestamp(at, UTC) - timedelta(seconds=100) + timedelta(hours=3)
    assert body["hours"][local_hour] == 1
    assert body["days"][-1] == {"date": there.date().isoformat(), "plays": 1, "minutes": 2}


@pytest.mark.parametrize("wanted", ["decade", "", "Week"])
async def test_an_unknown_range_is_refused(client, auth, wanted) -> None:
    answer = await client.get("/api/v1/stats", params={"range": wanted}, headers=auth)
    assert answer.status_code == 422


async def test_the_weeks_pulse_counts_the_same_plays(client, auth, service) -> None:
    quiet = (await client.get("/api/v1/insights", headers=auth)).json()
    assert quiet["headline"] == "Nothing played this week"
    assert (quiet["total_plays_7d"], quiet["minutes_listened_7d"]) == (0, 0)

    for days in (1, 2):
        await listen(service, service.navidrome.track(song_id(0, 1)), ago=days * DAY)
    await listen(service, service.navidrome.track(song_id(1, 1)), ago=DAY, finished=False)

    pulse = (await client.get("/api/v1/insights", headers=auth)).json()
    assert pulse["total_plays_7d"] == 2
    assert pulse["completion_rate"] == 0.67
    assert pulse["subheadline"] == "2 plays, mostly Amélie Korso"
    assert pulse["top_artists"][0]["name"] == "Amélie Korso"
    assert pulse["top_tracks"][0].get("match_score") is None, "invented percentages are gone"
