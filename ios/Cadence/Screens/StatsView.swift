import CadenceCore
import Charts
import SwiftUI

struct StatsView: View {
    @Environment(AppModel.self) private var app
    @State private var range = StatsRange.week
    @State private var stats: ListeningStats?
    /// What servers without the stats route know about the last seven days.
    @State private var insights: ListeningPulse?
    @State private var isLoading = true
    @State private var problem: String?

    var body: some View {
        List {
            if app.services.has(.stats) {
                Picker("Period", selection: $range) {
                    ForEach(StatsRange.allCases, id: \.self) { Text(Self.name($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .plainRow()
                .accessibilityIdentifier("stats.range")
            }
            if let stats {
                content(stats)
            } else if let insights {
                content(insights)
            } else {
                LoadState(
                    isLoading: isLoading, problem: problem,
                    emptyTitle: "No listening yet", emptyText: "Numbers appear after you have played some songs.",
                    symbol: "chart.bar"
                ) { await load() }
                .plainRow()
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle("Stats")
        .refreshable { await load() }
        .task(id: range) { await load() }
    }

    private static func name(_ range: StatsRange) -> String {
        switch range {
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        case .all: "All time"
        }
    }

    private func load() async {
        guard let account = app.services.account, let music = app.services.musicService else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if let fresh = try await music.stats(range: range) {
                guard fresh.range == range else { return }
                stats = fresh
            } else {
                insights = try await app.services.api.fetchInsights(account: account)
            }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.readableMessage
            stats = nil
        }
    }

    // MARK: - Stats

    @ViewBuilder
    private func content(_ stats: ListeningStats) -> some View {
        NumberGrid(numbers: numbers(stats))
            .plainRow()
        if stats.days.contains(where: { $0.minutes > 0 }) {
            header("Minutes")
            DayChart(days: stats.days)
                .plainRow()
        }
        entries("Top artists", stats.topArtists, round: true)
        entries("Top songs", stats.topTracks)
        entries("Top genres", stats.topGenres, symbol: "guitars")
    }

    private func numbers(_ stats: ListeningStats) -> [StatNumber] {
        var numbers = [
            StatNumber("Minutes", stats.minutes.formatted()),
            StatNumber("Plays", stats.plays.formatted()),
        ]
        if stats.range != .all, let before = stats.previousMinutes, before > 0 {
            let change = Double(stats.minutes - before) / Double(before)
            numbers.append(StatNumber(
                "vs. \(Self.name(stats.range).lowercased()) before",
                change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
            ))
        }
        numbers += [
            StatNumber("Songs", stats.distinctTracks.formatted()),
            StatNumber("Artists", stats.distinctArtists.formatted()),
            StatNumber("New artists", stats.newArtists.formatted()),
        ]
        if let finished = stats.finishedShare {
            numbers.append(StatNumber("Finished", finished.formatted(.percent.precision(.fractionLength(0)))))
        }
        if stats.streakDays > 0 {
            numbers.append(StatNumber("Days in a row", stats.streakDays.formatted()))
        }
        return numbers
    }

    @ViewBuilder
    private func entries(
        _ title: String, _ items: [StatsEntry], round: Bool = false, symbol: String? = nil
    ) -> some View {
        if !items.isEmpty {
            header(title)
            ForEach(items.prefix(5)) { entry in
                if let track = entry.track {
                    SongRow(track: track, detail: "\(track.artist) · \(plays(entry.plays))") {
                        app.actions.play([track])
                    }
                    .plainRow(trailing: Theme.Space.s)
                } else if round {
                    Button {
                        app.router.open(.artist(name: entry.name, id: nil))
                    } label: {
                        LinkRow(title: entry.name, subtitle: plays(entry.plays), url: entry.artworkURL, round: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .plainRow()
                } else {
                    LinkRow(title: entry.name, subtitle: plays(entry.plays), url: entry.artworkURL, symbol: symbol)
                        .plainRow()
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func plays(_ count: Int) -> String {
        "\(count.formatted()) \(count == 1 ? "play" : "plays")"
    }

    private func header(_ title: String) -> some View {
        SectionTitle(title: title)
            .padding(.top, Theme.Space.l)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    // MARK: - Older servers

    @ViewBuilder
    private func content(_ insights: ListeningPulse) -> some View {
        Text("The last seven days")
            .font(.subheadline)
            .foregroundStyle(Theme.inkSecondary)
            .plainRow()
        NumberGrid(numbers: [
            StatNumber("Minutes", insights.minutesListened7d.formatted()),
            StatNumber("Plays", insights.totalPlays7d.formatted()),
        ])
        .plainRow()
        if !insights.topArtists.isEmpty {
            header("Top artists")
            ForEach(insights.topArtists.prefix(5)) { artist in
                LinkRow(title: artist.name, subtitle: "", url: artist.artworkURL, round: true)
                    .plainRow()
            }
        }
        if !insights.topTracks.isEmpty {
            header("Top songs")
            SongRows(tracks: Array(insights.topTracks.prefix(5)))
        }
        if !insights.topGenres.isEmpty {
            header("Top genres")
            Text(insights.topGenres.prefix(5).joined(separator: ", "))
                .plainRow()
        }
    }
}

private struct StatNumber: Identifiable {
    let label: String
    let value: String
    var id: String { label }

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

private struct NumberGrid: View {
    let numbers: [StatNumber]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: Theme.Space.s, alignment: .top),
            count: typeSize.isAccessibilitySize ? 1 : 2
        )
        LazyVGrid(columns: columns, spacing: Theme.Space.s) {
            ForEach(numbers) { number in
                VStack(alignment: .leading, spacing: 2) {
                    Text(number.value)
                        .font(.title2.bold())
                        .monospacedDigit()
                    Text(number.label)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Space.m)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct DayChart: View {
    let days: [StatsDay]

    private var points: [(date: Date, minutes: Int)] {
        days.compactMap { day in
            let date = Format.day(day.date) ?? Format.day(day.date + "-01")
            return date.map { ($0, day.minutes) }
        }
    }

    var body: some View {
        let bars = points
        let span = (bars.last?.date.timeIntervalSince(bars.first?.date ?? Date()) ?? 0) / 86_400
        let unit: Calendar.Component = span / Double(max(bars.count - 1, 1)) > 20 ? .month : .day
        Chart(bars, id: \.date) { point in
            BarMark(x: .value("Date", point.date, unit: unit), y: .value("Minutes", point.minutes))
                .foregroundStyle(Theme.accent)
                .cornerRadius(2)
        }
        .frame(height: 180)
        .accessibilityIdentifier("stats.chart")
    }
}
