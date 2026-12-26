"""Turns the raw event log into plays: one record for every time a song was heard."""

from collections.abc import Iterable
from dataclasses import dataclass
from datetime import UTC, date, datetime, timedelta
from typing import Any

from cadence.clients.catalog import normalize_key
from cadence.models import TrackDTO

_ATTACH_WINDOW_SEC = 3 * 3600
_LONG_LISTEN_SEC = 240.0
_LONGEST_PAUSE_SEC = 600


@dataclass(slots=True)
class Play:
    key: str
    track: TrackDTO
    started_at: int
    hour: int
    duration_sec: int
    listened_sec: float = 0.0
    finished: bool | None = None
    skipped: bool = False
    ended: bool = False
    device: str | None = None

    @property
    def local_date(self) -> date:
        """Calendar day where the listener was, worked out from the hour the player reported."""
        started = datetime.fromtimestamp(self.started_at, UTC)
        return (started + timedelta(hours=hours_from_utc(self.hour, started.hour))).date()


def hours_from_utc(local_hour: int, utc_hour: int) -> int:
    """Where a listener is, from the hour they see. Covers Hawaii (-10) to New Zealand (+13)."""
    return (local_hour - utc_hour + 10) % 24 - 10


def counts_as_finished(listened_sec: float, duration_sec: int) -> bool:
    """Half the song or four minutes, the usual rule for a counted play."""
    if duration_sec <= 0:
        return False
    return listened_sec >= min(duration_sec * 0.5, _LONG_LISTEN_SEC)


def track_from_event(row: dict[str, Any]) -> TrackDTO:
    nav_id = row.get("navidrome_id")
    in_library = bool(nav_id) or row.get("source") == "library"
    return TrackDTO(
        id=str(row.get("track_id") or ""),
        title=str(row.get("title") or ""),
        artist=str(row.get("artist") or ""),
        album=str(row.get("album") or ""),
        duration_sec=int(row.get("duration_sec") or 0),
        artwork_url=row.get("artwork_url"),
        source="library" if in_library else "discovery",
        in_library=in_library,
        is_preview=not in_library,
        navidrome_id=nav_id,
        genre=row.get("genre"),
    )


def build_plays(events: Iterable[dict[str, Any]]) -> list[Play]:
    """Join starts and endings into plays, oldest first.

    Players differ in what they report: some send the ending at 75% of the song, some send it
    twice, some repeat the start after a pause, and older versions lost it completely. When the
    ending is missing, the start of the next song tells how long this one was playing.
    """
    plays: list[Play] = []
    latest: dict[str, Play] = {}

    for row in sorted(events, key=lambda r: (int(r["created_at"]), int(r.get("id") or 0))):
        kind = row.get("event_type")
        if kind not in ("play_start", "play_complete", "skip"):
            continue
        key = normalize_key(str(row.get("artist") or ""), str(row.get("title") or ""))
        if not key:
            continue
        at = int(row["created_at"])
        listened = max(0.0, float(row.get("listened_sec") or 0.0))
        duration = int(row.get("duration_sec") or 0)
        current = latest.get(key)

        if kind == "play_start":
            repeated_start = (
                current is not None
                and current is plays[-1]
                and not current.ended
                and at - current.started_at < max(duration, 60)
            )
            if repeated_start:
                continue
        elif current is not None and at - current.started_at <= _ATTACH_WINDOW_SEC:
            current.duration_sec = duration or current.duration_sec
            current.listened_sec = max(current.listened_sec, listened)
            if kind == "play_complete" or counts_as_finished(listened, current.duration_sec):
                current.finished = True
                current.skipped = False
            elif not current.finished:
                current.finished = False
                current.skipped = True
            current.ended = True
            continue

        play = Play(
            key=key,
            track=track_from_event(row),
            started_at=at if kind == "play_start" else at - int(listened),
            hour=int(row.get("hour_of_day") or 0) % 24,
            duration_sec=duration,
            listened_sec=listened,
            device=row.get("device"),
        )
        if kind != "play_start":
            play.ended = True
            play.finished = kind == "play_complete" or counts_as_finished(listened, duration)
            play.skipped = not play.finished
        plays.append(play)
        latest[key] = play

    plays.sort(key=lambda p: p.started_at)
    for index, play in enumerate(plays):
        if play.duration_sec <= 0 or play.skipped or index + 1 >= len(plays):
            continue
        until_next = plays[index + 1].started_at - play.started_at
        if not play.ended and until_next > play.duration_sec + _LONGEST_PAUSE_SEC:
            continue  # The app was closed at some point, and nobody knows when
        play.listened_sec = max(play.listened_sec, float(min(play.duration_sec, until_next)))
        if play.finished is None:
            play.finished = counts_as_finished(play.listened_sec, play.duration_sec)
    return plays
