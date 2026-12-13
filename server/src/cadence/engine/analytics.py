"""Live listening telemetry, affinity scoring, and time-of-day intelligence."""

import math
import time
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

from cadence.clients.catalog import normalize_key
from cadence.models import ArtistCardDTO, ListeningPulseDTO, TrackDTO

TIME_BUCKETS: dict[str, tuple[str, str]] = {
    "morning": ("Morning", "#F59E0B"),
    "afternoon": ("Afternoon", "#14B8A6"),
    "evening": ("Evening", "#FF5E3A"),
    "late_night": ("Late Night", "#8B5CF6"),
}

_SKIP_SUPPRESS_SEC = 48 * 3600
_SEVEN_DAYS_SEC = 7 * 86400


def resolve_time_bucket(local_hour: int | None = None) -> tuple[str, str, str]:
    """Return (bucket_key, label, accent_hex) for the listener's local hour."""
    hour = local_hour % 24 if local_hour is not None else datetime.now().hour
    if 5 <= hour <= 11:
        key = "morning"
    elif 12 <= hour <= 16:
        key = "afternoon"
    elif 17 <= hour <= 21:
        key = "evening"
    else:
        key = "late_night"
    label, accent = TIME_BUCKETS[key]
    return key, label, accent


def hour_to_bucket(hour: int) -> str:
    h = hour % 24
    if 5 <= h <= 11:
        return "morning"
    if 12 <= h <= 16:
        return "afternoon"
    if 17 <= h <= 21:
        return "evening"
    return "late_night"


@dataclass
class TrackAffinity:
    key: str
    plays_total: int = 0
    plays_7d: int = 0
    completes: int = 0
    skips: int = 0
    completion_sum: float = 0.0
    completion_samples: int = 0
    last_played_at: int = 0
    last_skipped_at: int = 0
    listened_sec_7d: float = 0.0
    time_bucket_hits: Counter[str] = field(default_factory=Counter)
    source: str = "library"
    last_track: TrackDTO | None = None

    @property
    def avg_completion(self) -> float:
        if self.completion_samples <= 0:
            return 1.0 if self.completes > 0 else 0.0
        return min(1.0, self.completion_sum / self.completion_samples)


@dataclass
class ArtistAffinity:
    name: str
    score: float = 0.0
    plays_7d: int = 0
    completes: int = 0
    skips: int = 0
    last_played_at: int = 0
    artwork_url: str | None = None
    time_bucket_hits: Counter[str] = field(default_factory=Counter)


@dataclass
class UserAnalytics:
    time_bucket: str
    time_label: str
    time_accent: str
    last_event_id: int = 0
    total_plays_7d: int = 0
    minutes_listened_7d: int = 0
    completion_rate: float = 0.0
    track_stats: dict[str, TrackAffinity] = field(default_factory=dict)
    artist_stats: dict[str, ArtistAffinity] = field(default_factory=dict)
    genre_scores: Counter[str] = field(default_factory=Counter)
    vibe_breakdown: dict[str, int] = field(default_factory=dict)
    recent_tracks: list[TrackDTO] = field(default_factory=list)
    skipped_keys_recent: set[str] = field(default_factory=set)
    worth_saving_candidates: list[TrackDTO] = field(default_factory=list)
    top_track_dtos: list[TrackDTO] = field(default_factory=list)

    def artist_affinity(self, artist: str) -> ArtistAffinity | None:
        return self.artist_stats.get(artist.strip().lower())

    def track_affinity(self, artist: str, title: str) -> TrackAffinity | None:
        return self.track_stats.get(normalize_key(artist, title))


