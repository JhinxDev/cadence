#if canImport(Network)
import Foundation
import Network

/// Feeds `NetworkStatusCenter` from `NWPathMonitor`.
public final class NetworkPathWatcher: Sendable {
    private let monitor = NWPathMonitor()

    @MainActor
    public init(center: NetworkStatusCenter) {
        monitor.pathUpdateHandler = { path in
            let status = NetworkStatus(isOnline: path.status == .satisfied, isExpensive: path.isExpensive)
            Task { @MainActor in center.update(status) }
        }
        monitor.start(queue: DispatchQueue(label: "dev.jhinx.cadence.network"))
    }

    deinit {
        monitor.cancel()
    }
}
#endif
