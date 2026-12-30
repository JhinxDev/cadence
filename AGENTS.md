# Cadence: Repository Agent Instructions

## Overview

Cadence is an MIT-licensed music player for **iPhone and CarPlay** (`ios/`) and **Windows** (`desktop/`) with an optional self-hosted **Cadence server** (`server/`) in front of Navidrome. Both apps also work straight against Navidrome or another OpenSubsonic server.

Read `DESIGN.md` before changing a screen (colors, sizes, names of things, order of menus) and `docs/API.md` before changing what the server and the apps say to each other.

## Stack

- **Server (`server/`):** Python 3.12, FastAPI, `httpx`, `aiosqlite`, `mutagen`, `pydantic-settings`, managed with `uv` (`ruff`, `pytest`).
  - `services.py` holds everything the server can do. The REST routes (`api/`), the MCP tools and the `cadence` command only call it.
  - `tools.py` is the one list of agent tools. `mcp.py` and `cli.py` are generated from it, so a new tool appears in both.
  - `engine/` decides what to play: `plays` (what counts as a play), `taste`, `candidates` (new music), `mixes`, `radio`, `releases`, `stats`, `home`.
  - `db.py` migrates forward only, by appending to `MIGRATIONS`. Never change an entry that was released.
- **Windows app (`desktop/`):** Tauri 2, React 19, TypeScript, Vite, Vitest and Rust (`src-tauri/`). Plain TypeScript stores in `src/state/` and `src/playback/` hold the state, React only shows it.
- **iPhone core (`ios/CadenceCore/`):** Swift 6 package without screens. `CadenceServices` puts it together from `MusicService` (server or Navidrome), `AudioPlaybackController`, `QueueEngine`, `RadioCoordinator`, `DownloadManager`, `PlaybackStateSync` and `ListeningOutbox`. Apple frameworks stay in `Apple/`, so the tests also run on Windows and Linux.
- **iPhone app and CarPlay (`ios/Cadence/`):** SwiftUI for iOS 17 and later (`dev.jhinx.cadence`), `XcodeGen` (`ios/project.yml`), and screenshot tests in demo mode (`ios/CadenceUITests/`).

## Rules for the server API

1. Apps in the field are older than the server. Add fields and routes, never rename or remove them, and announce new ones in `capabilities.features`.
2. A new feature gets a REST route, a tool (MCP and command line) and a line in `docs/API.md`.
3. Everything except `/health`, `capabilities` and the sign-in needs a session. On `/mcp` only `initialize`, `ping`, `tools/list` and `cadence_health` are open.
4. Unknown is `null`, never a guess. Numbers shown to the listener come from what was played.

## Commands

- **Server lint & tests:**
  ```bash
  cd server
  uv sync --dev
  uv run ruff check src tests
  uv run ruff format --check src tests
  uv run pytest -v
  ```
  *(On Windows if `server/.pytest_cache` has ACL restrictions, pass `-o "cache_dir=$env:TEMP\cadence-pytest-cache"`.)*
- **Windows Desktop checks & build:**
  ```bash
  cd desktop
  npm ci
  npm test
  npm run typecheck
  npm run build
  cd src-tauri && cargo check
  ```
- **Version check (add the tag before a release):**
  ```bash
  python scripts/check_versions.py vX.Y.Z
  ```
- **iOS icon verification & Simulator qualification (macOS):**
  ```bash
  python3 scripts/verify_app_icons.py ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset
  swift test --package-path ios/CadenceCore
  bash scripts/qualify-ios.sh /tmp/cadence-ios-evidence
  ```

## CarPlay & AppIcon Rules

1. **Opaque RGB CarPlay Icons:** `ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset/` must keep `AppIcon-1024.png` (`1024x1024`, `idiom: "universal"`, `platform: "ios"`) alongside explicit CarPlay slots `AppIcon-Car-120.png` (`120x120`, `idiom: "car"`, `size: "60x60"`, `scale: "2x"`) and `AppIcon-Car-180.png` (`180x180`, `idiom: "car"`, `size: "60x60"`, `scale: "3x"`). All icon PNGs must remain opaque RGB (`color_type == 2`, zero alpha channel).
2. **Safe Entitlement Default:** Keep `enable_carplay_entitlement: false` as the default in `.github/workflows/ios-testflight.yml` so unapproved forks can still sign builds; `scripts/deploy-testflight-ios.sh` verifies signed entitlements via `codesign` when enabled.
3. **Preserve Driver Navigation:** Never call `setRootTemplate` on a timer after CarPlay connects (which resets the driver's selected tab or pushed template). Update existing `CPListTemplate` instances in place with `updateSections(_:)`.

## Release & Desktop Icon Rules

1. **One Version for Every App:** The server, desktop, and iOS apps share one version. Raise every field listed by `scripts/check_versions.py` together, even when only one app changed, because the Windows installer takes its name and program version from the desktop files. CI fails when a field, the newest changelog entry, or the release tag differs.
2. **One Drawing for Every Icon:** `docs/images/app-icon.svg` is the master for iPhone, CarPlay, Windows and the README. `desktop/app-icon.png` is the same drawing at 1024 px with transparent corners (256 px radius), and `desktop/public/cadence-icon.png` at 128 px. After changing it, run `npm run tauri icon -- app-icon.png -o <temporary folder>` in `desktop/` and copy back only the seven files tracked in `src-tauri/icons/`.

## App Store & Licensing Guardrails (Mandatory)

1. **MIT Clean-Room Code Only:** Never copy or port GPL-3.0 code from `BLeeEZ/amperfy` or other GPL apps into this repository.
2. **App Store Guideline 5.2 Safe Client (`ios/`):** Never include `yt-dlp`, YouTube scraping, torrenting, or unauthorized media downloaders inside `ios/`. The iOS app speaks only OpenSubsonic (`/rest/*`) and the Cadence server's API (`/api/v1/*`).
3. **App Store Guideline 2.2 Copy Hygiene (`ios/`):** Never include trigger words such as `Beta`, `pre-release`, `unfinished`, or `placeholder` in user-facing iOS UI strings, `Info.plist`, or App Store strings.
4. **App Store Builds Carry No Server Address:** Upload builds for App Review with `prefill_server: false`, the default. `PRIVACY.md`, `SUPPORT.md` and `ios/Cadence/PrivacyInfo.xcprivacy` must match what the app does; the App Store page and the app's Settings link to the first two. App Store pictures use the built-in demo music, because Apple wants the rights to every cover in them.
5. **Direct Navidrome Compliance:** Without the Cadence server (`discoveryEnabled == false`) the iPhone app, CarPlay and the Windows app must work without a single `/api/v1/*` request. The one exception is `/api/v1/capabilities`, asked at sign-in, at start and when the connection comes back, only to find out what the server is.
6. **Clean Public Server Default:** `server/` defaults to `CADENCE_PROVIDER=preview` (legal 30-second previews from an open music catalog). Homelab-specific `command` provider scripts remain outside this repo on the operator's server.
7. **UI & Accessibility:** Follow `DESIGN.md` tokens, SwiftUI `@Observable` / `@MainActor` / `Sendable` hygiene, `#available(iOS 26, *)` Liquid Glass gating, `.scrollIndicators(.hidden)`, reduced-motion fallbacks, and VoiceOver labels.
