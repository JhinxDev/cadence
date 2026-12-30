import CadenceCore
import Foundation

/// Every song by an artist, read once and shared by the artist page, its full list and the car.
/// A long discography arrives in growing lists.
@MainActor
@Observable
final class ArtistSongsModel {
    struct Listing {
        var songs: [Track] = []
        var isLoading = false
        var problem: String?
        /// False while there may be more songs than these.
        var isWhole = false
    }

    private(set) var listings: [String: Listing] = [:]
    @ObservationIgnored private var reading: [String: Task<Void, Never>] = [:]
    /// The artist whose songs are playing while more of them are still on the way.
    @ObservationIgnored private var follower: Follower?
    @ObservationIgnored private let services: CadenceServices
    @ObservationIgnored private let actions: LibraryActions

    private struct Follower {
        let artist: String
        let generation: UInt64
        let shuffled: Bool
        var queued: Set<String>
    }

    init(services: CadenceServices, actions: LibraryActions) {
        self.services = services
        self.actions = actions
    }

    func reset() {
        reading.values.forEach { $0.cancel() }
        reading = [:]
        listings = [:]
        follower = nil
    }

    static func context(_ name: String) -> PlaybackContext {
        .playlist(name, id: "artist:\(name)")
    }

    /// The songs as far as they have arrived, the most popular first. `known` fills in until then.
    func songs(_ name: String, known: [Track] = []) -> [Track] {
        if let songs = listings[name]?.songs, !songs.isEmpty { return actions.shown(songs) }
        var seen = Set<String>()
        return actions.shown(known).filter { track in
            guard seen.isDisjoint(with: Self.keys(track)) else { return false }
            seen.formUnion(Self.keys(track))
            return true
        }
    }

    /// Reads the list, unless that is already running or a whole list was read a moment ago.
    func load(_ name: String) {
        guard reading[name] == nil, let music = services.musicService, let account = services.account else { return }
        let key = "artistSongs:\(name)"
        if let kept = services.pages.entry(key, as: ArtistSongs.self) {
            if listings[name] == nil {
                listings[name] = Listing(songs: kept.value.songs, isWhole: kept.value.complete)
            }
            if kept.isFresh && kept.value.complete { return }
        }
        listings[name, default: Listing()].isLoading = true
        listings[name]?.problem = nil
        reading[name] = Task {
            do {
                for try await page in music.artistSongs(name) {
                    guard !Task.isCancelled, account.accountKey == services.account?.accountKey else { return }
                    // A list that is read again never gets shorter on the way.
                    guard page.complete || page.songs.count >= (listings[name]?.songs.count ?? 0) else { continue }
                    listings[name]?.songs = page.songs
                    listings[name]?.isWhole = page.complete
                    services.pages.store(page, for: key)
                    follow(name, page.songs)
                }
            } catch {
                if !Task.isCancelled { listings[name]?.problem = error.readableMessage }
            }
            guard !Task.isCancelled else { return }
            listings[name]?.isLoading = false
            reading[name] = nil
            // Until the whole list is here, Retry or a later visit can still bring songs for the queue.
            if follower?.artist == name, listings[name]?.isWhole == true { follower = nil }
        }
    }

    /// Plays what is here at once. What arrives later joins the end of the queue.
    func play(_ name: String, songs: [Track], startAt index: Int = 0, shuffled: Bool = false) {
        guard songs.indices.contains(index) else { return }
        actions.play(songs, startAt: shuffled ? nil : index, context: Self.context(name), shuffled: shuffled)
        let isAllHere = reading[name] == nil && listings[name]?.isWhole == true
        follower = isAllHere ? nil : Follower(
            artist: name, generation: services.player.queueGeneration, shuffled: shuffled,
            queued: Set(songs.flatMap { Self.keys($0) })
        )
    }

    /// For when the listener clears the queue: what is still on the way stays out of it.
    func stopFollowing() {
        follower = nil
    }

    private func follow(_ name: String, _ songs: [Track]) {
        guard var playing = follower, playing.artist == name else { return }
        // Something else was put on in the meantime, or a radio took over what comes next.
        guard services.player.queueGeneration == playing.generation,
              services.player.context == Self.context(name) else {
            follower = nil
            return
        }
        var late: [Track] = []
        for track in actions.shown(songs) where playing.queued.isDisjoint(with: Self.keys(track)) {
            playing.queued.formUnion(Self.keys(track))
            late.append(track)
        }
        follower = playing
        guard !late.isEmpty else { return }
        if playing.shuffled { late.shuffle() }
        services.player.continueList(with: late.map { actions.current($0) })
    }

    /// One song can come as the library's copy and as the catalog's.
    private static func keys(_ track: Track) -> [String] {
        let name = "\(track.title)\n\(track.album)".lowercased()
        return [track.id, track.navidromeId, name].compactMap { $0 }
    }
}
