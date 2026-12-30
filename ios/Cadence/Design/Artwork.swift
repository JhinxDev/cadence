import CadenceCore
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// Covers, fetched in the size they are shown, decoded off the main thread and kept in a memory
/// cache limited by bytes, with the files cached on disk.
@MainActor
final class ArtworkLoader {
    /// Where one cover comes from at one size.
    struct Source {
        /// The small version, where the address says how to ask for it.
        let url: URL
        /// The address as it was, tried when the small one fails.
        let fallback: URL?
        /// The same picture has the same key after a new sign-in.
        let key: String
        let pixels: Int

        /// A cover that was downloaded with its song.
        init(file: URL, pixels: Int) {
            url = file
            fallback = nil
            key = "\(file.path)@\(pixels)"
            self.pixels = pixels
        }

        fileprivate init(remote address: URL, pixels: Int) {
            let sized = ArtworkSize.smaller(address, pixels: pixels) ?? Self.enlarged(address, pixels: pixels)
            url = sized ?? address
            fallback = sized == nil ? nil : address
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.queryItems?.removeAll { ["token", "t", "s", "p"].contains($0.name) }
            key = "\(components?.string ?? url.absoluteString)@\(pixels)"
            self.pixels = pixels
        }

        /// The library scales its own covers, so a big one asks for more than the address says.
        private static func enlarged(_ url: URL, pixels: Int) -> URL? {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.path.contains("/rest/getCoverArt") || components.path.contains("/api/v1/artwork/")
            else { return nil }
            // Edited still encoded: decoding and encoding again would turn a "+" in a user name
            // into a space.
            var items = components.percentEncodedQueryItems ?? []
            let named = items.first { $0.name == "size" }?.value.flatMap(Int.init)
            guard named.map({ $0 < pixels }) ?? true else { return nil }
            items.removeAll { $0.name == "size" }
            items.append(URLQueryItem(name: "size", value: "\(pixels)"))
            components.percentEncodedQueryItems = items
            return components.url
        }
    }

    private struct Address: Hashable {
        let raw: String
        let pixels: Int
    }

    /// The cover files, changed one at a time, so that a load that ends late brings nothing back.
    private actor Files {
        private var clearings = 0

        func write(_ data: Data, to file: URL, loadedAfter clearing: Int) {
            guard clearing >= clearings else { return }
            try? FileManager.default.createDirectory(
                at: ArtworkLoader.directory, withIntermediateDirectories: true
            )
            try? data.write(to: file, options: .atomic)
        }

        func remove(clearing: Int) {
            clearings = max(clearings, clearing)
            try? FileManager.default.removeItem(at: ArtworkLoader.directory)
        }
    }

