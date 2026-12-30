"""The day's playlists hold new music once, and the mixes don't all sound alike."""

from collections import Counter
from datetime import timedelta

import pytest
from conftest import (
    DAY,
    LIBRARY,
    TESTER,
    Clock,
    FakeSongProgram,
    history,
    listen,
    settle,
    song_id,
)

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.engine import neighbours
from cadence.models import FeedbackRequest
from cadence.services import CadenceService

_AVOIDED = ("vibe", "flow", "blend", "tune", "dial", "pulse")


def _keys(tracks: list) -> set[str]:
    return {normalize_key(t.artist, t.title) for t in tracks}


async def _home(service: CadenceService):
    """Home once everything it started has finished."""
    await service.home(TESTER)
    await settle(service)
    return await service.home(TESTER)


async def _open(service: CadenceService, mix_id: str, **how):
    mix = await service.mix(TESTER, mix_id, **how)
    await settle(service)
    return mix


async def _finds(service: CadenceService) -> dict:
    home = await _home(service)
    cards = [c for c in home.made_for_you if c.kind == "discovery"]
    assert [c.id for c in home.made_for_you[: len(cards)]] == [c.id for c in cards], "first"
    return {c.id: await _open(service, c.id) for c in cards}


def _check(lists: dict, owned: set[str]) -> None:
    seen: Counter[str] = Counter()
    for mix in lists.values():
        card = mix.mix
        assert mix.mode == "discover" and len(mix.tracks) >= neighbours.MIN_FINDS, card.id
        assert not _keys(mix.tracks) & owned, card.id
        seen.update(_keys(mix.tracks))
        words = f"{card.title} {card.reason} {card.badge} {card.updated_label}".lower()
        assert not [w for w in _AVOIDED if w in words], words
    assert max(seen.values()) == 1, "a song is in one playlist of the day"
    titles = [mix.mix.title for mix in lists.values()]
    assert len(titles) == len(set(titles))


async def test_discovery_playlists_hold_new_music_each_song_once(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)

    lists = await _finds(service)

    assert "weekly-finds" in lists and "around-0" in lists
    assert len(lists["weekly-finds"].tracks) > 30
    assert lists["around-0"].mix.title.startswith("If you like ")
    _check(lists, service.navidrome.owned_keys())
    if "small-artists" in lists:
        facts = await service.engine.facts()
        assert all(neighbours.little_known(facts, t) for t in lists["small-artists"].tracks)


async def test_discovery_playlists_work_without_the_program(service: CadenceService) -> None:
    await history(service)

    lists = await _finds(service)

    assert "weekly-finds" in lists
    _check(lists, service.navidrome.owned_keys())


async def test_a_playlist_with_too_little_in_it_is_left_out(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)
    service.catalog.offline = True
    program.songs_like = lambda artist, title: [("Amber Arcade", "Only One")]

    home = await _home(service)

    assert not [c for c in home.made_for_you if c.kind == "discovery"]


async def test_weekly_finds_stay_all_week_and_move_on_after_it(
    service: CadenceService, program: FakeSongProgram, clock: Clock
) -> None:
    await history(service)
    clock.advance(days=7 - clock.now().weekday())  # A Monday
    first = await _open(service, "weekly-finds")

    clock.advance(days=4)
    later = await _open(service, "weekly-finds")
    clock.advance(days=3)
    next_week = await _open(service, "weekly-finds")

    assert _keys(later.tracks) == _keys(first.tracks)
    again = _keys(next_week.tracks) & _keys(first.tracks)
    assert len(again) < len(next_week.tracks) / 2, "songs shown lately rest"


async def test_a_new_version_of_a_playlist_stays(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)
    before = (await _finds(service))["around-0"]

    fresh = await _open(service, "around-0", refresh=True)
    reopened = await _open(service, "around-0")

    assert _keys(fresh.tracks) != _keys(before.tracks)
    assert _keys(reopened.tracks) == _keys(fresh.tracks)
    assert not _keys(fresh.tracks) & service.navidrome.owned_keys()


async def test_tomorrows_songs_are_ready_the_day_before(
    service: CadenceService, program: FakeSongProgram, clock: Clock
) -> None:
    await history(service)
    await _home(service)
    tomorrow = (service.engine.listener_day(TESTER.username) + timedelta(days=1)).isoformat()

    keys = set(await service.db.get_mix_snapshot_keys(TESTER.username))

    assert {f"pool:All:{tomorrow}", f"finds:{tomorrow}"} <= keys


