"""Listening statistics counted from real plays."""

from collections import Counter, defaultdict
from datetime import date, timedelta

from cadence.clients.catalog import artist_key, lead_artist
from cadence.engine.plays import Play
from cadence.engine.taste import TasteProfile
from cadence.models import StatsDayDTO, StatsEntryDTO, StatsRange, StatsResponse

_RANGE_DAYS: dict[StatsRange, int | None] = {"week": 7, "month": 30, "year": 365, "all": None}


def _streak(days: set[date], today: date) -> int:
    """Days in a row with music, up to today. Today may still be quiet."""
    day = today if today in days else today - timedelta(days=1)
    count = 0
    while day in days:
        count += 1
        day -= timedelta(days=1)
    return count


def _minutes(plays: list[Play]) -> int:
    return round(sum(p.listened_sec for p in plays) / 60)


def build_stats(
    profile: TasteProfile, plays: list[Play], wanted: StatsRange, today: date, top: int = 10
) -> StatsResponse:
    dated = [(p.local_date, p) for p in plays]
    length = _RANGE_DAYS[wanted]
    start = today - timedelta(days=length - 1) if length else None
    chosen = [(d, p) for d, p in dated if start is None or d >= start]
    current = [p for _, p in chosen]
    heard = [p for p in current if not p.skipped]
    result = StatsResponse(
        range=wanted,
        plays=len(heard),
        minutes=_minutes(current),
        streak_days=_streak({d for d, p in dated if not p.skipped}, today),
    )
    if start is not None and length is not None:
        before = [p for d, p in dated if start - timedelta(days=length) <= d < start]
        has_history = any(d < start - timedelta(days=length - 1) for d, _ in dated)
        result.previous_minutes = _minutes(before) if before or has_history else None

    known_end = [p for p in current if p.finished is not None]
    if known_end:
        result.finished_share = round(sum(bool(p.finished) for p in known_end) / len(known_end), 2)

    by_track: dict[str, list[Play]] = defaultdict(list)
    by_artist: dict[str, list[Play]] = defaultdict(list)
    names: dict[str, str] = {}
    genre_plays: Counter[str] = Counter()
    genre_seconds: Counter[str] = Counter()
    for play in heard:
        artist = lead_artist(play.track.artist)
        key = artist_key(artist)
        names.setdefault(key, artist)
        by_track[play.key].append(play)
        by_artist[key].append(play)
        result.hours[play.hour] += 1
        for genre in profile.genres_of(play.track)[:1]:
            genre_plays[genre] += 1
            genre_seconds[genre] += round(play.listened_sec)
    result.distinct_tracks = len(by_track)
    result.distinct_artists = len(by_artist)
    if start is not None:
        earlier = {artist_key(lead_artist(p.track.artist)) for d, p in dated if d < start}
        result.new_artists = len(by_artist.keys() - earlier)
    else:
        result.new_artists = len(by_artist)

    monthly = length is None or length > 60
    buckets: dict[date, list[Play]] = defaultdict(list)
    for day, play in chosen:
        buckets[day.replace(day=1) if monthly else day].append(play)
    if buckets or start:
        cursor = start or min(buckets)
        cursor = cursor.replace(day=1) if monthly else cursor
        while cursor <= today:
            rows = buckets.get(cursor, [])
            result.days.append(
                StatsDayDTO(
                    date=cursor.isoformat(),
                    minutes=_minutes(rows),
                    plays=sum(not p.skipped for p in rows),
                )
            )
            if monthly:
                cursor = (cursor + timedelta(days=32)).replace(day=1)
            else:
                cursor += timedelta(days=1)

    def order(plays_of: list[Play]) -> tuple[int, float]:
        return len(plays_of), sum(p.listened_sec for p in plays_of)

    for key, rows in sorted(by_artist.items(), key=lambda kv: order(kv[1]), reverse=True)[:top]:
        fact = profile.facts.get(key) or {}
        result.top_artists.append(
            StatsEntryDTO(
                name=names[key],
                subtitle=", ".join(fact.get("genres", [])[:2]) or None,
                artwork_url=fact.get("picture_url")
                or profile.library.artwork.get(key)
                or rows[-1].track.artwork_url,
                plays=len(rows),
                minutes=_minutes(rows),
            )
        )
    for rows in sorted(by_track.values(), key=order, reverse=True)[:top]:
        track = profile.present(rows[-1].track)
        result.top_tracks.append(
            StatsEntryDTO(
                name=track.title,
                subtitle=track.artist,
                artwork_url=track.artwork_url,
                plays=len(rows),
                minutes=_minutes(rows),
                track=track,
            )
        )
    result.top_genres = [
        StatsEntryDTO(name=genre, plays=count, minutes=round(genre_seconds[genre] / 60))
        for genre, count in genre_plays.most_common(top)
    ]
    return result
