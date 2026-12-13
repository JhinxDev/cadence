import SwiftUI
import CadenceCore
#if canImport(UIKit)
import UIKit
#endif

public enum CadenceSymbolHelper {
    public static func systemName(for key: String?) -> String {
        switch key?.lowercased() {
        case "moon": return "moon.stars.fill"
        case "clock": return "clock.fill"
        case "compass": return "safari.fill"
        case "bolt": return "bolt.fill"
        case "headphones": return "headphones"
        case "sparkles": return "sparkles"
        case "flame": return "flame.fill"
        case "music": return "music.mic"
        case "heart": return "heart.fill"
        default: return "waveform"
        }
    }
}

public enum CadencePalette {
    public static let canvasBase = Color(hex: "#08080C")
    public static let surfaceElevated = Color(hex: "#12121B")
    public static let surfaceGlass = Color(hex: "#1B1B27")
    public static let surfaceStroke = Color.white.opacity(0.08)
    public static let inkPrimary = Color(hex: "#F7F7FA")
    public static let inkSecondary = Color(hex: "#9B9BA8")
    public static let inkMuted = Color(hex: "#666675")
    public static let accentPrimary = Color(hex: "#FF3B5C")
    public static let accentDiscovery = Color(hex: "#7C5CFF")
    public static let accentSuccess = Color(hex: "#2BD984")

    public static func moodTint(for mood: String) -> Color {
        switch mood {
        case "Energize": return Color(hex: "#FF5E3A")
        case "Chill": return Color(hex: "#3B82F6")
        case "Focus": return Color(hex: "#14B8A6")
        case "Workout": return Color(hex: "#F59E0B")
        case "Late Night": return Color(hex: "#8B5CF6")
        case "Discover": return Color(hex: "#EC4899")
        default: return accentPrimary
        }
    }
}

public extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

#if canImport(UIKit)
@MainActor
final class CadenceImageCache {
    static let shared = CadenceImageCache()

    private let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 180
        c.totalCostLimit = 36 * 1024 * 1024
        return c
    }()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) {
            return hit
        }
        if let existing = inFlight[url] {
            return await existing.value
        }
        let task = Task<UIImage?, Never> {
            defer { inFlight.removeValue(forKey: url) }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    return nil
                }
                guard let uiImage = UIImage(data: data) else { return nil }
                let cost = uiImage.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
                cache.setObject(uiImage, forKey: url as NSURL, cost: cost)
                return uiImage
            } catch {
                return nil
            }
        }
        inFlight[url] = task
        return await task.value
    }
}
#endif

struct CadencePressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.965

    func makeBody(configuration: Configuration) -> some View {
        PressBody(label: configuration.label, isPressed: configuration.isPressed, pressedScale: pressedScale)
    }

    private struct PressBody<Label: View>: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let isPressed: Bool
        let pressedScale: CGFloat

        var body: some View {
            label
                .scaleEffect(isPressed ? pressedScale : 1.0)
                .opacity(isPressed ? 0.92 : 1.0)
                .animation(
                    reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0),
                    value: isPressed
                )
        }
    }
}

extension View {
    @ViewBuilder
    func cadenceScrollEdgeEffects() -> some View {
        if #available(iOS 26, *) {
            self
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            self
        }
    }

    @ViewBuilder
    func cadenceGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            let base: Glass = tint.map { .regular.tint($0) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: .capsule)
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .background(
                    (tint ?? CadencePalette.surfaceElevated).opacity(tint == nil ? 0.58 : 0.85),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    func cadenceGlassCircle(tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            let base: Glass = tint.map { .regular.tint($0) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: .circle)
        } else {
            self
                .background(.ultraThinMaterial, in: Circle())
                .background(
                    (tint ?? CadencePalette.surfaceElevated).opacity(tint == nil ? 0.58 : 0.85),
                    in: Circle()
                )
                .overlay(
                    Circle().stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    func cadenceGlassRect(cornerRadius: CGFloat = 18, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            let base: Glass = tint.map { .regular.tint($0) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background(
                    .ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .background(
                    (tint ?? CadencePalette.surfaceGlass).opacity(tint == nil ? 0.65 : 0.82),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                )
        }
    }
}

struct AmbientObsidianBackdrop: View {
    let tint: Color

    var body: some View {
        ZStack {
            CadencePalette.canvasBase.ignoresSafeArea()
            RadialGradient(
                colors: [tint.opacity(0.28), tint.opacity(0.07), Color.clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [CadencePalette.accentDiscovery.opacity(0.14), Color.clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 340
            )
            .ignoresSafeArea()
        }
    }
}

struct CadenceMoodChipBar: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var moodNamespace

    var body: some View {
        let activeTint = CadencePalette.moodTint(for: appState.selectedMood)
        ScrollView(.horizontal) {
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 8) {
                    chipRow(activeTint: activeTint)
                }
            } else {
                chipRow(activeTint: activeTint)
            }
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: appState.selectedMood)
    }

    private func chipRow(activeTint: Color) -> some View {
        HStack(spacing: 8) {
            ForEach(appState.visibleMoods, id: \.self) { mood in
                let isSelected = mood == appState.selectedMood
                let chipTint = CadencePalette.moodTint(for: mood)
                Button {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.0)) {
                        appState.selectedMood = mood
                    }
                    Task { await appState.loadHome(mood: mood) }
                } label: {
                    Text(mood)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .foregroundStyle(isSelected ? .white : CadencePalette.inkPrimary)
                        .cadenceMoodChipSurface(
                            isSelected: isSelected,
                            tint: chipTint,
                            moodId: mood,
                            namespace: moodNamespace
                        )
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.95))
            }

            if appState.isLoadingHome && appState.homeFeed != nil {
                ProgressView()
                    .controlSize(.small)
                    .tint(activeTint)
                    .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 16)
    }
}

