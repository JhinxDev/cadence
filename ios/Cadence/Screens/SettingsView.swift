import SwiftUI
import CadenceCore

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var cacheBytes: Int64 = 0

    var body: some View {
        @Bindable var bindableState = appState
        NavigationStack {
            Form {
                Section("Server Connection") {
                    LabeledContent("Server", value: appState.account?.serverURL ?? "Demo")
                    LabeledContent("User", value: appState.account?.username ?? "-")
                    LabeledContent(
                        "Discovery Engine",
                        value: appState.capabilities.discoveryEnabled
                            ? (appState.capabilities.fullDiscoveryStreaming ? "Full Discovery + Save" : "Catalog Preview Mode")
                            : "Standard OpenSubsonic"
                    )
                }

                Section("Discovery & Radio") {
                    Toggle("Auto-save liked discovery songs", isOn: $bindableState.autoSaveOnLike)
                    Picker("Default Radio Mode", selection: $bindableState.preferredRadioMode) {
                        ForEach(RadioMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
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
                    Button("Refresh Home & Library Now") {
                        Task {
                            await appState.refreshSessionAndHome(force: true)
                            appState.showToast("Refreshed Home and Library")
                        }
                    }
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
}
