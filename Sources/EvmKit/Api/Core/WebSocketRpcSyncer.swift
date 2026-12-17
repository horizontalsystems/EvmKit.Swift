import BigInt
import Foundation
import HsToolKit

class WebSocketRpcSyncer {
    struct RpcHandler {
        let onSuccess: (JsonRpcResponse) -> Void
        let onError: (Error) -> Void
    }

    typealias SubscriptionHandler = (RpcSubscriptionResponse) -> Void

    weak var delegate: IRpcSyncerDelegate?

    private let rpcSocket: IRpcWebSocket
    private var logger: Logger?

    private var currentRpcId = 0
    private var rpcHandlers = [Int: RpcHandler]()
    private var subscriptionHandlers = [String: SubscriptionHandler]()

    private let queue = DispatchQueue(label: "io.horizontal-systems.ethereum-kit.web-socket-rpc-syncer", qos: .userInitiated)

    // Guards `_state` only. Not `queue`, which `send` blocks on and which the delegate may reach. Never held while calling the delegate.
    private let stateLock = NSLock()
    private var _state: SyncerState = .notReady(error: Kit.SyncError.notStarted)

    var state: SyncerState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    private init(rpcSocket: IRpcWebSocket, logger: Logger? = nil) {
        self.rpcSocket = rpcSocket
        self.logger = logger
    }

    private func set(state newState: SyncerState) {
        stateLock.lock()
        let changed = _state != newState
        _state = newState
        stateLock.unlock()

        if changed {
            delegate?.didUpdate(state: newState)
        }
    }

    /// Applies a state reported by the socket, unless the syncer is stopped. Checked together with the write, so a
    /// concurrent `stop()` is not overwritten. Returns whether the state was accepted.
    @discardableResult private func setUnlessStopped(state newState: SyncerState) -> Bool {
        stateLock.lock()
        guard !Self.isStopped(state: _state) else {
            stateLock.unlock()
            return false
        }
        let changed = _state != newState
        _state = newState
        stateLock.unlock()

        if changed {
            delegate?.didUpdate(state: newState)
        }

        return true
    }

    private static func isStopped(state: SyncerState) -> Bool {
        if case let .notReady(error) = state, let syncError = error as? Kit.SyncError, syncError == .notStarted {
            return true
        }

        return false
    }

    private var nextRpcId: Int {
        currentRpcId += 1
        return currentRpcId
    }

    private func _send(rpc: JsonRpc<some Any>, handler: RpcHandler) throws -> Int {
        let rpcId = nextRpcId

        try rpcSocket.send(rpc: rpc, rpcId: rpcId)

        rpcHandlers[rpcId] = handler

        return rpcId
    }

    /// Fails every request in flight exactly once. Holds `self`, so the callers are resumed even if the syncer is released.
    private func failRequests(error: Error) {
        queue.async {
            let handlers = self.rpcHandlers.values
            self.rpcHandlers = [:]
            self.subscriptionHandlers = [:]

            handlers.forEach { $0.onError(error) }
        }
    }

    private func cancel(rpcId: Int) {
        queue.async {
            let handler = self.rpcHandlers.removeValue(forKey: rpcId)
            handler?.onError(NetworkManager.TaskError())
        }
    }

    func send<T>(rpc: JsonRpc<T>, onSuccess: @escaping (T) -> Void, onError: @escaping (Error) -> Void) -> Int? {
        queue.sync {
            do {
                return try _send(
                    rpc: rpc,
                    handler: RpcHandler(
                        onSuccess: { response in
                            do {
                                try onSuccess(rpc.parse(response: response))
                            } catch {
                                onError(error)
                            }
                        },
                        onError: onError
                    )
                )
            } catch {
                onError(error)
                return nil
            }
        }
    }

