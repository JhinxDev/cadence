# Apple CarPlay Integration Guide

Cadence includes a native CarPlay audio template driver (`CarPlaySceneDelegate`) wired directly to the shared `AppState` and `AudioPlaybackController`:

- **Discovery Companion Mode:**
  - **Mixes tab:** Browse and start *My Supermix*, *Discover Mix*, *Replay Mix*, *New Release Mix*, and *Forgotten Favorites* directly from your car display.
  - **Radio tab:** Start **Personal**, **Chill**, **Energize**, or **Discover** infinite radio with one tap.
  - **Library tab:** Play **Liked Songs**, Navidrome **Playlists**, and **Albums**.
- **Direct Navidrome Mode:**
  - Automatically presents a clean **Library-first** layout (**Library**, **Playlists**, **Albums**) with zero broken companion mixes or radio requests.
- **CarPlay Now Playing (`CPNowPlayingTemplate`):**
  - Interactive **Up Next** queue jumping, **Album / Artist** quick jump (`nowPlayingTemplateAlbumArtistButtonTapped`), dynamic **Like / Unlike** (`heart` / `heart.fill`), and one-tap **Save to Navidrome** (`plus.circle` / `checkmark.circle`) on discovery tracks.
  - Tab sections refresh in place via `CPListTemplate.updateSections` without resetting the driver's active tab or pushed navigation stack.

---

## Why Unentitled Builds Show Apple's Generic CarPlay Icon

If CarPlay displays Apple's generic built-in **Now Playing** icon (a play triangle sliced into vertical bars) instead of Cadence's **Play Prism C** icon, there are two separate causes:

1. **Missing `com.apple.developer.carplay-audio` Entitlement (Most Common):**
   Apple restricts third-party CarPlay apps on physical vehicles unless the App ID has been approved for **CarPlay Audio App** and signed with `ios/Cadence/Cadence.CarPlay.entitlements`. Because unapproved forks would fail provisioning if this were forced on, `.github/workflows/ios-testflight.yml` defaults `enable_carplay_entitlement: false`. Without that entitlement, CarPlay does not launch Cadence's CarPlay scene on a real car head unit and falls back to iOS's generic Now Playing app.
2. **Missing Explicit `idiom: "car"` Opaque RGB App Icons:**
   CarPlay expects explicit `60x60@2x` (`120x120`) and `60x60@3x` (`180x180`) **opaque RGB** PNG slots (`idiom: "car"`, no alpha channel) inside `ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json`, in addition to the `1024x1024` iOS app icon. Both assets (`AppIcon-Car-120.png` and `AppIcon-Car-180.png`) are included and verified automatically by `scripts/verify_app_icons.py` during iOS qualification and TestFlight builds.

---

## Step 1: Test Immediately in Xcode Simulator

Apple lets you run and test CarPlay scenes locally in the Xcode Simulator without waiting for entitlement approval:

1. Verify icons, generate the Xcode project, and open it:
   ```bash
   python3 scripts/verify_app_icons.py ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset
   cd ios
   xcodegen generate
   open Cadence.xcodeproj
   ```
2. Run **Cadence** on an iPhone Simulator.
3. In the Simulator menu bar, choose **I/O -> External Displays -> CarPlay**.
4. Tap **Cadence** (with the Play Prism C icon) on the simulated car dashboard to test Mixes, Radio, Library, Up Next, Album/Artist navigation, and dynamic Like/Save buttons.

---

## Step 2: Request Apple's Free CarPlay Audio Entitlement (Required for Real Cars / TestFlight)

To display Cadence with its Play Prism C icon on physical CarPlay dashboards:

1. Open Apple's official CarPlay entitlement request form:  
   **https://developer.apple.com/contact/carplay/**
2. Sign in with your Apple Developer **Account Holder** account, select **Audio** (`CarPlay Audio App`), and enter your bundle identifier (`dev.jhinx.cadence` or your own bundle ID) along with a brief description (for example: *"Self-hosted OpenSubsonic/Navidrome music streaming player using CarPlay Audio templates"*).
3. Wait for Apple's approval email (typically a few business days).
4. Once approved, open **Apple Developer -> Certificates, Identifiers & Profiles -> Identifiers**, select your App ID, switch to **Additional Capabilities**, and enable **CarPlay Audio App**.
5. Build with CarPlay enabled:
   - **GitHub Actions (`ios-testflight.yml`):** Dispatch **TestFlight iOS Build** with **`enable_carplay_entitlement: true`**. `scripts/deploy-testflight-ios.sh` injects `CODE_SIGN_ENTITLEMENTS: Cadence/Cadence.CarPlay.entitlements`, verifies `com.apple.developer.carplay-audio` in the signed `.xcarchive` via `codesign`, and records `carplay_entitlement_signed: true` in `testflight-receipt.json`.
   - **Local Xcode:** Add `CODE_SIGN_ENTITLEMENTS: Cadence/Cadence.CarPlay.entitlements` under `targets.Cadence.settings.base` in `ios/project.yml` and re-run `xcodegen generate`.

After updating from TestFlight or Xcode on your iPhone, connect to your vehicle (wired or wireless CarPlay) and **Cadence** will appear on your dashboard with the Play Prism C icon.
