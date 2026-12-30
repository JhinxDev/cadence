"""What agents and the command line can do with Cadence.

Every tool is listed once here. The MCP server, its schemas and the `cadence` commands are all
made from this list.
"""

import json
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass, field
from typing import Annotated, Any

from pydantic import BaseModel, ConfigDict, Field, ValidationError

from cadence.models import (
    FeedbackKind,
    FeedbackRequest,
    ListeningEventType,
    MixStyle,
    RadioMode,
    RadioNextRequest,
    RadioStartRequest,
    StatsRange,
)
from cadence.services import CadenceService, Listener, explain_error


class ToolError(Exception):
    """A tool call that could not be done, with a reason a person understands."""


class Args(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


Text = Annotated[str, Field(min_length=1, max_length=200)]
Hour = Annotated[int | None, Field(ge=0, le=23, description="Hour of the day for the listener")]
Mood = Annotated[str, Field(description="All, Chill, Energize, Focus, Workout or Discover")]
TrackId = Annotated[str, Field(min_length=1, description="Library song id, or ext:... for new")]
Refresh = Annotated[bool, Field(description="Make a new version instead of today's")]


class RecentArgs(Args):
    limit: int = Field(default=25, ge=1, le=100)


class HomeArgs(Args):
    mood: Mood = "All"
    refresh: Refresh = False
    local_hour: Hour = None


class MixesArgs(Args):
    mood: Mood = "All"
    refresh: Refresh = False


class MixArgs(Args):
    mix_id: Text
    mood: Mood = "All"
    mode: RadioMode | None = None
    style: MixStyle = "natural"
    seed: int | None = None
    refresh: Refresh = False


class RadioArgs(Args):
    track_id: TrackId | None = None
    artist: Text | None = None
    mood: Text | None = None
    mode: RadioMode = "balanced"
    count: int = Field(default=20, ge=5, le=50)


class RadioMoreArgs(Args):
    session_id: Text
    mode: RadioMode | None = None
    count: int = Field(default=15, ge=5, le=50)


class SearchArgs(Args):
    query: Annotated[str, Field(min_length=1, max_length=120)]
    limit: int = Field(default=15, ge=1, le=30)


class SuggestArgs(Args):
    query: Annotated[str, Field(min_length=1, max_length=120)]


class PulseArgs(Args):
    local_hour: Hour = None


class StatsArgs(Args):
    range: StatsRange = "month"


class WorthSavingArgs(Args):
    mood: Mood = "All"
    limit: int = Field(default=20, ge=1, le=50)
    refresh: Refresh = False


class HistoryArgs(Args):
    limit: int = Field(default=50, ge=1, le=500)
    since_hours: int | None = Field(default=None, ge=1, le=8760)
    event_type: ListeningEventType | None = None


class LyricsArgs(Args):
    artist: Text
    title: Text
    duration_sec: int | None = Field(default=None, ge=1)


class ReleasesArgs(Args):
    days: int = Field(default=120, ge=1, le=365)


class AlbumArgs(Args):
    album_id: Text


class ArtistArgs(Args):
    name: Text


class StarArgs(Args):
    track_id: TrackId
    starred: bool = True
    auto_save: bool = Field(default=False, description="Also save a new song to the library")


class StarAlbumArgs(Args):
    album_id: Annotated[
        str, Field(min_length=1, description="Library album id, or ext:deezer-album:...")
    ]
    starred: bool = True


class SaveArgs(Args):
    track_id: TrackId
    star: bool = False


class BlockArgs(Args):
    track_id: TrackId | None = None
    artist: Text | None = None


class UnblockArgs(Args):
    kind: FeedbackKind
    key: Text


class NewPlaylistArgs(Args):
    name: Annotated[str, Field(min_length=1, max_length=120)]
    track_ids: list[TrackId] = Field(default_factory=list, max_length=500)


class PlaylistAddArgs(Args):
    playlist_id: Text
    track_ids: list[TrackId] = Field(min_length=1, max_length=500)


Handler = Callable[[CadenceService, Listener, Any], Awaitable[Any]]


@dataclass(frozen=True, slots=True)
class Tool:
    name: str
    command: str
    description: str
    run: Handler
    args: type[Args] = Args
    needs_login: bool = True
    writes: bool = False
    flags: Mapping[str, tuple[str, ...]] = field(default_factory=dict)
    """Command line spelling for arguments that don't follow the usual rule."""

    @property
    def input_schema(self) -> dict[str, Any]:
        schema = _simplify(self.args.model_json_schema())
        schema.setdefault("properties", {})
        return schema

    def listing(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "description": self.description,
            "inputSchema": self.input_schema,
            "annotations": {
                "readOnlyHint": not self.writes,
                "destructiveHint": False,
                "openWorldHint": False,
            },
        }


def _simplify(schema: Any) -> Any:
    """Drop the noise pydantic adds, and write "X or nothing" as just X."""
    if isinstance(schema, list):
        return [_simplify(item) for item in schema]
    if not isinstance(schema, dict):
        return schema
    kinds = schema.get("anyOf")
    if isinstance(kinds, list) and {"type": "null"} in kinds and len(kinds) == 2:
        inner = next(kind for kind in kinds if kind != {"type": "null"})
        schema = {**inner, **{k: v for k, v in schema.items() if k != "anyOf"}}
    return {
        key: {name: _simplify(prop) for name, prop in value.items()}
        if key == "properties"
        else _simplify(value)
        for key, value in schema.items()
        if key != "title" and not (key == "default" and value is None)
    }


def _plain(value: Any) -> Any:
    if isinstance(value, BaseModel):
        return value.model_dump(mode="json", exclude_none=True)
    if isinstance(value, dict):
        return {key: _plain(item) for key, item in value.items()}
    if isinstance(value, list):
        return [_plain(item) for item in value]
    return value


async def _recent(service: CadenceService, who: Listener, args: RecentArgs) -> Any:
    tracks = await service.engine.recently_offered(who.username, args.limit)
    return {"count": len(tracks), "tracks": tracks}


async def _capabilities(service: CadenceService, who: Listener, args: Args) -> Any:
    return service.capabilities()


async def _health(service: CadenceService, who: Listener, args: Args) -> Any:
    return await service.health()


async def _home(service: CadenceService, who: Listener, args: HomeArgs) -> Any:
    return await service.home(who, mood=args.mood, refresh=args.refresh, local_hour=args.local_hour)


async def _mixes(service: CadenceService, who: Listener, args: MixesArgs) -> Any:
    feed = await service.home(who, mood=args.mood, refresh=args.refresh)
    return {"mood": feed.mood, "count": len(feed.made_for_you), "mixes": feed.made_for_you}


async def _mix(service: CadenceService, who: Listener, args: MixArgs) -> Any:
    return await service.mix(
        who,
        args.mix_id,
        mood=args.mood,
        mode=args.mode,
        style=args.style,
        refresh=args.refresh,
        seed=args.seed,
    )


async def _radio(service: CadenceService, who: Listener, args: RadioArgs) -> Any:
    if sum(seed is not None for seed in (args.track_id, args.artist, args.mood)) != 1:
        raise ToolError("Start a radio from one thing: track_id, artist or mood.")
    batch = await service.start_radio(
        who,
        RadioStartRequest(
            seed_track=await service.track(who, args.track_id) if args.track_id else None,
            seed_artist=args.artist,
            mood=args.mood,
            mode=args.mode,
            count=args.count,
        ),
    )
    return batch.model_dump(mode="json", exclude_none=True, exclude={"mode_tracks"})


async def _radio_more(service: CadenceService, who: Listener, args: RadioMoreArgs) -> Any:
    batch = await service.next_radio(who, RadioNextRequest(**args.model_dump()))
    return batch.model_dump(mode="json", exclude_none=True, exclude={"mode_tracks"})


async def _search(service: CadenceService, who: Listener, args: SearchArgs) -> Any:
    return await service.search(who, args.query, args.limit)


async def _suggest(service: CadenceService, who: Listener, args: SuggestArgs) -> Any:
    return await service.suggest(who, args.query)


async def _pulse(service: CadenceService, who: Listener, args: PulseArgs) -> Any:
    return await service.engine.build_insights(who.username, who.password, args.local_hour)


async def _stats(service: CadenceService, who: Listener, args: StatsArgs) -> Any:
    return await service.engine.build_stats(who.username, who.password, args.range)


async def _worth_saving(service: CadenceService, who: Listener, args: WorthSavingArgs) -> Any:
    feed = await service.home(who, mood=args.mood, refresh=args.refresh)
    tracks = feed.worth_saving[: args.limit]
    return {"mood": feed.mood, "count": len(tracks), "tracks": tracks}


async def _history(service: CadenceService, who: Listener, args: HistoryArgs) -> Any:
    events = await service.history(
        who, limit=args.limit, since_hours=args.since_hours, event_type=args.event_type
    )
    return {"username": who.username, "count": len(events), "events": events}


async def _lyrics(service: CadenceService, who: Listener, args: LyricsArgs) -> Any:
    return await service.lyrics(who, args.artist, args.title, args.duration_sec)


async def _releases(service: CadenceService, who: Listener, args: ReleasesArgs) -> Any:
    return await service.releases(who, args.days)


async def _album(service: CadenceService, who: Listener, args: AlbumArgs) -> Any:
    return await service.album(who, args.album_id)


async def _artist(service: CadenceService, who: Listener, args: ArtistArgs) -> Any:
    return await service.artist(who, args.name)


async def _star(service: CadenceService, who: Listener, args: StarArgs) -> Any:
    return await service.star(who, args.track_id, starred=args.starred, auto_save=args.auto_save)


async def _likes(service: CadenceService, who: Listener, args: Args) -> Any:
    return await service.likes(who)


async def _star_album(service: CadenceService, who: Listener, args: StarAlbumArgs) -> Any:
    return await service.star_album(who, args.album_id, starred=args.starred)


async def _artist_songs(service: CadenceService, who: Listener, args: ArtistArgs) -> Any:
    return await service.artist_songs(who, args.name)


async def _save(service: CadenceService, who: Listener, args: SaveArgs) -> Any:
    return await service.save(who, args.track_id, star=args.star)


async def _hidden(service: CadenceService, who: Listener, args: Args) -> Any:
    return await service.feedback(who)


async def _block(service: CadenceService, who: Listener, args: BlockArgs) -> Any:
    if (args.track_id is None) == (args.artist is None):
        raise ToolError("Give either a track_id or an artist.")
    if args.artist is not None:
        request = FeedbackRequest(kind="artist", artist=args.artist)
    else:
        assert args.track_id is not None
        request = FeedbackRequest(kind="track", track=await service.track(who, args.track_id))
    return await service.block(who, request)


async def _unblock(service: CadenceService, who: Listener, args: UnblockArgs) -> Any:
    return await service.unblock(who, args.kind, args.key)


async def _playing(service: CadenceService, who: Listener, args: Args) -> Any:
    state = (await service.playback_state(who)).state
    if state is None:
        return {"state": None}
    return {
        "state": {
            **state.model_dump(mode="json", exclude_none=True, exclude={"queue"}),
            "current": state.queue[state.index] if state.queue else None,
            "up_next": state.queue[state.index + 1 : state.index + 11],
        }
    }


async def _playlists(service: CadenceService, who: Listener, args: Args) -> Any:
    rows = await service.playlists(who)
    return {"count": len(rows), "playlists": rows}


async def _new_playlist(service: CadenceService, who: Listener, args: NewPlaylistArgs) -> Any:
    return await service.create_playlist(who, args.name, args.track_ids)


async def _playlist_add(service: CadenceService, who: Listener, args: PlaylistAddArgs) -> Any:
    return await service.add_to_playlist(who, args.playlist_id, args.track_ids)


TOOLS: tuple[Tool, ...] = (
    Tool(
        "cadence_health",
        "health",
        "Is the server running, which version, and does Navidrome answer?",
        _health,
        needs_login=False,
    ),
    Tool(
        "cadence_capabilities",
        "capabilities",
        "What this server can do: full streaming, saving, deleting, and its feature list.",
        _capabilities,
    ),
    Tool(
        "cadence_home",
        "home",
        "The listener's Home: shortcuts, quick picks, mixes, songs worth saving, new releases.",
        _home,
        HomeArgs,
    ),
    Tool(
        "cadence_list_mixes",
        "mixes",
        "Today's personal mixes with their ids, descriptions and artists.",
        _mixes,
        MixesArgs,
    ),
    Tool(
        "cadence_get_mix",
        "mix",
        "The songs of one mix. It stays the same all day unless refresh is set.",
        _mix,
        MixArgs,
    ),
    Tool(
        "cadence_start_radio",
        "radio",
        "Start an endless radio from one song, one artist or a mood. Returns a session_id.",
        _radio,
        RadioArgs,
        flags={"track_id": ("--track-id", "--track")},
    ),
    Tool(
        "cadence_continue_radio",
        "radio-next",
        "The next songs of a running radio. It never repeats a song.",
        _radio_more,
        RadioMoreArgs,
    ),
    Tool(
        "cadence_search",
        "search",
        "Search the library and the music catalog together: songs, albums and artists.",
        _search,
        SearchArgs,
    ),
    Tool(
        "cadence_search_suggest",
        "suggest",
        "Quick suggestions for the start of a search.",
        _suggest,
        SuggestArgs,
    ),
    Tool(
        "cadence_releases",
        "releases",
        "New albums and singles by artists the listener plays or owns, newest first.",
        _releases,
        ReleasesArgs,
    ),
    Tool(
        "cadence_album",
        "album",
        "One album with its songs, from the library or the catalog (ext:deezer-album:...).",
        _album,
        AlbumArgs,
    ),
    Tool(
        "cadence_artist",
        "artist",
        "One artist: own songs, popular songs, releases and similar artists.",
        _artist,
        ArtistArgs,
    ),
    Tool(
        "cadence_artist_songs",
        "artist-songs",
        "Every song by an artist, the most popular first. complete is false while the server "
        "is still reading; ask again a few seconds later.",
        _artist_songs,
        ArtistArgs,
    ),
    Tool(
        "cadence_listening_pulse",
        "pulse",
        "Listening over the last 7 days: plays, minutes, finished share, top artists and songs.",
        _pulse,
        PulseArgs,
        flags={"local_hour": ("--hour", "--local-hour")},
    ),
    Tool(
        "cadence_stats",
        "stats",
        "Listening stats for a week, month, year or all time.",
        _stats,
        StatsArgs,
    ),
    Tool(
        "cadence_worth_saving",
        "worth-saving",
        "New songs the listener liked or finished several times but has not saved yet.",
        _worth_saving,
        WorthSavingArgs,
    ),
    Tool(
        "cadence_playback_history",
        "history",
        "Recent listening events: plays, skips, saves and likes.",
        _history,
        HistoryArgs,
    ),
    Tool(
        "cadence_discovery_recent",
        "discovery",
        "New songs Cadence offered lately that are not in the library.",
        _recent,
        RecentArgs,
    ),
    Tool(
        "cadence_playback_state",
        "playing",
        "What the listener's last active device is playing, and what comes next.",
        _playing,
    ),
    Tool(
        "cadence_lyrics",
        "lyrics",
        "Lyrics for a song, with times when they are known.",
        _lyrics,
        LyricsArgs,
        flags={
            "artist": ("--artist",),
            "title": ("--title",),
            "duration_sec": ("--duration", "--duration-sec"),
        },
    ),
    Tool(
        "cadence_star_track",
        "star",
        "Like or unlike a song.",
        _star,
        StarArgs,
        writes=True,
        flags={"starred": ("--unstar",)},
    ),
    Tool(
        "cadence_likes",
        "likes",
        "The songs and albums the listener liked, the latest first.",
        _likes,
    ),
    Tool(
        "cadence_star_album",
        "star-album",
        "Like or unlike an album, from the library or the catalog (ext:deezer-album:...).",
        _star_album,
        StarAlbumArgs,
        writes=True,
        flags={"starred": ("--unstar",)},
    ),
    Tool(
        "cadence_save_track",
        "save",
        "Save a new song (ext:...) into the Navidrome library.",
        _save,
        SaveArgs,
        writes=True,
    ),
    Tool(
        "cadence_playlists",
        "playlists",
        "The listener's playlists with their ids.",
        _playlists,
    ),
    Tool(
        "cadence_create_playlist",
        "playlist-create",
        "Make a playlist. New songs (ext:...) are saved to the library first.",
        _new_playlist,
        NewPlaylistArgs,
        writes=True,
    ),
    Tool(
        "cadence_add_to_playlist",
        "playlist-add",
        "Add songs to a playlist. New songs (ext:...) are saved to the library first.",
        _playlist_add,
        PlaylistAddArgs,
        writes=True,
    ),
    Tool(
        "cadence_hidden",
        "hidden",
        "Songs and artists the listener doesn't want suggested.",
        _hidden,
    ),
    Tool(
        "cadence_hide",
        "hide",
        "Never suggest a song or an artist again. It can be undone with cadence_unhide.",
        _block,
        BlockArgs,
        writes=True,
        flags={"track_id": ("--track-id", "--track")},
    ),
    Tool(
        "cadence_unhide",
        "unhide",
        "Allow a hidden song or artist again. Take kind and key from cadence_hidden.",
        _unblock,
        UnblockArgs,
        writes=True,
    ),
)

TOOLS_BY_NAME = {tool.name: tool for tool in TOOLS}


def _what_is_wrong(exc: ValidationError) -> str:
    return "; ".join(
        f"{'.'.join(str(part) for part in error['loc']) or 'arguments'}: {error['msg']}"
        for error in exc.errors()
    )


async def call_tool(
    service: CadenceService, who: Listener | None, name: str, arguments: Mapping[str, Any]
) -> Any:
    """Run one tool and return plain JSON data. Raises ToolError with a readable reason."""
    tool = TOOLS_BY_NAME[name]
    if tool.needs_login and who is None:
        raise ToolError(
            "This needs a valid sign-in. Run `cadence login`, or send Authorization: Bearer "
            "<token> with a Cadence session or the server's CADENCE_MCP_TOKEN."
        )
    try:
        args = tool.args.model_validate(dict(arguments))
    except ValidationError as exc:
        raise ToolError(_what_is_wrong(exc)) from exc
    try:
        return _plain(await tool.run(service, who, args))  # type: ignore[arg-type]
    except ToolError:
        raise
    except Exception as exc:
        known = explain_error(exc)
        if known is None:
            raise
        raise ToolError(known.message) from exc


def to_text(data: Any) -> str:
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))