def build_user_analytics(
    events: list[dict[str, Any]],
    *,
    library_songs: list[dict[str, Any]] | None = None,
    library_keys: set[str] | None = None,
    local_hour: int | None = None,
    now_ts: int | None = None,
) -> UserAnalytics:
    """Aggregate SQLite listening events and Navidrome play counts into live analytics."""
    now = int(now_ts if now_ts is not None else time.time())
    bucket_key, bucket_label, bucket_accent = resolve_time_bucket(local_hour)

    track_stats: dict[str, TrackAffinity] = {}
    artist_stats: dict[str, ArtistAffinity] = {}
    genre_scores: Counter[str] = Counter()
    vibe_counts: Counter[str] = Counter(
        {"Morning": 0, "Afternoon": 0, "Evening": 0, "Late Night": 0}
    )

    last_event_id = 0
    total_plays_7d = 0
    listened_sec_7d = 0.0
    ended_plays_7d = 0
    completed_plays_7d = 0

    def ensure_artist(name: str, artwork: str | None = None) -> ArtistAffinity | None:
        clean = name.strip()
        if not clean:
            return None
        low = clean.lower()
        existing = artist_stats.get(low)
        if existing is None:
            existing = ArtistAffinity(name=clean, artwork_url=artwork)
            artist_stats[low] = existing
        elif not existing.artwork_url and artwork:
            existing.artwork_url = artwork
        return existing

    # Seed baseline play counts from Navidrome songs so day-1 users still have real signals
    for song in library_songs or []:
        title = str(song.get("title") or "").strip()
        artist = str(song.get("artist") or "").strip()
        if not title or not artist:
            continue
        key = normalize_key(artist, title)
        if not key:
            continue
        play_count = int(song.get("playCount") or 0)
        starred = bool(song.get("starred"))
        genre = song.get("genre")
        song_id = str(song.get("id") or "")
        cover_id = song.get("coverArt") or song_id
        artwork = f"/api/v1/artwork/{cover_id}" if cover_id else None

        art_entry = ensure_artist(artist, artwork)
        if play_count > 0 or starred:
            stat = track_stats.setdefault(key, TrackAffinity(key=key, source="library"))
            stat.plays_total = max(stat.plays_total, play_count)
            if play_count > 0:
                stat.completes = max(stat.completes, play_count)
                stat.completion_sum += min(play_count, 5)
                stat.completion_samples += min(play_count, 5)
            if stat.last_track is None and song_id:
                stat.last_track = TrackDTO(
                    id=song_id,
                    title=title,
                    artist=artist,
                    album=str(song.get("album") or ""),
                    duration_sec=int(song.get("duration") or 0),
                    artwork_url=artwork,
                    source="library",
                    in_library=True,
                    is_preview=False,
                    is_starred=starred,
                    navidrome_id=song_id,
                    year=song.get("year"),
                    genre=genre,
                    bpm=song.get("bpm"),
                    play_count=play_count if play_count > 0 else None,
                )
        if art_entry is not None:
            if play_count > 0:
                art_entry.score += min(play_count, 25) * 1.4
            if starred:
                art_entry.score += 3.5
        if genre:
            genre_scores[str(genre)] += (2 if starred else 0) + min(play_count, 10)

    # Events arrive newest-first from SQLite
    seen_recent_keys: set[str] = set()
    recent_tracks: list[TrackDTO] = []

    for row in events:
        eid = int(row.get("id") or 0)
        if eid > last_event_id:
            last_event_id = eid

        title = str(row.get("title") or "").strip()
        artist = str(row.get("artist") or "").strip()
        if not title or not artist:
            continue
        key = normalize_key(artist, title)
        if not key:
            continue

        created_at = int(row.get("created_at") or now)
        age_sec = max(0, now - created_at)
        recency_weight = math.exp(-age_sec / (4.0 * 86400.0))
        event_type = str(row.get("event_type") or "play_start")
        source = str(row.get("source") or "library")
        duration_sec = int(row.get("duration_sec") or 0)
        listened_sec = float(row.get("listened_sec") or 0.0)
        ratio = float(row.get("completion_ratio") or 0.0)
        hour = int(row.get("hour_of_day") or 0) % 24
        ev_bucket = hour_to_bucket(hour)
        ev_bucket_label = TIME_BUCKETS[ev_bucket][0]
        genre = row.get("genre")
        artwork_url = row.get("artwork_url")
        track_id = str(row.get("track_id") or "")
        nav_id = row.get("navidrome_id")

        stat = track_stats.setdefault(key, TrackAffinity(key=key, source=source))
        if source == "library" or nav_id:
            stat.source = "library"
        if created_at > stat.last_played_at and event_type != "skip":
            stat.last_played_at = created_at
        stat.time_bucket_hits[ev_bucket] += 1

        if stat.last_track is None and track_id:
            in_lib = bool(nav_id) or source == "library"
            stat.last_track = TrackDTO(
                id=track_id,
                title=title,
                artist=artist,
                album=str(row.get("album") or ""),
                duration_sec=duration_sec,
                artwork_url=artwork_url,
                source="library" if in_lib else "discovery",
                in_library=in_lib,
                is_preview=not in_lib,
                navidrome_id=nav_id,
                genre=genre,
            )

        art_entry = ensure_artist(artist, artwork_url)

        if event_type in ("play_start", "play_complete", "radio_seed"):
            if event_type != "play_complete":
                stat.plays_total += 1
            elif stat.plays_total == 0:
                stat.plays_total = 1

            if age_sec <= _SEVEN_DAYS_SEC:
                if event_type != "play_complete":
                    stat.plays_7d += 1
                    total_plays_7d += 1
                    vibe_counts[ev_bucket_label] += 1
                listened_sec_7d += listened_sec
                stat.listened_sec_7d += listened_sec

            if event_type == "play_complete":
                stat.completes += 1
                stat.completion_sum += max(ratio, 0.85)
                stat.completion_samples += 1
                if age_sec <= _SEVEN_DAYS_SEC:
                    ended_plays_7d += 1
                    completed_plays_7d += 1
            elif event_type == "play_start" and age_sec <= _SEVEN_DAYS_SEC and ratio >= 0.75:
                ended_plays_7d += 1
                completed_plays_7d += 1

            if art_entry is not None:
                boost = 4.2 if event_type == "play_complete" else 2.4
                if ev_bucket == bucket_key:
                    boost *= 1.3
                art_entry.score += boost * recency_weight
                if age_sec <= _SEVEN_DAYS_SEC and event_type != "play_complete":
                    art_entry.plays_7d += 1
                if event_type == "play_complete":
                    art_entry.completes += 1
                art_entry.last_played_at = max(art_entry.last_played_at, created_at)
                art_entry.time_bucket_hits[ev_bucket] += 1

            if genre:
                genre_scores[str(genre)] += 2 if event_type == "play_complete" else 1

            if key not in seen_recent_keys and stat.last_track is not None:
                seen_recent_keys.add(key)
                recent_tracks.append(stat.last_track)

        elif event_type == "skip":
            stat.skips += 1
            stat.completion_sum += min(ratio, 0.35)
            stat.completion_samples += 1
            stat.last_skipped_at = max(stat.last_skipped_at, created_at)
            if age_sec <= _SEVEN_DAYS_SEC:
                ended_plays_7d += 1
            if art_entry is not None:
                art_entry.skips += 1
                art_entry.score -= 1.8 * recency_weight

        elif event_type in ("save", "star"):
            stat.completes += 1
            if art_entry is not None:
                art_entry.score += 5.0 * recency_weight
            if genre:
                genre_scores[str(genre)] += 3

        elif event_type == "unstar" and art_entry is not None:
            art_entry.score -= 2.5 * recency_weight

    skipped_keys_recent: set[str] = set()
    for key, stat in track_stats.items():
        if (
            stat.last_skipped_at > 0
            and (now - stat.last_skipped_at) <= _SKIP_SUPPRESS_SEC
            and stat.last_skipped_at >= stat.last_played_at
        ):
            skipped_keys_recent.add(key)

    recent_tracks = [
        t for t in recent_tracks if normalize_key(t.artist, t.title) not in skipped_keys_recent
    ]

    # Worth saving: unowned discovery tracks that the listener completed or replayed
    owned_keys = library_keys or set()
    worth_saving_pairs: list[tuple[float, TrackDTO]] = []
    for key, stat in track_stats.items():
        dto = stat.last_track
        if dto is None:
            continue
        if dto.in_library or dto.source != "discovery" or key in owned_keys:
            continue
        if key in skipped_keys_recent:
            continue
        if stat.completes == 0 and stat.plays_total < 2:
            continue
        score = stat.completes * 6.0 + stat.plays_total * 2.5 + stat.avg_completion * 4.0
        reason = (
            f"Finished {stat.completes}x · Worth saving"
            if stat.completes >= 2
            else f"Replayed {stat.plays_total}x · Ready to save"
        )
        annotated = dto.model_copy(
            update={
                "play_count": stat.plays_total or None,
                "match_score": min(99, max(88, int(88 + min(11, score / 2)))),
                "affinity_label": (
                    f"Finished {stat.completes}x"
                    if stat.completes >= 1
                    else f"Replayed {stat.plays_total}x"
                ),
                "reason": reason,
            }
        )
        worth_saving_pairs.append((score, annotated))

    worth_saving_pairs.sort(key=lambda item: item[0], reverse=True)
    worth_saving_candidates = [item[1] for item in worth_saving_pairs]

    # Top tracks by combined plays + completions
    top_pairs: list[tuple[float, TrackDTO]] = []
    for stat in track_stats.values():
        dto = stat.last_track
        if dto is None or stat.plays_total <= 0:
            continue
        score = (
            stat.plays_total * 2.0 + stat.completes * 2.5 + stat.plays_7d * 3.0 - stat.skips * 2.0
        )
        label = (
            f"{stat.plays_total} plays"
            if stat.plays_total >= 2
            else ("Completed" if stat.completes > 0 else "Recent")
        )
        top_pairs.append(
            (
                score,
                dto.model_copy(
                    update={
                        "play_count": stat.plays_total,
                        "affinity_label": label,
                        "reason": dto.reason or f"Played {stat.plays_total}x",
                    }
                ),
            )
        )
    top_pairs.sort(key=lambda item: item[0], reverse=True)

    completion_rate = (
        round(completed_plays_7d / ended_plays_7d, 2)
        if ended_plays_7d > 0
        else (0.88 if total_plays_7d > 0 else 0.0)
    )
    minutes_7d = int(round(listened_sec_7d / 60.0))
    if minutes_7d == 0 and total_plays_7d > 0:
        minutes_7d = total_plays_7d * 3

    return UserAnalytics(
        time_bucket=bucket_key,
        time_label=bucket_label,
        time_accent=bucket_accent,
        last_event_id=last_event_id,
        total_plays_7d=total_plays_7d,
        minutes_listened_7d=minutes_7d,
        completion_rate=completion_rate,
        track_stats=track_stats,
        artist_stats=artist_stats,
        genre_scores=genre_scores,
        vibe_breakdown={k: v for k, v in vibe_counts.items() if v > 0},
        recent_tracks=recent_tracks[:16],
        skipped_keys_recent=skipped_keys_recent,
        worth_saving_candidates=worth_saving_candidates,
        top_track_dtos=[item[1] for item in top_pairs[:10]],
    )


