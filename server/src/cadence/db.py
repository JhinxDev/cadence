"""SQLite persistence layer for Cadence cache, discovery registry, and sessions."""

import asyncio
import json
import time
from pathlib import Path
from typing import Any

import aiosqlite

from cadence.models import TrackDTO

SCHEMA_SQL = """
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

# Ordered, additive migrations. Each entry runs once and is recorded in PRAGMA user_version.
MIGRATIONS: tuple[tuple[str, ...], ...] = (
    (
        "ALTER TABLE listening_events ADD COLUMN event_uid TEXT",
        "ALTER TABLE listening_events ADD COLUMN device TEXT",
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_listening_event_uid "
        "ON listening_events(username, event_uid) WHERE event_uid IS NOT NULL",
        "ALTER TABLE discovery_tracks ADD COLUMN year INTEGER",
        "ALTER TABLE discovery_tracks ADD COLUMN unplayable_until INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE discovery_tracks ADD COLUMN failure_count INTEGER NOT NULL DEFAULT 0",
        """
        CREATE TABLE IF NOT EXISTS artist_facts (
            artist_key TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            deezer_id TEXT,
            picture_url TEXT,
            genres_json TEXT NOT NULL DEFAULT '[]',
            fans INTEGER NOT NULL DEFAULT 0,
            fetched_at INTEGER NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS impressions (
            username TEXT NOT NULL,
            track_key TEXT NOT NULL,
            shown_count INTEGER NOT NULL DEFAULT 1,
            last_shown_at INTEGER NOT NULL,
            PRIMARY KEY (username, track_key)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS feedback (
            username TEXT NOT NULL,
            kind TEXT NOT NULL,
            item_key TEXT NOT NULL,
            label TEXT NOT NULL,
            subtitle TEXT,
            artwork_url TEXT,
            created_at INTEGER NOT NULL,
            PRIMARY KEY (username, kind, item_key)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS mix_snapshots (
            username TEXT NOT NULL,
            snapshot_key TEXT NOT NULL,
            day TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY (username, snapshot_key)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS playback_state (
            username TEXT PRIMARY KEY,
            device_id TEXT NOT NULL,
            device_name TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS loudness (
            track_id TEXT PRIMARY KEY,
            integrated_lufs REAL,
            true_peak_db REAL,
            analyzed_at INTEGER NOT NULL
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_radio_sessions_created ON radio_sessions(created_at)",
    ),
    (
        """
        CREATE TABLE IF NOT EXISTS liked_albums (
            username TEXT NOT NULL,
            album_id TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT NOT NULL,
            year INTEGER,
            song_count INTEGER NOT NULL DEFAULT 0,
            artwork_url TEXT,
            liked_at INTEGER NOT NULL,
            PRIMARY KEY (username, album_id)
        )
        """,
    ),
    (
        # Artists were once looked up by name alone, which could bring a namesake's facts and
        # songs. Both are made again; nothing the listener did is touched
        "UPDATE artist_facts SET fetched_at = 0",
        "DELETE FROM mix_snapshots WHERE snapshot_key LIKE 'pool:%'"
        " OR snapshot_key LIKE 'mix:%' OR snapshot_key LIKE 'shelves:%'",
    ),
)

_RADIO_SESSION_KEEP_SEC = 14 * 86400
_DISCOVERY_KEEP_SEC = 120 * 86400


class Database:
    """Async SQLite store managing Cadence runtime state."""

    def __init__(self, db_path: Path) -> None:
        self.db_path = db_path
        self._conn: aiosqlite.Connection | None = None
        self._write_lock = asyncio.Lock()

    async def connect(self) -> None:
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._conn = await aiosqlite.connect(self.db_path)
        self._conn.row_factory = aiosqlite.Row
        await self._conn.execute("PRAGMA journal_mode=WAL;")
        await self._conn.execute("PRAGMA busy_timeout=5000;")
        await self._conn.execute("PRAGMA synchronous=NORMAL;")
        await self._conn.executescript(SCHEMA_SQL)
        await self._conn.commit()
        await self._migrate()
        await self.prune_expired()

    async def _migrate(self) -> None:
        async with self.conn.execute("PRAGMA user_version") as cur:
            row = await cur.fetchone()
        current = int(row[0]) if row else 0
        for version, statements in enumerate(MIGRATIONS, start=1):
            if version <= current:
                continue
            try:
                await self.conn.execute("BEGIN IMMEDIATE")
                for statement in statements:
                    await self.conn.execute(statement)
                await self.conn.execute(f"PRAGMA user_version = {version}")
                await self.conn.commit()
            except BaseException:
                await self.conn.rollback()
                raise

    async def close(self) -> None:
        if self._conn is not None:
            await self._conn.close()
            self._conn = None

    @property
    def conn(self) -> aiosqlite.Connection:
        if self._conn is None:
            raise RuntimeError("Database is not connected")
        return self._conn

    async def prune_expired(self) -> None:
        """Delete expired cache rows and sessions, old radio sessions and unused discoveries."""
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute("DELETE FROM external_cache WHERE expires_at < ?", (now,))
            await self.conn.execute("DELETE FROM auth_sessions WHERE expires_at <= ?", (now,))
            await self.conn.execute(
                "DELETE FROM radio_sessions WHERE created_at < ?", (now - _RADIO_SESSION_KEEP_SEC,)
            )
            await self.conn.execute(
                "DELETE FROM discovery_tracks WHERE updated_at < ? AND navidrome_id IS NULL "
                "AND ext_id NOT IN (SELECT track_id FROM listening_events)",
                (now - _DISCOVERY_KEEP_SEC,),
            )
            await self.conn.commit()

    async def get_cache(self, key: str) -> Any | None:
        now = int(time.time())
        async with self.conn.execute(
            "SELECT payload_json, expires_at FROM external_cache WHERE cache_key = ?",
            (key,),
        ) as cur:
            row = await cur.fetchone()
        if row is None or int(row["expires_at"]) < now:
            return None
        try:
            return json.loads(row["payload_json"])
        except json.JSONDecodeError:
            return None

    async def set_cache(self, key: str, payload: Any, ttl_seconds: int = 3600) -> None:
        expires_at = int(time.time()) + ttl_seconds
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO external_cache(cache_key, payload_json, expires_at)
                VALUES(?, ?, ?)
                ON CONFLICT(cache_key) DO UPDATE SET
                    payload_json = excluded.payload_json,
                    expires_at = excluded.expires_at
                """,
                (key, json.dumps(payload), expires_at),
            )
            await self.conn.commit()

    async def upsert_discovery_track(self, track: TrackDTO) -> None:
        await self.upsert_discovery_tracks([track], any_source=True)

    async def upsert_discovery_tracks(
        self, tracks: list[TrackDTO], *, any_source: bool = False
    ) -> None:
        """Store catalog tracks. Blank incoming fields never overwrite known values."""
        rows = [
            (
                t.id,
                t.title,
                t.artist,
                t.album,
                t.duration_sec,
                t.artwork_url,
                t.preview_url,
                t.deezer_id,
                t.isrc,
                t.bpm,
                json.dumps([t.genre] if t.genre else []),
                t.navidrome_id,
                t.year,
                int(time.time()),
            )
            for t in tracks
            if any_source or t.source == "discovery"
        ]
        if not rows:
            return
        async with self._write_lock:
            await self.conn.executemany(
                """
                INSERT INTO discovery_tracks(
                    ext_id, title, artist, album, duration_sec, artwork_url, preview_url,
                    deezer_id, isrc, bpm, genres_json, navidrome_id, year, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(ext_id) DO UPDATE SET
                    title = excluded.title,
                    artist = excluded.artist,
                    album = CASE WHEN excluded.album != '' THEN excluded.album
                                 ELSE discovery_tracks.album END,
                    duration_sec = CASE WHEN excluded.duration_sec > 0 THEN excluded.duration_sec
                                        ELSE discovery_tracks.duration_sec END,
                    artwork_url = COALESCE(excluded.artwork_url, discovery_tracks.artwork_url),
                    preview_url = COALESCE(excluded.preview_url, discovery_tracks.preview_url),
                    deezer_id = COALESCE(excluded.deezer_id, discovery_tracks.deezer_id),
                    isrc = COALESCE(excluded.isrc, discovery_tracks.isrc),
                    bpm = COALESCE(excluded.bpm, discovery_tracks.bpm),
                    genres_json = CASE WHEN excluded.genres_json != '[]' THEN excluded.genres_json
                                       ELSE discovery_tracks.genres_json END,
                    navidrome_id = COALESCE(excluded.navidrome_id, discovery_tracks.navidrome_id),
                    year = COALESCE(excluded.year, discovery_tracks.year),
                    updated_at = excluded.updated_at
                """,
                rows,
            )
            await self.conn.commit()

    async def remember_client_track(self, track: TrackDTO) -> None:
        """Keep a track a client reported, without trusting it to change what we already know.

        The client only supplies descriptive fields: links to a library file or a remote audio
        address always come from the server's own catalog lookups.
        """
        safe = track.model_copy(update={"navidrome_id": None, "preview_url": None})
        async with self.conn.execute(
            "SELECT 1 FROM discovery_tracks WHERE ext_id = ?", (track.id,)
        ) as cur:
            known = await cur.fetchone()
        if known is None:
            await self.upsert_discovery_tracks([safe], any_source=True)

    async def mark_unplayable(self, ext_id: str) -> int:
        """Record a failed stream and return the time until which the track is left out."""
        now = int(time.time())
        async with self._write_lock:
            async with self.conn.execute(
                "SELECT failure_count FROM discovery_tracks WHERE ext_id = ?", (ext_id,)
            ) as cur:
                row = await cur.fetchone()
            if row is None:
                return 0
            failures = int(row["failure_count"] or 0) + 1
            hours = min(24 * 14, 6 * 4 ** (failures - 1))
            until = now + hours * 3600
            await self.conn.execute(
                "UPDATE discovery_tracks SET failure_count = ?, unplayable_until = ? "
                "WHERE ext_id = ?",
                (failures, until, ext_id),
            )
            await self.conn.commit()
            return until

    async def clear_unplayable(self, ext_id: str) -> bool:
        """Allow a track again. True when it had failed before."""
        async with self._write_lock:
            async with self.conn.execute(
                "UPDATE discovery_tracks SET failure_count = 0, unplayable_until = 0 "
                "WHERE ext_id = ? AND failure_count > 0",
                (ext_id,),
            ) as cur:
                changed = cur.rowcount > 0
            await self.conn.commit()
        return changed

    async def get_unplayable_ids(self) -> set[str]:
        async with self.conn.execute(
            "SELECT ext_id FROM discovery_tracks WHERE unplayable_until > ?", (int(time.time()),)
        ) as cur:
            return {str(row["ext_id"]) for row in await cur.fetchall()}

    async def get_discovery_track(self, ext_id: str) -> TrackDTO | None:
        async with self.conn.execute(
            "SELECT * FROM discovery_tracks WHERE ext_id = ?",
            (ext_id,),
        ) as cur:
            row = await cur.fetchone()
        if row is None:
            return None
        return self._discovery_row_to_track(row)

    @staticmethod
    def _discovery_row_to_track(row: aiosqlite.Row) -> TrackDTO:
        genres = json.loads(row["genres_json"] or "[]")
        nav_id = row["navidrome_id"]
        return TrackDTO(
            id=row["ext_id"],
            title=row["title"],
            artist=row["artist"],
            album=row["album"] or "",
            duration_sec=int(row["duration_sec"] or 0),
            artwork_url=row["artwork_url"],
            source="discovery",
            in_library=bool(nav_id),
            is_preview=not bool(nav_id),
            navidrome_id=nav_id,
            year=row["year"],
            genre=genres[0] if genres else None,
            bpm=row["bpm"],
            preview_url=row["preview_url"],
            deezer_id=row["deezer_id"],
            isrc=row["isrc"],
        )

    async def mark_discovery_saved(self, ext_id: str, navidrome_id: str) -> None:
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute(
                "UPDATE discovery_tracks SET navidrome_id = ?, updated_at = ? WHERE ext_id = ?",
                (navidrome_id, now, ext_id),
            )
            await self.conn.commit()

    async def clear_navidrome_link(self, navidrome_id: str) -> None:
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute(
                "UPDATE discovery_tracks SET navidrome_id = NULL, updated_at = ? "
                "WHERE navidrome_id = ?",
                (now, navidrome_id),
            )
            await self.conn.commit()

    async def save_radio_session(
        self,
        session_id: str,
        username: str,
        seed: dict[str, Any],
        mode: str,
        served_keys: list[str],
    ) -> None:
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO radio_sessions(
                    session_id, username, seed_json, mode, served_keys_json, created_at
                )
                VALUES(?, ?, ?, ?, ?, ?)
                ON CONFLICT(session_id) DO UPDATE SET
                    mode = excluded.mode,
                    served_keys_json = excluded.served_keys_json
                """,
                (session_id, username, json.dumps(seed), mode, json.dumps(served_keys), now),
            )
            await self.conn.commit()

    async def get_radio_session(self, session_id: str, username: str) -> dict[str, Any] | None:
        async with self.conn.execute(
            "SELECT * FROM radio_sessions WHERE session_id = ? AND username = ?",
            (session_id, username),
        ) as cur:
            row = await cur.fetchone()
        if row is None:
            return None
        return {
            "session_id": row["session_id"],
            "username": row["username"],
            "seed": json.loads(row["seed_json"]),
            "mode": row["mode"],
            "served_keys": json.loads(row["served_keys_json"]),
            "created_at": int(row["created_at"]),
        }

    async def store_auth_session(
        self, session_id: str, username: str, secret_blob: str, expires_at: int
    ) -> None:
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute("DELETE FROM auth_sessions WHERE expires_at <= ?", (now,))
            await self.conn.execute(
                """
                INSERT INTO auth_sessions(session_id, username, secret_blob, expires_at, created_at)
                VALUES(?, ?, ?, ?, ?)
                ON CONFLICT(session_id) DO UPDATE SET
                    username = excluded.username,
                    secret_blob = excluded.secret_blob,
                    expires_at = excluded.expires_at
                """,
                (session_id, username, secret_blob, expires_at, now),
            )
            await self.conn.commit()

    async def get_auth_session(self, session_id: str) -> dict[str, Any] | None:
        now = int(time.time())
        async with self.conn.execute(
            "SELECT * FROM auth_sessions WHERE session_id = ? AND expires_at > ?",
            (session_id, now),
        ) as cur:
            row = await cur.fetchone()
        if row is None:
            return None
        return {
            "session_id": row["session_id"],
            "username": row["username"],
            "secret_blob": row["secret_blob"],
            "expires_at": int(row["expires_at"]),
        }

    async def record_listening_event(
        self,
        *,
        username: str,
        track_id: str,
        navidrome_id: str | None,
        title: str,
        artist: str,
        album: str,
        genre: str | None,
        artwork_url: str | None,
        source: str,
        event_type: str,
        listened_sec: float,
        duration_sec: int,
        hour_of_day: int,
        mood: str | None,
        created_at: int | None = None,
        event_uid: str | None = None,
        device: str | None = None,
    ) -> int:
        """Store one event. A repeated ``event_uid`` returns the first row instead of adding one."""
        now = int(created_at if created_at is not None else time.time())
        safe_duration = max(0, int(duration_sec or 0))
        safe_listened = max(0.0, float(listened_sec or 0.0))
        ratio = min(1.0, safe_listened / safe_duration) if safe_duration > 0 else 0.0
        if event_type == "play_complete" and ratio < 0.75:
            ratio = 1.0
        async with self._write_lock:
            if event_uid:
                async with self.conn.execute(
                    "SELECT id FROM listening_events WHERE username = ? AND event_uid = ?",
                    (username, event_uid),
                ) as existing:
                    known = await existing.fetchone()
                if known is not None:
                    return int(known["id"])
            cur = await self.conn.execute(
                """
                INSERT INTO listening_events(
                    username, track_id, navidrome_id, title, artist, album,
                    genre, artwork_url, source, event_type, listened_sec,
                    duration_sec, completion_ratio, hour_of_day, mood, created_at,
                    event_uid, device
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    username,
                    track_id,
                    navidrome_id,
                    title,
                    artist,
                    album,
                    genre,
                    artwork_url,
                    source,
                    event_type,
                    safe_listened,
                    safe_duration,
                    ratio,
                    int(hour_of_day) % 24,
                    mood,
                    now,
                    event_uid,
                    device,
                ),
            )
            await self.conn.commit()
            return int(cur.lastrowid or 0)

    async def last_event_type(
        self, username: str, track_id: str, event_types: tuple[str, ...], since_ts: int
    ) -> str | None:
        """Which of these happened last to a track, looking back to ``since_ts``."""
        marks = ", ".join("?" * len(event_types))
        async with self.conn.execute(
            "SELECT event_type FROM listening_events WHERE username = ? AND track_id = ? "
            f"AND event_type IN ({marks}) AND created_at >= ? ORDER BY id DESC LIMIT 1",
            (username, track_id, *event_types, since_ts),
        ) as cur:
            row = await cur.fetchone()
        return str(row["event_type"]) if row else None

    async def get_listening_events(
        self,
        username: str,
        since_ts: int | None = None,
        limit: int = 800,
    ) -> list[dict[str, Any]]:
        if since_ts is not None:
            query = (
                "SELECT * FROM listening_events WHERE username = ? AND created_at >= ? "
                "ORDER BY created_at DESC, id DESC LIMIT ?"
            )
            params: tuple[Any, ...] = (username, since_ts, limit)
        else:
            query = (
                "SELECT * FROM listening_events WHERE username = ? "
                "ORDER BY created_at DESC, id DESC LIMIT ?"
            )
            params = (username, limit)
        async with self.conn.execute(query, params) as cur:
            rows = await cur.fetchall()
        return [dict(row) for row in rows]

    async def get_like_events(self, username: str) -> list[dict[str, Any]]:
        """Every like and unlike ever noted, oldest first. Likes don't age like plays do."""
        async with self.conn.execute(
            "SELECT * FROM listening_events WHERE username = ? "
            "AND event_type IN ('star', 'unstar') ORDER BY created_at, id",
            (username,),
        ) as cur:
            return [dict(row) for row in await cur.fetchall()]

    # Catalog albums the listener liked. Library albums are liked in Navidrome

    async def like_album(
        self,
        username: str,
        album_id: str,
        *,
        title: str,
        artist: str,
        year: int | None,
        song_count: int,
        artwork_url: str | None,
    ) -> None:
        """Liking an album again keeps the day it was first liked."""
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO liked_albums(
                    username, album_id, title, artist, year, song_count, artwork_url, liked_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(username, album_id) DO UPDATE SET
                    title = excluded.title,
                    artist = excluded.artist,
                    year = excluded.year,
                    song_count = excluded.song_count,
                    artwork_url = excluded.artwork_url
                """,
                (
                    username,
                    album_id,
                    title,
                    artist,
                    year,
                    song_count,
                    artwork_url,
                    int(time.time()),
                ),
            )
            await self.conn.commit()

    async def unlike_album(self, username: str, album_id: str) -> None:
        async with self._write_lock:
            await self.conn.execute(
                "DELETE FROM liked_albums WHERE username = ? AND album_id = ?",
                (username, album_id),
            )
            await self.conn.commit()

    async def get_liked_albums(self, username: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM liked_albums WHERE username = ? ORDER BY liked_at DESC, rowid DESC",
            (username,),
        ) as cur:
            return [dict(row) for row in await cur.fetchall()]

    async def record_search_history(
        self,
        username: str,
        query: str,
        kind: str = "query",
        artwork_url: str | None = None,
        subtitle: str | None = None,
    ) -> None:
        cleaned = " ".join(query.split()).strip()
        if not cleaned:
            return
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO search_history(
                    username, query, query_lower, kind, artwork_url, subtitle, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(username, query_lower) DO UPDATE SET
                    query = excluded.query,
                    kind = excluded.kind,
                    artwork_url = COALESCE(excluded.artwork_url, search_history.artwork_url),
                    subtitle = COALESCE(excluded.subtitle, search_history.subtitle),
                    created_at = excluded.created_at
                """,
                (username, cleaned, cleaned.lower(), kind, artwork_url, subtitle, now),
            )
            await self.conn.commit()

    async def get_recent_searches(self, username: str, limit: int = 8) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT * FROM search_history WHERE username = ? "
            "ORDER BY created_at DESC, id DESC LIMIT ?",
            (username, limit),
        ) as cur:
            rows = await cur.fetchall()
        return [dict(row) for row in rows]

    async def delete_search_history(self, username: str, query: str | None = None) -> int:
        async with self._write_lock:
            if query and query.strip():
                cur = await self.conn.execute(
                    "DELETE FROM search_history WHERE username = ? AND query_lower = ?",
                    (username, " ".join(query.split()).strip().lower()),
                )
            else:
                cur = await self.conn.execute(
                    "DELETE FROM search_history WHERE username = ?",
                    (username,),
                )
            await self.conn.commit()
            return int(cur.rowcount or 0)

    async def get_recent_discovery_tracks(self, limit: int = 100) -> list[TrackDTO]:
        async with self.conn.execute(
            "SELECT * FROM discovery_tracks WHERE navidrome_id IS NULL "
            "ORDER BY updated_at DESC LIMIT ?",
            (limit,),
        ) as cur:
            rows = await cur.fetchall()
        return [self._discovery_row_to_track(row) for row in rows]

    # Artist facts (genres, picture, reach) learned from the open catalog

    async def get_artist_facts(self) -> dict[str, dict[str, Any]]:
        async with self.conn.execute("SELECT * FROM artist_facts") as cur:
            rows = await cur.fetchall()
        return {
            str(row["artist_key"]): {
                "name": row["name"],
                "deezer_id": row["deezer_id"],
                "picture_url": row["picture_url"],
                "genres": json.loads(row["genres_json"] or "[]"),
                "fans": int(row["fans"] or 0),
                "fetched_at": int(row["fetched_at"]),
            }
            for row in rows
        }

    async def store_artist_fact(
        self,
        artist_key: str,
        *,
        name: str,
        deezer_id: str | None,
        picture_url: str | None,
        genres: list[str],
        fans: int,
    ) -> None:
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO artist_facts(
                    artist_key, name, deezer_id, picture_url, genres_json, fans, fetched_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(artist_key) DO UPDATE SET
                    name = excluded.name,
                    deezer_id = excluded.deezer_id,
                    picture_url = excluded.picture_url,
                    genres_json = excluded.genres_json,
                    fans = excluded.fans,
                    fetched_at = excluded.fetched_at
                """,
                (
                    artist_key,
                    name,
                    deezer_id,
                    picture_url,
                    json.dumps(genres),
                    fans,
                    int(time.time()),
                ),
            )
            await self.conn.commit()

    # What the listener has already been shown

    async def record_impressions(self, username: str, track_keys: list[str]) -> None:
        """Count a song as shown, at most once in twelve hours."""
        if not track_keys:
            return
        now = int(time.time())
        async with self._write_lock:
            await self.conn.executemany(
                """
                INSERT INTO impressions(username, track_key, shown_count, last_shown_at)
                VALUES (?, ?, 1, ?)
                ON CONFLICT(username, track_key) DO UPDATE SET
                    shown_count = impressions.shown_count + 1,
                    last_shown_at = excluded.last_shown_at
                WHERE excluded.last_shown_at - impressions.last_shown_at > 43200
                """,
                [(username, key, now) for key in dict.fromkeys(track_keys)],
            )
            await self.conn.commit()

    async def get_impressions(self, username: str, since_ts: int) -> dict[str, int]:
        async with self.conn.execute(
            "SELECT track_key, shown_count FROM impressions "
            "WHERE username = ? AND last_shown_at >= ?",
            (username, since_ts),
        ) as cur:
            return {str(r["track_key"]): int(r["shown_count"]) for r in await cur.fetchall()}

    # "Don't play this again"

    async def set_feedback(
        self,
        username: str,
        *,
        kind: str,
        item_key: str,
        label: str,
        subtitle: str | None = None,
        artwork_url: str | None = None,
    ) -> None:
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO feedback(
                    username, kind, item_key, label, subtitle, artwork_url, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(username, kind, item_key) DO UPDATE SET
                    label = excluded.label,
                    subtitle = excluded.subtitle,
                    artwork_url = excluded.artwork_url
                """,
                (username, kind, item_key, label, subtitle, artwork_url, int(time.time())),
            )
            await self.conn.commit()

    async def delete_feedback(self, username: str, kind: str, item_key: str) -> bool:
        async with self._write_lock:
            cur = await self.conn.execute(
                "DELETE FROM feedback WHERE username = ? AND kind = ? AND item_key = ?",
                (username, kind, item_key),
            )
            await self.conn.commit()
            return bool(cur.rowcount)

    async def get_feedback(self, username: str) -> list[dict[str, Any]]:
        async with self.conn.execute(
            "SELECT kind, item_key, label, subtitle, artwork_url, created_at FROM feedback "
            "WHERE username = ? ORDER BY created_at DESC",
            (username,),
        ) as cur:
            return [dict(row) for row in await cur.fetchall()]

    # Mixes that stay the same for a day

    async def get_mix_snapshot(
        self, username: str, snapshot_key: str, day: str | None = None
    ) -> Any | None:
        """The stored version for ``day``, or the latest one whatever its day."""
        async with self.conn.execute(
            "SELECT day, payload_json FROM mix_snapshots WHERE username = ? AND snapshot_key = ?",
            (username, snapshot_key),
        ) as cur:
            row = await cur.fetchone()
        if row is None or (day is not None and row["day"] != day):
            return None
        return json.loads(row["payload_json"])

    async def get_mix_snapshot_day(self, username: str, snapshot_key: str) -> str | None:
        async with self.conn.execute(
            "SELECT day FROM mix_snapshots WHERE username = ? AND snapshot_key = ?",
            (username, snapshot_key),
        ) as cur:
            row = await cur.fetchone()
        return row["day"] if row else None

    async def get_mix_snapshot_keys(self, username: str) -> list[str]:
        async with self.conn.execute(
            "SELECT snapshot_key FROM mix_snapshots WHERE username = ?", (username,)
        ) as cur:
            return [row["snapshot_key"] async for row in cur]

    async def set_mix_snapshot(
        self, username: str, snapshot_key: str, day: str, payload: Any
    ) -> None:
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute(
                "DELETE FROM mix_snapshots WHERE created_at < ?", (now - 14 * 86400,)
            )
            await self.conn.execute(
                """
                INSERT INTO mix_snapshots(username, snapshot_key, day, payload_json, created_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(username, snapshot_key) DO UPDATE SET
                    day = excluded.day,
                    payload_json = excluded.payload_json,
                    created_at = excluded.created_at
                """,
                (username, snapshot_key, day, json.dumps(payload), now),
            )
            await self.conn.commit()

    # One shared "now playing" so another device can carry on

    async def set_playback_state(
        self, username: str, device_id: str, device_name: str, payload: Any, updated_at: int
    ) -> bool:
        """Save the queue. An older report never replaces a newer one."""
        async with self._write_lock:
            cur = await self.conn.execute(
                """
                INSERT INTO playback_state(
                    username, device_id, device_name, payload_json, updated_at
                ) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(username) DO UPDATE SET
                    device_id = excluded.device_id,
                    device_name = excluded.device_name,
                    payload_json = excluded.payload_json,
                    updated_at = excluded.updated_at
                WHERE excluded.updated_at >= playback_state.updated_at
                """,
                (username, device_id, device_name, json.dumps(payload), updated_at),
            )
            await self.conn.commit()
            return bool(cur.rowcount)

    async def get_playback_state(self, username: str) -> dict[str, Any] | None:
        async with self.conn.execute(
            "SELECT * FROM playback_state WHERE username = ?", (username,)
        ) as cur:
            row = await cur.fetchone()
        if row is None:
            return None
        return {
            "device_id": row["device_id"],
            "device_name": row["device_name"],
            "payload": json.loads(row["payload_json"]),
            "updated_at": int(row["updated_at"]),
        }

    # Measured loudness, used to play every track at the same level

    async def set_loudness(
        self, track_id: str, integrated_lufs: float | None, true_peak_db: float | None
    ) -> None:
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO loudness(track_id, integrated_lufs, true_peak_db, analyzed_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(track_id) DO UPDATE SET
                    integrated_lufs = excluded.integrated_lufs,
                    true_peak_db = excluded.true_peak_db,
                    analyzed_at = excluded.analyzed_at
                """,
                (track_id, integrated_lufs, true_peak_db, int(time.time())),
            )
            await self.conn.commit()

    async def get_loudness(self) -> dict[str, tuple[float | None, float | None]]:
        async with self.conn.execute(
            "SELECT track_id, integrated_lufs, true_peak_db FROM loudness"
        ) as cur:
            return {
                str(r["track_id"]): (r["integrated_lufs"], r["true_peak_db"])
                for r in await cur.fetchall()
            }