private extension View {
    @ViewBuilder
    func cadenceMoodChipSurface(
        isSelected: Bool,
        tint: Color,
        moodId: String,
        namespace: Namespace.ID
    ) -> some View {
        if #available(iOS 26, *) {
            self
                .glassEffect(
                    isSelected
                        ? .regular.tint(tint.opacity(0.78)).interactive()
                        : .regular.interactive(),
                    in: .capsule
                )
                .glassEffectID(isSelected ? "selected-mood" : "mood-\(moodId)", in: namespace)
        } else {
            self
                .background(
                    isSelected ? tint : CadencePalette.surfaceElevated,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(CadencePalette.surfaceStroke, lineWidth: isSelected ? 0 : 1)
                )
        }
    }
}

struct CadenceHomeSkeletonView: View {
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                spacing: 10
            ) {
                ForEach(0..<9, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(CadencePalette.surfaceElevated)
                        .aspectRatio(1, contentMode: .fit)
                }
            }
            .padding(.horizontal, 16)

            VStack(spacing: 12) {
                ForEach(0..<4, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(CadencePalette.surfaceElevated)
                            .frame(width: 50, height: 50)
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(CadencePalette.surfaceElevated)
                                .frame(width: 170, height: 14)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(CadencePalette.surfaceElevated.opacity(0.7))
                                .frame(width: 110, height: 11)
                        }
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .opacity(pulse ? 0.52 : 0.92)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

struct ArtworkView: View {
    let url: URL?
    let title: String
    let subtitle: String
    var cornerRadius: CGFloat = 10
    var accent: Color = CadencePalette.accentPrimary

    #if canImport(UIKit)
    @State private var loadedImage: UIImage?
    #endif

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    fallbackArt
                    #if canImport(UIKit)
                    if let display = url.flatMap({ CadenceImageCache.shared.cachedImage(for: $0) }) ?? loadedImage {
                        Image(uiImage: display)
                            .resizable()
                            .scaledToFill()
                    }
                    #else
                    if let url {
                        AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.16))) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                            }
                        }
                    }
                    #endif
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            #if canImport(UIKit)
            .onChange(of: url) { _, newURL in
                loadedImage = newURL.flatMap { CadenceImageCache.shared.cachedImage(for: $0) }
            }
            .task(id: url) {
                guard let url else {
                    loadedImage = nil
                    return
                }
                if let cached = CadenceImageCache.shared.cachedImage(for: url) {
                    loadedImage = cached
                    return
                }
                let fetched = await CadenceImageCache.shared.image(for: url)
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.16)) {
                    loadedImage = fetched
                }
            }
            #endif
    }

    private var fallbackArt: some View {
        let seed = abs(title.hashValue ^ subtitle.hashValue)
        let colors: [Color] = [
            accent,
            CadencePalette.accentDiscovery,
            Color(hex: "#14B8A6"),
            Color(hex: "#F59E0B"),
            Color(hex: "#3B82F6"),
        ]
        let c1 = colors[seed % colors.count]
        let c2 = colors[(seed + 2) % colors.count]
        return LinearGradient(
            colors: [c1.opacity(0.85), c2.opacity(0.55), CadencePalette.surfaceElevated],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: "waveform")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}

struct MixCollageArtwork: View {
    @Environment(AppState.self) private var appState
    let mix: MixCard
    var size: CGFloat = 160
    var showsTitleOverlay: Bool = false
    var showsEditorialStyle: Bool = false

