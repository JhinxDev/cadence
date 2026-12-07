import SwiftUI
import CadenceCore

enum LibrarySegment: String, CaseIterable {
    case playlists = "Playlists"
    case albums = "Albums"
    case artists = "Artists"
    case liked = "Liked"
    case offline = "Offline"
}

struct LibraryView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var segment: LibrarySegment = .playlists
    @State private var filterText: String = ""
    @Namespace private var segmentNamespace

    var body: some View {
        ZStack {
            AmbientObsidianBackdrop(tint: CadencePalette.accentPrimary)

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Library")
                        .font(.system(size: 32, weight: .bold))
                        .tracking(-0.6)
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .padding(.horizontal, 16)

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14))
                            .foregroundStyle(CadencePalette.inkMuted)
                        TextField("Filter \(segment.rawValue.lowercased())", text: $filterText)
                            .font(.system(size: 14))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !filterText.isEmpty {
                            Button {
                                filterText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(CadencePalette.inkMuted)
                            }
                            .accessibilityLabel("Clear filter")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                    .padding(.horizontal, 16)

                    ScrollView(.horizontal) {
                        if #available(iOS 26, *) {
                            GlassEffectContainer(spacing: 8) {
                                segmentRow
                            }
                        } else {
                            segmentRow
                        }
                    }
                    .scrollIndicators(.hidden)
                    .sensoryFeedback(.selection, trigger: segment)
                }
                .padding(.top, 10)
                .padding(.bottom, 12)

                ScrollView {
                    LazyVStack(spacing: 12) {
                        if segment != .offline && appState.isLoadingLibrary && isCurrentSegmentEmpty {
                            ProgressView("Loading your Navidrome library...")
                                .frame(maxWidth: .infinity)
                                .padding(.top, 50)
                        } else if segment != .offline, let err = appState.libraryError, isCurrentSegmentEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 32))
                                    .foregroundStyle(CadencePalette.accentPrimary)
                                Text("Could not load library")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                Text(err)
                                    .font(.system(size: 13))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .multilineTextAlignment(.center)
                                Button("Retry") {
                                    Task { await appState.loadLibrary(force: true) }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 46)
                        } else {
                            switch segment {
                            case .playlists:
                                if filteredPlaylists.isEmpty {
                                    emptyState(icon: "music.note.list", title: "No playlists yet", subtitle: "Create a playlist in Navidrome or pull down to refresh.")
                                } else {
                                    ForEach(filteredPlaylists) { playlist in
                                        NavigationLink {
                                            PlaylistDetailView(playlist: playlist)
                                        } label: {
                                            HStack(spacing: 12) {
                                                ArtworkView(
                                                    url: appState.artworkURL(for: playlist.artworkURL),
                                                    title: playlist.name,
                                                    subtitle: "\(playlist.songCount) songs",
                                                    cornerRadius: 10
                                                )
                                                .frame(width: 56, height: 56)

                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(playlist.name)
                                                        .font(.system(size: 16, weight: .semibold))
                                                        .foregroundStyle(CadencePalette.inkPrimary)
                                                    Text("\(playlist.songCount) tracks")
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(CadencePalette.inkSecondary)
                                                }
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .foregroundStyle(CadencePalette.inkMuted)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(CadencePressStyle(pressedScale: 0.985))
                                    }
                                }
                            case .albums:
                                if filteredAlbums.isEmpty {
                                    emptyState(icon: "square.stack", title: "No albums found", subtitle: "Try clearing the filter or pull down to refresh.")
                                } else {
                                    LazyVGrid(
                                        columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)],
                                        spacing: 16
                                    ) {
                                        ForEach(filteredAlbums) { album in
                                            NavigationLink {
                                                AlbumDetailView(album: album)
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    ArtworkView(
                                                        url: appState.artworkURL(for: album.artworkURL),
                                                        title: album.title,
                                                        subtitle: album.artist,
                                                        cornerRadius: 12
                                                    )
                                                    Text(album.title)
                                                        .font(.system(size: 14, weight: .semibold))
                                                        .foregroundStyle(CadencePalette.inkPrimary)
                                                        .lineLimit(1)
                                                    Text(album.artist)
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(CadencePalette.inkSecondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            .buttonStyle(CadencePressStyle(pressedScale: 0.97))
                                        }
                                    }
                                }
                            case .artists:
                                if filteredArtists.isEmpty {
                                    emptyState(icon: "music.mic", title: "No artists found", subtitle: "Artists in your Navidrome library will appear here.")
                                } else {
                                    ForEach(filteredArtists) { artist in
                                        Button {
                                            Task { await appState.startArtistRadio(artist.name, mode: .familiar) }
                                        } label: {
                                            HStack(spacing: 12) {
                                                ArtworkView(
                                                    url: appState.artworkURL(for: artist.artworkURL),
                                                    title: artist.name,
                                                    subtitle: artist.reason,
                                                    cornerRadius: 28
                                                )
                                                .frame(width: 52, height: 52)
                                                .clipShape(Circle())

                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(artist.name)
                                                        .font(.system(size: 16, weight: .semibold))
                                                        .foregroundStyle(CadencePalette.inkPrimary)
                                                    Text(artist.reason)
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(CadencePalette.inkSecondary)
                                                }
                                                Spacer()
                                                Image(systemName: "dot.radiowaves.left.and.right")
                                                    .foregroundStyle(CadencePalette.accentPrimary)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(CadencePressStyle(pressedScale: 0.985))
                                        .accessibilityLabel("Play \(artist.name) mix")
                                    }
                                }
                            case .liked:
                                if filteredLiked.isEmpty {
                                    emptyState(icon: "heart", title: "No liked songs yet", subtitle: "Tap the heart on any song to save it to your liked rotation.")
                                } else {
                                    ForEach(Array(filteredLiked.enumerated()), id: \.element.id) { idx, track in
                                        TrackRowView(
                                            track: track,
                                            onTap: {
                                                appState.player.play(tracks: filteredLiked, startAt: idx, contextTitle: "Liked Songs")
                                            },
                                            onStartRadio: {
                                                Task { await appState.playTrackAndStartRadio(track) }
                                            }
                                        )
                                    }
                                }
                            case .offline:
                                if appState.downloadedRecords.isEmpty {
                                    emptyState(icon: "arrow.down.circle", title: "No offline downloads yet", subtitle: "Download any album, playlist, or song for offline listening.")
                                } else {
                                    let tracks = appState.downloadedRecords.map(\.track)
                                    ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                                        TrackRowView(
                                            track: track,
                                            onTap: {
                                                appState.player.play(tracks: tracks, startAt: idx, contextTitle: "Offline Downloads")
                                            },
                                            onStartRadio: {
                                                Task { await appState.playTrackAndStartRadio(track) }
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 130)
                }
                .scrollIndicators(.hidden)
                .cadenceScrollEdgeEffects()
                .refreshable {
                    await appState.loadLibrary(force: true)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if appState.playlists.isEmpty && appState.albums.isEmpty && appState.artists.isEmpty && !appState.isLoadingLibrary {
                await appState.loadLibrary()
            }
        }
    }

    private var segmentRow: some View {
        HStack(spacing: 8) {
            ForEach(LibrarySegment.allCases, id: \.self) { seg in
                let active = seg == segment
                Button {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.0)) {
                        segment = seg
                    }
                } label: {
                    Text(seg.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .foregroundStyle(active ? .white : CadencePalette.inkPrimary)
                        .cadenceSegmentSurface(
                            active: active,
                            segId: seg.rawValue,
                            namespace: segmentNamespace
                        )
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.95))
            }
        }
        .padding(.horizontal, 16)
    }

    private var isCurrentSegmentEmpty: Bool {
        switch segment {
        case .playlists: return appState.playlists.isEmpty
        case .albums: return appState.albums.isEmpty
        case .artists: return appState.artists.isEmpty
        case .liked: return appState.starredTracks.isEmpty
        case .offline: return appState.downloadedRecords.isEmpty
        }
    }

    private func emptyState(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 38))
                .foregroundStyle(CadencePalette.inkMuted)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CadencePalette.inkPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(CadencePalette.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }

    private var filteredPlaylists: [PlaylistSummary] {
        filterText.isEmpty ? appState.playlists : appState.playlists.filter { $0.name.localizedCaseInsensitiveContains(filterText) }
    }

    private var filteredAlbums: [AlbumCard] {
        filterText.isEmpty ? appState.albums : appState.albums.filter {
            $0.title.localizedCaseInsensitiveContains(filterText) || $0.artist.localizedCaseInsensitiveContains(filterText)
        }
    }

    private var filteredArtists: [ArtistCard] {
        filterText.isEmpty ? appState.artists : appState.artists.filter { $0.name.localizedCaseInsensitiveContains(filterText) }
    }

    private var filteredLiked: [Track] {
        filterText.isEmpty ? appState.starredTracks : appState.starredTracks.filter {
            $0.title.localizedCaseInsensitiveContains(filterText) || $0.artist.localizedCaseInsensitiveContains(filterText)
        }
    }
}

