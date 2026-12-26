import CadenceCore
import SwiftUI

struct HomeView: View {
    var body: some View { Text("HomeView").pageBackground() }
}

struct DiscoverView: View {
    var body: some View { Text("DiscoverView").pageBackground() }
}

struct LibraryView: View {
    var body: some View { Text("LibraryView").pageBackground() }
}

struct SearchView: View {
    var body: some View { Text("SearchView").pageBackground() }
}

struct AlbumView: View {
    let id: String
    let title: String

    var body: some View { Text("AlbumView").pageBackground() }
}

struct ArtistView: View {
    let name: String
    let artistId: String?

    var body: some View { Text("ArtistView").pageBackground() }
}

struct PlaylistView: View {
    let playlist: PlaylistSummary

    var body: some View { Text("PlaylistView").pageBackground() }
}

struct MixView: View {
    let id: String
    let title: String

    var body: some View { Text("MixView").pageBackground() }
}

struct GenreView: View {
    let genre: String

    var body: some View { Text("GenreView").pageBackground() }
}

struct LikedSongsView: View {
    var body: some View { Text("LikedSongsView").pageBackground() }
}

struct ReleasesView: View {
    var body: some View { Text("ReleasesView").pageBackground() }
}

struct SearchResultsView: View {
    let category: SearchCategory

    var body: some View { Text("SearchResultsView").pageBackground() }
}

struct StatsView: View {
    var body: some View { Text("StatsView").pageBackground() }
}

struct SettingsView: View {
    var body: some View { Text("SettingsView").pageBackground() }
}

struct HiddenItemsView: View {
    var body: some View { Text("HiddenItemsView").pageBackground() }
}

struct NowPlayingView: View {
    var body: some View { Text("NowPlayingView").pageBackground() }
}