    var body: some View {
        let accent = Color(hex: mix.accentHex)
        let tileSize = max(1, (size - 2) / 2)
        ZStack(alignment: .bottomLeading) {
            if mix.artworkURLs.count >= 4 {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        tile(mix.artworkURLs[0], accent: accent, tileSize: tileSize)
                        tile(mix.artworkURLs[1], accent: accent, tileSize: tileSize)
                    }
                    HStack(spacing: 2) {
                        tile(mix.artworkURLs[2], accent: accent, tileSize: tileSize)
                        tile(mix.artworkURLs[3], accent: accent, tileSize: tileSize)
                    }
                }
            } else {
                LinearGradient(
                    colors: [accent.opacity(0.92), CadencePalette.surfaceElevated, CadencePalette.canvasBase],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay(alignment: .center) {
                    Image(systemName: mix.kind == "artist" ? "music.mic" : "sparkles")
                        .font(.system(size: size * 0.26, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.32))
                }
            }

            if showsEditorialStyle {
                LinearGradient(
                    colors: [accent.opacity(0.28), Color.clear, Color.black.opacity(0.68)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            if showsTitleOverlay {
                LinearGradient(
                    colors: [.clear, Color.black.opacity(0.76)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                Text(mix.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(CadencePalette.inkPrimary)
                    .lineLimit(2)
                    .padding(12)
            }
        }
        .overlay(alignment: .topLeading) {
            if showsEditorialStyle && !mix.badge.isEmpty {
                Text(mix.badge)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.56), in: Capsule())
                    .overlay(Capsule().stroke(accent.opacity(0.55), lineWidth: 0.75))
                    .padding(8)
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(showsEditorialStyle ? accent.opacity(0.36) : CadencePalette.surfaceStroke, lineWidth: 1)
        )
    }

    private func tile(_ raw: String, accent: Color, tileSize: CGFloat) -> some View {
        ArtworkView(
            url: appState.artworkURL(for: raw),
            title: mix.title,
            subtitle: mix.subtitle,
            cornerRadius: 0,
            accent: accent
        )
        .frame(width: tileSize, height: tileSize)
    }
}

struct TrackRowView: View {
    @Environment(AppState.self) private var appState
    let track: Track
    let onTap: () -> Void
    var onStartRadio: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    ArtworkView(
                        url: appState.artworkURL(for: track.artworkURL),
                        title: track.title,
                        subtitle: track.artist,
                        cornerRadius: 8
                    )
                    .frame(width: 50, height: 50)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(CadencePalette.inkPrimary)
                                .lineLimit(1)
                            if !track.inLibrary {
                                Text("NEW")
                                    .font(.system(size: 9, weight: .bold))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .layoutPriority(1)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(CadencePalette.accentDiscovery.opacity(0.26), in: Capsule())
                                    .foregroundStyle(CadencePalette.accentDiscovery)
                            } else if let label = track.affinityLabel, !label.isEmpty {
                                Text(label)
                                    .font(.system(size: 9, weight: .bold))
                                    .fixedSize(horizontal: true, vertical: false)
                                    .layoutPriority(1)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                                    .foregroundStyle(CadencePalette.inkSecondary)
                            }
                        }

                        Text(track.reason.map { "\(track.artist) · \($0)" } ?? track.artist)
                            .font(.system(size: 13))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.985))
            .accessibilityElement(children: .combine)

            if !track.inLibrary && appState.canSaveToLibrary {
                Button {
                    Task { await appState.saveToLibrary(track, star: false) }
                } label: {
                    if appState.savingTrackIds.contains(track.id) {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .frame(width: 44, height: 44)
                    }
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                .accessibilityLabel("Save \(track.title) to library")
                .sensoryFeedback(.success, trigger: track.inLibrary)
            }

            Menu {
                Button("Start Mix", systemImage: "dot.radiowaves.left.and.right") {
                    if let onStartRadio {
                        onStartRadio()
                    } else {
                        Task { await appState.playTrackAndStartRadio(track) }
                    }
                }

                if !track.inLibrary && appState.canSaveToLibrary {
                    Button("Save to Navidrome", systemImage: "plus.circle") {
                        Task { await appState.saveToLibrary(track, star: false) }
                    }
                }

                Button(
                    track.isStarred ? "Remove Like" : "Like Song",
                    systemImage: track.isStarred ? "heart.slash" : "heart"
                ) {
                    Task { await appState.toggleStar(track) }
                }

                if appState.isDownloaded(track.id) {
                    Button("Remove Offline Download", systemImage: "icloud.slash", role: .destructive) {
                        Task { await appState.removeOfflineDownload(track) }
                    }
                } else {
                    Button("Download Offline", systemImage: "arrow.down.circle") {
                        Task { await appState.downloadOffline([track]) }
                    }
                }

                if let onRemoveFromPlaylist {
                    Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                        onRemoveFromPlaylist()
                    }
                }

                if track.inLibrary && appState.canDeleteFromLibrary {
                    Button("Delete from Navidrome", systemImage: "trash", role: .destructive) {
                        appState.requestDeleteFromNavidrome(track)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(CadencePalette.inkSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More options for \(track.title)")
            .sensoryFeedback(.impact(weight: .light), trigger: track.isStarred)
        }
    }
}
