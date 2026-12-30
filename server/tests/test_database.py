"""The SQLite store: a fresh file, the upgrade from 0.5.1, and the rules it enforces."""

import asyncio
import sqlite3
import time
from pathlib import Path

import pytest
from conftest import DAY, TESTER, Clock, as_json, catalog_track, event

from cadence.db import MIGRATIONS, Database
from cadence.services import CadenceService

# The schema of release 0.5.1, copied from `git show ab2a7d5:server/src/cadence/db.py`
OLD_SCHEMA = """
CREATE TABLE IF NOT EXISTS external_cache (
    cache_key TEXT PRIMARY KEY,
    payload_json TEXT NOT NULL,
    expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_external_cache_expires ON external_cache(expires_at);
CREATE TABLE IF NOT EXISTS discovery_tracks (
    ext_id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    album TEXT NOT NULL DEFAULT '',
    duration_sec INTEGER NOT NULL DEFAULT 0,
    artwork_url TEXT,
    preview_url TEXT,
    deezer_id TEXT,
    isrc TEXT,
    bpm REAL,
    genres_json TEXT NOT NULL DEFAULT '[]',
    navidrome_id TEXT,
    updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS radio_sessions (
    session_id TEXT PRIMARY KEY,
    username TEXT NOT NULL,
    seed_json TEXT NOT NULL,
    mode TEXT NOT NULL,
    served_keys_json TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS auth_sessions (
    session_id TEXT PRIMARY KEY,
    username TEXT NOT NULL,
    secret_blob TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_expires ON auth_sessions(expires_at);
CREATE TABLE IF NOT EXISTS taste_snapshots (
    username TEXT PRIMARY KEY,
    payload_json TEXT NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS listening_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL,
    track_id TEXT NOT NULL,
    navidrome_id TEXT,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    album TEXT NOT NULL DEFAULT '',
    genre TEXT,
    artwork_url TEXT,
    source TEXT NOT NULL DEFAULT 'library',
    event_type TEXT NOT NULL,
    listened_sec REAL NOT NULL DEFAULT 0,
    duration_sec INTEGER NOT NULL DEFAULT 0,
    completion_ratio REAL NOT NULL DEFAULT 0,
    hour_of_day INTEGER NOT NULL,
    mood TEXT,
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_listening_user_time
    ON listening_events(username, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_listening_user_track
    ON listening_events(username, track_id, created_at DESC);
CREATE TABLE IF NOT EXISTS search_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL,
    query TEXT NOT NULL,
    query_lower TEXT NOT NULL,
    kind TEXT NOT NULL DEFAULT 'query',
    artwork_url TEXT,
    subtitle TEXT,
    created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_search_history_user_query
    ON search_history(username, query_lower);
"""

_OLD_TABLES = (
    "external_cache",
    "discovery_tracks",
    "radio_sessions",
    "auth_sessions",
    "taste_snapshots",
    "listening_events",
    "search_history",
)
_NEW_TABLES = (
    "artist_facts",
    "impressions",
    "feedback",
    "mix_snapshots",
    "playback_state",
    "loudness",
    "liked_albums",
)


@pytest.fixture
async def db(tmp_path: Path):
    database = Database(tmp_path / "data" / "cadence.db")
    await database.connect()
    yield database
    await database.close()


def _columns(path: Path, table: str) -> set[str]:
    with sqlite3.connect(path) as raw:
        return {row[1] for row in raw.execute(f"PRAGMA table_info({table})")}


def _dump(path: Path) -> dict[str, list[tuple]]:
    """Every old table, with the columns the old release knew about."""
    columns = {
        "discovery_tracks": "ext_id, title, artist, album, duration_sec, artwork_url, "
        "preview_url, deezer_id, isrc, bpm, genres_json, navidrome_id, updated_at",
        "listening_events": "id, username, track_id, navidrome_id, title, artist, album, genre, "
        "artwork_url, source, event_type, listened_sec, duration_sec, completion_ratio, "
        "hour_of_day, mood, created_at",
    }
    with sqlite3.connect(path) as raw:
        return {
            table: sorted(raw.execute(f"SELECT {columns.get(table, '*')} FROM {table}"), key=repr)
            for table in _OLD_TABLES
        }


