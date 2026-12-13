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
        await self.prune_expired()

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
        """Delete expired cache entries and expired auth sessions."""
        now = int(time.time())
        async with self._write_lock:
            await self.conn.execute("DELETE FROM external_cache WHERE expires_at < ?", (now,))
            await self.conn.execute("DELETE FROM auth_sessions WHERE expires_at <= ?", (now,))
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
        now = int(time.time())
        genres = [track.genre] if track.genre else []
        async with self._write_lock:
            await self.conn.execute(
                """
                INSERT INTO discovery_tracks(
                    ext_id, title, artist, album, duration_sec, artwork_url,
                    preview_url, deezer_id, isrc, bpm, genres_json, navidrome_id, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(ext_id) DO UPDATE SET
                    title = excluded.title,
                    artist = excluded.artist,
                    album = excluded.album,
                    duration_sec = excluded.duration_sec,
                    artwork_url = COALESCE(excluded.artwork_url, discovery_tracks.artwork_url),
                    preview_url = COALESCE(excluded.preview_url, discovery_tracks.preview_url),
                    deezer_id = COALESCE(excluded.deezer_id, discovery_tracks.deezer_id),
                    isrc = COALESCE(excluded.isrc, discovery_tracks.isrc),
                    bpm = COALESCE(excluded.bpm, discovery_tracks.bpm),
                    genres_json = CASE
                        WHEN excluded.genres_json != '[]' THEN excluded.genres_json
                        ELSE discovery_tracks.genres_json
                    END,
                    navidrome_id = COALESCE(excluded.navidrome_id, discovery_tracks.navidrome_id),
                    updated_at = excluded.updated_at
                """,
                (
                    track.id,
                    track.title,
                    track.artist,
                    track.album,
                    track.duration_sec,
                    track.artwork_url,
                    track.preview_url,
                    track.deezer_id,
                    track.isrc,
                    track.bpm,
                    json.dumps(genres),
                    track.navidrome_id,
                    now,
                ),
            )
            await self.conn.commit()

    async def upsert_discovery_tracks(self, tracks: list[TrackDTO]) -> None:
        discovery = [t for t in tracks if t.source == "discovery"]
        if not discovery:
            return
        now = int(time.time())
        rows = [
            (
                track.id,
                track.title,
                track.artist,
                track.album,
                track.duration_sec,
                track.artwork_url,
                track.preview_url,
                track.deezer_id,
                track.isrc,
                track.bpm,
                json.dumps([track.genre] if track.genre else []),
                track.navidrome_id,
                now,
            )
            for track in discovery
        ]
        async with self._write_lock:
            await self.conn.executemany(
                """
                INSERT INTO discovery_tracks(
                    ext_id, title, artist, album, duration_sec, artwork_url,
                    preview_url, deezer_id, isrc, bpm, genres_json, navidrome_id, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(ext_id) DO UPDATE SET
                    title = excluded.title,
                    artist = excluded.artist,
                    album = excluded.album,
                    duration_sec = excluded.duration_sec,
                    artwork_url = COALESCE(excluded.artwork_url, discovery_tracks.artwork_url),
                    preview_url = COALESCE(excluded.preview_url, discovery_tracks.preview_url),
                    deezer_id = COALESCE(excluded.deezer_id, discovery_tracks.deezer_id),
                    isrc = COALESCE(excluded.isrc, discovery_tracks.isrc),
                    bpm = COALESCE(excluded.bpm, discovery_tracks.bpm),
                    genres_json = CASE
                        WHEN excluded.genres_json != '[]' THEN excluded.genres_json
                        ELSE discovery_tracks.genres_json
                    END,
                    navidrome_id = COALESCE(excluded.navidrome_id, discovery_tracks.navidrome_id),
                    updated_at = excluded.updated_at
                """,
                rows,
            )
            await self.conn.commit()

    async def get_discovery_track(self, ext_id: str) -> TrackDTO | None:
        async with self.conn.execute(
            "SELECT * FROM discovery_tracks WHERE ext_id = ?",
            (ext_id,),
        ) as cur:
            row = await cur.fetchone()
        if row is None:
            return None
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
    ) -> int:
        now = int(created_at if created_at is not None else time.time())
        safe_duration = max(0, int(duration_sec or 0))
        safe_listened = max(0.0, float(listened_sec or 0.0))
        ratio = min(1.0, safe_listened / safe_duration) if safe_duration > 0 else 0.0
        if event_type == "play_complete" and ratio < 0.75:
            ratio = 1.0
        async with self._write_lock:
            cur = await self.conn.execute(
                """
                INSERT INTO listening_events(
                    username, track_id, navidrome_id, title, artist, album,
                    genre, artwork_url, source, event_type, listened_sec,
                    duration_sec, completion_ratio, hour_of_day, mood, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                ),
            )
            await self.conn.commit()
            return int(cur.lastrowid or 0)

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
        out: list[TrackDTO] = []
        for row in rows:
            genres = json.loads(row["genres_json"] or "[]")
            out.append(
                TrackDTO(
                    id=row["ext_id"],
                    title=row["title"],
                    artist=row["artist"],
                    album=row["album"] or "",
                    duration_sec=int(row["duration_sec"] or 0),
                    artwork_url=row["artwork_url"],
                    source="discovery",
                    in_library=False,
                    is_preview=True,
                    navidrome_id=None,
                    genre=genres[0] if genres else None,
                    bpm=row["bpm"],
                    preview_url=row["preview_url"],
                    deezer_id=row["deezer_id"],
                    isrc=row["isrc"],
                )
            )
        return out