    private let transport: HTTPTransport
    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]
    /// Every drawing of every row asks where its cover is, so that is worked out once.
    private var sources: [Address: Source] = [:]
    private var account: UserAccount?
    private let files = Files()
    /// How often the covers were cleared, to tell the loads from before.
    private var clearings = 0
    private nonisolated static let directory = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("covers", isDirectory: true)

    init(transport: HTTPTransport) {
        self.transport = transport
        memory.totalCostLimit = 80 * 1024 * 1024
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.memory.removeAllObjects() }
        }
    }

    /// Where to get a cover in the wanted pixel size.
    func source(_ raw: String?, services: CadenceServices, pixels: Int) -> Source? {
        guard let raw, !raw.isEmpty, let account = services.account else { return nil }
        if account != self.account {
            self.account = account
            sources = [:]
        }
        let address = Address(raw: raw, pixels: pixels)
        if let known = sources[address] { return known }
        guard let url = services.api.resolveURL(account: account, rawPathOrURL: raw) else { return nil }
        let source = Source(remote: url, pixels: pixels)
        sources[address] = source
        return source
    }

    func cached(_ source: Source) -> UIImage? {
        memory.object(forKey: source.key as NSString)
    }

    func image(_ source: Source) async -> UIImage? {
        if let image = cached(source) { return image }
        if let task = running[source.key] { return await task.value }
        let transport = transport
        let files = files
        let before = clearings
        let task = Task.detached(priority: .userInitiated) {
            await Self.load(source, transport: transport, files: files, clearing: before)
        }
        running[source.key] = task
        let image = await task.value
        // Cleared meanwhile: the picture is not kept.
        guard before == clearings else { return image }
        running[source.key] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale) * 4
            memory.setObject(image, forKey: source.key as NSString, cost: cost)
        }
        return image
    }

    private nonisolated static func load(
        _ source: Source, transport: HTTPTransport, files: Files, clearing: Int
    ) async -> UIImage? {
        let pixels = source.pixels
        if source.url.isFileURL {
            return (try? Data(contentsOf: source.url)).flatMap { downsample($0, pixels: pixels) }
        }
        let name = SHA256.hash(data: Data(source.key.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(name, isDirectory: false)
        if let data = try? Data(contentsOf: file), let image = downsample(data, pixels: pixels) {
            return image
        }
        for url in [source.url, source.fallback].compactMap({ $0 }) {
            guard let reply = try? await transport.send(URLRequest(url: url)),
                  (200..<300).contains(reply.1.statusCode),
                  let image = downsample(reply.0, pixels: pixels) else { continue }
            await files.write(reply.0, to: file, loadedAfter: clearing)
            return image
        }
        return nil
    }

    private nonisolated static func downsample(_ data: Data, pixels: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else { return nil }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    func clear() {
        memory.removeAllObjects()
        running = [:]
        sources = [:]
        clearings += 1
        let clearing = clearings
        Task { await files.remove(clearing: clearing) }
    }

    nonisolated static func diskBytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// A cover or an artist picture, with a still placeholder of the same size.
struct Artwork: View {
    private let raw: String?
    /// Set for songs, so that a downloaded one shows its stored cover.
    private let trackId: String?
    private let side: CGFloat?
    private let hint: CGFloat
    private let corner: CGFloat
    private let isRound: Bool
    private let symbol: String

    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var displayScale
    /// The picture on screen, so that emptying the memory cache does not blank it.
    @State private var held = Held()
    /// Counts the pictures that came after the first drawing, to draw again for them.
    @State private var arrivals = 0

    private final class Held {
        var key = ""
        var image: UIImage?
    }

    /// A fixed square.
    init(
        _ url: String?, side: CGFloat, corner: CGFloat = Theme.Radius.row,
        round: Bool = false, trackId: String? = nil
    ) {
        raw = url
        self.trackId = trackId
        self.side = side
        hint = side
        self.corner = corner
        isRound = round
        symbol = round ? "person.fill" : "music.note"
    }

    /// A square that fills the width it is given. `hint` is about how wide that is.
    init(
        _ url: String?, filling hint: CGFloat, corner: CGFloat = Theme.Radius.card,
        round: Bool = false, trackId: String? = nil
    ) {
        raw = url
        self.trackId = trackId
        side = nil
        self.hint = hint
        self.corner = corner
        isRound = round
        symbol = round ? "person.fill" : "music.note"
    }

    private var pixels: Int { Int((hint * displayScale).rounded(.up)) }

    private var source: ArtworkLoader.Source? {
        if let trackId, let local = app.services.downloads.localArtworkURL(for: trackId) {
            return ArtworkLoader.Source(file: local, pixels: pixels)
        }
        return app.artwork.source(raw, services: app.services, pixels: pixels)
    }

    var body: some View {
        let source = source
        // A cover that is in memory is drawn at once, without the placeholder first.
        let image = source.flatMap { app.artwork.cached($0) ?? (held.key == $0.key ? held.image : nil) }
        let _ = arrivals
        Theme.surfaceRaised
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: max(14, hint * 0.3)))
                        .foregroundStyle(Theme.inkMuted)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: isRound ? (side ?? hint) : corner))
            .accessibilityHidden(true)
            .task(id: source?.key) {
                guard let source else { return }
                let inMemory = app.artwork.cached(source)
                var image = inMemory
                if image == nil { image = await app.artwork.image(source) }
                guard let image else { return }
                held.key = source.key
                held.image = image
                if inMemory == nil { arrivals += 1 }
            }
    }
}

/// One soft wash of the cover's own color behind the top of a screen.
struct CoverWash: View {
    let url: String?
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var color: Color?

    var body: some View {
        LinearGradient(
            colors: [(color ?? .clear).opacity(reduceTransparency ? 0 : 0.35), .clear],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 360)
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.25), value: color)
        .task(id: url) {
            guard let cover = app.artwork.source(url, services: app.services, pixels: 64),
                  let image = await app.artwork.image(cover) else { return }
            color = image.averageColor
        }
    }
}

private extension UIImage {
    var averageColor: Color? {
        guard let cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return Color(
            red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255
        )
    }
}