def _make_old_database(path: Path) -> None:
    now = int(time.time())
    raw = sqlite3.connect(path)
    raw.executescript(OLD_SCHEMA)
    raw.execute("INSERT INTO external_cache VALUES ('k', '{\"a\": 1}', ?)", (now + 3600,))
    raw.execute(
        "INSERT INTO discovery_tracks VALUES ('ext:deezer:1', 'Old Find', 'Somebody', 'Album', "
        "201, 'https://e-cdns-images.dzcdn.net/a.jpg', NULL, '1', 'XX0000000001', 101.5, "
        "'[\"Pop\"]', NULL, ?)",
        (now - DAY,),
    )
    raw.execute(
        "INSERT INTO radio_sessions VALUES ('r1', 'tester', '{\"seed_artist\": \"Somebody\"}', "
        "'balanced', '[\"somebody::old find\"]', ?)",
        (now - DAY,),
    )
    raw.execute(
        "INSERT INTO auth_sessions VALUES ('s1', 'tester', 'sealed', ?, ?)", (now + DAY, now)
    )
    raw.execute("INSERT INTO taste_snapshots VALUES ('tester', '{}', ?)", (now,))
    for n, kind in enumerate(("play_start", "play_complete", "star")):
        raw.execute(
            "INSERT INTO listening_events (username, track_id, title, artist, source, "
            "event_type, listened_sec, duration_sec, completion_ratio, hour_of_day, created_at) "
            "VALUES ('tester', 'ext:deezer:1', 'Old Find', 'Somebody', 'discovery', ?, ?, 201, "
            "?, 21, ?)",
            (kind, 201 if n == 1 else 0, 1.0 if n == 1 else 0.0, now - DAY + n * 100),
        )
    raw.execute(
        "INSERT INTO search_history (username, query, query_lower, kind, created_at) "
        "VALUES ('tester', 'Somebody', 'somebody', 'artist', ?)",
        (now,),
    )
    raw.commit()
    raw.close()


