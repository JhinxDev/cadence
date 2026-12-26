import Foundation

/// Why a stream did not play, read from what the server actually answers.
public enum StreamProblem: Equatable, Sendable {
    case unauthorized
    /// The server says this track cannot be played. Skip it.
    case trackUnavailable(String)
    /// The server or its library is not answering. Keep the queue and retry.
    case serverUnavailable(String)
    /// The server answers, but could not get this song from where it comes from.
    case sourceFailed(String)
    case offline
    /// The server serves audio; the player failed for another reason.
    case playable

    public static func classify(status: Int, contentType: String?, body: Data) -> StreamProblem {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let detail = (json?["detail"] as? String) ?? "This track can't be played right now."
        let code = json?["code"] as? String

        switch status {
        case 401, 403:
            return .unauthorized
        case 404, 410, 415, 416:
            return .trackUnavailable(detail)
        case 500:
            return .trackUnavailable(detail)
        // The server's own words; a proxy in front of a stopped server sends no `detail`.
        case 502 where json?["detail"] != nil && code != "library_offline":
            return .sourceFailed(detail)
        case 408, 429, 502...599:
            return .serverUnavailable(code == "library_offline" ? "Your music library is offline." : detail)
        case 200, 206:
            let type = contentType?.lowercased() ?? ""
            guard type.contains("json") || type.contains("xml") || type.contains("html") else { return .playable }
            // Subsonic reports failures with status 200 and a JSON or XML body.
            let envelope = json?["subsonic-response"] as? [String: Any]
            let error = envelope?["error"] as? [String: Any]
            let errorCode = error?["code"] as? Int
            if errorCode == 40 || errorCode == 41 { return .unauthorized }
            if let text = String(data: body, encoding: .utf8),
               text.contains("code=\"40\"") || text.contains("code=\"41\"") {
                return .unauthorized
            }
            return .trackUnavailable((error?["message"] as? String) ?? detail)
        default:
            return .trackUnavailable(detail)
        }
    }
}