    func subscribe<T>(subscription: RpcSubscription<T>, onSuccess: @escaping () -> Void, onError: @escaping (Error) -> Void, successHandler: @escaping (T) -> Void, errorHandler: @escaping (Error) -> Void) {
        _ = send(
            rpc: SubscribeJsonRpc(params: subscription.params),
            onSuccess: { [weak self] subscriptionId in
                self?.subscriptionHandlers[subscriptionId] = { response in
                    do {
                        try successHandler(subscription.parse(result: response.params.result))
                    } catch {
                        errorHandler(error)
                    }
                }
                onSuccess()
            },
            onError: onError
        )
    }

    private func subscribeToNewHeads() {
        subscribe(
            subscription: NewHeadsRpcSubscription(),
            onSuccess: {},
            onError: { _ in
//                    self?.onFailSync(error: error)
            },
            successHandler: { [weak self] header in
                self?.delegate?.didUpdate(lastBlockHeight: header.number)
            },
            errorHandler: { [weak self] error in
                self?.logger?.error("NewHeads Handle Failed: \(error)")
            }
        )
    }
}

extension WebSocketRpcSyncer: IRpcWebSocketDelegate {
    func didUpdate(socketState: WebSocketState) {
        guard !Self.isStopped(state: state) else {
            // do not react to web socket state if syncer was stopped
            return
        }

        switch socketState {
        case .connecting:
            setUnlessStopped(state: .preparing)
        case .connected:
            if setUnlessStopped(state: .ready) {
                subscribeToNewHeads()
            }
        case let .disconnected(error):
            failRequests(error: error)
            setUnlessStopped(state: .notReady(error: error))
        }
    }

    func didReceive(rpcResponse: JsonRpcResponse) {
        queue.async { [weak self] in
            let handler = self?.rpcHandlers.removeValue(forKey: rpcResponse.id)
            handler?.onSuccess(rpcResponse)
        }
    }

    func didReceive(subscriptionResponse: RpcSubscriptionResponse) {
        queue.async { [weak self] in
            self?.subscriptionHandlers[subscriptionResponse.params.subscriptionId]?(subscriptionResponse)
        }
    }
}

extension WebSocketRpcSyncer: IRpcSyncer {
    var source: String {
        "WebSocket \(rpcSocket.source)"
    }

    func start() {
        set(state: .preparing)

        rpcSocket.start()
    }

    func stop() {
        set(state: .notReady(error: Kit.SyncError.notStarted))

        rpcSocket.stop()

        // The socket reports its disconnection later, when this syncer ignores it. Requests sent from now on fail at once,
        // so this is the last cleanup needed.
        failRequests(error: Kit.SyncError.notStarted)
    }

    func fetch<T>(rpc: JsonRpc<T>) async throws -> T {
        try Task.checkCancellation()

        let request = CancellableRequest()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let rpcId = send(
                    rpc: rpc,
                    onSuccess: { value in
                        continuation.resume(returning: value)
                    },
                    onError: { error in
                        continuation.resume(throwing: error)
                    }
                )

                // Nil when sending failed, then `onError` has been called. The cancellation may have come before the id was known.
                if let rpcId, request.isCancelled(settingRpcId: rpcId) {
                    cancel(rpcId: rpcId)
                }
            }
        } onCancel: {
            if let rpcId = request.cancel() {
                cancel(rpcId: rpcId)
            }
        }
    }
}

extension WebSocketRpcSyncer {
    static func instance(socket: IWebSocket, logger: Logger? = nil) -> WebSocketRpcSyncer {
        let rpcSocket = RpcWebSocket(socket: socket, logger: logger)
        socket.delegate = rpcSocket

        let syncer = WebSocketRpcSyncer(rpcSocket: rpcSocket, logger: logger)
        rpcSocket.delegate = syncer

        return syncer
    }
}

extension WebSocketRpcSyncer {
    /// The id of a sent request and whether its task was cancelled, whichever comes first.
    private final class CancellableRequest {
        private let lock = NSLock()
        private var rpcId: Int?
        private var isCancelled = false

        func isCancelled(settingRpcId rpcId: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }

            self.rpcId = rpcId
            return isCancelled
        }

        /// Returns the id if the request has been sent.
        func cancel() -> Int? {
            lock.lock()
            defer { lock.unlock() }

            isCancelled = true
            return rpcId
        }
    }
}
