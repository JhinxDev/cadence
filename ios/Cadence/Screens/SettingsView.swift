import SwiftUI
import CadenceCore

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var cacheBytes: Int64 = 0
    @State private var isRefreshing = false

    var body: some View {
        @Bindable var bindableState = appState
        NavigationStack {
            Form {
                Section("Server Connection") {
                    LabeledContent("Server", value: serverDisplayLabel)
                    LabeledContent("User", value: appState.account?.username ?? "-")
                    LabeledContent("Connection Mode", value: modeTitle)
                    LabeledContent("App Version", value: appVersionDisplay)

                    modeSummaryRow
                }

                Section {
                    if appState.canSaveToLibrary {
                        Toggle("Auto-save liked discovery songs", isOn: $bindableState.autoSaveOnLike)
                    } else if appState.isDiscoveryCompanionActive {
                        LabeledContent("Save to Navidrome", value: "Catalog preview only")
                    }

                    Picker("Default Radio Mode", selection: $bindableState.preferredRadioMode) {
                        ForEach(RadioMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                } header: {
                    Text(appState.isDiscoveryCompanionActive ? "Discovery & Radio" : "Library Radio")
                } footer: {
                    Text(radioSectionFooter)
                }

                Section {
                    Picker("Crossfade", selection: $bindableState.crossfadeDuration) {
                        Text("Off").tag(0.0)
                        Text("2 seconds").tag(2.0)
                        Text("4 seconds").tag(4.0)
                        Text("6 seconds").tag(6.0)
                        Text("8 seconds").tag(8.0)
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Smoothly fades out the ending track as the next mix or queue track fades in.")
                }

                Section {
                    ForEach(AppState.allOptionalMoods, id: \.self) { mood in
                        Toggle(
                            mood,
                            isOn: Binding(
                                get: { appState.enabledMoods.contains(mood) },
                                set: { _ in appState.toggleMood(mood) }
                            )
                        )
                    }
                } header: {
                    Text("Home Vibes")
                } footer: {
                    Text("\"All\" is always shown first. Toggle any additional vibes you want across Home and Mixes.")
                }

                Section("Offline Cache & Sync") {
                    LabeledContent("Downloaded Storage", value: ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                    LabeledContent(
                        "Feed Snapshot",
                        value: appState.lastCacheSavedAt.map { $0.formatted(.relative(presentation: .named)) } ?? "Live session"
                    )
                    Button {
                        guard !isRefreshing else { return }
                        isRefreshing = true
                        Task {
                            await appState.refreshSessionAndHome(force: true)
                            isRefreshing = false
                            appState.showToast("Refreshed Home and Library")
                        }
                    } label: {
                        HStack {
                            Text("Refresh Home & Library Now")
                            Spacer()
                            if isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isRefreshing)

                    Button("Clear Offline Downloads", role: .destructive) {
                        Task {
                            await appState.cacheManager.clearAll()
                            cacheBytes = await appState.cacheManager.totalBytes()
                            appState.downloadedRecords = []
                        }
                    }
                }

                Section {
                    Button("Sign Out", role: .destructive) {
                        appState.signOut()
                        dismiss()
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                cacheBytes = await appState.cacheManager.totalBytes()
            }
        }
    }

    private var serverDisplayLabel: String {
        if appState.account?.isDemo == true {
            return "Demo Catalog"
        }
        return appState.account?.serverURL ?? "Not connected"
    }

    private var appVersionDisplay: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.1"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? "v\(short)" : "v\(short) (\(build))"
    }

    private var modeTitle: String {
        if appState.account?.isDemo == true {
            return "Demo Mode"
        }
        if appState.isDiscoveryCompanionActive {
            return appState.capabilities.fullDiscoveryStreaming
                ? "Companion (Full Discovery + Save)"
                : "Companion (Catalog Preview)"
        }
        return "Direct Navidrome / OpenSubsonic"
    }

    private var modeDescription: String {
        if appState.account?.isDemo == true {
            return "Exploring local sample tracks, mixes, and synced lyrics without a live server."
        }
        if appState.isDiscoveryCompanionActive {
            if appState.capabilities.fullDiscoveryStreaming {
                return "Connected to Cadence Discovery Companion v\(appState.capabilities.version). Personalized mood mixes, outside-library radio, and saving to Navidrome are active."
            }
            return "Connected to Cadence Discovery Companion v\(appState.capabilities.version) in preview mode. Personalized mixes and radio previews are active alongside your Navidrome library."
        }
        return "Connected directly to your Navidrome server. Library streaming, playlists, albums, liked rotation, offline downloads, and lyrics are active. Connect through a Cadence Companion server to unlock outside-library discovery."
    }

    private var modeIcon: String {
        if appState.isDiscoveryCompanionActive {
            return "sparkles"
        }
        return "music.note.house.fill"
    }

    private var modeAccent: Color {
        appState.isDiscoveryCompanionActive ? CadencePalette.accentDiscovery : CadencePalette.accentSuccess
    }

    private var modeSummaryRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: modeIcon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(modeAccent)
                .frame(width: 28, height: 28)
                .background(modeAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(modeDescription)
                .font(.system(size: 12))
                .foregroundStyle(CadencePalette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var radioSectionFooter: String {
        if appState.isDiscoveryCompanionActive {
            return "Choose how mixes and infinite radio balance your Navidrome library with new discoveries."
        }
        return "Controls how Library Radio balances your starred favorites with deeper cuts across your Navidrome collection."
    }
}
