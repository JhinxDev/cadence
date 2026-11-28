import SwiftUI
import CadenceCore

struct ExploreRadioView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let tint = CadencePalette.moodTint(for: appState.selectedMood)
        ZStack {
            AmbientObsidianBackdrop(tint: tint)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("INFINITE DISCOVERY")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.1)
                            .foregroundStyle(CadencePalette.inkSecondary)
                        Text("Mixes & Radio")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    // Synced live vibe bar (shared with HomeView)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(appState.visibleMoods, id: \.self) { mood in
                                let active = appState.selectedMood == mood
                                Button {
                                    Task { await appState.loadHome(mood: mood) }
                                } label: {
                                    Text(mood)
                                        .font(.system(size: 13, weight: .semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            active ? CadencePalette.moodTint(for: mood) : CadencePalette.surfaceElevated,
                                            in: Capsule()
                                        )
                                        .foregroundStyle(active ? .white : CadencePalette.inkPrimary)
                                        .overlay(
                                            Capsule().stroke(CadencePalette.surfaceStroke, lineWidth: active ? 0 : 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                            if appState.isLoadingHome {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(tint)
                                    .padding(.leading, 4)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)

                    // Streamlined instant Radio Hero card (zero option clutter)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(radioTitle)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(CadencePalette.inkPrimary)

                        Text(radioSubtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(CadencePalette.inkSecondary)

                        Button {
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
                                .background(tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(16)
                    .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                    .padding(.horizontal, 16)

                    if let mixes = appState.homeFeed?.madeForYou {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(appState.selectedMood == "All" ? "Personalized Mixes" : "\(appState.selectedMood) Mixes")
                                .font(.system(size: 20, weight: .bold))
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
                                    .buttonStyle(.plain)

                                    Button {
                                        Task { await appState.playMixImmediately(mix) }
                                    } label: {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 38, height: 38)
                                            .background(Color(hex: mix.accentHex), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Play \(mix.title)")
                                }
                                .padding(12)
                                .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
                .padding(.bottom, 130)
            }
            .scrollIndicators(.hidden)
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
