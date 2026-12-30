import CadenceCore
import SwiftUI

enum AppTab: Hashable {
    case home, discover, library, search
}

enum SearchCategory: Hashable {
    case artists, albums, songs

    var title: String {
        switch self {
        case .artists: "Artists"
        case .albums: "Albums"
        case .songs: "Songs"
        }
    }
}

enum Route: Hashable {
    case album(id: String, title: String)
    case artist(name: String, id: String?)
    case playlist(PlaylistSummary)
    case mix(id: String, title: String)
    case genre(String)
    case songs(title: String, tracks: [Track])
    case liked
    case likedAlbums
    case artistSongs(name: String)
    case releases
    case searchResults(SearchCategory)
    case stats
    case settings
    case hidden
}

enum AppSheet: Identifiable {
    case addToPlaylist([Track])

    var id: String {
        switch self {
        case .addToPlaylist(let tracks): "add-\(tracks.map(\.id).joined(separator: ","))"
        }
    }
}

/// A destructive step that waits for a yes.
struct Confirmation: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let button: String
    let action: @MainActor () -> Void
}

@MainActor
@Observable
final class Router {
    var tab: AppTab = .home
    var isNowPlayingShown = false
    var sheet: AppSheet?
    var confirmation: Confirmation?
    /// Screens that can show a sheet or a question, the one on top last.
    var layers: [UUID] = []
    private var paths: [AppTab: [Route]] = [:]

    /// Pushes on the current tab, closing Now Playing first.
    func open(_ route: Route) {
        isNowPlayingShown = false
        if paths[tab]?.last != route {
            paths[tab, default: []].append(route)
        }
    }

    /// Choosing the active tab again goes back to its first screen.
    func select(_ new: AppTab) {
        if new == tab {
            paths[new] = []
        } else {
            tab = new
        }
    }

    func path(_ tab: AppTab) -> Binding<[Route]> {
        Binding(get: { self.paths[tab] ?? [] }, set: { self.paths[tab] = $0 })
    }

    /// Closes the pages of a playlist that is gone, on every tab, and nothing else.
    func close(playlistId: String) {
        for tab in paths.keys {
            paths[tab]?.removeAll { route in
                guard case .playlist(let shown) = route else { return false }
                return shown.id == playlistId
            }
        }
    }

    func reset() {
        tab = .home
        paths = [:]
        isNowPlayingShown = false
        sheet = nil
        confirmation = nil
    }
}

struct AppMessage: Identifiable {
    let id = UUID()
    let text: String
    let isError: Bool
    let undo: (@MainActor () -> Void)?
}

/// The short line at the bottom of the screen.
@MainActor
@Observable
final class MessageCenter {
    private(set) var current: AppMessage?
    @ObservationIgnored private var dismissal: Task<Void, Never>?

    func show(_ text: String, isError: Bool = false, undo: (@MainActor () -> Void)? = nil) {
        let message = AppMessage(text: text, isError: isError, undo: undo)
        current = message
        AccessibilityNotification.Announcement(text).post()
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(undo == nil ? 4 : 7))
            guard !Task.isCancelled, self?.current?.id == message.id else { return }
            self?.current = nil
        }
    }

    func failure(_ what: String, _ error: Error) {
        show("\(what). \(error.readableMessage)", isError: true)
    }

    func undo() {
        let action = current?.undo
        dismiss()
        action?()
    }

    func dismiss() {
        dismissal?.cancel()
        current = nil
    }
}
