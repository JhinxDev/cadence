import SwiftUI
import CadenceCore

struct SearchView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var isSearchFocused: Bool
    @State private var query: String = ""
    @State private var suggestions: SearchSuggestions?
    @State private var results: SearchResults?
    @State private var isSearching = false
    @State private var showingFullResults = false
    @State private var suggestTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            AmbientObsidianBackdrop(tint: CadencePalette.accentPrimary)

            VStack(alignment: .leading, spacing: 14) {
                Text("Search")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(CadencePalette.inkPrimary)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(CadencePalette.inkSecondary)
                    TextField(
                        appState.isDiscoveryCompanionActive
                            ? "Songs, artists, or discover new music"
                            : "Search songs, albums, or artists",
                        text: $query
                    )
                        .focused($isSearchFocused)
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await submitSearch() }
                        }
                        .onChange(of: query) { _, newValue in
                            scheduleSuggestions(for: newValue)
                        }
                    if !query.isEmpty {
                        Button {
                            suggestTask?.cancel()
                            query = ""
                            suggestions = nil
                            results = nil
                            showingFullResults = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(CadencePalette.inkMuted)
                        }
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .cadenceGlassCapsule()
                .padding(.horizontal, 16)

                if isSearching && showingFullResults {
                    ProgressView(appState.isDiscoveryCompanionActive ? "Searching library & catalog..." : "Searching Navidrome library...")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else if showingFullResults, let results {
                    fullResultsView(results)
                } else if !trimmedQuery.isEmpty {
                    liveSuggestionsView
                } else {
                    smartSearchHubView
                }

                Spacer(minLength: 0)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await appState.loadSearchHome()
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var liveSuggestionsView: some View {
        let localTracks = localMatchingTracks(for: trimmedQuery)
        let localArtists = localMatchingArtists(for: trimmedQuery)
        let mergedArtists = deduplicatedArtists(localArtists + (suggestions?.topArtists ?? []))
        let mergedTracks = deduplicatedTracks(localTracks + (suggestions?.topTracks ?? []))
        let queryRows = mergedQueryStrings(for: trimmedQuery)

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !queryRows.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(queryRows, id: \.self) { term in
                            HStack(spacing: 12) {
                                Button {
                                    query = term
                                    Task { await submitSearch() }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 14))
                                            .foregroundStyle(CadencePalette.inkSecondary)
                                        Text(term)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    query = term
                                    isSearchFocused = true
                                } label: {
                                    Image(systemName: "arrow.up.left")
                                        .font(.system(size: 13))
                                        .foregroundStyle(CadencePalette.inkMuted)
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Fill \(term)")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }
                    }
                }

                if !mergedArtists.isEmpty {
                    sectionTitle("Artists")
                    LazyVStack(spacing: 10) {
                        ForEach(mergedArtists.prefix(3)) { artist in
                            Button {
                                isSearchFocused = false
                                Task {
                                    await appState.recordSearch(
                                        query: artist.name,
                                        kind: "artist",
                                        artworkURL: artist.artworkURL,
                                        subtitle: "Artist · \(artist.name)"
                                    )
                                    await appState.startArtistRadio(artist.name, mode: .balanced)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(
                                        url: appState.artworkURL(for: artist.artworkURL),
                                        title: artist.name,
                                        subtitle: artist.reason,
                                        cornerRadius: 24
                                    )
                                    .frame(width: 46, height: 46)
                                    .clipShape(Circle())

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(artist.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                            .lineLimit(1)
                                        Text(artist.reason)
                                            .font(.system(size: 12))
                                            .foregroundStyle(CadencePalette.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .font(.system(size: 14))
                                        .foregroundStyle(CadencePalette.accentPrimary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                if !mergedTracks.isEmpty {
                    sectionTitle("Top songs")
                    LazyVStack(spacing: 10) {
                        ForEach(mergedTracks.prefix(5)) { track in
                            TrackRowView(
                                track: track,
                                onTap: {
                                    isSearchFocused = false
                                    Task { await appState.playTrackAndStartRadio(track) }
                                },
                                onStartRadio: {
                                    isSearchFocused = false
                                    Task { await appState.playTrackAndStartRadio(track) }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                }

                Button {
                    Task { await submitSearch() }
                } label: {
                    HStack {
                        Image(systemName: "sparkle.magnifyingglass")
                        Text("Search all for \"\(trimmedQuery)\"")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12))
                            .foregroundStyle(CadencePalette.inkMuted)
                    }
                    .padding(14)
                    .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                    .foregroundStyle(CadencePalette.inkPrimary)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .cadenceScrollEdgeEffects()
    }

    private func fullResultsView(_ results: SearchResults) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !results.artists.isEmpty {
                    sectionTitle("Artists")
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) {
                            ForEach(results.artists) { artist in
                                Button {
                                    Task { await appState.startArtistRadio(artist.name, mode: .balanced) }
                                } label: {
                                    VStack(spacing: 8) {
                                        ArtworkView(
                                            url: appState.artworkURL(for: artist.artworkURL),
                                            title: artist.name,
                                            subtitle: artist.reason,
                                            cornerRadius: 44
                                        )
                                        .frame(width: 88, height: 88)
                                        .clipShape(Circle())
                                        Text(artist.name)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 94)
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                }

                if !results.libraryTracks.isEmpty {
                    sectionTitle("In your library")
                    LazyVStack(spacing: 12) {
                        ForEach(results.libraryTracks) { track in
                            TrackRowView(
                                track: track,
                                onTap: { Task { await appState.playTrackAndStartRadio(track) } },
                                onStartRadio: { Task { await appState.playTrackAndStartRadio(track) } }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                }

                if !results.libraryAlbums.isEmpty {
                    sectionTitle("Albums")
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) {
                            ForEach(results.libraryAlbums) { album in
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
                                        .frame(width: 132, height: 132)
                                        Text(album.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                            .lineLimit(1)
                                        Text(album.artist)
                                            .font(.system(size: 12))
                                            .foregroundStyle(CadencePalette.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 132)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                }

                if !results.discoveryTracks.isEmpty {
                    sectionTitle("Discover new music")
                    LazyVStack(spacing: 12) {
                        ForEach(results.discoveryTracks) { track in
                            TrackRowView(
                                track: track,
                                onTap: { Task { await appState.playTrackAndStartRadio(track) } }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                }

                if results.artists.isEmpty
                    && results.libraryTracks.isEmpty
                    && results.libraryAlbums.isEmpty
                    && results.discoveryTracks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 32))
                            .foregroundStyle(CadencePalette.inkMuted)
                        Text("No results for \"\(results.query)\"")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                        Text("Try another song title, album, or artist name.")
                            .font(.system(size: 13))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 36)
                }
            }
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .cadenceScrollEdgeEffects()
    }

    private var smartSearchHubView: some View {
        let recent = appState.searchHome?.recentSearches ?? []
        let artists = effectiveForYouArtists
        let suggested = effectiveSuggestedQueries
        let tiles = effectiveVibeTiles

        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            sectionTitle("Recent searches")
                            Spacer()
                            Button("Clear") {
                                Task { await appState.clearSearchHistory() }
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .padding(.trailing, 16)
                        }

                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(recent) { item in
                                    Button {
                                        query = item.query
                                        Task { await submitSearch() }
                                    } label: {
                                        HStack(spacing: 8) {
                                            if item.artworkURL != nil {
                                                ArtworkView(
                                                    url: appState.artworkURL(for: item.artworkURL),
                                                    title: item.title,
                                                    subtitle: item.subtitle,
                                                    cornerRadius: 6
                                                )
                                                .frame(width: 28, height: 28)
                                            } else {
                                                Image(systemName: CadenceSymbolHelper.systemName(for: item.iconName))
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(CadencePalette.inkSecondary)
                                                    .frame(width: 28, height: 28)
                                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            }
                                            Text(item.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(CadencePalette.inkPrimary)
                                                .lineLimit(1)
                                        }
                                        .padding(.leading, 6)
                                        .padding(.trailing, 12)
                                        .padding(.vertical, 6)
                                        .background(CadencePalette.surfaceElevated, in: Capsule())
                                        .overlay(Capsule().stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                                    }
                                    .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .scrollIndicators(.hidden)
                    }
                }

                if !artists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(kicker: "ADAPTED TO YOU", title: "Picked from your listening")
                        ScrollView(.horizontal) {
                            HStack(spacing: 14) {
                                ForEach(artists) { artist in
                                    Button {
                                        query = artist.name
                                        Task { await submitSearch() }
                                    } label: {
                                        VStack(spacing: 6) {
                                            ArtworkView(
                                                url: appState.artworkURL(for: artist.artworkURL),
                                                title: artist.name,
                                                subtitle: artist.reason,
                                                cornerRadius: 40
                                            )
                                            .frame(width: 78, height: 78)
                                            .clipShape(Circle())
                                            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)

                                            Text(artist.name)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(CadencePalette.inkPrimary)
                                                .lineLimit(1)

                                            Text(artist.reason)
                                                .font(.system(size: 10))
                                                .foregroundStyle(CadencePalette.inkSecondary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 86)
                                    }
                                    .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .scrollIndicators(.hidden)
                    }
                }

                if !suggested.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader(kicker: "SMART SUGGESTIONS", title: "Try searching")
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(suggested) { item in
                                Button {
                                    if let track = item.track {
                                        Task { await appState.playTrackAndStartRadio(track) }
                                    } else {
                                        query = item.query
                                        Task { await submitSearch() }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        if item.artworkURL != nil {
                                            ArtworkView(
                                                url: appState.artworkURL(for: item.artworkURL),
                                                title: item.title,
                                                subtitle: item.subtitle,
                                                cornerRadius: 8
                                            )
                                            .frame(width: 42, height: 42)
                                        } else {
                                            Image(systemName: CadenceSymbolHelper.systemName(for: item.iconName))
                                                .font(.system(size: 16, weight: .semibold))
                                                .foregroundStyle(CadencePalette.accentPrimary)
                                                .frame(width: 42, height: 42)
                                                .background(CadencePalette.accentPrimary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundStyle(CadencePalette.inkPrimary)
                                                .lineLimit(1)
                                            Text(item.subtitle)
                                                .font(.system(size: 11))
                                                .foregroundStyle(CadencePalette.inkSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(10)
                                    .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if !tiles.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(kicker: "EXPLORE BY MOOD & GENRE", title: "Browse vibes")
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(tiles) { tile in
                                vibeTileCard(tile)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .cadenceScrollEdgeEffects()
    }

    private func vibeTileCard(_ tile: SmartSearchItem) -> some View {
        let accent = Color(hex: tile.accentHex ?? "#7C5CFF")
        return Button {
            query = tile.query
            Task { await submitSearch() }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if tile.artworkURL != nil {
                    ArtworkView(
                        url: appState.artworkURL(for: tile.artworkURL),
                        title: tile.title,
                        subtitle: tile.subtitle,
                        cornerRadius: 10
                    )
                    .frame(width: 58, height: 58)
                    .rotationEffect(.degrees(12))
                    .offset(x: 10, y: 10)
                    .opacity(0.82)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: CadenceSymbolHelper.systemName(for: tile.iconName))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(accent.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Spacer(minLength: 4)

                    Text(tile.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(tile.subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(height: 104)
            .background(
                LinearGradient(
                    colors: [accent.opacity(0.45), CadencePalette.surfaceElevated],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(accent.opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
    }

    private var effectiveForYouArtists: [ArtistCard] {
        if let list = appState.searchHome?.forYouArtists, !list.isEmpty {
            return list
        }
        var out: [ArtistCard] = []
        var seen: Set<String> = []
        for artist in appState.artists + (appState.homeFeed?.recommendedArtists ?? []) {
            let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, seen.insert(key).inserted {
                out.append(artist)
            }
            if out.count >= 6 { break }
        }
        return out
    }

    private var effectiveSuggestedQueries: [SmartSearchItem] {
        if let list = appState.searchHome?.suggestedQueries, !list.isEmpty {
            return list
        }
        var out: [SmartSearchItem] = []
        for track in (appState.homeFeed?.quickPicks ?? appState.starredTracks).prefix(4) {
            out.append(
                SmartSearchItem(
                    id: "local-sq-\(track.id)",
                    kind: "track",
                    title: track.title,
                    subtitle: track.artist,
                    query: "\(track.artist) \(track.title)",
                    artworkURL: track.artworkURL,
                    iconName: "sparkles",
                    track: track
                )
            )
        }
        return out
    }

    private var effectiveVibeTiles: [SmartSearchItem] {
        if let list = appState.searchHome?.vibeTiles, !list.isEmpty {
            return list
        }
        return [
            SmartSearchItem(id: "v-1", kind: "vibe", title: "Energize", subtitle: "High-tempo favorites", query: "Energize", iconName: "bolt", accentHex: "#FF5E3A"),
            SmartSearchItem(id: "v-2", kind: "vibe", title: "Chill", subtitle: "Laid-back rotation", query: "Chill", iconName: "headphones", accentHex: "#3B82F6"),
            SmartSearchItem(id: "v-3", kind: "vibe", title: "Late Night", subtitle: "After-hours mood", query: "Late Night", iconName: "moon", accentHex: "#8B5CF6"),
            SmartSearchItem(id: "v-4", kind: "vibe", title: "Focus", subtitle: "Deep work sounds", query: "Focus", iconName: "sparkles", accentHex: "#14B8A6"),
        ]
    }

    private func sectionHeader(kicker: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kicker)
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(CadencePalette.inkSecondary)
            Text(title)
                .font(.system(size: 19, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(CadencePalette.inkPrimary)
        }
        .padding(.horizontal, 16)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(CadencePalette.inkPrimary)
            .padding(.horizontal, 16)
    }

    private func scheduleSuggestions(for raw: String) {
        suggestTask?.cancel()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            suggestions = nil
            results = nil
            showingFullResults = false
            return
        }
        showingFullResults = false
        guard let account = appState.account else { return }

        suggestTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if account.isDemo {
                let tracks = (DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks).filter {
                    $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed)
                }
                let artists = DemoCatalog.artists.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
                suggestions = SearchSuggestions(
                    query: trimmed,
                    suggestions: tracks.prefix(4).map { "\($0.artist) - \($0.title)" },
                    topTracks: Array(tracks.prefix(5)),
                    topArtists: Array(artists.prefix(3))
                )
                return
            }
            if appState.isDiscoveryCompanionActive {
                if let fetched = try? await appState.apiClient.searchSuggest(account: account, query: trimmed),
                   !Task.isCancelled {
                    suggestions = fetched
                }
            } else if let found = try? await appState.subsonicClient.search(
                account: account,
                query: trimmed,
                songCount: 6,
                albumCount: 4,
                artistCount: 4
            ), !Task.isCancelled {
                suggestions = SearchSuggestions(
                    query: trimmed,
                    suggestions: found.libraryTracks.prefix(4).map { "\($0.artist) - \($0.title)" },
                    topTracks: Array(found.libraryTracks.prefix(5)),
                    topArtists: Array(found.artists.prefix(3))
                )
            }
        }
    }

    private func submitSearch() async {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty, appState.account != nil else { return }
        suggestTask?.cancel()
        isSearchFocused = false
        showingFullResults = true
        isSearching = true
        defer { isSearching = false }

        results = await appState.searchCatalog(query: trimmed)
        await appState.loadSearchHome(force: true)
    }

    private func localMatchingTracks(for q: String) -> [Track] {
        let pool = appState.starredTracks + (appState.homeFeed?.quickPicks ?? [])
        return pool.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
        }
    }

    private func localMatchingArtists(for q: String) -> [ArtistCard] {
        let pool = appState.artists + (appState.homeFeed?.recommendedArtists ?? [])
        return pool.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private func deduplicatedArtists(_ input: [ArtistCard]) -> [ArtistCard] {
        var seen: Set<String> = []
        var out: [ArtistCard] = []
        for artist in input {
            let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, seen.insert(key).inserted {
                out.append(artist)
            }
        }
        return out
    }

    private func deduplicatedTracks(_ input: [Track]) -> [Track] {
        var seen: Set<String> = []
        var out: [Track] = []
        for track in input {
            let key = "\(track.artist.lowercased())::\(track.title.lowercased())"
            if seen.insert(key).inserted {
                out.append(track)
            }
        }
        return out
    }

    private func mergedQueryStrings(for q: String) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        func add(_ text: String) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = clean.lowercased()
            if !clean.isEmpty, seen.insert(key).inserted, out.count < 6 {
                out.append(clean)
            }
        }
        for artist in localMatchingArtists(for: q).prefix(2) { add(artist.name) }
        for item in (suggestions?.suggestions ?? []) { add(item) }
        for track in localMatchingTracks(for: q).prefix(2) { add("\(track.artist) - \(track.title)") }
        return out
    }
}
