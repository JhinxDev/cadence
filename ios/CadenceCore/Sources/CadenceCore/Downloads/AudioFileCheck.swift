import Foundation

/// Makes sure that what was downloaded is audio and not, say, a JSON error with status 200.
public enum AudioFileCheck {
    public static let extensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "ogg", "opus", "wav", "aiff", "caf", "alac",
    ]

    /// Nil when the file can be kept, otherwise what is wrong with it.
    public static func problem(
        statusCode: Int,
        contentType: String?,
        header: Data,
        fileSize: Int64,
        expectedBytes: Int64?,
        durationSec: Int,
        isPreview: Bool
    ) -> String? {
        guard statusCode == 200 || statusCode == 206 else {
            return "The server answered with an error (\(statusCode))."
        }
        let type = contentType?.lowercased() ?? ""
        if type.contains("json") || type.contains("xml") || type.hasPrefix("text/") {
            return "The server sent an error message instead of the song."
        }
        if let first = header.first(where: { !" \t\r\n".utf8.contains($0) }),
           first == UInt8(ascii: "{") || first == UInt8(ascii: "<") {
            return "The server sent an error message instead of the song."
        }
        if fileSize < 1024 { return "The downloaded file is too small to be a song." }
        if let expectedBytes, expectedBytes > 0, fileSize < expectedBytes {
            return "The download stopped early."
        }
        // Even very low bitrates are well above 500 bytes a second.
        if !isPreview, durationSec > 0, fileSize < Int64(durationSec) * 500 {
            return "The downloaded file is shorter than the song."
        }
        return nil
    }

    /// The extension `AVPlayer` needs to recognise the file: from its first bytes, else from the
    /// content type, else from the names given.
    public static func fileExtension(
        header: Data,
        contentType: String?,
        suggestedFilename: String? = nil,
        urlExtension: String? = nil
    ) -> String {
        if let sniffed = sniff(header) { return sniffed }
        let type = contentType?.lowercased() ?? ""
        let byType: [(String, String)] = [
            ("mpeg", "mp3"), ("mp3", "mp3"), ("mp4", "m4a"), ("m4a", "m4a"), ("aac", "aac"),
            ("flac", "flac"), ("opus", "opus"), ("ogg", "ogg"), ("wav", "wav"), ("aiff", "aiff"),
        ]
        if let match = byType.first(where: { type.contains($0.0) }) { return match.1 }
        let suggested = suggestedFilename.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        if extensions.contains(suggested) { return suggested }
        let fromURL = urlExtension?.lowercased() ?? ""
        if extensions.contains(fromURL) { return fromURL }
        return "m4a"
    }

    private static func sniff(_ header: Data) -> String? {
        let bytes = [UInt8](header.prefix(64))
        guard bytes.count >= 12 else { return nil }
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        if text(0..<3) == "ID3" { return "mp3" }
        if text(0..<4) == "fLaC" { return "flac" }
        if text(0..<4) == "OggS" {
            return String(decoding: bytes, as: UTF8.self).contains("OpusHead") ? "opus" : "ogg"
        }
        if text(0..<4) == "RIFF" && text(8..<12) == "WAVE" { return "wav" }
        if text(0..<4) == "FORM" && text(8..<11) == "AIF" { return "aiff" }
        if text(0..<4) == "caff" { return "caf" }
        if text(4..<8) == "ftyp" { return "m4a" }
        if bytes[0] == 0xFF && (bytes[1] == 0xF1 || bytes[1] == 0xF9) { return "aac" }
        if bytes[0] == 0xFF && (bytes[1] == 0xFB || bytes[1] == 0xF3 || bytes[1] == 0xF2) { return "mp3" }
        return nil
    }
}
