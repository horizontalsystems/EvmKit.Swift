import Foundation

enum NodeFaultKind: Equatable {
    /// The node provably did not process the request (connection refused, DNS failure, 4xx).
    case notDelivered
    /// The node may or may not have processed the request (timeout, 5xx, broken response).
    case ambiguous
    /// The node refused the request because of a rate limit or a quota.
    case rateLimited
}

enum RpcFailureClass: Equatable {
    /// The caller cancelled the request; nobody is penalised.
    case cancelled
    /// The device has no connection; nobody is penalised.
    case deviceOffline
    /// A legitimate answer to a bad request (e.g. "execution reverted"); another node would answer the same.
    case requestError
    /// The node does not provide the requested method; another node may.
    case unsupported
    /// A well-formed JSON-RPC error outside the known lists, for a re-sendable request. It is genuine only if another
    /// node gives the same code and message; if another node answers instead, the node that returned it is at fault.
    case unrecognizedError(code: Int, message: String)
    case nodeFault(NodeFaultKind)
}
