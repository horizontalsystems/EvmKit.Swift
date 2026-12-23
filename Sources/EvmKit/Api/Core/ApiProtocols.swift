import BigInt
import HsToolKit

public protocol IRpcApiProvider: AnyObject {
    var source: String { get }
    /// The recent health of each node, one line per node, for status output.
    var nodesStatus: [String] { get }
    func fetch<T>(rpc: JsonRpc<T>) async throws -> T
}

public extension IRpcApiProvider {
    var nodesStatus: [String] {
        []
    }
}

protocol IApiStorage {
    var lastBlockHeight: Int? { get throws }
    func save(lastBlockHeight: Int) throws

    var accountState: AccountState? { get throws }
    func save(accountState: AccountState) throws
}

public protocol IRpcSyncer: AnyObject {
    var delegate: IRpcSyncerDelegate? { get set }

    var source: String { get }
    /// The recent health of each node, one line per node, for status output.
    var nodesStatus: [String] { get }
    var state: SyncerState { get }

    func start()
    func stop()

    func fetch<T>(rpc: JsonRpc<T>) async throws -> T
}

public extension IRpcSyncer {
    var nodesStatus: [String] {
        []
    }
}

public protocol IRpcSyncerDelegate: AnyObject {
    func didUpdate(state: SyncerState)
    func didUpdate(lastBlockHeight: Int)
}

protocol IRpcWebSocket: AnyObject {
    var delegate: IRpcWebSocketDelegate? { get set }
    var source: String { get }

    func start()
    func stop()

    func send(rpc: JsonRpc<some Any>, rpcId: Int) throws
}

protocol IRpcWebSocketDelegate: AnyObject {
    func didUpdate(socketState: WebSocketState)
    func didReceive(rpcResponse: JsonRpcResponse)
    func didReceive(subscriptionResponse: RpcSubscriptionResponse)
}

public enum SyncerState {
    case preparing
    case ready
    case notReady(error: Error)
}

extension SyncerState: Equatable {
    public static func == (lhs: SyncerState, rhs: SyncerState) -> Bool {
        switch (lhs, rhs) {
        case (.preparing, .preparing): return true
        case (.ready, .ready): return true
        case let (.notReady(lhsError), .notReady(rhsError)): return "\(lhsError)" == "\(rhsError)"
        default: return false
        }
    }
}
