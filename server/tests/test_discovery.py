"""Home and the mixes: what is offered as new, what stays away, and when anything changes."""

import asyncio
from collections.abc import Iterable
from random import Random
from typing import Any

import pytest
from conftest import (
    DAY,
    LIBRARY_ARTISTS,
    NEW_ARTISTS,
    TESTER,
    TRAP_MARKS,
    UNWANTED,
    Clock,
    as_json,
    catalog_track,
    history,
    listen,
    settle,
    song_id,
)

from cadence.clients.catalog import artist_key, lead_artist, normalize_key
from cadence.engine.candidates import is_fresh
from cadence.engine.library import build_snapshot
from cadence.engine.mixes import DISCOVERY_MIXES, favourites
from cadence.engine.sequence import blend
from cadence.engine.taste import build_taste_profile
from cadence.models import ReleaseDTO
from cadence.services import CadenceService

FAVOURITE = "Amélie Korso"


async def _get(client, auth, path: str, **params: Any) -> dict:
    answer = await client.get(f"/api/v1{path}", params=params, headers=auth)
    assert answer.status_code == 200, f"{path}: {answer.text}"
    return answer.json()


async def _home(client, auth, service: CadenceService, **params: Any) -> dict:
    """Home once the slower shelves have arrived."""
    await _get(client, auth, "/home", **params)
    await settle(service)
    return await _get(client, auth, "/home", **params)


async def _mix(client, auth, mix_id: str, **params: Any) -> dict:
    return await _get(client, auth, f"/mixes/{mix_id}", **params)


def _keys(tracks: Iterable[dict]) -> set[str]:
    return {normalize_key(t["artist"], t["title"]) for t in tracks}


def _ids(mix: dict) -> list[str]:
    return [t["id"] for t in mix["tracks"]]


def _artists_in_a_row(tracks: list[dict]) -> list[str]:
    """Artists that follow themselves, in a list where that could have been avoided."""
    names = [artist_key(lead_artist(t["artist"])) for t in tracks]
    if names and max(map(names.count, names)) > (len(names) + 1) // 2:
        return []
    return [a for a, b in zip(names, names[1:], strict=False) if a == b]


def _credits(payload: Any) -> list[str]:
    """Every text that names who or what is being shown. Explanations are left out."""
    named = {
        "artist",
        "subtitle",
        "name",
        "title",
        "featured_artists",
        "subheadline",
        "seed_artist",
        "artist_name",
    }
    found: list[str] = []
    if isinstance(payload, dict):
        for key, value in payload.items():
            if key in named:
                found += [str(v) for v in (value if isinstance(value, list) else [value])]
            else:
                found += _credits(value)
    elif isinstance(payload, list):
        for item in payload:
            found += _credits(item)
    return found


def _mentions(payload: Any, artist: str) -> list[str]:
    return [text for text in _credits(payload) if artist in text]


async def _everything(client, auth, service: CadenceService) -> list[dict]:
    """Home, each mix it lists and the releases."""
    home = await _home(client, auth, service)
    pages = [home, await _get(client, auth, "/releases")]
    pages += [await _mix(client, auth, card["id"]) for card in home["made_for_you"]]
    pages.append(await _get(client, auth, "/insights"))
    return pages


