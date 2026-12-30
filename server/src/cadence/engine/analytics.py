"""What one listener plays, finishes and skips, and what that says about their taste."""

import math
import time
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

from cadence.clients.catalog import artist_key, lead_artist, normalize_key, split_artists
from cadence.engine.library import LibrarySnapshot
from cadence.engine.plays import Play, build_plays, track_from_event
from cadence.models import ArtistCardDTO, ListeningPulseDTO, TrackDTO

TIME_BUCKETS: dict[str, tuple[str, str]] = {
    "morning": ("Morning", "#F59E0B"),
    "afternoon": ("Afternoon", "#14B8A6"),
    "evening": ("Evening", "#FF5E3A"),
    "late_night": ("Late Night", "#8B5CF6"),
}

_DAY = 86400
_WEEK = 7 * _DAY
_SKIP_REST_SEC = 48 * 3600


def hour_to_bucket(hour: int) -> str:
    h = hour % 24
    if 5 <= h <= 11:
        return "morning"
    if 12 <= h <= 16:
        return "afternoon"
    if 17 <= h <= 21:
        return "evening"
    return "late_night"


def resolve_time_bucket(local_hour: int | None = None) -> tuple[str, str, str]:
    """Return (bucket_key, label, accent_hex) for the listener's local hour."""
    key = hour_to_bucket(local_hour if local_hour is not None else datetime.now().hour)
    label, accent = TIME_BUCKETS[key]
    return key, label, accent


@dataclass
class TrackAffinity:
    key: str
    track: TrackDTO
    plays_total: int = 0
    plays_7d: int = 0
    completes: int = 0
    skips: int = 0
    last_played_at: int = 0
    last_skipped_at: int = 0
    buckets: Counter[str] = field(default_factory=Counter)


@dataclass
class ArtistAffinity:
    name: str
    score: float = 0.0
    plays_total: int = 0
    plays_7d: int = 0
    completes: int = 0
    skips: int = 0
    last_played_at: int = 0
    artwork_url: str | None = None
    buckets: Counter[str] = field(default_factory=Counter)


@dataclass
class UserAnalytics:
    time_bucket: str
    time_label: str
    time_accent: str
    now: int = 0
    last_event_id: int = 0
    plays: list[Play] = field(default_factory=list)
    total_plays_7d: int = 0
    minutes_listened_7d: int = 0
    completion_rate: float = 0.0
    track_stats: dict[str, TrackAffinity] = field(default_factory=dict)
    artist_stats: dict[str, ArtistAffinity] = field(default_factory=dict)
    vibe_breakdown: dict[str, int] = field(default_factory=dict)
    recent_tracks: list[TrackDTO] = field(default_factory=list)
    skipped_keys_recent: set[str] = field(default_factory=set)
    liked_keys: set[str] = field(default_factory=set)
    liked_album_ids: set[str] = field(default_factory=set)  # Library albums
    liked_at: dict[str, int] = field(default_factory=dict)
    saved_at: dict[str, int] = field(default_factory=dict)
    worth_saving: list[TrackDTO] = field(default_factory=list)

    def artist_affinity(self, credit: str) -> ArtistAffinity | None:
        return self.artist_stats.get(artist_key(lead_artist(credit)))

    def track_affinity(self, artist: str, title: str) -> TrackAffinity | None:
        return self.track_stats.get(normalize_key(artist, title))

    def last_heard(self, key: str) -> int:
        stat = self.track_stats.get(key)
        return max(stat.last_played_at, stat.last_skipped_at) if stat else 0


def plural(count: int, word: str) -> str:
    return f"{count} {word}" if count == 1 else f"{count} {word}s"