def score_track(
    track: TrackDTO,
    analytics: UserAnalytics | None,
    *,
    top_artists: list[str] | None = None,
    top_genres: list[str] | None = None,
) -> float:
    """Compute live affinity score for ranking Quick Picks and adaptive shelves."""
    base = 50.0
    if track.is_starred:
        base += 14.0
    if track.play_count:
        base += min(track.play_count, 20) * 1.5

    top_artist_ranks = {a.strip().lower(): idx for idx, a in enumerate(top_artists or [])}
    art_low = track.artist.strip().lower()
    if art_low in top_artist_ranks:
        base += max(4.0, 18.0 - top_artist_ranks[art_low] * 1.6)

    if track.genre and top_genres:
        top_g = {g.lower() for g in top_genres[:4]}
        if track.genre.lower() in top_g:
            base += 6.0

    if analytics is None:
        return base

    key = normalize_key(track.artist, track.title)
    if key in analytics.skipped_keys_recent:
        base -= 45.0

    art_aff = analytics.artist_affinity(track.artist)
    if art_aff is not None:
        base += min(28.0, art_aff.score * 0.9)
        if art_aff.time_bucket_hits.get(analytics.time_bucket, 0) > 0:
            base += 7.0

    t_aff = analytics.track_stats.get(key)
    if t_aff is not None:
        base += min(24.0, t_aff.plays_7d * 4.5 + t_aff.completes * 2.5)
        base -= t_aff.skips * 8.0
        if t_aff.time_bucket_hits.get(analytics.time_bucket, 0) > 0:
            base += 6.0

    return base


