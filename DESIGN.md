# Cadence Design System (`DESIGN.md`)

Aesthetic direction: **Apple Music x YouTube Music Dark Obsidian**, refined for iOS 26 Liquid Glass (`#available(iOS 26, *)`) with translucent material fallbacks on iOS 17 to iOS 25. Built for low-glare listening, dynamic mood lighting, instant startup restoration, and one-handed mix discovery.

## Color Tokens

| Token | Hex / Value | Usage |
| --- | --- | --- |
| `canvasBase` | `#08080C` | Primary OLED obsidian background |
| `surfaceElevated` | `#12121B` | Content-layer cards, mix tiles, search containers, skeletons |
| `surfaceGlass` | `#1B1B27` (at `0.65` to `0.82` opacity + `.ultraThinMaterial`) | Fallback floating mini-player, control pills, and banners on iOS 17 to iOS 25 |
| `surfaceStroke` | `#FFFFFF` at `0.08` opacity | Hairline 1pt borders on content cards and fallback glass surfaces |
| `inkPrimary` | `#F7F7FA` | Headlines, track titles, primary actions |
| `inkSecondary` | `#9B9BA8` | Artist names, subtitles, metadata |
| `inkMuted` | `#666675` | Timestamps, section kickers, inactive tab icons |
| `accentPrimary` | `#FF3B5C` | Active play highlights, save CTA, progress scrubbers, liked heart |
| `accentDiscovery` | `#7C5CFF` | `NEW` discovery badges, radio tuner accents |
| `accentSuccess` | `#2BD984` | `Saved` / `In Library` confirmations, offline ready badge |
| `ambientGlow` | Dynamic artwork tint / mood tint at `0.28` alpha radial blur | Soft top-of-screen ambient wash behind Home, Mixes, and Now Playing |

### Mood Accent Tints

- **All:** `#FF3B5C`
- **Energize:** `#FF5E3A`
- **Chill:** `#3B82F6`
- **Focus:** `#14B8A6`
- **Workout:** `#F59E0B`
- **Late Night:** `#8B5CF6`
- **Discover:** `#EC4899`

## Layer Hierarchy & Apple HIG Liquid Glass (`2026-11-29`)

- **Floating Controls Only:** Liquid Glass is applied strictly to navigation and floating controls (tab bar, bottom mini-player accessory, mood vibe chips, library segment filters, Now Playing header controls, radio mode chips, toast banner, and secondary capsule CTAs). Content cards remain on `surfaceElevated` so text and artwork maintain crisp contrast.
- **iOS 26.1+ Tab Bar & Mini-Player:** Uses native `.tabBarMinimizeBehavior(.onScrollDown)` and `.tabViewBottomAccessory(isEnabled:)` so the Mini-Player floats natively above the tab bar while stationary and collapses inline during scrolling via `@Environment(\.tabViewBottomAccessoryPlacement)`. iOS 17.0 to iOS 26.0 retains the floating `MiniPlayerBar` pill above the standard `TabView`.
- **Grouped Glass Containers:** Mood chips (`CadenceMoodChipBar`), Library segments (`LibraryView`), and Now Playing radio mode pills (`NowPlayingView`) wrap interactive siblings in `GlassEffectContainer(spacing: 8)` with `@Namespace` `glassEffectID` transitions.
- **Scroll Edge Effects:** All vertically scrolling surfaces apply `.scrollEdgeEffectStyle(.soft, for: .top)` and `.scrollEdgeEffectStyle(.soft, for: .bottom)` on iOS 26+ so scrolled titles and album art soften cleanly under the status bar and floating tab bar.
- **Tactile Press & Haptics:** Interactive tiles, cards, rows, and transport buttons use `CadencePressStyle` (immediate pointer-down scale `0.965` with critically damped spring `duration: 0.22, bounce: 0.0`) paired with declarative `.sensoryFeedback(...)` on vibe/segment selection, play/pause, shuffle, like, and save actions.

## Typography

Native Apple **SF Pro** (`Font.system(..., design: .default)`) plus **SF Mono** (`monospacedDigit()`) for timecodes:

- **Screen Title:** `32pt`, `.bold`, `-0.6` tracking
- **Section Header:** `21pt`, `.bold`, `-0.3` tracking
- **Section Kicker:** `11pt`, `.bold`, uppercase, `+1.1` tracking (`inkSecondary`)
- **Track Title:** `15pt`, `.semibold`, `1` line limit
- **Track Subtitle:** `13pt`, `.regular`, `inkSecondary`, `1` line limit
- **Pill / Badge:** `8pt` to `13pt`, `.semibold`
- **Timecodes:** `11pt`, `.medium`, `.monospacedDigit()`, `inkMuted`

## Performance & State Architecture

- **Instant Cold/Resume Startup:** `ContentCacheStore` persists per-account `ServerCapabilities`, `HomeFeed` snapshots per mood, playlists, albums, artists, and starred tracks in `Application Support/Cadence/content-cache.json`. `AppState.init()` hydrates synchronously before the first frame, while parallel refresh tasks update stale data (>120s Home / >180s Library) silently on launch and foreground resume (`scenePhase == .active`).
- **Decoded Artwork Cache:** `CadenceImageCache` (`NSCache`, 180 items / 36 MB ceiling + in-flight request deduplication) serves cached album/artist covers synchronously across view switches and backs onto the shared 200 MB disk `URLCache`.
- **@Observable Invalidation Isolation:** Fast-ticking `0.5s` playback progress (`MiniPlayerProgressLine`, `NowPlayingScrubberView`, `NowPlayingSyncedLyricsView`) is isolated into leaf views so artwork, headers, transport buttons, and track drawers avoid twice-per-second re-renders.

