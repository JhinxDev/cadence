import CadenceCore
import SwiftUI

struct LibraryView: View {
    var body: some View { Text("LibraryView").pageBackground() }
}

struct SearchView: View {
    var body: some View { Text("SearchView").pageBackground() }
}

struct PlaylistView: View {
    let playlist: PlaylistSummary

    var body: some View { Text("PlaylistView").pageBackground() }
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
