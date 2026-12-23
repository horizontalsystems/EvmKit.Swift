import BigInt
@testable import EvmKit
import Foundation
@testable import HsToolKit
import XCTest

final class RpcBlockchainAccountSyncTests: StorageTestCase {
    private let address = Address(raw: Data(repeating: 0x11, count: 20))
    private let nodeFault = NetworkManager.ResponseError(statusCode: 525, json: nil, rawData: nil)

    private func makeBlockchain(syncer: IRpcSyncer, delegate: RecordingDelegate, retryDelays: [TimeInterval] = [0, 0], retryTimeLimit: TimeInterval = 120) throws -> RpcBlockchain {
        let blockchain = try RpcBlockchain.instance(
            address: address,
            storage: ApiStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: "api"),
            syncer: syncer,
            transactionBuilder: TransactionBuilder(chain: .ethereum, address: address),
            accountSyncRetryDelays: retryDelays,
            accountSyncRetryTimeLimit: retryTimeLimit
        )
        blockchain.delegate = delegate
        return blockchain
    }

    func testNodeFaultIsRetriedAndEndsSynced() throws {
        let syncer = ScriptedRpcSyncer(rounds: [nodeFault, nil])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.synced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .synced])
        XCTAssertEqual(syncer.balanceRequests, 2)
    }

    func testNotSyncedAfterRetriesExhausted() throws {
        let syncer = ScriptedRpcSyncer(rounds: [nodeFault])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.notSynced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .notSynced(error: nodeFault)])
        XCTAssertEqual(syncer.balanceRequests, 3)
    }

    func testDeviceOfflineIsNotRetried() throws {
        let error = URLError(.notConnectedToInternet)
        let syncer = ScriptedRpcSyncer(rounds: [error, nil])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.notSynced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .notSynced(error: error)])
        XCTAssertEqual(syncer.balanceRequests, 1)
    }

    func testRateLimitIsNotRetried() throws {
        let error = NetworkManager.ResponseError(statusCode: 429, json: nil, rawData: nil)
        let syncer = ScriptedRpcSyncer(rounds: [error, nil])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.notSynced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .notSynced(error: error)])
        XCTAssertEqual(syncer.balanceRequests, 1)
    }

    func testMixedPoolFaultsAreRetriedWhenLastNodeIsRateLimited() throws {
        let node1 = try RpcNode(url: XCTUnwrap(URL(string: "https://node1.example")))
        let node2 = try RpcNode(url: XCTUnwrap(URL(string: "https://node2.example")))
        let transport = FakeTransport([
            node1.url: [.failure(nodeFault), .success(["jsonrpc": "2.0", "id": 1, "result": "0x7"])],
            node2.url: [.failure(NetworkManager.ResponseError(statusCode: 429, json: nil, rawData: nil))],
        ])
        let syncer = ExecutorRpcSyncer(executor: RpcFailoverExecutor(nodes: [node1, node2], transport: transport, health: RpcNodeHealth()))
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.synced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .synced])
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url, node1.url])
    }

    func testOnlyFirstRetryRunsAfterTimeLimit() throws {
        let syncer = ScriptedRpcSyncer(rounds: [nodeFault, nodeFault, nil])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate, retryTimeLimit: 0)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.notSynced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .notSynced(error: nodeFault)])
        XCTAssertEqual(syncer.balanceRequests, 2)
    }

    func testTimeoutIsNotRetriedAfterTimeLimit() throws {
        let error = URLError(.timedOut)
        let syncer = ScriptedRpcSyncer(rounds: [error, nil])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate, retryTimeLimit: 0)

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [delegate.notSynced], timeout: 5)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .notSynced(error: error)])
        XCTAssertEqual(syncer.balanceRequests, 1)
    }

    func testRefreshDuringRetrySupersedes() throws {
        let syncer = ScriptedRpcSyncer(rounds: [nodeFault, nil])
        let delegate = RecordingDelegate()
        let blockchain = try makeBlockchain(syncer: syncer, delegate: delegate, retryDelays: [60])

        withExtendedLifetime(blockchain) {
            blockchain.start()
            wait(for: [syncer.firstRoundRequested], timeout: 5)

            blockchain.refresh()
            wait(for: [delegate.synced], timeout: 5)

            // The superseded sync ends as soon as its wait is cancelled; give it time to report, which it must not do.
            delegate.notSynced.isInverted = true
            wait(for: [delegate.notSynced], timeout: 0.3)
        }

        XCTAssertEqual(delegate.states, [.syncing(progress: nil), .synced])
        XCTAssertEqual(syncer.balanceRequests, 2)
    }
}

