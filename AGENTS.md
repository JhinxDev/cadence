# Cadence: Repository Agent Instructions

## Overview

Cadence is a clean-room MIT-licensed music streaming client for **iOS / Apple CarPlay** (`ios/`) and **Windows Desktop** (`desktop/`), paired with an optional self-hosted **Discovery Companion** backend (`server/`) for Navidrome / OpenSubsonic servers. Clients work both standalone against Navidrome (Direct Navidrome Mode) and with the Discovery Companion.

## Stack

- **Discovery Companion (`server/`):** Python 3.12+, FastAPI, Uvicorn, `httpx`, `aiosqlite`, `mutagen`, `pydantic-settings`, managed with `uv` (`ruff` + `pytest`).
- **Windows Desktop (`desktop/`):** Tauri 2, React 19, TypeScript 5.9, Vite 7, Vitest 4, and Rust (`desktop/src-tauri/`) with equal-power crossfade, floating Mini-Player window, `cadence-cache` HTTP `206` protocol, Windows tray, and SMTC media keys.
- **iOS Core (`ios/CadenceCore/`):** Swift 5.10 / Swift 6 strict-concurrency SwiftPM library with `OpenSubsonicClient`, `CadenceAPIClient`, `QueueEngine`, `OfflineCacheManager`, `KeychainStore`, `ContentCacheStore`, `PlaybackSessionStore`, and `AudioPlaybackController`.
- **iOS App & CarPlay (`ios/Cadence/`):** Native SwiftUI (iOS 17.0+, `dev.jhinx.cadence`), `CarPlaySceneDelegate`, `XcodeGen` (`ios/project.yml`), and XCUITest screenshot qualification (`ios/CadenceUITests/`).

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
2. **Rounded Desktop Icons:** `desktop/app-icon.png` is the 1024 px master with transparent corners (the iOS `AppIcon-1024.png` with a 256 px corner radius). After changing it, run `npm run tauri icon` in `desktop/` and keep only the seven files tracked in `src-tauri/icons/`.

## App Store & Licensing Guardrails (Mandatory)

1. **MIT Clean-Room Code Only:** Never copy or port GPL-3.0 code from `BLeeEZ/amperfy` or other GPL apps into this repository.
2. **App Store Guideline 5.2 Safe Client (`ios/`):** Never include `yt-dlp`, YouTube scraping, torrenting, or unauthorized media downloaders inside `ios/`. The iOS app speaks strictly OpenSubsonic (`/rest/*`) and Cadence Companion REST (`/api/v1/*`) APIs.
3. **App Store Guideline 2.2 Copy Hygiene (`ios/`):** Never include trigger words such as `Beta`, `pre-release`, `unfinished`, or `placeholder` in user-facing iOS UI strings, `Info.plist`, or App Store strings.
4. **Direct Navidrome Compliance:** Ensure Direct Navidrome Mode (`discoveryEnabled == false`) works cleanly on both iOS, CarPlay, and Desktop with zero broken `/api/v1/*` requests.
5. **Clean Public Server Default:** `server/` defaults to `CADENCE_PROVIDER=preview` (legal 30-second catalog previews from open music APIs + Navidrome/Maestro similarity). Homelab-specific `command` provider scripts remain outside this repo on the operator's server.
6. **UI & Accessibility:** Follow `DESIGN.md` tokens, SwiftUI `@Observable` / `@MainActor` / `Sendable` hygiene, `#available(iOS 26, *)` Liquid Glass gating, `.scrollIndicators(.hidden)`, reduced-motion fallbacks, and VoiceOver labels.
