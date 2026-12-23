import Foundation

protocol IRpcTransport {
    func send(node: RpcNode, parameters: [String: Any], timeout: TimeInterval?) async throws -> Any
}

/// A broadcast request that can tell its own result when a node replies that it already has the transaction.
protocol IBroadcastJsonRpc {
    var alreadyBroadcastResult: Any { get }
}

/// Sends one JSON-RPC request to the nodes of a provider, moving to the next node on a node fault.
struct RpcFailoverExecutor {
    static let multiNodeTimeout: TimeInterval = 15
    static let singleNodeAttempts = 3

    private let nodes: [RpcNode]
    private let transport: IRpcTransport
    private let health: RpcNodeHealth

    init(nodes: [RpcNode], transport: IRpcTransport, health: RpcNodeHealth = .shared) {
        self.nodes = nodes
        self.transport = transport
        self.health = health
    }

    /// The recent health of each node, one line per node in declared order.
    var nodesStatus: [String] {
        health.status(nodes)
    }

    func execute<T>(rpc: JsonRpc<T>, parameters: [String: Any]) async throws -> T {
        guard !nodes.isEmpty else {
            throw NodeApiProvider.RequestError.invalidProviderIndex
        }

        let order = health.ordered(nodes)
        let attempts = nodes.count == 1 ? Self.singleNodeAttempts : nodes.count
        // A single node keeps the network manager's own timeout; in a pool a hanging node must not hold the request for long.
        let timeout: TimeInterval? = nodes.count > 1 ? Self.multiNodeTimeout : nil
        var lastError: Error = NodeApiProvider.RequestError.invalidProviderIndex
        // Unrecognised JSON-RPC errors not yet confirmed by another node, in the order they were returned.
        var unconfirmedErrors = [UnrecognizedError]()
        // The first rejection of a broadcast that came with a rate-limit status. It is thrown only at the end, when the other
        // attempts were provably undelivered, rate limited or answered that the method is not supported. An ambiguous failure
        // is thrown as itself: that node may have taken the transaction, which a rejection would hide.
        var rejection: Error?
        // Nodes that were already sent this request again after an interrupted connection.
        var resentUrls = Set<URL>()

        for attempt in 0 ..< attempts {
            let node = order[attempt % order.count]

            try Task.checkCancellation()

            do {
                let result: T

                do {
                    result = try await send(rpc: rpc, parameters: parameters, node: node, timeout: timeout)
                } catch where rpc.isSafeToResend && !resentUrls.contains(node.url) && RpcErrorClassifier.isConnectionInterrupted(error) {
                    try Task.checkCancellation()

                    // The connection was dropped, typically by app suspension, which says nothing about the node: it is asked
                    // once more over a new connection, without a health report and without using up an attempt.
                    resentUrls.insert(node.url)
                    result = try await send(rpc: rpc, parameters: parameters, node: node, timeout: timeout)
                }

                // Another node answered, so the nodes that returned an unrecognised error were wrong. An answer from a
                // user-added node is not trusted enough to blame a predefined node.
                for unconfirmed in unconfirmedErrors where unconfirmed.node.isUserAdded || !node.isUserAdded {
                    health.reportFailure(url: unconfirmed.node.url, rateLimited: false, error: unconfirmed.error)
                }

                health.reportSuccess(url: node.url)
                return result
            } catch {
                // A cancelled task can surface as a broken response; it says nothing about the node.
                if Task.isCancelled {
                    throw CancellationError()
                }

                // A broadcast is only re-sent after the earlier node provably did not take it; a later node replying that the
                // transaction is already in its mempool means the broadcast went through.
                if !rpc.isSafeToResend, attempt > 0, RpcErrorClassifier.isAlreadyBroadcast(error),
                   let result = (rpc as? IBroadcastJsonRpc)?.alreadyBroadcastResult as? T
                {
                    return result
                }

                switch RpcErrorClassifier.classify(error, isSafeToResend: rpc.isSafeToResend) {
                case .cancelled, .deviceOffline:
                    throw error
                case .requestError:
                    // The request itself is at fault. The node's health is left as it is, so error replies cannot clear a cooldown.
                    throw error
                case .unsupported:
                    lastError = error
                case let .unrecognizedError(code, message):
                    let unrecognized = UnrecognizedError(node: node, error: error, code: code, message: message)

                    // The same reply from two nodes is a genuine answer to the request; nobody is penalised.
                    if let match = unconfirmedErrors.first(where: { $0.matches(unrecognized) }) {
                        throw match.error
                    }

                    // A single node cannot be checked against another one.
                    if nodes.count == 1 {
                        throw error
                    }

                    unconfirmedErrors.append(unrecognized)
                case let .nodeFault(kind):
                    health.reportFailure(url: node.url, rateLimited: kind == .rateLimited, error: error)
                    RpcFaultRecorder.current?.record(kind: kind, isTimeout: RpcErrorClassifier.isTimeout(error), url: node.url)

                    if !rpc.isSafeToResend, rejection == nil, RpcErrorClassifier.isRejectionBehindRateLimit(error) {
                        rejection = error
                    }

                    // The node may have processed a request that must not be repeated (e.g. a broadcast transaction).
                    if !rpc.isSafeToResend, kind == .ambiguous {
                        throw error
                    }

                    // Repeating at once to the only node that is limiting would only be limited again; the caller retries later.
                    // A broadcast (not safe to resend) is exempt and keeps all its attempts: nothing retries a user's send
                    // later, and a rate-limited reply means the node did not take the transaction, so repeating it is safe.
                    if nodes.count == 1, kind == .rateLimited, rpc.isSafeToResend {
                        throw error
                    }

                    lastError = error
                }
            }
        }

        // No other node confirmed or contradicted the unrecognised error, so it is thrown without blaming its node.
        if let first = unconfirmedErrors.first {
            throw first.error
        }

        throw rejection ?? lastError
    }

    private func send<T>(rpc: JsonRpc<T>, parameters: [String: Any], node: RpcNode, timeout: TimeInterval?) async throws -> T {
        let json = try await transport.send(node: node, parameters: parameters, timeout: timeout)

        guard let rpcResponse = JsonRpcResponse.response(jsonObject: json) else {
            throw NodeApiProvider.RequestError.invalidResponse(jsonObject: json)
        }

        return try rpc.parse(response: rpcResponse)
    }
}

extension RpcFailoverExecutor {
    private struct UnrecognizedError {
        let node: RpcNode
        let error: Error
        let code: Int
        let message: String

        func matches(_ other: UnrecognizedError) -> Bool {
            code == other.code && Self.normalized(message) == Self.normalized(other.message)
        }

        /// Lowercased, with hex values and then digit runs replaced by placeholders and whitespace collapsed, so replies
        /// that differ only in an amount, address or hash still match.
        private static func normalized(_ message: String) -> String {
            message
                .lowercased()
                .replacingOccurrences(of: "0x[0-9a-f]+", with: "<hex>", options: .regularExpression)
                .replacingOccurrences(of: "[0-9]+", with: "<num>", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
