import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The one place requests leave the app, so tests can stand in for the network.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CadenceAPIError.connectionFailed("The server sent no HTTP response.")
        }
        return (data, http)
    }
}

/// An error answer from the server, with its machine-readable `code` when it sent one.
public struct ServerFailure: Equatable, Sendable {
    public let status: Int
    public let code: String?
    public let message: String

    public init(status: Int, code: String? = nil, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }
}

public enum CadenceAPIError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case unauthorized
    case server(ServerFailure)
    case decodingFailed
    case offline
    case timedOut
    case connectionFailed(String)
    case featureUnavailable(ServerFeature)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid server URL"
        case .unauthorized: return "Session expired or invalid credentials"
        case .server(let failure): return failure.message
        case .decodingFailed: return "The server sent an answer Cadence could not read"
        case .offline: return "You are offline"
        case .timedOut: return "The server took too long to answer"
        case .connectionFailed(let message): return message
        case .featureUnavailable: return "This server does not support that yet"
        }
    }

    /// The server's `code`, for example `track_unavailable`.
    public var code: String? {
        if case .server(let failure) = self { return failure.code }
        return nil
    }

    public var statusCode: Int? {
        if case .server(let failure) = self { return failure.status }
        if case .unauthorized = self { return 401 }
        return nil
    }

    /// Worth trying again later without any change.
    public var isTransient: Bool {
        switch self {
        case .offline, .timedOut, .connectionFailed: return true
        case .server(let failure): return failure.status >= 500 || failure.status == 408 || failure.status == 429
        default: return false
        }
    }

    static func from(_ error: Error) -> Error {
        if error is CancellationError || error is CadenceAPIError { return error }
        guard let urlError = error as? URLError else {
            return CadenceAPIError.connectionFailed(error.localizedDescription)
        }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return CadenceAPIError.offline
        case .timedOut:
            return CadenceAPIError.timedOut
        case .cancelled:
            return CancellationError()
        case .cannotFindHost, .dnsLookupFailed:
            return CadenceAPIError.connectionFailed("No server was found at that address. Check the spelling.")
        case .cannotConnectToHost:
            return CadenceAPIError.connectionFailed(
                "Nothing answered at that address. Check the port and that the server is running."
            )
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return CadenceAPIError.connectionFailed("The server's certificate could not be verified.")
        default:
            return CadenceAPIError.connectionFailed(urlError.localizedDescription)
        }
    }
}

public typealias SubsonicError = CadenceAPIError

/// Builds every URL with `URLComponents`, so that `&`, `+`, `#` and friends survive.
enum RequestBuilder {
    private static let pathAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:"
    )

    /// Percent-encodes one path segment (ids may contain `/`, `?` or spaces).
    static func pathSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? ""
    }

    /// `URLComponents` leaves `+` alone, but servers read it as a space.
    static func encodedQuery(_ items: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.queryItems = items
        return (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    /// `path` must already be percent-encoded and start with `/`.
    static func url(base: String, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard !base.isEmpty,
              var components = URLComponents(string: base),
              let host = components.host, !host.isEmpty else {
            throw CadenceAPIError.invalidURL
        }
        var prefix = components.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.percentEncodedPath = prefix + path
        if !query.isEmpty {
            components.percentEncodedQuery = encodedQuery(query)
        }
        guard let url = components.url else { throw CadenceAPIError.invalidURL }
        return url
    }
}

/// Where the signed-in account lives (the keychain in the app).
public protocol AccountStoring: Sendable {
    func loadAccount() -> UserAccount?
    func saveAccount(_ account: UserAccount)
    func clearAccount()
}

public final class MemoryAccountStore: AccountStoring {
    private let storage: Locked<UserAccount?>

    public init(_ account: UserAccount? = nil) {
        storage = Locked(account)
    }

    public func loadAccount() -> UserAccount? { storage.current }
    public func saveAccount(_ account: UserAccount) { storage.withValue { $0 = account } }
    public func clearAccount() { storage.withValue { $0 = nil } }
}

/// Remembers which tokens were replaced, so callers holding an old account value still work,
/// and makes sure parallel 401s log in only once.
final class TokenBroker: Sendable {
    private struct State {
        var replacements: [String: String] = [:]
        var inFlight: [String: Task<String, Error>] = [:]
    }

    private let state = Locked(State())

    func current(_ token: String?) -> String? {
        guard var token else { return nil }
        let replacements = state.current.replacements
        var seen: Set<String> = [token]
        while let next = replacements[token], seen.insert(next).inserted {
            token = next
        }
        return token
    }

    func refresh(stale: String, login: @escaping @Sendable () async throws -> String) async throws -> String {
        let task: Task<String, Error> = state.withValue { state in
            if let fresh = state.replacements[stale] {
                return Task { fresh }
            }
            if let running = state.inFlight[stale] { return running }
            let created = Task { try await login() }
            state.inFlight[stale] = created
            return created
        }
        do {
            let fresh = try await task.value
            state.withValue { state in
                if fresh != stale { state.replacements[stale] = fresh }
                state.inFlight[stale] = nil
            }
            return fresh
        } catch {
            state.withValue { $0.inFlight[stale] = nil }
            throw error
        }
    }

    func reset() {
        state.withValue { $0 = State() }
    }
}