## Layout, Spacing & Shape

- **Horizontal gutter:** `16pt` (`20pt` to `22pt` on Now Playing); horizontal pill bars apply `.padding(.horizontal, 16)` inside the `ScrollView` so trailing pills never clip against parent gutters.
- **Section vertical rhythm:** `26pt` between major shelves; Quick Picks pager uses `.scrollTargetBehavior(.viewAligned)`.
- **Corner radii:** Speed Dial tiles `12pt`, Quick Picks artwork `8pt`, Mix/Album cards `16pt`, Artist portraits `Circle()`, Mini-Player fallback `18pt`, Now Playing hero artwork `22pt` with ambient artwork shadow (`radius: 32, y: 16`).
- **Tap targets & Accessibility:** Minimum `40pt` to `44pt` hit areas on action controls; respects `@Environment(\.accessibilityReduceMotion)` (falls back to crisp `0.15s` opacity transitions and disables ambient skeleton pulsing).
- **Maintenance Checklist:** Every new UI screen must adopt `.cadenceScrollEdgeEffects()`, isolate time-varying playback readers from static headers/art grids, gate iOS 26 modifiers behind `#available(iOS 26, *)`, and verify snapshot tests in `CadenceSnapshotTests`.

## Desktop Windows Hybrid (`2026-12-01`)

The Tauri 2 Windows client (`desktop/`) adapts the Cadence Obsidian tokens into an Apple Music x YouTube Music widescreen workspace without extra toolbar clutter:

- **Decluttered Left Rail (`236px`):** Compact `Search (Ctrl+K)` trigger, primary navigation (`Home`, `Mixes & Radio`, `Library`), scrollable Navidrome `Playlists` list, and one 4-section `Settings` modal (`<dialog>`).
- **Widescreen Stage (`max-width: 1200px`):** Dynamic mood `--ambient-tint` wash behind a blurred Featured Hero Banner (`Open Mix` + `Play Radio`), Speed Dial grid, 2-column Quick Picks, and horizontal Mix/Artist/Album shelves with scroll chevrons.
- **Slide-Over Right Drawer (`420px`) & Bottom Dock (`82px`):** Persistent bottom player bar with equal-power crossfade status badge (`Gapless` or `2s/4s/6s/8s Fade`), Windows SMTC media key sync, and a slide-over drawer switching cleanly across `Up Next` (with instant `Familiar` / `Balanced` / `Discover` pills), synced `Lyrics`, and `Related` tracks.

## CarPlay & Dual-Mode Clarity (`2026-12-07`)

- **Dual-Mode Consistency:** On iOS, Desktop, and CarPlay, sign-in and Settings explain **Direct Navidrome Mode** vs. **Discovery Companion Mode** clearly, and when `discovery_enabled == false`, CarPlay switches to a Library-first tab layout (`Library`, `Playlists`, `Albums`) without exposing broken companion mixes or radio.
- **Non-Destructive CarPlay Updates:** Tab `CPListTemplate` instances update in place via `updateSections(_:)` as `AppState` refreshes, preserving the driver's selected tab and pushed screens, while `CPNowPlayingTemplate` dynamically reflects starred (`heart.fill` / `heart`) and discovery save (`plus.circle` / `checkmark.circle`) state alongside Album/Artist quick navigation.

## Live Adaptive Intelligence & Editorial Overhaul (`2026-12-13`)

- **Live 2-Page Speed Dial & Adaptive Shelves:** Both iOS (`HomeView`) and Windows Desktop (`HomeView`) lead above the fold with a live 2-page Speed Dial with contextual pills (`RECENT`, `ON REPEAT`, time-of-day, `FRESH`), affinity-annotated Quick Picks, compact header **Offline** and **Listening Pulse** quick-access pills, a **Worth Saving** discovery shelf with 1-tap `Save to Library`, and a compact **Listening Pulse** card opening an interactive analytics breakdown (`ListeningPulseSheet` / `<dialog>`). Desktop also displays the active app version pill cleanly in the left rail footer.
- **Editorial Mixes, Mix Tuner & Smart Search Hub:** Mix cards adopt directional accent scrims, top-left badges, and dynamic Time-of-Day and Artist Mixes (`Mixes & Radio` + `MixDetailView`). `MixDetailView` integrates interactive **Blend** (`Familiar`, `Balanced`, `Discover`) and **Flow** (`Natural Flow`, `Deep Cuts`, `High Energy`, `Chill Down`) controls, a Library vs. Discovery ratio bar, and one-tap **Remix** controls. Search idle state surfaces Recent Searches, artwork-backed **Picked From Your Listening** suggestions, and icon+gradient+artwork **Browse Vibes** tiles.

## Source & License Provenance

- Design system authored for **Cadence** (`2026-11-27`, Liquid Glass & performance update `2026-11-29`), MIT licensed.
- Icons use native Apple **SF Symbols**.
