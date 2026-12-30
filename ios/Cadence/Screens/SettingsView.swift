import CadenceCore
import SwiftUI

struct SettingsView: View {
    private static let links: [(title: String, url: URL?)] = [
        ("Help", URL(string: "https://github.com/JhinxDev/cadence/blob/main/SUPPORT.md")),
        ("Privacy policy", URL(string: "https://github.com/JhinxDev/cadence/blob/main/PRIVACY.md")),
        ("MIT license", URL(string: "https://github.com/JhinxDev/cadence/blob/main/LICENSE")),
    ]

    @Environment(AppModel.self) private var app
    @State private var coverBytes: Int64 = 0
    @State private var isSigningOut = false

    var body: some View {
        Form {
            account
            availability
            playback
            quality
            Section("Downloads") {
                DownloadSettingsRows()
            }
            if app.services.has(.feedback) {
                Section {
                    NavigationLink("Hidden songs and artists", value: Route.hidden)
                        .accessibilityIdentifier("settings.hidden")
                }
            }
            Section("Storage") {
                LabeledContent("Cached covers") {
                    Text(Format.bytes(coverBytes)).monospacedDigit()
                }
                Button("Clear cached covers") {
                    app.artwork.clear()
                    coverBytes = 0
                    app.messages.show("Cached covers cleared")
                }
                .accessibilityIdentifier("settings.clearCovers")
            }
            Section {
                Button("Sign out", role: .destructive) { isSigningOut = true }
                    .accessibilityIdentifier("settings.signOut")
                    .confirmationDialog("Sign out?", isPresented: $isSigningOut, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive) { app.signOut(removeDownloads: false) }
                        Button("Sign out and remove downloads", role: .destructive) {
                            app.signOut(removeDownloads: true)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Music stops and this iPhone forgets your login.")
                    }
            }
            about
        }
        .scrollContentBackground(.hidden)
        .pageBackground()
        .tint(Theme.accentInk)
        .navigationTitle("Settings")
        .task {
            coverBytes = await Task.detached { ArtworkLoader.diskBytes() }.value
        }
    }

    private var account: some View {
        Section("Account") {
            if let account = app.services.account {
                LabeledContent("Server", value: account.serverURL)
                LabeledContent("Username", value: account.username)
                LabeledContent(
                    "Connected to", value: account.bearerToken == nil ? "Music server" : "Cadence server"
                )
            }
        }
        .listRowBackground(Theme.surface)
    }

    private var availability: some View {
        let services = app.services
        let all: [(name: String, isAvailable: Bool)] = [
            ("Your library, playlists and likes", true),
            ("Lyrics", !services.isCompanion || services.capabilities.lyricsEnabled),
            ("New music, mixes and radio", services.isCompanion),
            ("Saving new songs", services.canSave),
            ("Deleting songs", services.canDelete),
            ("Stats", services.isCompanion),
            ("Don't play again", services.has(.feedback)),
            ("Continue from another device", services.has(.playbackState)),
        ]
        return Section("On this server") {
            ForEach(all, id: \.name) { feature in
                HStack {
                    Text(feature.name)
                        .foregroundStyle(feature.isAvailable ? Theme.ink : Theme.inkMuted)
                    Spacer()
                    Image(systemName: feature.isAvailable ? "checkmark" : "minus")
                        .foregroundStyle(feature.isAvailable ? Theme.success : Theme.inkMuted)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(feature.name)
                .accessibilityValue(feature.isAvailable ? "Available" : "Not available")
            }
        }
        .listRowBackground(Theme.surface)
    }

    private var playback: some View {
        let services = app.services
        let settings = services.playbackSettings
        @Bindable var model = app
        return Section("Playback") {
            VStack(alignment: .leading) {
                LabeledContent("Crossfade") {
                    Text(settings.crossfadeDuration == 0 ? "Off" : "\(Int(settings.crossfadeDuration)) s")
                        .monospacedDigit()
                }
                Slider(value: Binding(
                    get: { settings.crossfadeDuration },
                    set: { services.playbackSettings.crossfadeDuration = $0 }
                ), in: 0...12, step: 1)
                .tint(Theme.accent)
                .accessibilityLabel("Crossfade")
                .accessibilityValue("\(Int(settings.crossfadeDuration)) seconds")
                .accessibilityIdentifier("settings.crossfade")
            }
            Toggle("Even volume", isOn: Binding(
                get: { settings.loudnessLevelling },
                set: { services.playbackSettings.loudnessLevelling = $0 }
            ))
            .tint(Theme.accent)
            Toggle("Keep playing when the queue ends", isOn: Binding(
                get: { settings.autoplay },
                set: { services.playbackSettings.autoplay = $0 }
            ))
            .tint(Theme.accent)
            if services.isCompanion {
                Picker("Radio and mixes", selection: $model.radioMode) {
                    ForEach(RadioMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("settings.radioMode")
            }
        }
        .listRowBackground(Theme.surface)
    }

    private var quality: some View {
        let services = app.services
        let choices: [StreamQuality] = [.original] + [320, 192, 128, 96].map { StreamQuality.limited(kbps: $0) }
        return Section("Sound quality") {
            Picker("On Wi-Fi", selection: Binding(
                get: { services.playbackSettings.wifiQuality },
                set: { services.playbackSettings.wifiQuality = $0 }
            )) {
                ForEach(choices, id: \.self) { Text(Self.name($0)).tag($0) }
            }
            Picker("On mobile data", selection: Binding(
                get: { services.playbackSettings.mobileQuality },
                set: { services.playbackSettings.mobileQuality = $0 }
            )) {
                ForEach(choices, id: \.self) { Text(Self.name($0)).tag($0) }
            }
        }
        .listRowBackground(Theme.surface)
    }

    private static func name(_ quality: StreamQuality) -> String {
        quality.maxBitrate.map { "\($0) kbps" } ?? "Original"
    }

    private var about: some View {
        Section {
            LabeledContent("Version") {
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    .monospacedDigit()
            }
            ForEach(Self.links, id: \.title) { link in
                if let url = link.url {
                    Link(link.title, destination: url)
                        .accessibilityIdentifier("settings.link.\(link.title)")
                }
            }
        } footer: {
            Text("Cadence is free, open-source software under the MIT license.")
        }
        .listRowBackground(Theme.surface)
    }
}

/// Everything hidden with "Don't play again", with a way back.
struct HiddenItemsView: View {
    @Environment(AppModel.self) private var app
    @State private var items: [FeedbackItem]?
    @State private var problem: String?

    var body: some View {
        List {
            if let items, !items.isEmpty {
                ForEach(items) { item in
                    HStack(spacing: Theme.Space.m) {
                        LinkRow(
                            title: item.label,
                            subtitle: item.subtitle ?? (item.kind == .artist ? "Artist" : "Song"),
                            url: item.artworkURL, round: item.kind == .artist
                        )
                        Spacer(minLength: 0)
                        Button("Play again") {
                            Task {
                                if let left = await app.actions.unhide(item) { self.items = left }
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accentInk)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("hidden.restore.\(item.label)")
                    }
                    .plainRow()
                }
            } else {
                LoadState(
                    isLoading: items == nil && problem == nil, problem: problem,
                    emptyTitle: "Nothing is hidden",
                    emptyText: "Songs and artists you choose not to play again appear here.",
                    symbol: "nosign"
                ) { await load() }
                .plainRow()
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle("Hidden")
        .task { await load() }
    }

    private func load() async {
        do {
            items = try await app.services.musicService?.feedback() ?? []
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.readableMessage
        }
    }
}
