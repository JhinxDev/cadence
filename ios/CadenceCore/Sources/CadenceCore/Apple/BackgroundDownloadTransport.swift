#if canImport(Darwin)
import Foundation

/// Downloads that carry on while the app is suspended.
///
/// The app delegate must pass `application(_:handleEventsForBackgroundURLSession:completionHandler:)`
/// on to `handleEvents(identifier:completionHandler:)`, or iOS cannot wake the app correctly.
public final class BackgroundDownloadTransport: NSObject, DownloadTransport, URLSessionDownloadDelegate, @unchecked Sendable {
    public static let identifier = "dev.jhinx.cadence.downloads"
    /// iOS allows one session per identifier in a process.
    public static let shared = BackgroundDownloadTransport()

    private struct State {
        var handler: (@Sendable (DownloadEvent) -> Void)?
        var waiting: [DownloadEvent] = []
        var tasks: [String: URLSessionDownloadTask] = [:]
        var waitForStores: (@Sendable () async -> Void)?
    }

    private let state = Locked(State())
    // Set once in `init`, before anything can read it.
    private var session: URLSession!
    @MainActor private var completion: (() -> Void)?

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func setEventHandler(_ handler: @escaping @Sendable (DownloadEvent) -> Void) {
        let waiting = state.withValue { state in
            state.handler = handler
            let waiting = state.waiting
            state.waiting = []
            return waiting
        }
        for event in waiting { handler(event) }
    }

    public func setStoreWaiter(_ wait: @escaping @Sendable () async -> Void) {
        state.withValue { $0.waitForStores = wait }
    }

    public func start(id: String, request: URLRequest) {
        let task = state.withValue { state in
            let task = session.downloadTask(with: request)
            task.taskDescription = id
            state.tasks[id] = task
            return task
        }
        task.resume()
    }

    public func cancel(id: String) {
        let known = state.withValue { $0.tasks.removeValue(forKey: id) }
        known?.cancel()
        // Tasks left over from an earlier launch are only known to the session.
        session.getAllTasks { [state] tasks in
            let current = state.current.tasks[id]?.taskIdentifier
            for task in tasks where task.taskDescription == id && task.taskIdentifier != current {
                task.cancel()
            }
        }
    }

    public func activeIds() async -> [String] {
        await session.allTasks
            .filter { $0.state == .running || $0.state == .suspended }
            .compactMap(\.taskDescription)
    }

    @MainActor
    public func handleEvents(identifier: String, completionHandler: @escaping () -> Void) -> Bool {
        guard identifier == Self.identifier else { return false }
        completion = completionHandler
        return true
    }

    private func send(_ event: DownloadEvent) {
        let handler = state.withValue { state in
            if state.handler == nil { state.waiting.append(event) }
            return state.handler
        }
        handler?(event)
    }

    // MARK: - URLSessionDownloadDelegate

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        // Progress is worthless once the app has no screen, so it is never kept.
        state.current.handler?(.progress(id: id, received: totalBytesWritten, expected: expected))
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = downloadTask.taskDescription else { return }
        // The file is deleted when this method returns, so move it now.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("cadence-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
        } catch {
            send(.failed(id: id, message: "The song could not be saved.", transient: true))
            return
        }
        let response = downloadTask.response as? HTTPURLResponse
        let length = response?.expectedContentLength ?? -1
        send(.finished(
            id: id,
            file: kept,
            statusCode: response?.statusCode ?? 0,
            contentType: response?.value(forHTTPHeaderField: "Content-Type"),
            expectedBytes: length > 0 && response?.statusCode == 200 ? length : nil
        ))
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        state.withValue { state in
            if state.tasks[id]?.taskIdentifier == task.taskIdentifier { state.tasks[id] = nil }
        }
        // A cancelled task was stopped on purpose, or will be found missing on the next open.
        guard let error, (error as? URLError)?.code != .cancelled else { return }
        send(.failed(id: id, message: error.localizedDescription, transient: true))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            // iOS may suspend the app right after the completion handler.
            await self.state.current.waitForStores?()
            let completion = self.completion
            self.completion = nil
            completion?()
        }
    }
}
#endif
