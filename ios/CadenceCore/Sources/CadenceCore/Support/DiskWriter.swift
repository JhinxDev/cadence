import Dispatch
import Foundation

/// Serial disk access so that encoding and writing never run on the main thread.
/// Reads go through the same queue, so a read always sees the writes made before it.
final class DiskWriter: Sendable {
    private let queue: DispatchQueue

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .utility)
    }

    /// Encodes and writes in the background. `produce` returns nil to skip the write.
    func write(to url: URL, _ produce: @escaping @Sendable () -> Data?) {
        queue.async {
            guard let data = produce() else { return }
            Self.save(data, to: url)
        }
    }

    /// Runs `work` in the background, in turn with the writes.
    func run(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    /// The same, for work whose answer the caller waits for without blocking.
    func perform<Answer: Sendable>(_ work: @escaping @Sendable () -> Answer) async -> Answer {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    @discardableResult
    static func save(_ data: Data, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    func read(_ url: URL) -> Data? {
        queue.sync { try? Data(contentsOf: url) }
    }

    func remove(_ url: URL) {
        queue.sync { try? FileManager.default.removeItem(at: url) }
    }

    /// Waits until every queued write has finished.
    func flush() {
        queue.sync {}
    }
}
