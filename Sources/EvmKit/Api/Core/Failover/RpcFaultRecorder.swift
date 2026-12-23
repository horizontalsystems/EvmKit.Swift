import Foundation

/// Tells the caller of one request how the nodes failed, which the thrown error (the last node's) does not show.
/// The caller installs it as the task-local `current` and `RpcFailoverExecutor` fills it in, so the errors themselves stay
/// as they are for every other caller. It stays empty when the request is not sent through the executor.
final class RpcFaultRecorder: @unchecked Sendable {
    @TaskLocal static var current: RpcFaultRecorder?

    private let lock = NSLock()
    /// The latest fault of each node.
    private var kinds = [URL: NodeFaultKind]()
    private var _hasTimeout = false

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return kinds.isEmpty
    }

    /// Whether the latest fault of any node was something other than a rate limit.
    var hasOtherThanRateLimit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return kinds.values.contains { $0 != .rateLimited }
    }

    /// Whether any attempt timed out, even if the same node failed differently later.
    var hasTimeout: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _hasTimeout
    }

    func record(kind: NodeFaultKind, isTimeout: Bool, url: URL) {
        lock.lock()
        defer { lock.unlock() }
        kinds[url] = kind
        _hasTimeout = _hasTimeout || isTimeout
    }
}