def annotate_track(
    track: TrackDTO,
    analytics: UserAnalytics | None,
    *,
    top_artists: list[str] | None = None,
    fallback_reason: str | None = None,
) -> TrackDTO:
    """Attach clean match_score, affinity_label, and contextual reason to a TrackDTO."""
    score = score_track(track, analytics, top_artists=top_artists)
    match_pct = min(99, max(78, int(round(68 + min(31, score * 0.28)))))

    t_aff = analytics.track_affinity(track.artist, track.title) if analytics else None
    art_aff = analytics.artist_affinity(track.artist) if analytics else None
    plays = max(track.play_count or 0, t_aff.plays_total if t_aff else 0)

    affinity_label = track.affinity_label
    reason = track.reason or fallback_reason

    if plays >= 3:
        affinity_label = affinity_label or f"Replayed {plays}x"
        if not reason or reason == "Heavy rotation":
            reason = f"Played {plays}x in your rotation"
    elif t_aff and t_aff.completes >= 1 and not track.in_library:
        affinity_label = affinity_label or f"Finished {t_aff.completes}x"
        reason = reason or "Kept listening in discovery"
    elif (
        art_aff and art_aff.time_bucket_hits.get(analytics.time_bucket if analytics else "", 0) >= 2
    ):
        time_label = analytics.time_label if analytics else "Now"
        affinity_label = affinity_label or f"{match_pct}% match"
        reason = reason or f"{time_label} staple from {track.artist}"
    elif not track.in_library:
        affinity_label = affinity_label or f"{match_pct}% match"
        if not reason and top_artists:
            reason = f"Matched to {top_artists[0]}"
    elif track.is_starred:
        affinity_label = affinity_label or "Liked"
        reason = reason or "From your liked songs"
    else:
        affinity_label = affinity_label or f"{match_pct}% match"

    return track.model_copy(
        update={
            "play_count": plays if plays > 0 else track.play_count,
            "match_score": track.match_score or match_pct,
            "affinity_label": affinity_label,
            "reason": reason,
        }
    )


