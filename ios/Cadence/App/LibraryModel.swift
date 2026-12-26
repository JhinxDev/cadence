import CadenceCore
import Foundation

enum LibrarySection: String, CaseIterable, Identifiable {
    case playlists, albums, artists, songs, downloads

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum AlbumOrder: String, CaseIterable {
    case recentlyAdded, name, artist, mostPlayed, year

    var title: String {
        switch self {
        case .recentlyAdded: "Recently added"
        case .name: "A to Z"
        case .artist: "Artist"
        case .mostPlayed: "Most played"
        case .year: "Year"
        }
    }

    var sort: AlbumSort {
        switch self {
        case .recentlyAdded: .recentlyAdded
        case .name: .name
        case .artist: .artist
        case .mostPlayed: .mostPlayed
        case .year: .year(ascending: false)
        }
    }
}

enum SongOrder: String, CaseIterable {
    case recentlyAdded, title, artist, mostPlayed, year

    var label: String {
        switch self {
        case .recentlyAdded: "Recently added"
        case .title: "A to Z"
        case .artist: "Artist"
        case .mostPlayed: "Most played"
        case .year: "Year"
        }
    }

    var sort: SongSort {
        switch self {
        case .recentlyAdded: .recentlyAdded
        case .title: .title
        case .artist: .artist
        case .mostPlayed: .mostPlayed
        case .year: .year
        }
    }
}

enum ArtistOrder: String, CaseIterable {
    case name, albumCount

    var title: String {
        switch self {
        case .name: "A to Z"
        case .albumCount: "Most albums"
        }
    }

    var sort: ArtistSort { self == .name ? .name : .albumCount }
}

/// A list that loads page by page while it is scrolled.
@MainActor
@Observable
final class Pager<Item: Identifiable & Sendable> where Item.ID == String {
    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var hasLoaded = false

    @ObservationIgnored private var nextOffset: Int? = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var fetch: (@MainActor (Int) async throws -> Page<Item>?)?

    func seed(_ cached: [Item]) {
        items = cached
        nextOffset = cached.count
    }

    func reset() {
        generation += 1
        items = []
        nextOffset = 0
        isLoading = false
        hasLoaded = false
        problem = nil
    }

    /// Fetches the first page again. What is on screen stays until the answer is there.
    func reload() async {
        generation += 1
        isLoading = false
        await load(offset: 0)
    }

    func loadMore(after item: Item) async {
        guard let nextOffset, !isLoading, items.suffix(12).contains(where: { $0.id == item.id }) else { return }
        await load(offset: nextOffset)
    }

    private func load(offset: Int) async {
        guard let fetch else { return }
        let mine = generation
        isLoading = true
        do {
            let page = try await fetch(offset)
            guard mine == generation, let page else { return }
            if offset == 0 {
                items = page.items
            } else {
                let known = Set(items.map(\.id))
                items += page.items.filter { !known.contains($0.id) }
            }
            nextOffset = page.nextOffset
            hasLoaded = true
            problem = nil
        } catch {
            guard mine == generation else { return }
            if !(error is CancellationError) { problem = error.readableMessage }
        }
        isLoading = false
    }

    func remove(id: String) {
        items.removeAll { $0.id == id }
    }
}

private func storedSetting<Value: RawRepresentable>(_ key: String) -> Value? where Value.RawValue == String {
    UserDefaults.standard.string(forKey: key).flatMap { Value(rawValue: $0) }
}

@MainActor
@Observable
final class LibraryModel {
    var section: LibrarySection = .playlists
    var albumOrder: AlbumOrder = storedSetting("cadence.albumOrder") ?? .recentlyAdded {
        didSet { store(albumOrder.rawValue, "cadence.albumOrder", changed: oldValue != albumOrder, albums.reload) }
    }
    var songOrder: SongOrder = storedSetting("cadence.songOrder") ?? .title {
        didSet { store(songOrder.rawValue, "cadence.songOrder", changed: oldValue != songOrder, songs.reload) }
    }
    var artistOrder: ArtistOrder = storedSetting("cadence.artistOrder") ?? .name {
        didSet { store(artistOrder.rawValue, "cadence.artistOrder", changed: oldValue != artistOrder, artists.reload) }
    }

    private(set) var playlists: [PlaylistSummary] = []
    private(set) var liked: [Track] = []
    private(set) var hasLoadedOverview = false
    private(set) var problem: String?

    let albums = Pager<AlbumCard>()
    let artists = Pager<ArtistCard>()
    let songs = Pager<Track>()

    @ObservationIgnored var onLoad: (@MainActor () -> Void)?
    @ObservationIgnored private let services: CadenceServices

    init(services: CadenceServices) {
        self.services = services
        albums.fetch = { [weak self] offset in
            guard let self, let account = self.services.account else { return nil }
            return try await self.services.subsonic.fetchAlbums(
                account: account, sort: self.albumOrder.sort, offset: offset, size: 40
            )
        }
        artists.fetch = { [weak self] offset in
            guard let self, let account = self.services.account else { return nil }
            // Subsonic only hands out the whole artist list, so take all of it for the index.
            return try await self.services.subsonic.fetchArtists(
                account: account, sort: self.artistOrder.sort, offset: offset, size: 100_000
            )
        }
        songs.fetch = { [weak self] offset in
            guard let self, let account = self.services.account else { return nil }
            return try await self.services.subsonic.fetchSongs(
                account: account, sort: self.songOrder.sort, offset: offset, size: 60
            )
        }
    }

    private func store(_ value: String, _ key: String, changed: Bool, _ reload: @escaping @MainActor () async -> Void) {
        guard changed else { return }
        UserDefaults.standard.set(value, forKey: key)
        Task { await reload() }
    }

    func seed(_ cache: ContentCacheSnapshot) {
        playlists = cache.playlists
        liked = cache.starredTracks
        albums.seed(cache.albums)
        artists.seed(cache.artists)
    }

    func reset() {
        section = .playlists
        playlists = []
        liked = []
        hasLoadedOverview = false
        problem = nil
        albums.reset()
        artists.reset()
        songs.reset()
    }

    /// Playlists and liked songs, shown first and on CarPlay.
    func loadOverview() async {
        await loadPlaylists()
        await loadLiked()
        hasLoadedOverview = true
        onLoad?()
    }

    func loadPlaylists() async {
        guard let account = services.account, let music = services.musicService else { return }
        do {
            let fresh = try await music.playlists()
            guard account.accountKey == services.account?.accountKey else { return }
            playlists = fresh
            problem = nil
        } catch {
            if !(error is CancellationError) { problem = error.readableMessage }
        }
    }

    func loadLiked() async {
        guard let account = services.account else { return }
        do {
            let fresh = try await services.subsonic.fetchStarredTracks(account: account)
            guard account.accountKey == services.account?.accountKey else { return }
            liked = fresh
        } catch {
            if !(error is CancellationError) { problem = error.readableMessage }
        }
    }

    func likeChanged(_ track: Track, liked isLiked: Bool) {
        liked.removeAll { $0.id == track.id || $0.id == track.navidromeId }
        if isLiked { liked.insert(track, at: 0) }
        onLoad?()
    }

    func removed(trackId: String) {
        liked.removeAll { $0.id == trackId }
        songs.remove(id: trackId)
    }
}