private extension View {
    @ViewBuilder
    func cadenceSegmentSurface(
        active: Bool,
        segId: String,
        namespace: Namespace.ID
    ) -> some View {
        if #available(iOS 26, *) {
            self
                .glassEffect(
                    active
                        ? .regular.tint(CadencePalette.accentPrimary.opacity(0.75)).interactive()
                        : .regular.interactive(),
                    in: .capsule
                )
                .glassEffectID(active ? "selected-lib-seg" : "lib-seg-\(segId)", in: namespace)
        } else {
            self
                .background(
                    active ? CadencePalette.accentPrimary : CadencePalette.surfaceElevated,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(CadencePalette.surfaceStroke, lineWidth: active ? 0 : 1)
                )
        }
    }
}

struct AlbumDetailView: View {
    @Environment(AppState.self) private var appState
    let album: AlbumCard
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    private var displayedTracks: [Track] {
        tracks.filter { !appState.deletedTrackIds.contains($0.id) }
    }

    var body: some View {
        ZStack {
            AmbientObsidianBackdrop(tint: CadencePalette.accentPrimary)
            ScrollView {
                VStack(spacing: 16) {
                    ArtworkView(
                        url: appState.artworkURL(for: album.artworkURL),
                        title: album.title,
                        subtitle: album.artist,
                        cornerRadius: 18
                    )
                    .frame(width: 210, height: 210)
                    .shadow(color: .black.opacity(0.45), radius: 22, y: 10)

                    VStack(spacing: 4) {
                        Text(album.title)
                            .font(.system(size: 24, weight: .bold))
                            .tracking(-0.3)
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .multilineTextAlignment(.center)
                        Text(album.year.map { "\(album.artist) · \($0)" } ?? album.artist)
                            .font(.system(size: 14))
                            .foregroundStyle(CadencePalette.inkSecondary)
                    }

                    HStack(spacing: 12) {
                        Button {
                            guard !displayedTracks.isEmpty else { return }
                            appState.player.play(tracks: displayedTracks, startAt: 0, contextTitle: album.title)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(CadencePalette.accentPrimary, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                        .disabled(displayedTracks.isEmpty)

                        Button {
                            Task { await appState.downloadOffline(displayedTracks) }
                        } label: {
                            Label("Offline", systemImage: "arrow.down.circle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .foregroundStyle(CadencePalette.inkPrimary)
                                .cadenceGlassCapsule()
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                        .disabled(displayedTracks.isEmpty)
                    }

                    if isLoading {
                        ProgressView().padding(.top, 20)
                    } else if displayedTracks.isEmpty {
                        Text("No tracks found in this album.")
                            .font(.system(size: 14))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .padding(.top, 20)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(Array(displayedTracks.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    onTap: { appState.player.play(tracks: displayedTracks, startAt: idx, contextTitle: album.title) },
                                    onStartRadio: { Task { await appState.playTrackAndStartRadio(track) } }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 130)
            }
            .scrollIndicators(.hidden)
            .cadenceScrollEdgeEffects()
        }
        .toolbarTitleDisplayMode(.inline)
        .task(id: album.id) {
            if let cached = appState.cachedAlbumTracks(albumId: album.id), !cached.isEmpty {
                tracks = cached
                isLoading = false
            }
            let fetched = await appState.loadAlbumTracks(albumId: album.id)
            if !fetched.isEmpty || tracks.isEmpty {
                tracks = fetched
            }
            isLoading = false
        }
    }
}

struct PlaylistDetailView: View {
    @Environment(AppState.self) private var appState
    let playlist: PlaylistSummary
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    private var displayedTracks: [Track] {
        tracks.filter { !appState.deletedTrackIds.contains($0.id) }
    }

    var body: some View {
        ZStack {
            AmbientObsidianBackdrop(tint: CadencePalette.accentDiscovery)
            ScrollView {
                VStack(spacing: 16) {
                    ArtworkView(
                        url: appState.artworkURL(for: playlist.artworkURL),
                        title: playlist.name,
                        subtitle: "\(displayedTracks.isEmpty ? playlist.songCount : displayedTracks.count) tracks",
                        cornerRadius: 18
                    )
                    .frame(width: 200, height: 200)
                    .shadow(color: .black.opacity(0.45), radius: 22, y: 10)

                    Text(playlist.name)
                        .font(.system(size: 24, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        Button {
                            guard !displayedTracks.isEmpty else { return }
                            appState.player.play(tracks: displayedTracks, startAt: 0, contextTitle: playlist.name)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(CadencePalette.accentPrimary, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                        .disabled(displayedTracks.isEmpty)

                        Button {
                            guard !displayedTracks.isEmpty else { return }
                            appState.player.play(tracks: displayedTracks.shuffled(), startAt: 0, contextTitle: playlist.name)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .foregroundStyle(CadencePalette.inkPrimary)
                                .cadenceGlassCapsule()
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                        .disabled(displayedTracks.isEmpty)
                    }

                    if isLoading {
                        ProgressView().padding(.top, 20)
                    } else if displayedTracks.isEmpty {
                        Text("This playlist has no tracks yet.")
                            .font(.system(size: 14))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .padding(.top, 20)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(Array(displayedTracks.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    onTap: { appState.player.play(tracks: displayedTracks, startAt: idx, contextTitle: playlist.name) },
                                    onStartRadio: { Task { await appState.playTrackAndStartRadio(track) } },
                                    onRemoveFromPlaylist: {
                                        let serverIdx = tracks.firstIndex(where: { $0.id == track.id }) ?? idx
                                        Task {
                                            if await appState.removeTrackFromPlaylist(playlistId: playlist.id, songIndex: serverIdx, track: track) {
                                                tracks.removeAll { $0.id == track.id }
                                            }
                                        }
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 130)
            }
            .scrollIndicators(.hidden)
            .cadenceScrollEdgeEffects()
        }
        .toolbarTitleDisplayMode(.inline)
        .task(id: playlist.id) {
            if let cached = appState.cachedPlaylistTracks(playlistId: playlist.id), !cached.isEmpty {
                tracks = cached
                isLoading = false
            }
            let fetched = await appState.loadPlaylistTracks(playlistId: playlist.id)
            if !fetched.isEmpty || tracks.isEmpty {
                tracks = fetched
            }
            isLoading = false
        }
    }
}