def build_listening_pulse(
    analytics: UserAnalytics,
    *,
    top_artists: list[str],
    top_genres: list[str],
    artist_artwork_map: dict[str, str],
    fallback_tracks: list[TrackDTO],
) -> ListeningPulseDTO:
    """Build compact live Listening Pulse card payload for Home and Insights."""
    ranked_artists: list[ArtistCardDTO] = []
    seen_art: set[str] = set()

    sorted_aff = sorted(
        analytics.artist_stats.values(),
        key=lambda a: (a.score, a.plays_7d, a.completes),
        reverse=True,
    )
    for aff in sorted_aff:
        low = aff.name.lower()
        if low in seen_art:
            continue
        seen_art.add(low)
        art_url = aff.artwork_url or artist_artwork_map.get(low)
        reason = (
            f"{aff.plays_7d} plays this week"
            if aff.plays_7d > 0
            else (f"{aff.completes} finished" if aff.completes > 0 else "Core rotation")
        )
        ranked_artists.append(
            ArtistCardDTO(
                id=f"pulse-art-{len(ranked_artists)}",
                name=aff.name,
                reason=reason,
                artwork_url=art_url,
                in_library=True,
                seed_artist=aff.name,
            )
        )
        if len(ranked_artists) >= 5:
            break

    for name in top_artists:
        low = name.strip().lower()
        if not low or low in seen_art:
            continue
        seen_art.add(low)
        ranked_artists.append(
            ArtistCardDTO(
                id=f"pulse-art-{len(ranked_artists)}",
                name=name,
                reason="In heavy rotation",
                artwork_url=artist_artwork_map.get(low),
                in_library=True,
                seed_artist=name,
            )
        )
        if len(ranked_artists) >= 5:
            break

    genres = [g for g, _ in analytics.genre_scores.most_common(5)]
    for g in top_genres:
        if g not in genres:
            genres.append(g)
        if len(genres) >= 5:
            break

    lead_genres = " & ".join(genres[:2]) if genres else "Library"
    if analytics.total_plays_7d > 0:
        headline = f"{analytics.time_label} {lead_genres} pulse"
        lead_artist = ranked_artists[0].name if ranked_artists else "your library"
        subheadline = (
            f"{analytics.total_plays_7d} plays · {analytics.minutes_listened_7d} min · "
            f"Led by {lead_artist}"
        )
    else:
        headline = f"{analytics.time_label} rotation ready"
        lead_artist = ranked_artists[0].name if ranked_artists else "your favorites"
        subheadline = f"Tuned around {lead_artist} and {lead_genres}"

    top_tracks = analytics.top_track_dtos[:5]
    if not top_tracks:
        top_tracks = [
            annotate_track(t, analytics, top_artists=top_artists) for t in fallback_tracks[:5]
        ]

    return ListeningPulseDTO(
        headline=headline,
        subheadline=subheadline,
        time_bucket=analytics.time_bucket,
        time_label=analytics.time_label,
        total_plays_7d=analytics.total_plays_7d,
        minutes_listened_7d=analytics.minutes_listened_7d,
        completion_rate=analytics.completion_rate,
        top_artists=ranked_artists,
        top_genres=genres[:5],
        top_tracks=top_tracks,
        vibe_breakdown=analytics.vibe_breakdown,
    )
