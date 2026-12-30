import Foundation

/// The times Navidrome writes, such as `2026-03-01T12:30:00.123456789Z`.
enum ISODate {
    // Reading a date does not change the formatter.
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()

    static func parse(_ value: Any?) -> Date? {
        guard var text = value as? String else { return nil }
        // Fractions of a second come in any length, which the formatter does not read.
        if let dot = text.firstIndex(of: ".") {
            let end = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
            text.removeSubrange(dot..<end)
        }
        return formatter.date(from: text)
    }

    static func seconds(_ value: Any?) -> Int? {
        parse(value).map { Int($0.timeIntervalSince1970) }
    }
}