/// Fails the balance and nonce requests of each round with the round's error, or answers them when it is `nil`; the last round repeats.
private final class ScriptedRpcSyncer: IRpcSyncer {
    weak var delegate: IRpcSyncerDelegate?
    let source = "scripted"
    let state: SyncerState = .ready
    let firstRoundRequested = XCTestExpectation(description: "Both requests of the first round")

    private let rounds: [Error?]
    private let lock = NSLock()
    private var _balanceRequests = 0
    private var _nonceRequests = 0

    var balanceRequests: Int {
        lock.lock()
        defer { lock.unlock() }
        return _balanceRequests
    }

    init(rounds: [Error?]) {
        self.rounds = rounds
        firstRoundRequested.expectedFulfillmentCount = 2
        firstRoundRequested.assertForOverFulfill = false
    }

    func start() {
        delegate?.didUpdate(state: .ready)
    }

    func stop() {}

    func fetch<T>(rpc: JsonRpc<T>) async throws -> T {
        switch rpc {
        case is GetBalanceJsonRpc:
            return try answer(BigUInt(7), error: nextError(\._balanceRequests))
        case is GetTransactionCountJsonRpc:
            return try answer(1, error: nextError(\._nonceRequests))
        default:
            return try answer(100, error: nil)
        }
    }

    private func nextError(_ counter: ReferenceWritableKeyPath<ScriptedRpcSyncer, Int>) -> Error? {
        defer { firstRoundRequested.fulfill() }

        lock.lock()
        defer { lock.unlock() }
        let round = self[keyPath: counter]
        self[keyPath: counter] += 1
        return rounds[min(round, rounds.count - 1)]
    }

    private func answer<T>(_ value: Any, error: Error?) throws -> T {
        if let error {
            throw error
        }

        return try XCTUnwrap(value as? T)
    }
}

/// Sends the balance request through a real executor and answers the others.
private final class ExecutorRpcSyncer: IRpcSyncer {
    weak var delegate: IRpcSyncerDelegate?
    let source = "executor"
    let state: SyncerState = .ready

    private let executor: RpcFailoverExecutor

    init(executor: RpcFailoverExecutor) {
        self.executor = executor
    }

    func start() {
        delegate?.didUpdate(state: .ready)
    }

    func stop() {}

    func fetch<T>(rpc: JsonRpc<T>) async throws -> T {
        if rpc is GetBalanceJsonRpc {
            return try await executor.execute(rpc: rpc, parameters: [:])
        }

        return try XCTUnwrap(1 as? T)
    }
}

private final class RecordingDelegate: IBlockchainDelegate {
    let synced = XCTestExpectation(description: "Synced")
    let notSynced = XCTestExpectation(description: "Not synced")

    private let lock = NSLock()
    private var _states = [SyncState]()

    var states: [SyncState] {
        lock.lock()
        defer { lock.unlock() }
        return _states
    }

    func onUpdate(syncState: SyncState) {
        lock.lock()
        _states.append(syncState)
        lock.unlock()

        switch syncState {
        case .synced: synced.fulfill()
        case .notSynced: notSynced.fulfill()
        case .syncing: ()
        }
    }

    func onUpdate(lastBlockHeight _: Int) {}
    func onUpdate(accountState _: AccountState) {}
}
