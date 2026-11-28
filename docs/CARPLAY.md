# Apple CarPlay Integration Guide

Cadence includes a native CarPlay audio template driver (`CarPlaySceneDelegate`) wired directly to the shared `AppState` and `AudioPlaybackController`:

- **Mixes tab:** Browse and start *My Supermix*, *Discover Mix*, *Replay Mix*, *New Release Mix*, and *Forgotten Favorites* directly from your car display.
- **Radio tab:** Start **Personal**, **Chill**, **Energize**, or **Discover** infinite radio with one tap.
- **Library tab:** Play **Liked Songs**, Navidrome **Playlists**, and **Albums**.
- **Now Playing controls:** Native Apple **CarPlay Now Playing** screen with interactive **Up Next** queue jumping and one-tap **Like / Save to Navidrome**.

---

## Step 1: Test Immediately in Xcode Simulator

Apple lets you run and test CarPlay scenes locally in the Xcode Simulator without waiting for entitlement approval:

1. Generate and open the Xcode project:
   ```bash
   cd ios
   xcodegen generate
   open Cadence.xcodeproj
   ```
2. Run **Cadence** on an iPhone Simulator.
3. In the Simulator menu bar, choose **I/O -> External Displays -> CarPlay**.
4. Tap **Cadence** on the simulated car dashboard to test the Mixes, Radio, Library, and Up Next templates.

---

## Step 2: Request Apple's Free CarPlay Audio Entitlement (Required for Real Cars / TestFlight)

By default, iOS blocks third-party apps from appearing on physical CarPlay car displays until Apple enables the **`com.apple.developer.carplay-audio`** capability on your App ID (TestFlight builds keep this disabled by default so signing succeeds out of the box).

To enable CarPlay on your physical iPhone and real car:

1. Go to Apple's official CarPlay entitlement request form:  
   **https://developer.apple.com/contact/carplay/**
2. Sign in with your Apple Developer account (`Account Holder`), choose **Audio** (`CarPlay Audio App`), and enter your bundle identifier (`dev.example.cadence` or your own bundle ID) along with a brief description (for example: *"Self-hosted OpenSubsonic/Navidrome music streaming player using CarPlay Audio templates"*).
3. Wait for Apple's approval email (usually a few business days).
4. Once approved, open **Apple Developer -> Certificates, Identifiers & Profiles -> Identifiers**, select your App ID, switch to **Additional Capabilities**, and enable **CarPlay Audio App**.
5. Build with CarPlay enabled:
   - **GitHub Actions (`ios-testflight.yml`):** Dispatch **TestFlight iOS Build** with **`enable_carplay_entitlement: true`** (this automatically wires `ios/Cadence/Cadence.CarPlay.entitlements` when generating `Cadence.xcodeproj`).
   - **Local Xcode:** Add `CODE_SIGN_ENTITLEMENTS: Cadence/Cadence.CarPlay.entitlements` under `targets.Cadence.settings.base` in `ios/project.yml` and re-run `xcodegen generate`.

After updating on your iPhone, connect to CarPlay (wired or wireless) and **Cadence** will appear on your vehicle dashboard automatically.
