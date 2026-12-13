import SwiftUI
import CadenceCore

struct ExploreRadioView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var radioLaunchPulse = false

    var body: some View {
        let tint = CadencePalette.moodTint(for: appState.selectedMood)
        let allMixes = appState.homeFeed?.madeForYou ?? []
        let editorialMixes = allMixes.filter { $0.kind == "editorial" }
        let adaptiveMixes = allMixes.filter { $0.kind == "time" || $0.kind == "artist" }

        ZStack {
            AmbientObsidianBackdrop(tint: tint)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: appState.selectedMood)

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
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

                    CadenceMoodChipBar()

                    radioHeroCard(tint: tint)

                    if !editorialMixes.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(kicker: "UPDATED LIVE", title: appState.selectedMood == "All" ? "Personalized Mixes" : "\(appState.selectedMood) Mixes")
                            ScrollView(.horizontal) {
                                HStack(spacing: 14) {
                                    ForEach(editorialMixes) { mix in
                                        editorialMixCard(mix)
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                            .scrollIndicators(.hidden)
                        }
                    }

                    if !adaptiveMixes.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(kicker: "ADAPTED TO YOU", title: "Built Around Your Rotation")
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                                spacing: 12
                            ) {
                                ForEach(adaptiveMixes) { mix in
                                    compactMixGridCard(mix)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if allMixes.isEmpty && appState.isLoadingHome {
                        ProgressView("Loading mixes...")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 28)
                    } else if allMixes.isEmpty {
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

    private func radioHeroCard(tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(radioTitle)
                        .font(.system(size: 22, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(CadencePalette.inkPrimary)
                    Text(radioSubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(CadencePalette.inkSecondary)
                }
                Spacer()
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
            }

            if appState.isDiscoveryCompanionActive {
                HStack(spacing: 8) {
                    ForEach(RadioMode.allCases, id: \.self) { mode in
                        let selected = appState.preferredRadioMode == mode
                        Button {
                            appState.preferredRadioMode = mode
                        } label: {
                            Text(mode.displayTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .foregroundStyle(selected ? .white : CadencePalette.inkSecondary)
                                .background(
                                    selected ? tint.opacity(0.88) : Color.white.opacity(0.06),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.95))
                    }
                }
            }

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
                colors: [tint.opacity(0.22), Color.clear],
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
                .stroke(tint.opacity(0.3), lineWidth: 1)
        )
        .padding(.horizontal, 16)
    }

    private func editorialMixCard(_ mix: MixCard) -> some View {
        let accent = Color(hex: mix.accentHex)
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                NavigationLink {
                    MixDetailView(mix: mix)
                } label: {
                    MixCollageArtwork(mix: mix, size: 176, showsEditorialStyle: true)
                        .shadow(color: accent.opacity(0.26), radius: 14, y: 7)
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.97))

                Button {
                    Task { await appState.playMixImmediately(mix) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(accent, in: Circle())
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                .padding(10)
                .accessibilityLabel("Play \(mix.title)")
            }

            NavigationLink {
                MixDetailView(mix: mix)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mix.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .lineLimit(1)
                    Text(mix.reason ?? mix.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .lineLimit(2)
                }
                .frame(width: 176, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }

    private func compactMixGridCard(_ mix: MixCard) -> some View {
        let accent = Color(hex: mix.accentHex)
        return ZStack(alignment: .topTrailing) {
            NavigationLink {
                MixDetailView(mix: mix)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    MixCollageArtwork(mix: mix, size: 56, showsEditorialStyle: false)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(mix.badge)
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(accent)
                        Text(mix.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .lineLimit(1)
                        Text(mix.reason ?? mix.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .lineLimit(2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [accent.opacity(0.16), CadencePalette.surfaceElevated],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(accent.opacity(0.24), lineWidth: 1)
                )
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.97))

            Button {
                Task { await appState.playMixImmediately(mix) }
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(accent, in: Circle())
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.9))
            .padding(12)
            .accessibilityLabel("Play \(mix.title)")
        }
    }

    private func sectionHeader(kicker: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kicker)
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(CadencePalette.inkSecondary)
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(CadencePalette.inkPrimary)
        }
        .padding(.horizontal, 16)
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