def build_user_analytics(
    events: list[dict[str, Any]],
    *,
    library: LibrarySnapshot | None = None,
    local_hour: int | None = None,
    now_ts: int | None = None,
) -> UserAnalytics:
    now = int(now_ts if now_ts is not None else time.time())
    bucket, label, accent = resolve_time_bucket(local_hour)
    library = library or LibrarySnapshot()
    result = UserAnalytics(time_bucket=bucket, time_label=label, time_accent=accent, now=now)
    result.liked_album_ids = library.liked_album_ids
    artists = result.artist_stats
    tracks = result.track_stats

    def credited(credit: str) -> list[tuple[ArtistAffinity, float]]:
        """The lead artist gets full credit, guests a smaller share."""
        lead = lead_artist(credit)
        rows: list[tuple[ArtistAffinity, float]] = []
        for name in dict.fromkeys([lead, *split_artists(credit)]):
            key = artist_key(name)
            if not key or any(artist_key(row.name) == key for row, _ in rows):
                continue
            row = artists.setdefault(
                key, ArtistAffinity(name=name, artwork_url=library.artwork.get(key))
            )
            rows.append((row, 1.0 if name == lead else 0.3))
        return rows

    # Likes and play counts from Navidrome, so a new listener starts from what they already own
    for song in library.songs:
        plays = song.play_count or 0
        on_liked_album = song.album_id in library.liked_album_ids
        if not plays and not song.is_starred and not on_liked_album:
            continue
        key = normalize_key(song.artist, song.title)
        stat = tracks.setdefault(key, TrackAffinity(key=key, track=song))
        stat.plays_total = max(stat.plays_total, plays)
        stat.last_played_at = max(stat.last_played_at, library.last_played.get(song.id, 0))
        for row, share in credited(song.artist):
            liked = 2.0 if song.is_starred else 0.5 if on_liked_album else 0.0
            row.score += share * (liked + 1.2 * min(plays, 15))

    result.plays = build_plays(events)
    event_plays: Counter[str] = Counter()
    ended_7d = finished_7d = 0
    listened_7d = 0.0
    buckets_7d: Counter[str] = Counter()

    for play in result.plays:
        age = max(0, now - play.started_at)
        # Half of the weight fades within a week, the rest carries long-standing favourites
        weight = 0.55 * math.exp(-age / (5 * _DAY)) + 0.45 * math.exp(-age / (60 * _DAY))
        play_bucket = hour_to_bucket(play.hour)
        this_week = age <= _WEEK
        stat = tracks.get(play.key)
        if stat is None:
            stat = tracks[play.key] = TrackAffinity(
                key=play.key, track=library.by_key.get(play.key, play.track)
            )
        event_plays[play.key] += 1

        if this_week:
            listened_7d += play.listened_sec
            if play.finished is not None:
                ended_7d += 1
                finished_7d += int(play.finished)
        if play.skipped:
            stat.skips += 1
            stat.last_skipped_at = max(stat.last_skipped_at, play.started_at)
            for row, share in credited(play.track.artist):
                row.skips += 1
                row.score -= 2.0 * weight * share
            continue

        stat.last_played_at = max(stat.last_played_at, play.started_at)
        stat.buckets[play_bucket] += 1
        stat.completes += int(bool(play.finished))
        if this_week:
            stat.plays_7d += 1
            result.total_plays_7d += 1
            buckets_7d[TIME_BUCKETS[play_bucket][0]] += 1
        gain = 5.0 if play.finished else 1.0
        if play_bucket == bucket:
            gain *= 1.25
        for row, share in credited(play.track.artist):
            row.score += gain * weight * share
            row.plays_total += 1
            row.plays_7d += int(this_week)
            row.completes += int(bool(play.finished))
            row.last_played_at = max(row.last_played_at, play.started_at)
            row.buckets[play_bucket] += 1
            row.artwork_url = row.artwork_url or play.track.artwork_url

    for key, count in event_plays.items():
        tracks[key].plays_total = max(tracks[key].plays_total, count)

    for row in sorted(events, key=lambda r: (int(r["created_at"]), int(r.get("id") or 0))):
        result.last_event_id = max(result.last_event_id, int(row.get("id") or 0))
        kind = row.get("event_type")
        if kind not in ("save", "star", "unstar"):
            continue
        key = normalize_key(str(row.get("artist") or ""), str(row.get("title") or ""))
        if not key:
            continue
        if kind == "star":
            result.liked_keys.add(key)
            result.liked_at[key] = int(row["created_at"])
        elif kind == "unstar":
            result.liked_keys.discard(key)
            result.liked_at.pop(key, None)
        else:
            result.saved_at[key] = int(row["created_at"])
        track = track_from_event(row)
        tracks.setdefault(key, TrackAffinity(key=key, track=library.by_key.get(key, track)))
        age = max(0, now - int(row["created_at"]))
        weight = math.exp(-age / (45 * _DAY))
        for artist, share in credited(track.artist):
            artist.score += (-3.0 if kind == "unstar" else 6.0) * weight * share

    result.skipped_keys_recent = {
        key
        for key, stat in tracks.items()
        if stat.last_skipped_at > stat.last_played_at
        and now - stat.last_skipped_at <= _SKIP_REST_SEC
    }

    seen: set[str] = set()
    for play in reversed(result.plays):
        if play.key in seen or play.skipped or play.key in result.skipped_keys_recent:
            continue
        seen.add(play.key)
        result.recent_tracks.append(tracks[play.key].track)
        if len(result.recent_tracks) >= 20:
            break

    keepers = [
        stat
        for key, stat in tracks.items()
        if (key in result.liked_keys or (stat.completes >= 2 and stat.completes > stat.skips))
        and key not in library.by_key
        and not stat.track.in_library
        and key not in result.skipped_keys_recent
    ]
    keepers.sort(
        key=lambda s: (s.key in result.liked_keys, s.completes - s.skips, s.last_played_at),
        reverse=True,
    )
    for stat in keepers:
        times = f"{plural(stat.completes, 'time')}"
        liked = stat.key in result.liked_keys
        result.worth_saving.append(
            stat.track.model_copy(
                update={
                    "play_count": stat.plays_total or None,
                    "affinity_label": "Liked" if liked else f"Finished {times}",
                    "reason": "You liked it" if liked else f"You finished it {times}",
                }
            )
        )

    result.completion_rate = round(finished_7d / ended_7d, 2) if ended_7d else 0.0
    result.minutes_listened_7d = round(listened_7d / 60)
    result.vibe_breakdown = dict(buckets_7d)
    return result


