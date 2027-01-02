# Changelog

All notable changes to Cadence will be documented in this file.

## Unreleased

### New

- **Cadence is on the App Store.** [Cadence for Navidrome](https://apps.apple.com/app/id6840114108) 0.7.0 is free for iPhones with iOS 17 or later.

### Fixed

- **A song that can't be played is skipped at once.** The server looked for it again each time it was asked, which was heard as up to ten seconds of silence. Now it remembers for half an hour.
- **Lower sound quality plays properly on the iPhone.** With a limit such as 128 kbit/s, the server now asks for MP3. Navidrome's own choice is Ogg, which iPhones play badly or not at all.
- **Suggestions leave out re-uploads.** A song like "Title - Artist you know" under a stranger's name is somebody else's copy, and is no longer offered as new music.
- **No artist twice in a row at the end of a short mix,** unless there is nobody else left.

## [0.7.0] - 2026-12-30

Better recommendations, every song by an artist, likes for albums, and smoother playback on the iPhone.

### New

- **Playlists of new music, made from your taste.** Weekly Finds, "If you like" lists for artists you play, and Small Artists contain only songs you don't own and haven't heard. They have a shelf of their own on Home, and no song is in two of them. A list named after an artist holds what is close to that artist.
- **Similar songs instead of similar artists.** Radio, mixes and the new playlists start from the songs you love and look for songs that go with them. This needs a program of your own, set with `CADENCE_SIMILAR_SCRIPT`; [the setup guide](docs/SETUP.md) shows how. Without one, Cadence keeps using the artists your favourites' fans also play.
- **Every song by an artist.** An artist's page lists all their songs, the ones you own and the ones you don't, with Play all, Shuffle and Radio.
- **Like an album.** Liked albums stand next to liked songs on the Liked page, and in CarPlay.
- **A new app icon** on iPhone, CarPlay and Windows.
- **The iPhone demo has music.** It plays short pieces of its own, so you can hear the app without a server.
- **Help and the privacy policy** are linked in the iPhone's settings.

### Changed

- **The newest comes first.** Liked songs and albums are sorted by when you liked them, playlists by when they last changed.
- **A radio keeps to the song it started from.** Songs from your library play in it only when they belong there. Before, the same favourites came up in every radio.
- **Artist mixes work for small artists** that the music catalog hardly knows.
- Agents have 30 tools instead of 27: all songs by an artist, everything you like, and liking an album are new.

### Smoother on the iPhone

- The next song is loaded while the current one plays, so Next starts at once and songs follow each other without a gap.
- The whole song is loaded while it plays, so a weak signal no longer stops it. While audio still arrives, Cadence waits instead of starting the song again.
- Lists and pages load covers in the size they show, up to 25 times smaller than before.
- Pages you already opened appear at once and are brought up to date behind the scenes.
- Saving the queue, downloads and pages no longer holds up the screen.
- Long lists keep loading when you flick through them fast.

### Fixed

- A liked album did not show up anywhere.
- A like could be missing from Liked when you opened the page right after tapping the heart.
- Clearing the queue while an artist's songs were still loading let the late ones come back.
- Opening the app after iOS had paused its start could show an old error on Home.
- Filtering albums or songs said that nothing matches when the server could not be reached. It now says why and offers to try again.
- Deleting a playlist could close another page instead of its own.
- Artists who share a name with somebody else got the other one's songs, pictures and neighbours.
- The first Home after an update or a few days away waited for every list. It now opens within seconds and fills in the rest.
- Opening an artist took several seconds.

## [0.6.0] - 2026-12-26

The server and both apps were rebuilt from the inside, with one design and the same words everywhere.

### New

- **Discover plays new artists.** About four in five songs come from artists you have never played. Every artist you like votes for the artists their fans also play, and those with the most votes come first.
- **New releases:** albums and singles of the last months from the artists you play, and a New Release Mix that contains only those.
- **Artist and album pages** for your library and for music you don't own yet.
- **Statistics:** minutes, plays, streaks, top songs, artists, albums and genres for a week, a month, a year or all time, compared with the time before.
- **Carry on from another device:** the queue and the exact position move between iPhone and PC.
- **Don't play again:** hide a song or an artist from everything Cadence suggests. Settings lists what is hidden.
- **Even volume:** the server measures how loud songs are and the apps play them at one level. Needs ffmpeg in the image (`WITH_FFMPEG=true`).
- **Playlists:** create, rename and delete them, change their order, and add songs from any menu.
- **Agents:** 27 tools instead of 14, on `/mcp` and as commands. `cadence login` stores a sign-in, `cadence mcp` uses it.

### iPhone and CarPlay

- Four places, Home, Discover, Library and Search, with stats, settings and lyrics one tap away.
- A new player with a scrubber, sleep timer, AirPlay and queue. Swipe the cover to change songs. It also works in landscape and with very large text.
- The queue can be reordered, cleared and undone.
- Downloads run in the background, wait for Wi-Fi if you want, and stay under a limit you set.
- Sound quality for Wi-Fi and mobile data is chosen separately.
- CarPlay updates its lists in place, and shows Home, Discover, Library and what you downloaded.

### Windows

- New pages for Discover, artists, new releases and stats, and full-screen Now Playing with lyrics.
- Queue, lyrics and details sit in a side panel that no longer blocks the rest of the app.
- Song lists that sort, select several songs, drag into playlists and the queue, and work from the keyboard. Settings lists the shortcuts.
- Pages use the whole window, from 960 pixels up to a wide monitor.
- Choose the output device, keep liked songs on the computer, and get told when a new version is out.
- Only one Cadence runs at a time, and it opens where you left it.
- The password moved from the app's storage to the Windows Credential Manager.

### Changed

- **`/mcp` needs a sign-in** for everything except the health check. Use a Cadence session or the new `CADENCE_MCP_TOKEN`. `CADENCE_MCP_USERNAME` and `CADENCE_MCP_PASSWORD` alone no longer open it.
- **Mixes stay the same all day** and change every morning, or with New version. Before, every visit shuffled them.
- **Radio keeps to its song or artist,** never repeats a song in a session, and reacts to skips and finished songs.
- **Plays are counted once.** Repeated, late or missing reports from the apps no longer change the numbers, and unknown values stay empty instead of being made up.
- **Worth saving** shows songs you finished twice or liked. Nothing is saved on its own. In the Windows app, saving songs you like is a setting that is now off.
- **Deep purple** is the only accent in both apps.

### Fixed

- Home and radio failed with an error when a request was cancelled while another one waited for the same result.
- Songs that failed to load fell back to expired previews. The apps now hear why a song cannot play and skip it.
- Passwords and tokens in addresses reached the access log.
- Genres stayed empty for most songs.
- Saving the same song twice at the same time downloaded it twice.
- When the music catalog was down for a moment, a thin Discover Mix or an artist without a genre stayed for the whole day or longer. Cadence now keeps the last good answer and asks again. While the catalog hangs, pages stop waiting for it after a few seconds.
- Saving and deleting failed for family members who may not start a library scan. The song is saved or deleted, and Navidrome notices it by itself.
- A new download with an old date could be thrown out of the cache before it was played, and one that broke off could be played as if it were complete.
- Removing a song from a playlist could remove a different one when the playlist had changed on another device. The apps now check first, and load the list again instead of writing over it.
- "Song [Live]" and "Song [Remix]" counted as the studio version, so they could not be saved, and deleting one could delete the other.
- One failed request left the whole library empty in the Windows app.
- When a connection died without an error, for example on a weak mobile network, the music stayed silent. Both apps now load the song again at the same place.
- Days and hours were wrong for listeners in New Zealand.
- The first Home of a day took up to 15 seconds, because background lookups used up the catalog's request limit. They now let a waiting page go first, and songs prepared for a day without listening are used at the next visit.
- Navidrome no longer receives sign-ins and trusted headers that were meant for Cadence.

## [0.5.1] - 2026-12-25

### Fixed

- **Windows Installer Matches the Release:** The v0.5.0 release offered `Cadence_0.4.1_x64-setup.exe` because it raised only the server version. The server, desktop, and iOS apps are back on one version, and the desktop demo mode reads its version from `package.json` instead of a typed copy.
- **Cadence Icon on the Installer:** The installer and uninstaller showed the generic NSIS icon. Both now carry the Cadence icon, and the Windows icon set has rounded, transparent corners instead of a dark square.

### Changed

- **Version Check in CI:** `scripts/check_versions.py` compares every version field, the newest changelog entry, and the release tag. The server and Windows workflows run it first, so a tag that does not match the desktop version fails before an installer is built or uploaded.

### Documentation

- Moved the `README.md` header to the shared centered layout with a live latest-release badge and a short project summary.

## [0.5.0] - 2026-12-19

### Added
- **Standardized MCP Server (`POST /mcp` + `cadence mcp`):** Added a zero-dependency JSON-RPC 2.0 MCP server in `server/src/cadence/mcp.py` supporting Streamable HTTP (`/mcp`) and stdio (`cadence mcp`), matching Vantage and Lumen Home conventions. Exposes 14 tools covering health, capabilities, recent cached discovery tracks, personalized home feed, mixes, unified search, search suggestions, 7-day listening pulse, worth-saving discoveries, playback history, lyrics, starring, and saving tracks.
- **Scriptable CLI (`cadence`):** Added `server/src/cadence/cli.py` registered under `[project.scripts]` with `--json` output and remote (`--url`/`CADENCE_URL`) or local SQLite execution parity across `mcp`, `health`, `capabilities`, `home`, `mixes`, `mix`, `search`, `pulse`, `worth-saving`, `history`, `discovery`, `star`, `save`, and `lyrics`.
- **Health Alias & Optional Headless MCP Auth:** Added `/api/health` alias alongside `/health` with `mcp_enabled: true`, and optional `CADENCE_MCP_USERNAME` / `CADENCE_MCP_PASSWORD` settings alongside Bearer session tokens (`Authorization: Bearer <token>` or `X-Cadence-Token`).
- **Tests:** Added `server/tests/test_mcp.py` verifying health aliases, HTTP methods, JSON-RPC initialization/ping/notifications, unauthenticated safety, authenticated batch tool execution, playback history filtering, error codes, and CLI version output.

## [0.4.1] - 2026-12-13

### Added & Improved
- **Natural Mix Engine (`server/`):** Added `_sequence_natural_mix` and cross-pool artist anti-clumping in `engine/mixes.py`, combining weighted varied openers, organic deficit-driven Library/Discovery blending, 3-artist cooldown windows, skip suppression, energy shaping, and rolling rotation seeds (`refresh=true` generates a fresh mix sequence). Extended `GET /api/v1/mixes/{mix_id}` with `mode`, `style` (`natural`, `deep_cuts`, `upbeat`, `chill`), and `seed` query params plus `library_ratio`, `insights_note`, and `generated_at` response fields.
- **Interactive Mix Tuner (iOS & Desktop):** Upgraded `MixDetailView` across iOS and Windows Desktop with **Blend** pills (`Familiar`, `Balanced`, `Discover`), **Flow** pills (`Natural Flow`, `Deep Cuts`, `High Energy`, `Chill Down`), a live Library vs. Discovery split bar with mix intelligence notes, and a **Remix** button for instant fresh sequencing.
- **Desktop Version Visibility & Above-the-Fold Home Polish:** Added a persistent `v0.4.1` version pill in the Windows Desktop `Sidebar` (plus Companion server version in Settings and `App Version` in iOS `SettingsView`). Promoted the live 2-page **Speed Dial** right to the top of Desktop Home with a live **Listening Pulse** quick pill and Radio action directly in the top bar.

## [0.4.0] - 2026-12-13

### Added & Improved
- **Live Listening Analytics & Adaptive Intelligence (`server/`):** Added persistent SQLite `listening_events` and `search_history` tables (`db.py`), Navidrome native `playCount` ingestion (`navidrome.py`), and a live scoring engine (`analytics.py`) tracking 7-day plays, listening minutes, completion rates, time-of-day affinity (`Morning`, `Afternoon`, `Evening`, `Late Night`), and 48-hour skip suppression. Added `POST /api/v1/events/play`, `GET /api/v1/insights`, `GET /api/v1/search/home`, `POST /api/v1/search/history`, `DELETE /api/v1/search/history`, and `local_hour`/`refresh` controls on `/home` and `/mixes/{mix_id}`.
- **Live 2-Page Speed Dial, Worth Saving & Listening Pulse:** Speed Dial now adapts dynamically from live recent plays, heavy-rotation tracks/albums, and time-of-day signals across 2 swipeable pages (up to 18 items on iOS and paginated 8-tile grids on Desktop) with contextual status badges (`RECENT`, `ON REPEAT`, `EVENING`, `FRESH`). Added the **Worth Saving** shelf surfacing completed or replayed discovery songs with 1-tap `Save to Library`, a compact header **Offline** pill, and the tappable **Listening Pulse** summary card opening an insights breakdown sheet/dialog across iOS and Windows Desktop.
- **Editorial Mixes & Smart Search Hub (iOS & Desktop):** Added dynamic **Time-of-Day Mixes** (`Evening Unwind`, `Late Night Blend`, `Morning Momentum`, `Afternoon Flow`) and **Artist Mixes** (`<Artist> Mix`), editorial `MixCollage` treatments with featured artist chips and mix refresh controls, and an inline `Familiar`/`Balanced`/`Discover` mode selector on `Mixes & Radio`. Replaced the static search idle view with **Smart Search**: Recent Searches with clear controls, artwork-backed **Picked From Your Listening** artist & suggestion cards, and **Browse Vibes** icon+gradient+artwork tiles.
- **Live Telemetry Wiring (`CadenceCore` & Desktop `CrossfadeAudioEngine`):** Wired `play_start`, `>=75%` / track-end `play_complete`, early manual `skip` (`<30%` after `>=2s`), `save`, and `star`/`unstar` events with optimistic live Speed Dial promotion and debounced background refresh while preserving Direct Navidrome Mode isolation (`discovery_enabled == false`).

## [0.3.0] - 2026-12-07

### Added & Improved
- **CarPlay App Icon & Scene Polish:** Added explicit opaque RGB `idiom: "car"` icon variants (`AppIcon-Car-120.png` at `60x60@2x` and `AppIcon-Car-180.png` at `60x60@3x`) generated from the Play Prism C master icon alongside `scripts/verify_app_icons.py` checks in iOS CI and TestFlight packaging. Replaced the 2-second CarPlay root-template reset with in-place `CPListTemplate.updateSections` updates, implemented `nowPlayingTemplateAlbumArtistButtonTapped` for album/artist browsing, added dynamic Like and Save-to-Navidrome Now Playing buttons, added async cached row artwork, and added Direct Navidrome CarPlay tabs.
- **Direct Navidrome vs. Discovery Companion Dual-Mode UX:** Upgraded iOS `LoginView` and Desktop `LoginScreen` with live capability probing (`/api/v1/capabilities` vs. OpenSubsonic `ping.view`) and clear mode cards explaining what Navidrome hosts versus what the optional Cadence Discovery Companion unlocks. Hardened standalone Direct Navidrome mode across iOS, CarPlay, and Windows Desktop with real OpenSubsonic `search3.view`, `getRandomSongs.view`, `getSimilarSongs2.view`, `getTopSongs.view`, `getLyricsBySongId.view`, and `star.view`/`unstar.view` without Demo Catalog fallbacks or broken companion calls.
- **App Store Review Hygiene & Swift Concurrency Fixes:** Audited all iOS strings and `Info.plist` for App Store compliance, fixed `AppState.loadLibrary` `withTaskGroup` capture safety, `CadenceAPIClient` `Sendable` decoder safety, `AudioPlaybackController` track-switch race guards and Demo pause/resume, `QueueEngine` shuffle/unshuffle determinism, and `OfflineCacheManager` audio extension resolution.
- **Desktop Front-End & Rust Hardening:** Fixed Rust clippy warnings, mutex recovery, and cache filename traversal checks in `desktop/src-tauri/src/cache.rs`; gated companion-only settings cleanly; added filled progress and volume sliders, cold-load Obsidian skeletons, interactive crossfade Settings pill, mini-player artwork glow and pointer-drag scrubbing, native Direct Navidrome OpenSubsonic lyrics (`getLyricsBySongId.view` / `getLyrics.view`), `inert` drawer handling, reduced-motion accessibility improvements, WCAG AA `--ink-muted` contrast adjustments, and 8 new dual-mode unit tests (`desktop/src/__tests__/dualMode.test.tsx`).
- **Companion Backend Hardening:** Fixed `/api/v1/capabilities` and `/health` reporting when `CADENCE_PROVIDER=command` lacks `CADENCE_PROVIDER_SCRIPT`, added optional `mode`/`provider`/`library_delete_enabled` capability fields, hardened OpenSubsonic proxy path/query handling, fixed HTTP suffix byte ranges (`416` responses), added `asyncio.Lock` + `busy_timeout` SQLite concurrency protection, added `cadence_root` containment in `saver.py`, and expanded backend tests to 25 passing cases.
- **Repository & Documentation Overhaul:** Rewrote `README.md`, `docs/SETUP.md`, `docs/CARPLAY.md`, `AGENTS.md`, `docker-compose.yml`, and `.env.example` with clear two-path onboarding (Direct Navidrome vs. Discovery Companion), kept Early Public / Beta framing on GitHub, and updated TestFlight receipt diagnostics.

### Documentation

- Added Early Public / Beta status badge and evergreen release links to `README.md`.

## [0.2.4] - 2026-12-02

### Fixed
- Fixed Windows WebView2 deadlock when opening or restoring the floating **Mini-Player** by making `open_mini_player` and `close_mini_player` async Tauri commands (running off the main UI thread), spawning tray-triggered mini-player opens via `tauri::async_runtime::spawn`, and guarding concurrent window creation with `mini_creating`.
- Hardened mini-player window detection (`?window=mini` plus `getCurrentWindow().label === "mini"`) and reinforced `cadence://mini-state` synchronization before and immediately after opening the mini-player window.

## [0.2.3] - 2026-12-02

### Fixed
- Fixed Cadence Desktop failing to start playback on restored sessions (`CrossfadeAudioEngine.toggle()` exited early when `deckA` had not yet been lazily initialized after `restoreMetadataOnly()`, and `seek()` ignored restored tracks before decks existed).
- Configured matching WebView2 `--autoplay-policy=no-user-gesture-required` browser arguments across both the main window (`tauri.conf.json`) and floating mini-player window (`src-tauri/src/lib.rs`) so play requests triggered from the Mini-Player, Windows System Tray, and hardware media keys are not blocked.
- Hardened `CrossfadeAudioEngine` against `AbortError` race conditions during rapid track switching or pausing, applied pending seeks after `loadedmetadata`, added `load()` reset on URL assignment, recovered from errored/ended decks in `resume()`, wired distinct `MediaSession` play/pause handlers with artwork, and handled `HEAD` requests in the `cadence-cache` protocol handler.
- Preserved saved `currentIndex` and playback position across restarts (`QueueEngine.load` + throttled session saving), split the tray IPC listener into a mount-only effect, added transparent single-flight `401` bearer token refresh, and synced Like and Save-to-Navidrome state reactively across `PlayerDock`, `TrackRow`, `NowPlayingDrawer`, and `MiniPlayerApp`.
- Fixed UI edge cases across desktop components: `MiniPlayerApp` IPC listener registration order and `keydown` re-registration, scrubber drag previews with buffering spinner feedback in `PlayerDock` and `MiniPlayerApp`, `DetailViews` stale-track clearing with retry error states and Fisher-Yates shuffling, `SearchView` out-of-order response cancellation, `NowPlayingDrawer` lyrics reloading on tab switch, `Artwork` / `MixCollage` fallback resets, and `downloadOffline` status reporting.

## [0.2.2] - 2026-12-02

### Added
- Added an optional movable floating **Mini-Player** window (`376x126px`) to **Cadence Desktop for Windows** (`MiniPlayerApp`), toggled via the pop-out button in `PlayerDock` or the **Open Mini-Player** item in the Windows System Tray menu.
- Configured the floating Mini-Player to auto-hide the main window when popped out and restore it cleanly on **Expand** (`Escape` or closing the mini window), keeping `CrossfadeAudioEngine` playing uninterrupted with zero gap.
- Included full drag-anywhere card repositioning, always-on-top by default with a quick **Pin** toggle (`set_mini_always_on_top`), thin seekable scrubber, Prev / Play-Pause / Next, Like, Save to Navidrome (`+`), Mute + Volume slider, and artwork `NEW` discovery badges synchronized over Tauri IPC events (`cadence://mini-state` and `cadence://mini-action`).

## [0.2.1] - 2026-12-01

### Fixed
- Fixed Windows audio playback in `CrossfadeAudioEngine` by removing Web Audio `createMediaElementSource` + forced `crossOrigin="anonymous"` (which muted or blocked cross-origin/redirected streams in WebView2), adding deck reset guards against spurious error events, limiting error auto-skipping, and surfacing clear playback error messages.
- Fixed the clipped bottom-right volume bar in `PlayerDock` (`min-width: 0` on range sliders, dedicated `volume-control` layout with Mute/Unmute button, and responsive grid column bounds) so the volume icon and slider stay crisp inside any window width (`>= 960px`).
- Fixed an infinite re-fetch loop in `MixDetailView`, `AlbumDetailView`, and `PlaylistDetailView` caused by un-memoized cache getters in `CadenceContext`, and wired the bottom-center Play button to launch the active view or Quick Picks cleanly even when clicked with an empty queue.

## [0.2.0] - 2026-12-01

### Added
- Built **Cadence Desktop for Windows** (`desktop/`) with **Tauri 2 + React 19 + TypeScript**, using a decluttered Apple Music x YouTube Music desktop hybrid layout in Cadence Obsidian (`Sidebar`, blurred Featured Hero Banner, Speed Dial, Quick Picks, Horizontal Mix Shelves, Slide-Over Queue/Lyrics/Related Drawer, Bottom Player Dock, `Ctrl+K` Search, and a slim 4-section Settings dialog).
- Added Web Audio API **equal-power crossfade** (`cos`/`sin`, configurable `Off`, `2s`, `4s`, `6s`, `8s`) with 15-second standby pre-buffering, Windows SMTC media key controls (`navigator.mediaSession`), and Windows System Tray playback controls with configurable close-to-tray behavior.
- Added **Windows Local Offline Cache** backed by Tauri IPC (`cache_download`, `cache_list`, `cache_remove`, `cache_clear`) and a `cadence-cache` HTTP `206` byte-range custom protocol server for instant seeking.
- Enabled FastAPI `CORSMiddleware` in `server/src/cadence/main.py` exposing `Content-Range`, `Accept-Ranges`, and `Content-Length` headers for Tauri desktop clients, plus Windows NSIS `.exe` CI packaging (`.github/workflows/desktop-windows.yml`).

## [0.1.7] - 2026-12-01

### Added & Improved
- Added Apple Music-style equal-power crossfade and 15-second track pre-buffering in `AudioPlaybackController` (`CrossfadeCurve`), configurable via Settings (`Off`, `2 seconds`, `4 seconds` default, `6 seconds`, `8 seconds`) with clean gapless fallback when standby buffering finishes near track end.
- Added **Remove from Playlist** and **Delete from Navidrome** (with confirmation alert) inside track row menus (`TrackRowView`) and **Delete from Navidrome** inside the **Now Playing** sheet menu (`NowPlayingView`), backed by `DELETE /api/v1/library/tracks/{track_id}` (`delete_library_track`) with path-traversal protection, empty-folder pruning, and automatic Navidrome rescanning.
- Cleaned up stale **Fascinating Earthbound Objects** and **KAVver.** tracks and normalized `/data/music` ownership on the live server so smart playlists such as `New in Navidrome` reflect deletions immediately.
- Optimized end-to-end loading speed across server and iOS: stable cacheable cover art URLs (replacing randomized salts), a 256-entry / 20 MB server-side artwork LRU cache, a shared pooled `httpx.AsyncClient` for upstream streaming and artwork proxying, stale-while-revalidate caching on `/api/v1/mixes/{mix_id}`, batched SQLite discovery upserts, and in-memory detail caches on iOS for Mix, Album, and Playlist views.

## [0.1.6] - 2026-11-30

### Fixed & Improved
- Automatically pause audio immediately on AirPods or Bluetooth disconnect (`AudioRoutePolicy`) even when Automatic Ear Detection is disabled on the headphones or iOS fires non-`oldDeviceUnavailable` route changes.
- Enforced strict radio mode ratios (`Discover` = 100% new tracks outside your Navidrome library with zero library backfill, `Balanced` = 50/50 library and discovery, `Familiar` = 80/20 library and discovery) backed by accent-insensitive `normalize_key` and full Navidrome song deduplication (`get_all_library_songs`).
- Eliminated the 1 to 2 second delay when switching between `Familiar`, `Balanced`, and `Discover` by pre-blending all three `mode_tracks` in `/api/v1/radio/start` and `/api/v1/radio/next?replace=true`, caching the backend radio candidate pool, and performing instant `0 ms` optimistic queue swaps on iOS.

## [0.1.5] - 2026-11-29

### Added & Improved
- Redesigned the iOS interface around Apple HIG and native iOS 26 Liquid Glass (`#available(iOS 26, *)` with material fallbacks for iOS 17 to iOS 25), including `.tabViewBottomAccessory` + `.tabBarMinimizeBehavior(.onScrollDown)` for the adaptive Mini-Player, `GlassEffectContainer` mood and library filter bars, soft `.scrollEdgeEffectStyle` chrome blending, `CadencePressStyle` tactile button springs, and declarative `.sensoryFeedback` haptics.
- Added synchronous disk snapshot hydration (`ContentCacheStore` in `CadenceCore`) and per-mood in-memory feed caching so Home, Mixes, and Library render immediately on cold launch or long background wakeups while refreshing silently in parallel (`async let`) on launch and `scenePhase == .active`.
- Added in-memory decoded artwork caching (`CadenceImageCache`) and isolated `0.5s` playback progress ticks into leaf views (`MiniPlayerProgressLine`, `NowPlayingScrubberView`, `NowPlayingSyncedLyricsView`) to prevent unnecessary SwiftUI redraws.
- Fixed horizontal clipping on the Library segment bar (`Playlists` / `Albums` / `Artists` / `Liked` / `Offline`) by placing horizontal gutters inside the scroll container.
- Sped up backend `/api/v1/home`, `/api/v1/search`, and `/api/v1/mixes/*` latency by parallelizing album + playlist taste collection and adding per-user TTL + Stale-While-Revalidate caching with in-flight request coalescing, login cache warming, `?refresh=true` bypass, and automatic cache invalidation on library saves/stars.

## [0.1.4] - 2026-11-29

### Fixed & Improved
- Made **Speed Dial** tiles launch a dynamic mix playlist (`playSpeedDialMix`) with queue context instead of playing a single isolated track or unmixed list.
- Added **Start Mix** (and offline download removal when already cached) directly inside every track row's `...` menu (`TrackRowView`) and inside the **Now Playing** header menu (`NowPlayingView`).
- Switched iOS `AVAudioSession` to `.longFormAudio`, wrapped remote AirPods/Lock Screen commands in background tasks, and added automatic stale-stream recovery so paused audio resumes reliably from earbuds.
- Added atomic `PlaybackSessionStore` persistence (`playback-session.json`) to restore the active queue, mix title, timestamp, radio session, and vibe filter across iOS background terminations.
- Stripped noisy soundtrack/video parenthetical suffixes (such as `(From the documentary "...")`) from discovery catalog titles and saved Navidrome audio tags/filenames (`clean_display_title`).

## [0.1.3] - 2026-11-28

### Added & Changed
- Replaced `AppIcon-1024.png` with the Play Prism C mark (brushed silver-pearl play prism with a glowing coral-orange carved `C`).
- Added native Apple CarPlay audio integration (`CarPlaySceneDelegate`, Mixes / Radio / Library tabs, Now Playing with Up Next and Like/Save controls, and opt-in `Cadence.CarPlay.entitlements`).
- Overhauled public repository documentation (`README.md`, `docs/SETUP.md`, `docs/CARPLAY.md`) with app screenshots, dual-route networking docs, and fixed CI badges.

## [0.1.2] - 2026-11-28

### Changed & Improved
- Made Home vibe chips (`All`, `Chill`, `Energize`, `Discover`) dynamically driven by real Navidrome playlists (`Chill & Late Night`, `Energize`, `Focus & Cinematic`, `Rap & Street`) instead of empty genre tags, reshaping Speed Dial, Quick Picks, Personalized Mixes, and Infinite Radio (`seed_mood`).
- Improved `All` Speed Dial accuracy by blending top active playlists (`On Repeat`, `Chill & Late Night`, `Energize`, `Rap & Street`, `Liked Music`) with diverse frequent/recent albums (filtering ambient 1-hour noise and limiting one album per artist).
- Streamlined the **Mixes & Radio** tab (`ExploreRadioView`) to remove multi-row option menu clutter in favor of one synced Vibe bar, one instant Radio Hero card, and direct mix quick-play buttons.
- Added customizable **Home Vibes** toggles (`Chill`, `Energize`, `Discover`, `Focus`, `Late Night`, `Workout`, `Rap & Street`) in `SettingsView`.

## [0.1.1] - 2026-11-28

### Fixed & Improved
- Fixed `/rest/*` OpenSubsonic proxy header forwarding (`subsonic_proxy.py`) stripping mismatched `content-encoding` / `content-length` headers after `httpx` decompression so `Library` playlists, albums, artists, and liked tracks load reliably on iOS.
- Added fast live search suggestions (`GET /api/v1/search/suggest`) and instant typeahead dropdown results in `SearchView` while keeping Starter Vibes dynamically seeded from the user's library.
- Removed truncated mix overlay badges (`PERSONALIZED` / `NEW`) from `MixCollageArtwork` so mix cards display clean 2x2 collage art with full titles underneath.
- Enforced uniform 1:1 square poster framing across `ArtworkView` and `MixCollageArtwork` (center-cropping 16:9 music video thumbnails cleanly).
- Hardened `AudioPlaybackController` for long background sessions with KVO playback-state syncing, `mediaServicesWereReset` recovery, background tasks during track transitions/radio fetches, and throttled Lock Screen / AirPods `MPNowPlayingInfoCenter` updates.
- Refined the Cadence app icon (`AppIcon-1024.png`) to a cleaner minimalist matte obsidian harmonic mark.

## [0.1.0] - 2026-11-27

### Added
- Clean-room MIT SwiftUI iOS client (`Cadence` + `CadenceCore`) with Dark Obsidian design system (`DESIGN.md`), mood-filtered Home, Speed Dial, 4-row Quick Picks, Made For You mixes, Infinite Radio (Familiar / Balanced / Discover), Search, Library, Now Playing (Up Next, Synced Lyrics, Related), Offline caching, AirPods/Lock Screen remote controls, and CarPlay scene support.
- Self-hosted Python/FastAPI Discovery Companion (`server/`) combining Navidrome/OpenSubsonic, Maestro audio similarity, Deezer/ListenBrainz/iTunes metadata, LRCLIB synced lyrics, HTTP Range streaming, and one-tap save-to-Navidrome.
- GitHub Actions CI for Python lint/tests, Docker build, macOS iOS Simulator UI verification, and TestFlight deployment.
