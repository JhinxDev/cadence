import SwiftUI
import CadenceCore

struct ExploreRadioView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var radioLaunchPulse = false

    var body: some View {
        let tint = CadencePalette.moodTint(for: appState.selectedMood)
        ZStack {
            AmbientObsidianBackdrop(tint: tint)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: appState.selectedMood)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(appState.isDiscoveryCompanionActive ? "INFINITE DISCOVERY" : "LIBRARY RADIO & MIXES")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.1)
                            .foregroundStyle(CadencePalette.inkSecondary)
                        Text("Mixes & Radio")
                            .font(.system(size: 32, weight: .bold))
                            .tracking(-0.6)
                            .foregroundStyle(CadencePalette.inkPrimary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    // Synced live vibe bar (shared with HomeView)
                    CadenceMoodChipBar()

                    // Streamlined instant Radio Hero card (zero option clutter)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(radioTitle)
                            .font(.system(size: 20, weight: .bold))
                            .tracking(-0.2)
                            .foregroundStyle(CadencePalette.inkPrimary)

                        Text(radioSubtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(CadencePalette.inkSecondary)

                        Button {
                            radioLaunchPulse.toggle()
                            Task {
                                let mode: RadioMode = appState.selectedMood == "Discover"
                                    ? .discover
                                    : appState.preferredRadioMode
                                await appState.startMoodRadio(mood: appState.selectedMood, mode: mode)
                                appState.isNowPlayingPresented = true
                            }
                        } label: {
                            Label("Play \(radioTitle)", systemImage: "dot.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(tint, in: Capsule())
                                .foregroundStyle(.white)
                                .shadow(color: tint.opacity(0.35), radius: 14, y: 6)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.97))
                        .sensoryFeedback(.impact(weight: .medium), trigger: radioLaunchPulse)
                    }
                    .padding(18)
                    .background(
                        LinearGradient(
                            colors: [tint.opacity(0.18), Color.clear],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        ),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                    )
                    .background(
                        CadencePalette.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                    )
                    .padding(.horizontal, 16)

                    if let mixes = appState.homeFeed?.madeForYou, !mixes.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(appState.selectedMood == "All" ? "Personalized Mixes" : "\(appState.selectedMood) Mixes")
                                .font(.system(size: 20, weight: .bold))
                                .tracking(-0.2)
                                .foregroundStyle(CadencePalette.inkPrimary)
                                .padding(.horizontal, 16)

                            ForEach(mixes) { mix in
                                HStack(spacing: 12) {
                                    NavigationLink {
                                        MixDetailView(mix: mix)
                                    } label: {
                                        HStack(spacing: 14) {
                                            MixCollageArtwork(mix: mix, size: 72)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(mix.title)
                                                    .font(.system(size: 16, weight: .bold))
                                                    .foregroundStyle(CadencePalette.inkPrimary)
                                                    .lineLimit(1)
                                                Text(mix.subtitle)
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(CadencePalette.inkSecondary)
                                                    .lineLimit(2)
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(CadencePressStyle(pressedScale: 0.985))

                                    Button {
                                        Task { await appState.playMixImmediately(mix) }
                                    } label: {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 40, height: 40)
                                            .background(Color(hex: mix.accentHex), in: Circle())
                                    }
                                    .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                                    .accessibilityLabel("Play \(mix.title)")
                                }
                                .padding(12)
                                .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                                .padding(.horizontal, 16)
                            }
                        }
                    } else if appState.isLoadingHome {
                        ProgressView("Loading mixes...")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 28)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 32))
                                .foregroundStyle(CadencePalette.inkMuted)
                            Text("No mixes ready yet")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(CadencePalette.inkPrimary)
                            Text("Start Personal Radio above or pull down to refresh your library.")
                                .font(.system(size: 13))
                                .foregroundStyle(CadencePalette.inkSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 24)
                    }
                }
                .padding(.bottom, 130)
            }
            .scrollIndicators(.hidden)
            .cadenceScrollEdgeEffects()
            .refreshable {
                await appState.loadHome(mood: appState.selectedMood, force: true)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var radioTitle: String {
        switch appState.selectedMood {
        case "All": return "Personal Radio"
        case "Discover": return "Discover Radio"
        default: return "\(appState.selectedMood) Radio"
        }
    }

    private var radioSubtitle: String {
        if !appState.isDiscoveryCompanionActive {
            switch appState.selectedMood {
            case "All":
                return "Continuous rotation from your starred songs and Navidrome library"
            case "Discover":
                return "Unstarred cuts and deep picks waiting in your Navidrome collection"
            default:
                return "Instant \(appState.selectedMood.lowercased()) mix from your Navidrome library"
            }
        }
        switch appState.selectedMood {
        case "All":
            return "Endless rotation mixing your favorites and fresh artists"
        case "Discover":
            return "Mostly new artists & tracks outside your Navidrome library"
        default:
            return "Instant \(appState.selectedMood.lowercased()) mix from your playlists & similar artists"
        }
    }
}
