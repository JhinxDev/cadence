import CadenceCore
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// Covers, fetched in the size they are shown, decoded off the main thread and kept in a memory
/// cache limited by bytes, with the files cached on disk.
@MainActor
final class ArtworkLoader {
    private let transport: HTTPTransport
    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]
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

    /// The URL to fetch for a cover, at the wanted pixel size where the server can scale.
    static func url(_ raw: String?, services: CadenceServices, pixels: Int) -> URL? {
        guard let account = services.account,
              let url = services.api.resolveURL(account: account, rawPathOrURL: raw) else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path.contains("/rest/getCoverArt") || components.path.contains("/api/v1/artwork/")
        else { return url }
        // Edited still encoded: decoding and encoding again would turn a "+" in a user name
        // into a space.
        var items = components.percentEncodedQueryItems ?? []
        items.removeAll { $0.name == "size" }
        items.append(URLQueryItem(name: "size", value: "\(pixels)"))
        components.percentEncodedQueryItems = items
        return components.url
    }

    /// The same picture has the same key after a new sign-in.
    private static func key(_ url: URL, pixels: Int) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems?.removeAll { ["token", "t", "s", "p"].contains($0.name) }
        return "\(components?.string ?? url.absoluteString)@\(pixels)"
    }

    func cached(_ url: URL, pixels: Int) -> UIImage? {
        memory.object(forKey: Self.key(url, pixels: pixels) as NSString)
    }

    func image(_ url: URL, pixels: Int) async -> UIImage? {
        let key = Self.key(url, pixels: pixels)
        if let image = memory.object(forKey: key as NSString) { return image }
        if let task = running[key] { return await task.value }
        let transport = transport
        let task = Task.detached(priority: .userInitiated) {
            await Self.load(url, key: key, pixels: pixels, transport: transport)
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale) * 4
            memory.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    private nonisolated static func load(
        _ url: URL, key: String, pixels: Int, transport: HTTPTransport
    ) async -> UIImage? {
        if url.isFileURL {
            return (try? Data(contentsOf: url)).flatMap { downsample($0, pixels: pixels) }
        }
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(name)
        if let data = try? Data(contentsOf: file), let image = downsample(data, pixels: pixels) {
            return image
        }
        guard let reply = try? await transport.send(URLRequest(url: url)),
              (200..<300).contains(reply.1.statusCode),
              let image = downsample(reply.0, pixels: pixels) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? reply.0.write(to: file, options: .atomic)
        return image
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
        try? FileManager.default.removeItem(at: Self.directory)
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
    @State private var loaded: (url: URL, image: UIImage)?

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

    private var url: URL? {
        if let trackId, let local = app.services.downloads.localArtworkURL(for: trackId) { return local }
        return ArtworkLoader.url(raw, services: app.services, pixels: pixels)
    }

    var body: some View {
        let source = url
        let image = source.flatMap { source in
            loaded?.url == source ? loaded?.image : app.artwork.cached(source, pixels: pixels)
        }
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
            .task(id: source) {
                guard let source, let image = await app.artwork.image(source, pixels: pixels) else { return }
                loaded = (source, image)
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
            guard let cover = ArtworkLoader.url(url, services: app.services, pixels: 64),
                  let image = await app.artwork.image(cover, pixels: 64) else { return }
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