async def _block(client, auth, **body: Any) -> dict:
    answer = await client.post("/api/v1/feedback", json=body, headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()


# New music


async def test_discover_mix_has_nothing_owned_or_heard(client, auth, service) -> None:
    # Without play counts, owning a song is the only thing that can keep it out
    for song in service.navidrome.songs.values():
        song.pop("playCount", None)
        song.pop("played", None)
    await history(service)
    heard = {
        normalize_key(r["artist"], r["title"])
        for r in await service.db.get_listening_events("tester")
    }

    mix = await _mix(client, auth, "discover-mix")

    assert len(mix["tracks"]) >= 30
    assert not _keys(mix["tracks"]) & service.navidrome.owned_keys()
    assert not _keys(mix["tracks"]) & heard
    assert not any(t["in_library"] for t in mix["tracks"])
    assert mix["library_ratio"] == 0

    # Nor among the day's new songs, from which Home and radio pick as well
    profile = await service.engine.profile(TESTER.username, TESTER.password)
    pool = await service.engine.discovery_pool(profile, "All")
    offered = {normalize_key(t.artist, t.title) for t in pool.tracks}
    assert offered and not offered & service.navidrome.owned_keys()


async def test_discover_mix_is_mostly_artists_never_played(client, auth, service) -> None:
    await history(service)
    played = {artist_key(a) for a in (*LIBRARY_ARTISTS, NEW_ARTISTS[0])}

    tracks = (await _mix(client, auth, "discover-mix"))["tracks"]

    unplayed = [t for t in tracks if artist_key(lead_artist(t["artist"])) not in played]
    assert len(unplayed) >= 0.7 * len(tracks)


async def test_altered_seasonal_and_very_short_versions_are_never_offered(
    client, auth, service
) -> None:
    await history(service)
    pages = await _everything(client, auth, service)
    offered = [t for page in pages for t in page.get("tracks", []) + page.get("quick_picks", [])]
    assert len(offered) > 100
    titles = [t["title"] for t in offered if not t["in_library"]]
    for mark in TRAP_MARKS:
        assert not [t for t in titles if mark in t], mark
    assert all(t["duration_sec"] >= 75 for t in offered)


@pytest.mark.parametrize(
    "title",
    [
        "Song (Slowed + Reverb)",
        "Song - Sped Up",
        "Song (speed up)",
        "Song (Nightcore)",
        "Song [Karaoke]",
        "Song (8D Audio)",
        "Song (Instrumental)",
        "A Cappella Song",
        "Christmas Lights",
        "Xmas Morning",
        "Joyeux Noël",
    ],
)
def test_these_versions_are_not_ordinary_songs(title: str) -> None:
    profile = build_taste_profile("tester", build_snapshot([]), [])
    assert not is_fresh(catalog_track("A", title), profile)


@pytest.mark.parametrize(
    ("artist", "title", "fresh"),
    [
        ("misc99", "Harbour -Amber Vessel", False),
        ("misc99", "Amber Vessel - Harbour", False),
        ("misc99", "Harbour - Someone Unknown", True),
        ("misc99", "Self-Made", True),
        ("misc99", "Harbour - Live", True),
        ("Amber Vessel", "Harbour - Amber Vessel", True),
        ("Someone feat. Amber Vessel", "Harbour - Amber Vessel", True),
    ],
)
def test_somebody_elses_upload_of_a_known_artist_is_left_out(
    artist: str, title: str, fresh: bool
) -> None:
    owned = {"id": "1", "title": "Lanterns", "artist": "Amber Vessel", "duration": 200}
    profile = build_taste_profile("tester", build_snapshot([owned]), [])
    assert is_fresh(catalog_track(artist, title), profile) is fresh


@pytest.mark.parametrize(
    ("title", "duration", "fresh"),
    [
        ("Slow Motion", 200, True),
        ("Instrument of Peace", 200, True),
        ("Noelle", 200, True),
        ("Interlude", 74, False),
        ("Interlude", 75, True),
        ("Long Jam", 600, True),
        ("Long Jam", 601, False),
    ],
)
def test_ordinary_songs_are_judged_by_length(title: str, duration: int, fresh: bool) -> None:
    profile = build_taste_profile("tester", build_snapshot([]), [])
    assert is_fresh(catalog_track("A", title, duration=duration), profile) is fresh


async def test_songs_heard_from_a_mix_are_not_offered_again(
    client, auth, service, clock: Clock
) -> None:
    await history(service)
    first = (await _mix(client, auth, "discover-mix"))["tracks"][:8]
    for track in first:
        await listen(service, await service.db.get_discovery_track(track["id"]))

    clock.advance(days=1)
    later = await _mix(client, auth, "discover-mix")

    assert not _keys(first) & _keys(later["tracks"])


async def test_worth_saving_holds_songs_finished_twice(client, auth, service) -> None:
    await history(service)
    home = await _get(client, auth, "/home")
    assert [t["title"] for t in home["worth_saving"]] == ["Lantern Fields"]
    assert home["worth_saving"][0]["reason"] == "You finished it 2 times"
    assert home["worth_saving"][0]["in_library"] is False


async def test_recommended_artists_are_new_to_the_listener(client, auth, service) -> None:
    await history(service)
    cards = (await _get(client, auth, "/home"))["recommended_artists"]
    assert len(cards) >= 6
    known = {artist_key(a) for a in (*LIBRARY_ARTISTS, NEW_ARTISTS[0])}
    assert not {artist_key(c["name"]) for c in cards} & known
    assert all(c["in_library"] is False and c["reason"].startswith("Fans of ") for c in cards)


# Songs and artists the listener doesn't want


async def test_a_blocked_artist_appears_nowhere(client, auth, service) -> None:
    await history(service)
    for artist in (FAVOURITE, UNWANTED):
        await _block(client, auth, kind="artist", artist=artist)

    pages = await _everything(client, auth, service)
    radio = await client.post(
        "/api/v1/radio/start", json={"seed_artist": "Baptiste Nord"}, headers=auth
    )
    pages.append(radio.json())

    for artist in (FAVOURITE, UNWANTED):
        for page in pages:
            assert not _mentions(page, artist), artist


async def test_blocking_takes_effect_on_shelves_already_built_today(client, auth, service) -> None:
    await history(service)
    before = await _everything(client, auth, service)
    for artist in (FAVOURITE, UNWANTED):
        assert any(_mentions(page, artist) for page in before), "the test needs them to show first"
        await _block(client, auth, kind="artist", artist=artist)

    after = await _everything(client, auth, service)

    for artist in (FAVOURITE, UNWANTED):
        for page in after:
            assert not _mentions(page, artist), artist


async def test_a_blocked_song_appears_nowhere_but_search(client, auth, service) -> None:
    await history(service)
    track = service.navidrome.track(song_id(0, 1))
    before = await _everything(client, auth, service)
    assert any(track.id in str(page) for page in before)

    await _block(client, auth, kind="track", track=as_json(track))

    for page in await _everything(client, auth, service):
        rows = page.get("tracks", []) + page.get("quick_picks", []) + page.get("worth_saving", [])
        rows += [t for tile in page.get("speed_dial", []) for t in tile.get("tracks", [])]
        rows += page.get("top_tracks", [])
        assert track.id not in [t["id"] for t in rows]
    found = await _get(client, auth, "/search", q=track.title)
    assert track.id in [t["id"] for t in found["library_tracks"]]


async def test_a_blocked_artist_is_still_found_by_search(client, auth, service) -> None:
    await _block(client, auth, kind="artist", artist=FAVOURITE)
    found = await _get(client, auth, "/search", q=FAVOURITE)
    assert any(t["artist"] == FAVOURITE for t in found["library_tracks"])


async def test_allowing_an_artist_again_brings_them_back(client, auth, service) -> None:
    await history(service)
    listed = await _block(client, auth, kind="artist", artist=FAVOURITE)
    [item] = listed["items"]
    without = await _mix(client, auth, "supermix", refresh=True)
    assert not _mentions(without, FAVOURITE)

    answer = await client.delete(
        "/api/v1/feedback/artist", params={"key": item["key"]}, headers=auth
    )
    assert answer.json()["items"] == []

    again = await _mix(client, auth, "supermix", refresh=True)
    assert _mentions(again, FAVOURITE)


async def test_a_song_just_skipped_takes_a_rest(client, auth, service, clock: Clock) -> None:
    await history(service)
    liked = service.navidrome.track(song_id(0, 2))
    await listen(service, liked, ago=3600, finished=False)

    for mix_id in ("supermix", "replay-mix", "time-mix"):
        assert liked.id not in _ids(await _mix(client, auth, mix_id)), mix_id
    home = await _get(client, auth, "/home")
    assert liked.id not in [t["id"] for t in home["quick_picks"]]

    async def in_the_running() -> bool:
        profile = await service.engine.profile("tester", "secret123")
        return liked.id in {t.id for t in favourites(profile, profile.library.songs, Random(1))}

    assert not await in_the_running()
    clock.advance(days=3)
    assert await in_the_running(), "the rest is over after two days"


# The same all day


@pytest.mark.parametrize("mix_id", ["supermix", "discover-mix", "artist-mix-0", "genre-mix-0"])
async def test_a_mix_stays_the_same_all_day(
    client, auth, service, clock: Clock, mix_id: str
) -> None:
    await history(service)
    first = _ids(await _mix(client, auth, mix_id))
    await listen(service, service.navidrome.track(song_id(7, 5)))
    clock.advance(hours=5)
    assert _ids(await _mix(client, auth, mix_id)) == first


async def test_a_mix_survives_a_restart(client, app, auth, make_service) -> None:
    await history(app.state.service)
    before = {m: _ids(await _mix(client, auth, m)) for m in ("supermix", "discover-mix")}
    home = await _get(client, auth, "/home")

    app.state.service = await make_service()

    for mix_id, ids in before.items():
        assert _ids(await _mix(client, auth, mix_id)) == ids
    again = await _get(client, auth, "/home")
    assert [t["id"] for t in again["quick_picks"]] == [t["id"] for t in home["quick_picks"]]
    assert [t["id"] for t in again["speed_dial"]] == [t["id"] for t in home["speed_dial"]]


@pytest.mark.parametrize("mix_id", ["supermix", "discover-mix"])
async def test_refreshing_changes_a_mix_once_and_the_new_one_stays(
    client, auth, service, mix_id: str
) -> None:
    await history(service)
    first = _ids(await _mix(client, auth, mix_id))

    fresh = _ids(await _mix(client, auth, mix_id, refresh=True))

    assert fresh != first
    assert _ids(await _mix(client, auth, mix_id)) == fresh


async def test_a_seed_gives_a_mix_of_its_own_without_replacing_todays(
    client, auth, service
) -> None:
    await history(service)
    today = _ids(await _mix(client, auth, "supermix"))
    seeded = _ids(await _mix(client, auth, "supermix", seed=7))
    assert seeded == _ids(await _mix(client, auth, "supermix", seed=7))
    assert seeded != _ids(await _mix(client, auth, "supermix", seed=8))
    assert _ids(await _mix(client, auth, "supermix")) == today


@pytest.mark.parametrize("mix_id", ["supermix", "discover-mix", "replay-mix"])
async def test_a_mix_changes_the_next_day(client, auth, service, clock: Clock, mix_id: str) -> None:
    await history(service)
    monday = _ids(await _mix(client, auth, mix_id))
    clock.advance(days=1)
    assert _ids(await _mix(client, auth, mix_id)) != monday


async def test_home_shelves_stay_put_until_asked_to_change(client, auth, service) -> None:
    await history(service)

    def shelves(home: dict) -> tuple:
        return (
            [t["id"] for t in home["quick_picks"]],
            [t["id"] for t in home["speed_dial"]],
            [(m["id"], m["track_count"]) for m in home["made_for_you"]],
        )

    first = shelves(await _get(client, auth, "/home"))
    await listen(service, service.navidrome.track(song_id(8, 4)))
    assert shelves(await _get(client, auth, "/home"))[:2] == first[:2]

    changed = shelves(await _get(client, auth, "/home", refresh=True))
    assert changed[:2] != first[:2]
    assert shelves(await _get(client, auth, "/home"))[:2] == changed[:2]


async def test_a_like_shows_up_in_a_mix_built_earlier(client, auth, service) -> None:
    mix = await _mix(client, auth, "supermix")
    track = next(t for t in mix["tracks"] if t["in_library"] and not t["is_starred"])
    await client.post(
        "/api/v1/library/star", json={"track_id": track["id"], "starred": True}, headers=auth
    )
    again = await _mix(client, auth, "supermix")
    assert next(t for t in again["tracks"] if t["id"] == track["id"])["is_starred"]


# Order and balance


async def test_no_artist_plays_twice_in_a_row(client, auth, service) -> None:
    await history(service)
    home = await _home(client, auth, service)
    assert not _artists_in_a_row(home["quick_picks"])
    for card in home["made_for_you"]:
        tracks = (await _mix(client, auth, card["id"], refresh=True))["tracks"]
        assert not _artists_in_a_row(tracks), card["id"]


async def test_no_song_is_in_a_mix_twice(client, auth, service) -> None:
    await history(service)
    home = await _home(client, auth, service)
    for card in home["made_for_you"]:
        tracks = (await _mix(client, auth, card["id"]))["tracks"]
        longest = 50 if card["id"] == "weekly-finds" else 40
        assert len(_keys(tracks)) == len(tracks) == card["track_count"] <= longest, card["id"]
    assert len(_keys(home["quick_picks"])) == len(home["quick_picks"]) == 16
    assert len({t["id"] for t in home["speed_dial"]}) == len(home["speed_dial"]) == 18


async def test_the_new_release_card_waits_for_the_first_release_lookup(
    client, auth, service, clock: Clock, monkeypatch
) -> None:
    await history(service)
    gate = asyncio.Event()
    look_up = service.engine.catalog.get_artist_releases

    async def _slow(name: str, **kwargs):
        await gate.wait()
        return await look_up(name, **kwargs)

    monkeypatch.setattr(service.engine.catalog, "get_artist_releases", _slow)

    async def card() -> dict | None:
        home = await asyncio.wait_for(_get(client, auth, "/home"), 5)  # Home doesn't wait
        return next((c for c in home["made_for_you"] if c["id"] == "new-releases"), None)

    assert await card() is None, "there is nothing to make it from yet"
    gate.set()
    await settle(service)
    shown = await card()
    mix = await _mix(client, auth, "new-releases")
    assert (shown["track_count"], shown["subtitle"]) == (
        len(mix["tracks"]),
        mix["mix"]["subtitle"],
    )
    assert not [t for t in mix["tracks"] if t["in_library"]], "new releases, not old favourites"

    gate.clear()
    clock.advance(days=1)
    next_day = await card()
    assert next_day["track_count"] == shown["track_count"], "made from the last known list"
    gate.set()


@pytest.mark.parametrize(
    ("mode", "least", "most"),
    [("familiar", 0.75, 0.85), ("balanced", 0.35, 0.45), ("discover", 0.0, 0.0)],
)
async def test_the_mode_sets_how_much_of_a_mix_is_already_known(
    client, auth, service, mode, least, most
) -> None:
    await history(service)
    mix = await _mix(client, auth, "supermix", mode=mode)
    share = sum(t["in_library"] for t in mix["tracks"]) / len(mix["tracks"])
    assert least <= share <= most
    assert mix["library_ratio"] == round(share, 2)
    assert mix["mode"] == mode


def _songs(artist: str, count: int) -> list:
    return [catalog_track(artist, f"{artist} song {n}") for n in range(count)]


def test_blending_keeps_the_share_and_spaces_artists() -> None:
    first = [t for name in "ABCDE" for t in _songs(name, 4)]
    second = [t for name in "FGHIJ" for t in _songs(name, 4)]
    mixed = blend(first, second, first_share=0.8, limit=20, max_per_artist=4)
    assert sum(t.artist in "ABCDE" for t in mixed) == 16
    for stretch in range(5, 21, 5):
        assert sum(t.artist in "ABCDE" for t in mixed[:stretch]) == stretch * 4 // 5
    assert all(a.artist != b.artist for a, b in zip(mixed, mixed[1:], strict=False))


def test_blending_without_filling_gets_shorter_instead() -> None:
    mine, new = _songs("A", 3) + _songs("B", 3), _songs("C", 2)
    assert [t.artist for t in blend(mine, new, first_share=0.0, limit=10, fill=False)] == ["C"] * 2
    assert len(blend(mine, new, first_share=0.0, limit=10)) == 8


def test_blending_avoids_the_artist_that_just_played_and_excluded_songs() -> None:
    a, b = _songs("A", 2), _songs("B", 2)
    skip = {normalize_key("B", "B song 0")}
    mixed = blend(a, b, first_share=0.5, limit=4, after=["A"], exclude=skip)
    assert mixed[0].artist == "B"
    assert [t.title for t in mixed if t.artist == "B"] == ["B song 1"]


def test_blending_gives_a_leftover_artist_a_spot_further_up() -> None:
    first = [*_songs("B", 1), *_songs("C", 1), *_songs("A", 3)]
    mixed = [t.artist for t in blend(first, [], first_share=1.0, limit=8)]
    assert sorted(mixed) == ["A", "A", "A", "B", "C"]
    assert all(a != b for a, b in zip(mixed, mixed[1:], strict=False)), mixed

    after = [t.artist for t in blend(first[1:], [], first_share=1.0, limit=8, after=["A"])]
    assert after[0] == "C", "the radio must not go on with the voice that just sang"


def test_blending_one_artist_still_gives_a_queue() -> None:
    mixed = blend(_songs("A", 30), [], first_share=1.0, limit=20, max_per_artist=3)
    assert len(mixed) == 10, "a short mix rather than one voice for hours"


# Every mix, every mood, every state


async def test_every_mix_home_lists_opens(client, auth, service) -> None:
    await history(service)
    first = await _get(client, auth, "/home")
    assert "new-releases" not in [card["id"] for card in first["made_for_you"]]
    home = await _home(client, auth, service)  # The release lookup is done now
    listed = [card["id"] for card in home["made_for_you"]]
    finds = [i for i in listed if i in DISCOVERY_MIXES]
    assert listed[: len(finds)] == finds, "the playlists of new music come first"
    assert {"weekly-finds", "around-0"} <= set(finds)
    assert listed[len(finds) :][:6] == [
        "supermix",
        "discover-mix",
        "replay-mix",
        "new-releases",
        "forgotten-favorites",
        "time-mix",
    ]
    assert {"artist-mix-0", "genre-mix-0"} <= set(listed)
    for card in home["made_for_you"]:
        mix = await _mix(client, auth, card["id"])
        assert mix["mix"]["id"] == card["id"]
        assert mix["mix"]["title"] == card["title"]
        assert mix["tracks"], card["id"]


async def test_an_unknown_mix_is_the_supermix(client, auth) -> None:
    for mix_id in ("nothing", "artist-mix-9", "genre-mix-x"):
        assert (await _mix(client, auth, mix_id))["mix"]["title"].endswith("Supermix")


@pytest.mark.parametrize("mood", ["Chill", "Energize", "Discover", "Focus", "Rap & Street"])
async def test_every_mood_opens(client, auth, service, mood: str) -> None:
    await history(service)
    home = await _get(client, auth, "/home", mood=mood)
    assert home["mood"] == mood
    assert home["quick_picks"] and home["made_for_you"]
    for card in home["made_for_you"][:3]:
        assert (await _mix(client, auth, card["id"], mood=mood))["tracks"]


async def test_discover_mood_shows_only_new_songs(client, auth, service) -> None:
    await history(service)
    home = await _get(client, auth, "/home", mood="Discover")
    assert not any(t["in_library"] for t in home["quick_picks"])
    assert all(tile["badge"] == "NEW TO YOU" for tile in home["speed_dial"])


async def test_a_mood_follows_the_listeners_playlists(client, auth) -> None:
    rap = await _mix(client, auth, "supermix", mood="Rap & Street", mode="familiar")
    owned = [t for t in rap["tracks"] if t["in_library"]]
    assert {t["artist"] for t in owned} <= {"Baptiste Nord", "Kasimir Roe"}
    assert owned


async def test_new_releases_arrive_on_the_second_home(client, auth, service) -> None:
    await history(service)
    assert (await _get(client, auth, "/home"))["new_releases"] == []

    shelf = (await _home(client, auth, service))["new_releases"]

    assert shelf
    dates = [r["release_date"] for r in shelf]
    assert dates == sorted(dates, reverse=True)
    per_artist = [r["artist"] for r in shelf]
    assert max(per_artist.count(a) for a in per_artist) <= 2


async def test_releases_are_recent_past_ones(client, auth, service, clock: Clock) -> None:
    await history(service)
    today = clock.now().date()
    for days in (30, 120, 365):
        found = (await _get(client, auth, "/releases", days=days))["releases"]
        ages = [(today - type(today).fromisoformat(r["release_date"])).days for r in found]
        assert found and all(0 <= age <= days for age in ages)
    owned = [r for r in found if r["in_library"]]
    assert owned, "a release the listener owns is marked"


async def test_an_empty_library_and_history_are_valid_answers(client, auth, service) -> None:
    service.navidrome.empty()

    home = await _home(client, auth, service)

    assert home["speed_dial"] == home["quick_picks"] == home["made_for_you"] == []
    assert home["new_releases"] == home["worth_saving"] == home["recommended_artists"] == []
    assert home["listening_pulse"]["headline"] == "Nothing played this week"
    for mix_id in ("supermix", "discover-mix", "replay-mix", "new-releases", "time-mix"):
        mix = await _mix(client, auth, mix_id)
        assert mix["tracks"] == [] and mix["mix"]["track_count"] == 0
    assert (await _get(client, auth, "/releases"))["releases"] == []
    search = await _get(client, auth, "/search/home")
    assert search["for_you_artists"] == [] and search["recent_searches"] == []
    radio = await client.post("/api/v1/radio/start", json={}, headers=auth)
    assert radio.status_code == 200 and radio.json()["tracks"] == []


async def test_a_library_without_history_still_fills_home(client, auth, service) -> None:
    home = await _home(client, auth, service)
    assert len(home["quick_picks"]) == 16
    assert home["made_for_you"] and home["recommended_artists"]
    assert home["listening_pulse"]["total_plays_7d"] == 0


async def test_home_works_when_the_catalog_is_unreachable(client, auth, service) -> None:
    await history(service)
    service.catalog.offline = True
    home = await _home(client, auth, service)
    assert home["quick_picks"] and home["speed_dial"]
    assert home["recommended_artists"] == home["new_releases"] == []


async def test_home_says_so_when_navidrome_is_down_from_the_start(client, auth, service) -> None:
    service.navidrome.offline = True
    answer = await client.get("/api/v1/home", headers=auth)
    assert answer.status_code == 503
    assert answer.json()["code"] == "library_offline"


async def test_home_keeps_working_when_navidrome_stops(client, auth, service, clock: Clock) -> None:
    await _get(client, auth, "/home")
    service.navidrome.offline = True
    clock.advance(hours=1)
    await settle(service)
    assert (await _get(client, auth, "/home"))["quick_picks"]


async def test_songs_added_to_navidrome_show_up_later(client, auth, service, clock: Clock) -> None:
    await _get(client, auth, "/home")
    service.navidrome.add_song(
        {"id": "new-one", "title": "Fresh Paint", "artist": "Zed Quarry", "playCount": 30}
    )
    clock.advance(seconds=DAY)
    await _get(client, auth, "/home")
    await settle(service)
    assert "new-one" in _ids(await _mix(client, auth, "supermix", refresh=True, mode="familiar"))


async def test_a_joint_release_with_a_hidden_artist_is_left_out(
    client, auth, service, clock: Clock
) -> None:
    await history(service)
    service.catalog.extra_releases["Baptiste Nord"] = [
        ReleaseDTO(
            id="ext:deezer-album:777",
            title="Shared Ground",
            artist=f"Baptiste Nord & {FAVOURITE}",
            kind="single",
            release_date=clock.now().date().isoformat(),
            track_count=1,
        )
    ]
    before = (await _get(client, auth, "/releases"))["releases"]
    assert "Shared Ground" in [r["title"] for r in before]

    await _block(client, auth, kind="artist", artist=FAVOURITE)

    after = (await _get(client, auth, "/releases"))["releases"]
    assert "Shared Ground" not in [r["title"] for r in after]
    assert not _mentions(after, FAVOURITE)