async def _a_large_library(service: CadenceService) -> None:
    for number, (artist, genre, _album, _songs) in enumerate(LIBRARY[:9]):
        for extra in range(10):
            song = {"id": f"x{number}-{extra}", "title": f"Side {number} {extra}"}
            service.navidrome.add_song({**song, "artist": artist, "genre": genre})
    await history(service)
    for number in range(9):
        for extra in range(5):
            track = service.navidrome.track(f"x{number}-{extra}")
            await listen(service, track, ago=(number + 3 * extra + 1) * DAY)
    service.engine.library_changed(TESTER.username)


async def test_mixes_differ_and_keep_their_promises(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await _a_large_library(service)
    home = await _home(service)
    cards = [c for c in home.made_for_you if c.kind != "discovery"]
    mixes = {c.id: await _open(service, c.id) for c in cards}

    openers: Counter[str] = Counter()
    for mix in mixes.values():
        openers.update(_keys(mix.tracks[:5]))
    assert max(openers.values()) <= 2, openers.most_common(3)

    editorial = [_keys(m.tracks) for m in mixes.values() if m.mix.kind == "editorial"]
    assert len(editorial) >= 4
    for i, one in enumerate(editorial):
        for other in editorial[i + 1 :]:
            assert len(one & other) <= max(len(one), len(other)) / 3

    genre_mixes = [m for m in mixes.values() if m.mix.kind == "genre"]
    assert genre_mixes
    for mix in genre_mixes:
        genre = mix.mix.title.removesuffix(" Mix")
        assert all(t.genre == genre for t in mix.tracks if t.in_library), genre

    heard = {key for key, stat in (await _stats(service)).items() if stat.plays_total}
    for mix_id in ("replay-mix", "forgotten-favorites"):
        for t in mixes[mix_id].tracks if mix_id in mixes else []:
            key = normalize_key(t.artist, t.title)
            assert t.is_starred or t.play_count or key in heard, (mix_id, t.title)


async def _stats(service: CadenceService) -> dict:
    profile = await service.engine.profile(TESTER.username, TESTER.password)
    return profile.analytics.track_stats


async def test_an_artist_radio_starts_from_their_most_played_songs(
    service: CadenceService, program: FakeSongProgram
) -> None:
    await history(service)
    artist = LIBRARY[4][0]
    favourite = [service.navidrome.track(song_id(4, n)) for n in (3, 4, 5)]
    for days in range(1, 6):
        for track in favourite:
            await listen(service, track, ago=days * DAY + 60 * int(track.id[-1]))

    radio = await service.start_radio(TESTER, _request(seed_artist=artist, count=30))
    await settle(service)

    asked = {title for name, title in program.seeds() if name == artist}
    assert asked == {t.title for t in favourite}
    theirs = [
        i
        for i, t in enumerate(radio.tracks)
        if artist_key(lead_artist(t.artist)) == artist_key(artist)
    ]
    assert len(theirs) >= 3 and theirs[0] < 6, "they come back, from the start on"


def _request(**seed):
    from cadence.models import RadioStartRequest

    return RadioStartRequest(**seed)


async def test_a_song_radio_keeps_the_programs_order_and_follows_what_was_finished(
    service: CadenceService, program: FakeSongProgram, clock: Clock
) -> None:
    await history(service)
    seed = service.navidrome.track(song_id(1, 2))
    told = [(f"Invented Act {n}", f"Numbered Song {n}") for n in range(30)]
    program.told[normalize_key(seed.artist, seed.title)] = told

    radio = await service.start_radio(TESTER, _request(seed_track=seed, mode="discover"))
    await settle(service)

    place = {title: n for n, (_, title) in enumerate(told)}
    order = [place[t.title] for t in radio.tracks if t.title in place]
    assert len(order) >= 10
    assert all(n < 8 for n in order[:4]), order[:4]

    finished = radio.tracks[0]
    clock.advance(seconds=600)  # It plays through after the radio started
    await listen(service, finished)
    await service.next_radio(TESTER, _next(radio.session_id))
    await settle(service)

    assert (finished.artist, finished.title) in program.seeds()


def _next(session_id: str):
    from cadence.models import RadioNextRequest

    return RadioNextRequest(session_id=session_id)


async def test_answers_that_come_late_join_the_radio(
    service: CadenceService, program: FakeSongProgram, monkeypatch
) -> None:
    import asyncio

    await history(service)
    monkeypatch.setattr("cadence.engine.radio._PATIENCE_SEC", 0.1)
    seed = service.navidrome.track(song_id(1, 2))
    told = [(f"Invented Act {n}", f"Numbered Song {n}") for n in range(30)]
    program.told[normalize_key(seed.artist, seed.title)] = told
    program.gate = asyncio.Event()

    radio = await service.start_radio(TESTER, _request(seed_track=seed, mode="discover"))
    assert not {t.title for t in radio.tracks} & {title for _, title in told}
    program.gate.set()
    await settle(service)
    more = await service.next_radio(TESTER, _next(radio.session_id))

    assert {t.title for t in more.tracks} & {title for _, title in told}


async def test_home_gets_the_first_song_of_the_new_playlists_ready(
    service: CadenceService, program: FakeSongProgram, monkeypatch: pytest.MonkeyPatch
) -> None:
    await history(service)
    lists = await _finds(service)
    asked: list[str] = []
    monkeypatch.setattr(
        service, "prepare", lambda tracks, limit=3: asked.extend(t.id for t in tracks)
    )

    await service.home(TESTER)

    assert {mix.tracks[0].id for mix in lists.values()} <= set(asked)


async def test_home_gets_ready_only_what_can_be_played(
    service: CadenceService, program: FakeSongProgram, monkeypatch: pytest.MonkeyPatch
) -> None:
    await history(service)
    lists = await _finds(service)
    broken, hidden = (mix.tracks[0] for mix in list(lists.values())[:2])
    await service.db.mark_unplayable(broken.id)
    await service.block(TESTER, FeedbackRequest(kind="track", track=hidden))
    asked: list[str] = []
    monkeypatch.setattr(
        service, "prepare", lambda tracks, limit=3: asked.extend(t.id for t in tracks)
    )

    await service.home(TESTER)
    ready = set(asked)  # Opening a playlist gets songs ready too

    assert not {broken.id, hidden.id} & ready
    for mix_id in lists:
        assert (await _open(service, mix_id)).tracks[0].id in ready, mix_id


async def test_a_song_the_program_always_fails_on_does_not_unsettle_the_day(
    service: CadenceService, program: FakeSongProgram, clock: Clock
) -> None:
    await history(service)
    await _finds(service)
    broken = program.seeds()[0]
    clock.advance(days=3)  # Nothing is prepared for this day
    await service.db.conn.execute("DELETE FROM mix_snapshots")
    await service.db.conn.execute("DELETE FROM external_cache")
    await service.db.conn.commit()
    answer = program._run

    async def _run(question: dict) -> dict | None:
        failed = (question["artist"], question.get("title")) == broken
        return None if failed else await answer(question)

    service.similar._run_program = _run
    first = await _finds(service)
    clock.advance(seconds=3600)
    second = await _finds(service)

    assert {k: _keys(m.tracks) for k, m in first.items()} == {
        k: _keys(m.tracks) for k, m in second.items()
    }


async def test_playlists_prepared_for_a_day_away_are_there_at_the_next_visit(
    service: CadenceService, program: FakeSongProgram, clock: Clock
) -> None:
    await history(service)
    await _home(service)
    await settle(service)
    tomorrow = service.engine.listener_day(TESTER.username) + timedelta(days=1)
    prepared = await service.db.get_mix_snapshot(TESTER.username, f"finds:{tomorrow}")
    assert prepared

    clock.advance(days=2)
    await _open(service, "artist-mix-0")  # Any page may be the first of the visit
    await _home(service)

    day = service.engine.listener_day(TESTER.username)
    assert await service.db.get_mix_snapshot(TESTER.username, f"finds:{day}") == prepared


async def test_artists_who_share_a_name_are_kept_apart(
    service: CadenceService, program: FakeSongProgram
) -> None:
    async def _run(question: dict) -> dict:
        return {"songs": [{"artist": "Twin", "title": f"After {question['titles'][0]}"}]}

    service.similar._run_program = _run
    for title in ("One", "Two", "One"):
        songs = await service.similar.artist_songs("Twin", [title])
        assert [s.title for s in songs] == [f"After {title}"]


async def test_old_data_is_cleared_while_the_server_runs(
    service: CadenceService, program: FakeSongProgram, clock: Clock
) -> None:
    await history(service)
    await service.db.set_cache("song-source:old", [], 60)
    await _home(service)
    clock.advance(days=1)
    await _home(service)
    await settle(service)

    async with service.db.conn.execute(
        "SELECT count(*) FROM external_cache WHERE cache_key = 'song-source:old'"
    ) as cur:
        assert (await cur.fetchone())[0] == 0
