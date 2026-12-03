<div align="center">

<img src="ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="96" height="96" alt="Cadence icon" />

# Cadence

**A self-hosted, open-source YouTube Music experience for your Navidrome & OpenSubsonic library.**

[![MIT License](https://img.shields.io/badge/license-MIT-FF3B5C?style=flat-square)](LICENSE)
![Status: Beta](https://img.shields.io/badge/status-Beta-7C5CFF?style=flat-square)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B%20SwiftUI-7C5CFF?style=flat-square)](ios/project.yml)
[![Windows](https://img.shields.io/badge/Windows-Tauri%202%20Desktop-FF3B5C?style=flat-square)](desktop/package.json)
[![Python 3.12+](https://img.shields.io/badge/backend-Python%203.12%20%2F%20FastAPI-2BD984?style=flat-square)](server/pyproject.toml)
[![Backend CI](https://github.com/JhinxDev/cadence/actions/workflows/ci.yml/badge.svg)](https://github.com/JhinxDev/cadence/actions/workflows/ci.yml)
[![iOS CI](https://github.com/JhinxDev/cadence/actions/workflows/ios-simulator.yml/badge.svg)](https://github.com/JhinxDev/cadence/actions/workflows/ios-simulator.yml)
[![Windows CI](https://github.com/JhinxDev/cadence/actions/workflows/desktop-windows.yml/badge.svg)](https://github.com/JhinxDev/cadence/actions/workflows/desktop-windows.yml)

[Quick Start](#quick-start) · [Full Setup Guide](docs/SETUP.md) · [CarPlay Guide](docs/CARPLAY.md) · [Design System](DESIGN.md) · [Changelog](CHANGELOG.md)

</div>

---

## Screenshots

<p align="center">
  <img src="docs/images/home.png" width="22%" alt="Cadence Home" />
  <img src="docs/images/mixes-home.png" width="22%" alt="Discover New Artists and Listen Again" />
  <img src="docs/images/mixes-radio.png" width="22%" alt="Mixes and Radio" />
  <img src="docs/images/library.png" width="22%" alt="Navidrome Library" />
</p>

## Why Cadence?

Most self-hosted mobile players only browse what you already downloaded. **Cadence (Beta)** brings the streaming discovery loop to a clean-room, MIT-licensed native iOS, CarPlay, and desktop client powered by your own **Navidrome / OpenSubsonic** library:

- **Vibe-Aware Home Feed:** Switch seamlessly between **`All`**, **`Chill`**, **`Energize`**, **`Discover`**, and customizable vibes (`Focus`, `Late Night`, `Workout`, `Rap & Street`). Every vibe updates Speed Dial, Quick Picks, Personalized Mixes, and Recommended Artists from your real playlists and listening history.
- **Personalized Mixes:** *My Supermix*, *Discover Mix*, *Replay Mix*, *New Release Mix*, and *Forgotten Favorites* blend heavy rotation with new artists tailored to your taste.
- **Infinite Multi-Mode Radio:** Start radio from any song, artist, or vibe and steer the queue live across **Familiar**, **Balanced**, and **Discover** without repeating tracks.
- **Stream-Then-Save Discovery:** Hear new tracks outside your library right inside mixes and radio, then save or like favorites straight into Navidrome (when paired with a server audio provider hook).
- **Live Typeahead Search & Synced Lyrics:** Instant search suggestions combining your Navidrome catalog and open music metadata, plus synced `.lrc` lyrics via Navidrome and LRCLIB.
- **Reliable iOS Audio & CarPlay:** `AVAudioSession` background playback with KVO state sync, AirPods/Lock Screen controls, offline disk cache, AirPlay route picker, and native `CPTabBarTemplate` + `CPNowPlayingTemplate` Apple CarPlay integration.

## Standalone vs. Discovery Companion

You can point the Cadence iOS app at any OpenSubsonic server immediately, or run the companion Docker service to unlock external discovery:

| Capability | Direct Navidrome / OpenSubsonic | With Cadence Companion (`server/`) |
| --- | --- | --- |
| Library (`Playlists`, `Albums`, `Artists`, `Liked`, `Offline`) | Full access | Transparent `/rest/*` proxy |
| Listen Again & Recently Added Shelves | Included | Included |
| Playlist-Backed Home Vibes (`Chill`, `Energize`, `Discover`) | Standard view | Personalized taste & playlist engine |
| Recommended Artists & External Mixes | Library only | Blended open catalog + library |
| Infinite Multi-Mode Radio & Live Search Suggest | Local fallback | Full radio & typeahead engine |
| Synced `.lrc` Lyrics | Navidrome tags | Navidrome + LRCLIB synced fallback |
| Lookahead Stream Prefetch & One-Tap Save | N/A | HTTP `206` Range stream + atomic cache |

## Architecture

```mermaid
flowchart LR
  iOS["Cadence iOS + CarPlay (SwiftUI / CadenceCore)"] -->|"/api/v1/* (Bearer JWT)"| API["Discovery Companion (FastAPI)"]
  iOS -->|"/rest/* (OpenSubsonic Proxy)"| API
  API -->|"Playlists, Stars, Scans, Stream"| ND["Navidrome / OpenSubsonic"]
  API -->|"Metadata, Related Artists, Lyrics"| CAT["Deezer / iTunes / LRCLIB + SQLite TTL"]
  API -->|"Pluggable Audio Provider"| PROV["preview (default) or custom command"]
```

## Quick Start

Start the **Discovery Companion** alongside your existing Navidrome instance:

```bash
git clone https://github.com/JhinxDev/cadence.git
cd cadence
cp .env.example .env
```

Edit `.env` with your Navidrome URL and a strong random signing secret (`openssl rand -hex 32`):

```dotenv
NAVIDROME_URL=http://navidrome:4533
CADENCE_SECRET_KEY=replace-with-a-64-char-random-hex-secret
CADENCE_PROVIDER=preview
```

Launch the container and verify it can reach Navidrome:

```bash
docker compose up -d --build
curl -fsS http://localhost:4545/health
```

Expected response:

```json
{"status":"ok","service":"cadence","version":"0.1.4","provider":"preview","navidrome_reachable":true}
```

Then open **Cadence** on your iPhone (or build from source using `ios/project.yml`), enter your HTTPS server URL (`https://cadence.example.com`) and Navidrome credentials, and start listening.

For reverse proxy setup, GitHub Actions TestFlight deployment, CarPlay entitlement activation, and custom provider hooks, see **[docs/SETUP.md](docs/SETUP.md)** and **[docs/CARPLAY.md](docs/CARPLAY.md)**.

## Repository Layout

| Path | Description |
| --- | --- |
| `server/` | Python 3.12 / FastAPI Discovery Companion, taste engine, SQLite TTL cache, and `/rest/*` OpenSubsonic proxy |
| `desktop/` | Tauri 2 + React 19 + TypeScript Windows desktop app with Web Audio crossfade, local offline cache, tray, and SMTC media keys |
| `ios/CadenceCore/` | SwiftPM networking, queue engine, offline cache manager, Keychain store, and `AudioPlaybackController` |
| `ios/Cadence/` | Native SwiftUI iOS 17+ views (`HomeView`, `ExploreRadioView`, `LibraryView`, `SearchView`, `NowPlayingView`, `CarPlaySceneDelegate`) |
| `ios/CadenceUITests/` | Automated `XCUIApplication` smoke and screenshot verification suite (`--demo-mode`) |
| `scripts/` | iOS Simulator qualification and TestFlight archive/upload automation scripts |
| `docs/` | Detailed [Setup Guide](docs/SETUP.md) and [CarPlay Guide](docs/CARPLAY.md) |

## Development & Tests

**Backend (Python 3.12+ with `uv`):**

```bash
cd server
uv sync --dev
uv run ruff check src tests
uv run ruff format --check src tests
uv run pytest -v
```

**Windows Desktop App (Tauri 2 + Node 22+ + Rust):**

```bash
cd desktop
npm ci
npm test
npm run typecheck
npm run tauri build
```

**iOS Core & Simulator Qualification (macOS + Xcode 16+ + XcodeGen):**

```bash
swift test --package-path ios/CadenceCore
bash scripts/qualify-ios.sh ./cadence-ios-evidence
```

You can also launch the app without any server by passing `--demo-mode` as a launch argument in Xcode, or tapping **Preview Offline Demo** on the sign-in screen.

## License

MIT License. See [LICENSE](LICENSE) for full text. Built clean-room from scratch so self-hosters keep full freedom over their code and App Store / TestFlight distribution.