def track_affinity_score(track: TrackDTO, analytics: UserAnalytics) -> float:
    """How much this listener likes a song, before thinking about when it was last heard."""
    score = 6.0 if track.is_starred else 0.0
    if not track.is_starred and track.album_id in analytics.liked_album_ids:
        score += 2.0  # A liked album says less about one song than a liked song does
    artist = analytics.artist_affinity(track.artist)
    if artist is not None:
        score += 5.0 * math.log1p(max(0.0, artist.score))
        if artist.buckets.get(analytics.time_bucket):
            score += 2.0
    stat = analytics.track_affinity(track.artist, track.title)
    plays = max(track.play_count or 0, stat.plays_total if stat else 0)
    score += 4.0 * math.log1p(plays)
    if stat is not None:
        score += 2.0 * min(stat.completes, 4) - 6.0 * stat.skips
        if stat.buckets.get(analytics.time_bucket):
            score += 2.0
    return score


def freshness_penalty(track: TrackDTO, analytics: UserAnalytics) -> float:
    """Rest songs that were just played, so favourites come back without repeating all day."""
    key = normalize_key(track.artist, track.title)
    if key in analytics.skipped_keys_recent:
        return 60.0
    heard = analytics.last_heard(key)
    if not heard:
        return 0.0
    days = max(0.0, (analytics.now - heard) / _DAY)
    return 18.0 * math.exp(-days / 2.0)


def explain(track: TrackDTO, analytics: UserAnalytics) -> TrackDTO:
    """Add a true, short note about why a song is here."""
    stat = analytics.track_affinity(track.artist, track.title)
    plays = max(track.play_count or 0, stat.plays_total if stat else 0)
    label = track.affinity_label
    reason = track.reason
    if plays >= 2:
        label = label or f"Played {plural(plays, 'time')}"
    elif track.is_starred:
        label = label or "Liked"
    elif not track.in_library and not plays:
        label = label or "New to you"
    if not reason:
        if track.is_starred:
            reason = "From your liked songs"
        elif plays >= 2:
            reason = f"You played it {plural(plays, 'time')}"
        elif track.in_library:
            reason = "From your library"
    return track.model_copy(
        update={
            "play_count": plays or None,
            "affinity_label": label,
            "reason": reason,
            "match_score": None,
        }
    )


def build_listening_pulse(
    analytics: UserAnalytics,
    *,
    top_artists: list[str],
    top_genres: list[str],
    top_tracks: list[TrackDTO],
    owns_artist: Any = None,
    hidden: set[str] | None = None,
) -> ListeningPulseDTO:
    """The last seven days in a few lines. ``hidden`` artists are counted but not named."""
    hidden = hidden or set()
    week = sorted(
        (a for key, a in analytics.artist_stats.items() if a.plays_7d and key not in hidden),
        key=lambda a: (a.plays_7d, a.score),
        reverse=True,
    )
    known = {artist_key(a.name) for a in week}
    rows = week[:5]
    for name in top_artists:
        if len(rows) >= 5:
            break
        stat = analytics.artist_stats.get(artist_key(name))
        if stat is not None and artist_key(name) not in known:
            rows.append(stat)

    artists = [
        ArtistCardDTO(
            id=f"pulse-art-{index}",
            name=row.name,
            reason=f"{plural(row.plays_7d, 'play')} this week" if row.plays_7d else "A favourite",
            artwork_url=row.artwork_url,
            in_library=bool(owns_artist(row.name)) if owns_artist else True,
            seed_artist=row.name,
        )
        for index, row in enumerate(rows)
    ]
    if analytics.total_plays_7d:
        headline = f"{plural(analytics.minutes_listened_7d, 'minute')} this week"
        subheadline = plural(analytics.total_plays_7d, "play")
        if artists:
            subheadline += f", mostly {artists[0].name}"
    else:
        headline = "Nothing played this week"
        subheadline = "Play something and your week shows up here"
    return ListeningPulseDTO(
        headline=headline,
        subheadline=subheadline,
        time_bucket=analytics.time_bucket,
        time_label=analytics.time_label,
        total_plays_7d=analytics.total_plays_7d,
        minutes_listened_7d=analytics.minutes_listened_7d,
        completion_rate=analytics.completion_rate,
        top_artists=artists,
        top_genres=top_genres[:5],
        top_tracks=top_tracks[:5],
        vibe_breakdown=analytics.vibe_breakdown,
    )