async def test_a_fresh_database_has_every_table_at_the_latest_version(db: Database) -> None:
    with sqlite3.connect(db.db_path) as raw:
        tables = {r[0] for r in raw.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        version = raw.execute("PRAGMA user_version").fetchone()[0]
    assert {*_OLD_TABLES, *_NEW_TABLES} <= tables
    assert version == len(MIGRATIONS)
    assert {"event_uid", "device"} <= _columns(db.db_path, "listening_events")
    assert {"year", "unplayable_until", "failure_count"} <= _columns(db.db_path, "discovery_tracks")


async def test_upgrading_an_old_database_loses_nothing(tmp_path: Path) -> None:
    path = tmp_path / "old.db"
    _make_old_database(path)
    before = _dump(path)

    db = Database(path)
    await db.connect()
    try:
        assert _dump(path) == before
        rows = await db.get_listening_events("tester")
        assert [r["event_type"] for r in rows] == ["star", "play_complete", "play_start"]
        assert all(r["event_uid"] is None and r["device"] is None for r in rows)
        assert await db.get_cache("k") == {"a": 1}
        track = await db.get_discovery_track("ext:deezer:1")
        assert track is not None and track.genre == "Pop" and track.year is None
        assert (await db.get_radio_session("r1", "tester"))["served_keys"]
        assert (await db.get_auth_session("s1"))["username"] == "tester"
        assert [r["query"] for r in await db.get_recent_searches("tester")] == ["Somebody"]
        assert await db.get_unplayable_ids() == set()
    finally:
        await db.close()


async def test_new_columns_and_tables_work_after_an_upgrade(tmp_path: Path) -> None:
    path = tmp_path / "old.db"
    _make_old_database(path)
    db = Database(path)
    await db.connect()
    try:
        values = dict(
            username="tester",
            track_id="ext:deezer:1",
            navidrome_id=None,
            title="Old Find",
            artist="Somebody",
            album="",
            genre=None,
            artwork_url=None,
            source="discovery",
            event_type="skip",
            listened_sec=3,
            duration_sec=201,
            hour_of_day=8,
            mood=None,
            event_uid="play-1:end",
            device="Phone",
        )
        first = await db.record_listening_event(**values)
        assert await db.record_listening_event(**values) == first

        assert await db.mark_unplayable("ext:deezer:1") > time.time()
        assert await db.get_unplayable_ids() == {"ext:deezer:1"}

        newer = catalog_track("Somebody", "Old Find", year=2024, id="ext:deezer:1")
        await db.upsert_discovery_tracks([newer])
        assert (await db.get_discovery_track("ext:deezer:1")).year == 2024

        await db.set_feedback("tester", kind="artist", item_key="somebody", label="Somebody")
        await db.set_playback_state("tester", "d", "Phone", {"queue": []}, 10)
        await db.set_loudness("ext:deezer:1", -9.0, -0.5)
        assert (await db.get_feedback("tester"))[0]["label"] == "Somebody"
        assert (await db.get_playback_state("tester"))["device_name"] == "Phone"
        assert await db.get_loudness() == {"ext:deezer:1": (-9.0, -0.5)}
    finally:
        await db.close()


async def test_upgrading_from_0_6_adds_liked_albums(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "six.db"
    with monkeypatch.context() as older:
        older.setattr("cadence.db.MIGRATIONS", MIGRATIONS[:1])
        db = Database(path)
        await db.connect()
        await db.set_feedback("tester", kind="artist", item_key="somebody", label="Somebody")
        await db.close()

    db = Database(path)
    await db.connect()
    try:
        assert (await db.get_feedback("tester"))[0]["label"] == "Somebody"
        assert await db.get_liked_albums("tester") == []
    finally:
        await db.close()


def _every_row(path: Path) -> dict[str, list[dict]]:
    with sqlite3.connect(path) as raw:
        raw.row_factory = sqlite3.Row
        tables = raw.execute("SELECT name FROM sqlite_master WHERE type = 'table'").fetchall()
        return {
            name: sorted((dict(r) for r in raw.execute(f"SELECT * FROM {name}")), key=repr)
            for (name,) in tables
        }


async def test_artists_are_looked_up_again_without_losing_what_the_listener_did(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "seven.db"
    stale = ["pool:All:2030-01-01", "mix:supermix:All:balanced:natural:", "shelves:All:morning"]
    kept = ["releases", "subjects", "radio-library", "finds-shown", "poolside"]
    with monkeypatch.context() as older:
        older.setattr("cadence.db.MIGRATIONS", MIGRATIONS[:2])
        db = Database(path)
        await db.connect()
        for key in (*stale, *kept):
            await db.set_mix_snapshot("tester", key, "2030-01-01", [key])
        await db.store_artist_fact(
            "somebody",
            name="Somebody",
            deezer_id="7",
            picture_url=None,
            genres=["Pop"],
            fans=900,
        )
        for kind, item in (("artist", "somebody"), ("track", "somebody::old find")):
            await db.set_feedback("tester", kind=kind, item_key=item, label="Somebody")
        await db.like_album(
            "tester",
            "ext:deezer-album:1",
            title="Record",
            artist="Somebody",
            year=2020,
            song_count=8,
            artwork_url=None,
        )
        for number, kind in enumerate(("play_start", "play_complete", "star", "save")):
            await db.record_listening_event(
                username="tester",
                track_id="ext:deezer:1",
                navidrome_id=None,
                title="Old Find",
                artist="Somebody",
                album="",
                genre=None,
                artwork_url=None,
                source="discovery",
                event_type=kind,
                listened_sec=200,
                duration_sec=201,
                hour_of_day=8,
                mood=None,
                event_uid=f"play-{number}",
                device="Phone",
            )
        await db.record_search_history("tester", "Somebody")
        await db.record_impressions("tester", ["somebody::old find"])
        await db.save_radio_session("r1", "tester", {"seed_artist": "Somebody"}, "balanced", [])
        await db.set_playback_state("tester", "d", "Phone", {"queue": []}, 10)
        await db.close()
    before = _every_row(path)

    db = Database(path)
    await db.connect()
    try:
        assert sorted(await db.get_mix_snapshot_keys("tester")) == sorted(kept)
    finally:
        await db.close()
    after = _every_row(path)

    untouched = set(before) - {"mix_snapshots", "artist_facts"}
    assert {"feedback", "liked_albums", "listening_events", "search_history"} <= untouched
    assert all(before[table] for table in ("feedback", "liked_albums", "listening_events"))
    assert {t: after[t] for t in untouched} == {t: before[t] for t in untouched}
    [old], [new] = before["artist_facts"], after["artist_facts"]
    assert new == {**old, "fetched_at": 0}


async def test_liking_an_album_again_keeps_its_day(db: Database, clock: Clock) -> None:
    async def _like(title: str) -> None:
        await db.like_album(
            "tester",
            "ext:deezer-album:1",
            title=title,
            artist="Somebody",
            year=2020,
            song_count=8,
            artwork_url=None,
        )

    await _like("First Name")
    [first] = await db.get_liked_albums("tester")
    clock.advance(days=3)
    await _like("Better Name")
    [again] = await db.get_liked_albums("tester")

    assert (again["title"], again["liked_at"]) == ("Better Name", first["liked_at"])
    await db.unlike_album("other", "ext:deezer-album:1")
    assert await db.get_liked_albums("tester"), "only the owner can unlike it"


async def test_opening_a_database_again_changes_nothing(tmp_path: Path) -> None:
    path = tmp_path / "old.db"
    _make_old_database(path)
    before = _dump(path)
    for _ in range(3):
        db = Database(path)
        await db.connect()
        await db.close()
    assert _dump(path) == before


async def test_a_failed_upgrade_leaves_the_old_database_as_it_was(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "old.db"
    _make_old_database(path)
    before = _dump(path)
    broken = ((*MIGRATIONS[0], "ALTER TABLE nowhere ADD COLUMN x"),)
    monkeypatch.setattr("cadence.db.MIGRATIONS", broken)

    db = Database(path)
    with pytest.raises(sqlite3.OperationalError):
        await db.connect()
    await db.close()

    assert _dump(path) == before
    assert "event_uid" not in _columns(path, "listening_events")


async def test_opening_tidies_up_what_nobody_needs_any_more(db: Database, clock: Clock) -> None:
    heard = catalog_track("A", "Heard Long Ago")
    saved = catalog_track("A", "Saved Long Ago", navidrome_id="s1")
    forgotten = catalog_track("A", "Never Used")
    await db.upsert_discovery_tracks([heard, saved, forgotten])
    await db.record_listening_event(
        username="tester",
        track_id=heard.id,
        navidrome_id=None,
        title=heard.title,
        artist="A",
        album="",
        genre=None,
        artwork_url=None,
        source="discovery",
        event_type="play_start",
        listened_sec=0,
        duration_sec=200,
        hour_of_day=1,
        mood=None,
    )
    await db.set_cache("short", 1, ttl_seconds=60)
    await db.save_radio_session("radio", "tester", {}, "balanced", [])

    clock.advance(days=121)
    await db.prune_expired()

    assert await db.get_discovery_track(heard.id)
    assert await db.get_discovery_track(saved.id)
    assert await db.get_discovery_track(forgotten.id) is None
    assert await db.get_radio_session("radio", "tester") is None
    async with db.conn.execute("SELECT COUNT(*) FROM external_cache") as cursor:
        assert (await cursor.fetchone())[0] == 0
    assert len(await db.get_listening_events("tester")) == 1


async def test_a_session_stops_working_the_moment_it_expires(db: Database, clock: Clock) -> None:
    await db.store_auth_session("live", "tester", "blob", int(time.time()) + 100)
    assert await db.get_auth_session("live")

    clock.advance(seconds=101)
    assert await db.get_auth_session("live") is None

    # The next sign-in also clears it away
    await db.store_auth_session("new", "tester", "blob", int(time.time()) + 100)
    async with db.conn.execute("SELECT session_id FROM auth_sessions") as cursor:
        assert [r[0] for r in await cursor.fetchall()] == ["new"]


async def test_many_writes_at_once_all_arrive(service: CadenceService) -> None:
    db = service.db
    track = service.navidrome.song_to_dto(service.navidrome.songs["s00-1"])
    await asyncio.gather(
        *(service.record_events(TESTER, [event(track, "play_start")]) for _ in range(40)),
        *(db.set_cache(f"k{n}", n) for n in range(40)),
        *(db.record_impressions("tester", [f"a::{n}"]) for n in range(40)),
        *(db.record_search_history("tester", f"query {n}") for n in range(40)),
    )
    assert len(await db.get_listening_events("tester", limit=100)) == 40
    assert [await db.get_cache(f"k{n}") for n in range(40)] == list(range(40))
    assert await db.get_impressions("tester", 0) == {f"a::{n}": 1 for n in range(40)}
    assert len(await db.get_recent_searches("tester", limit=100)) == 40


async def test_an_event_sent_twice_at_the_same_moment_counts_once(service: CadenceService) -> None:
    track = service.navidrome.song_to_dto(service.navidrome.songs["s00-1"])
    one = event(track, "play_start", event_id="play-7:start")
    ids = await asyncio.gather(*(service.record_events(TESTER, [one]) for _ in range(20)))
    assert len({found[0] for found in ids}) == 1
    assert len(await service.db.get_listening_events("tester")) == 1


async def test_a_resent_batch_counts_once(client, auth, service: CadenceService) -> None:
    track = as_json(service.navidrome.song_to_dto(service.navidrome.songs["s00-1"]))
    batch = {
        "events": [
            {"track": track, "event_type": "play_start", "event_id": "p1:start"},
            {"track": track, "event_type": "play_complete", "event_id": "p1:end"},
        ]
    }
    for _ in range(3):
        answer = await client.post("/api/v1/events/batch", json=batch, headers=auth)
        assert answer.json() == {"recorded": 2}
    assert len(await service.db.get_listening_events("tester")) == 2


async def test_two_listeners_may_use_the_same_event_id(service: CadenceService) -> None:
    from conftest import OTHER

    track = service.navidrome.song_to_dto(service.navidrome.songs["s00-1"])
    for who in (TESTER, OTHER):
        await service.record_events(who, [event(track, "play_start", event_id="1")])
    assert len(await service.db.get_listening_events("tester")) == 1
    assert len(await service.db.get_listening_events("other")) == 1


async def test_a_song_counts_as_shown_at_most_twice_a_day(db: Database, clock: Clock) -> None:
    async def shown() -> int:
        await db.record_impressions("tester", ["a::b", "a::b"])
        return (await db.get_impressions("tester", 0))["a::b"]

    assert await shown() == 1
    clock.advance(hours=11)
    assert await shown() == 1
    clock.advance(hours=1, seconds=1)
    assert await shown() == 2, "twelve hours after it last counted"


async def test_the_pause_for_an_unplayable_track_grows_and_clears(
    db: Database, clock: Clock
) -> None:
    track = catalog_track("A", "Broken")
    await db.upsert_discovery_tracks([track])

    pauses = []
    for _ in range(6):
        now = int(time.time())
        pauses.append(round((await db.mark_unplayable(track.id) - now) / 3600))
    assert pauses == [6, 24, 96, 336, 336, 336]

    await db.clear_unplayable(track.id)
    assert await db.get_unplayable_ids() == set()
    now = int(time.time())
    assert round((await db.mark_unplayable(track.id) - now) / 3600) == 6, "it starts over"

    clock.advance(hours=6, seconds=1)
    assert await db.get_unplayable_ids() == set()


async def test_marking_a_track_nobody_knows_does_nothing(db: Database) -> None:
    assert await db.mark_unplayable("ext:deezer:404") == 0
    assert await db.get_unplayable_ids() == set()


async def test_blank_catalog_fields_never_erase_known_ones(db: Database) -> None:
    full = catalog_track("A", "Song", album="Record", duration=200, year=2020, genre="Pop")
    await db.upsert_discovery_tracks([full])
    bare = full.model_copy(
        update={
            "album": "",
            "duration_sec": 0,
            "year": None,
            "genre": None,
            "preview_url": None,
            "artwork_url": None,
        }
    )
    await db.upsert_discovery_tracks([bare])
    kept = await db.get_discovery_track(full.id)
    assert (kept.album, kept.duration_sec, kept.year, kept.genre) == ("Record", 200, 2020, "Pop")
    assert kept.preview_url == full.preview_url and kept.artwork_url == full.artwork_url


async def test_a_track_a_client_reports_cannot_point_at_a_file_or_an_address(
    db: Database,
) -> None:
    sneaky = catalog_track(
        "A", "Planted", navidrome_id="s00-1", preview_url="https://evil.example/x.mp3"
    )
    await db.remember_client_track(sneaky)
    stored = await db.get_discovery_track(sneaky.id)
    assert stored.navidrome_id is None and stored.preview_url is None

    real = catalog_track("A", "Real")
    await db.upsert_discovery_tracks([real])
    await db.remember_client_track(real.model_copy(update={"title": "Renamed by a client"}))
    assert (await db.get_discovery_track(real.id)).title == "Real"


async def test_an_older_playback_report_never_replaces_a_newer_one(db: Database) -> None:
    assert await db.set_playback_state("tester", "phone", "Phone", {"v": 1}, 100)
    assert not await db.set_playback_state("tester", "desk", "Desk", {"v": 2}, 99)
    assert (await db.get_playback_state("tester"))["payload"] == {"v": 1}
    assert await db.set_playback_state("tester", "desk", "Desk", {"v": 3}, 100)


async def test_a_mix_is_stored_for_its_day(db: Database, clock: Clock) -> None:
    await db.set_mix_snapshot("tester", "mix:a", "2030-01-01", [1])
    assert await db.get_mix_snapshot("tester", "mix:a", "2030-01-01") == [1]
    assert await db.get_mix_snapshot("tester", "mix:a", "2030-01-02") is None
    assert await db.get_mix_snapshot("tester", "mix:a") == [1]
    assert await db.get_mix_snapshot("other", "mix:a") is None

    clock.advance(days=13)
    await db.set_mix_snapshot("tester", "mix:b", "2030-01-14", [2])
    assert await db.get_mix_snapshot("tester", "mix:a") == [1], "kept for a day off"

    clock.advance(days=2)
    await db.set_mix_snapshot("tester", "mix:b", "2030-01-16", [3])
    assert await db.get_mix_snapshot("tester", "mix:a") is None, "old versions are cleared"


async def test_using_a_closed_database_says_so(tmp_path: Path) -> None:
    db = Database(tmp_path / "x.db")
    with pytest.raises(RuntimeError, match="not connected"):
        await db.get_cache("k")
