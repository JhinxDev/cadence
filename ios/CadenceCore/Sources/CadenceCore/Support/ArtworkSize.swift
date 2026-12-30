import Foundation

/// Cover addresses that name their size, asked for in the size they are shown at.
public enum ArtworkSize {
    /// Few sizes, so that few variants of one cover are stored.
    private static let steps = [144, 264, 500, 1000]

    /// The same picture in about the wanted size, or nil when the address says nothing about its
    /// size or is small enough already.
    public static func smaller(_ url: URL, pixels: Int) -> URL? {
        let size = steps.first { $0 >= pixels } ?? steps[steps.count - 1]
        let address = url.absoluteString
        let host = url.host?.lowercased() ?? ""
        let changed: String?
        if host.hasSuffix(".dzcdn.net") {
            changed = deezer(address, size: size)
        } else if host.hasSuffix(".googleusercontent.com") {
            changed = google(address, size: size)
        } else if address.contains("/api/v1/artwork/") || address.contains("/rest/getCoverArt") {
            changed = library(address, size: size)
        } else {
            changed = nil
        }
        return changed.flatMap(URL.init(string:))
    }

    /// `.../<hash>/1000x1000-000000-80-0-0.jpg`
    private static func deezer(_ address: String, size: Int) -> String? {
        guard let slash = address.lastIndex(of: "/") else { return nil }
        let name = address[address.index(after: slash)...]
        guard let dash = name.firstIndex(of: "-") else { return nil }
        let sides = name[..<dash].split(separator: "x").compactMap { Int($0) }
        guard sides.count == 2, max(sides[0], sides[1]) > size else { return nil }
        return String(address[...slash]) + "\(size)x\(size)" + String(name[dash...])
    }

    /// `...<id>=w544-h544-l90-rj` or `...<id>=s544`
    private static func google(_ address: String, size: Int) -> String? {
        guard !address.contains("?"), let equals = address.lastIndex(of: "=") else { return nil }
        var options = address[address.index(after: equals)...].split(separator: "-").map(String.init)
        func side(_ option: String) -> Int? {
            guard let letter = option.first, "whs".contains(letter) else { return nil }
            return Int(option.dropFirst())
        }
        guard let longest = options.compactMap(side).max(), longest > size else { return nil }
        for index in options.indices {
            guard let value = side(options[index]) else { continue }
            let scaled = (Double(value) * Double(size) / Double(longest)).rounded()
            options[index] = String(options[index].prefix(1)) + String(Int(scaled))
        }
        return String(address[...equals]) + options.joined(separator: "-")
    }

    /// The covers of the library itself, `...?size=600`.
    private static func library(_ address: String, size: Int) -> String? {
        guard let name = address.range(of: "?size=") ?? address.range(of: "&size=") else { return nil }
        let digits = address[name.upperBound...].prefix { $0.isNumber }
        guard let current = Int(digits), current > size else { return nil }
        return address.replacingCharacters(in: digits.startIndex..<digits.endIndex, with: String(size))
    }
}
