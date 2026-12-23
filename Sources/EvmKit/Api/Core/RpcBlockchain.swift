import BigInt
import Foundation
import HsExtensions
import HsToolKit

class RpcBlockchain {
    static let defaultAccountSyncRetryDelays: [TimeInterval] = [1, 3]
    /// Leaves room for a repeat after one node of a pool has used up `RpcFailoverExecutor.multiNodeTimeout`.
    static let defaultAccountSyncRetryTimeLimit: TimeInterval = 20

    weak var delegate: IBlockchainDelegate?

    private let address: Address
    private let storage: IApiStorage
    private let syncer: IRpcSyncer
    private let transactionBuilder: TransactionBuilder
    /// Seconds to wait before each repeat of an account sync that failed because of a node; at most as many repeats as delays.
    private let accountSyncRetryDelays: [TimeInterval]
    /// Seconds after the start of an account sync from which no repeat is made, see `fetchAccountState` for the exception.
    private let accountSyncRetryTimeLimit: TimeInterval
    private var logger: Logger?

    /// Guards every mutable property below. Never held across an `await` or while calling the delegate.
    private let queue = DispatchQueue(label: "io.horizontalsystems.evm_kit.rpc_blockchain", qos: .userInitiated)
    // Calls the delegate in the order in which the state changed. Work is added while `queue` is held, never the other way round.
    private let delegateQueue = DispatchQueue(label: "io.horizontalsystems.evm_kit.rpc_blockchain.delegate", qos: .userInitiated)
    private var tasks = Set<AnyTask>()
    private var _syncState: SyncState = .notSynced(error: Kit.SyncError.notStarted)
    private var lastBlockHeightHighWater: Int?
    private var accountSyncGeneration = 0
    private var accountSyncInFlight = false
    private var accountSyncTask: AnyTask?
    /// Set by `stop()`. Until the next `start()` or `refresh()` late callbacks and batches are ignored.
    private var isStopped = false

    var syncState: SyncState {
        queue.sync { _syncState }
    }

    init(
        address: Address, storage: IApiStorage, syncer: IRpcSyncer, transactionBuilder: TransactionBuilder,
        accountSyncRetryDelays: [TimeInterval] = defaultAccountSyncRetryDelays,
        accountSyncRetryTimeLimit: TimeInterval = defaultAccountSyncRetryTimeLimit,
        logger: Logger? = nil
    ) {
        self.address = address
        self.storage = storage
        self.syncer = syncer
        self.transactionBuilder = transactionBuilder
        self.accountSyncRetryDelays = accountSyncRetryDelays
        self.accountSyncRetryTimeLimit = accountSyncRetryTimeLimit
        self.logger = logger
    }

    private func set(syncState: SyncState) {
        queue.sync {
            guard !isStopped || syncState.notSynced else {
                return
            }

            _set(syncState: syncState)
        }
    }

    /// Must be called on `queue`.
    private func _set(syncState: SyncState) {
        guard _syncState != syncState else {
            return
        }

        _syncState = syncState

        delegateQueue.async { [weak self] in
            // The kit may have been stopped since; then only `.notSynced` is reported.
            guard let self, syncState.notSynced || !queue.sync(execute: { self.isStopped }) else {
                return
            }

            delegate?.onUpdate(syncState: syncState)
        }
    }

    private func syncLastBlockHeight() {
        queue.sync {
            guard !isStopped else {
                return
            }

            Task { [weak self, syncer] in
                let lastBlockHeight = try await syncer.fetch(rpc: BlockNumberJsonRpc())
                self?.onUpdate(lastBlockHeight: lastBlockHeight)
            }.store(in: &tasks)
        }
    }

    private func onUpdate(lastBlockHeight: Int) {
        // Overlapping requests can finish out of order; a lower height must not replace a newer one.
        queue.sync {
            guard !isStopped else {
                return
            }

            if let highWater = lastBlockHeightHighWater, lastBlockHeight < highWater {
                return
            }

            lastBlockHeightHighWater = lastBlockHeight

            do {
                try storage.save(lastBlockHeight: lastBlockHeight)
            } catch {
                logger?.storageError(error, context: "Save last block height")
            }

            delegateQueue.async { [weak self] in
                self?.delegate?.onUpdate(lastBlockHeight: lastBlockHeight)
            }
        }
    }

    /// Starts an account sync that supersedes any running one, or, with `onlyIfNotSynced`, starts one only when
    /// the state is `.notSynced` and none is running. Returns without starting when the condition is not met.
    private func startAccountSync(onlyIfNotSynced: Bool) {
        let start: (generation: Int, superseded: AnyTask?)? = queue.sync {
            guard !isStopped else {
                return nil
            }

            if onlyIfNotSynced {
                guard case .notSynced = _syncState, !accountSyncInFlight else {
                    return nil
                }
            }

            accountSyncGeneration += 1
            accountSyncInFlight = true
            let superseded = accountSyncTask
            accountSyncTask = nil
            return (generation: accountSyncGeneration, superseded: superseded)
        }

        guard let start else {
            return
        }

        start.superseded?.cancel()

        let generation = start.generation

        let task = Task { [weak self, syncer, address, accountSyncRetryDelays, accountSyncRetryTimeLimit] in
            let result: Result<AccountState, Error>

            do {
                result = try await .success(Self.fetchAccountState(
                    address: address, syncer: syncer, retryDelays: accountSyncRetryDelays, retryTimeLimit: accountSyncRetryTimeLimit
                ))
            } catch {
                result = .failure(error)
            }

            self?.finishAccountSync(generation: generation, result: result)
        }

        queue.sync {
            // The task may already have finished, or been superseded, before it is stored here.
            if generation == accountSyncGeneration {
                accountSyncTask = AnyTask(task)
            } else {
                task.cancel()
            }
        }
    }

    /// Repeats the requests after a node fault, waiting for the next of `retryDelays` each time, and throws the last error.
    /// Other errors are thrown at once: another try would give the same result, or the sync was cancelled.
    ///
    /// A repeat that would start `retryTimeLimit` seconds or more after the first request is not made, so slow nodes do not
    /// hold back the result for long. The first repeat is exempt: `systemUptime` keeps running while the app is suspended with
    /// the device awake, and that time must not take away the repeat meant for a suspended request. The exemption does not
    /// apply when a node timed out, as another round would probably wait for it again; then the repeat is made only within
    /// the limit.
    private static func fetchAccountState(address: Address, syncer: IRpcSyncer, retryDelays: [TimeInterval], retryTimeLimit: TimeInterval) async throws -> AccountState {
        let startTime = ProcessInfo.processInfo.systemUptime
        var retries = 0

        while true {
            do {
                async let balance = try fetch(rpc: GetBalanceJsonRpc(address: address, defaultBlockParameter: .latest), syncer: syncer)
                async let nonce = try fetch(rpc: GetTransactionCountJsonRpc(address: address, defaultBlockParameter: .latest), syncer: syncer)

                return try await AccountState(balance: balance, nonce: nonce)
            } catch let failure as AccountRequestFailure {
                guard failure.isRetryable, retries < retryDelays.count else {
                    throw failure.error
                }

                let delay = retryDelays[retries]
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime

                guard (retries == 0 && !failure.isTimeout) || elapsed + delay < retryTimeLimit else {
                    throw failure.error
                }

                retries += 1
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    /// Throws only `AccountRequestFailure`, which `fetchAccountState` unwraps.
    private static func fetch<T>(rpc: JsonRpc<T>, syncer: IRpcSyncer) async throws -> T {
        let recorder = RpcFaultRecorder()

        do {
            return try await RpcFaultRecorder.$current.withValue(recorder) {
                try await syncer.fetch(rpc: rpc)
            }
        } catch {
            throw AccountRequestFailure(
                error: error,
                isRetryable: isRetryable(error: error, recorder: recorder),
                isTimeout: recorder.isEmpty ? RpcErrorClassifier.isTimeout(error) : recorder.hasTimeout
            )
        }
    }

    /// Nodes that are all limiting would only be limited again. When another node of the pool failed for a different reason,
    /// that node is worth another try even if the error thrown is the rate limit of the last one.
    private static func isRetryable(error: Error, recorder: RpcFaultRecorder) -> Bool {
        guard case let .nodeFault(kind) = RpcErrorClassifier.classify(error) else {
            return false
        }

        return kind != .rateLimited || recorder.hasOtherThanRateLimit
    }

    private func cancelSync(stop: Bool) {
        let cancelled: (tasks: Set<AnyTask>, accountSyncTask: AnyTask?) = queue.sync {
            if stop {
                isStopped = true
            }

            let cancelled = (tasks: tasks, accountSyncTask: accountSyncTask)
            tasks = Set()
            accountSyncTask = nil
            accountSyncInFlight = false
            accountSyncGeneration += 1
            return cancelled
        }

        cancelled.tasks.forEach { $0.cancel() }
        cancelled.accountSyncTask?.cancel()
    }

    private func finishAccountSync(generation: Int, result: Result<AccountState, Error>) {
        let newSyncState: SyncState
        var accountState: AccountState?

        switch result {
        case let .success(state):
            accountState = state
            newSyncState = .synced
        case let .failure(error):
            if let webSocketError = error as? WebSocketStateError {
                switch webSocketError {
                case .connecting:
                    newSyncState = .syncing(progress: nil)
                case .couldNotConnect:
                    newSyncState = .notSynced(error: webSocketError)
                }
            } else {
                newSyncState = .notSynced(error: error)
            }
        }

        // A superseded sync (after `refresh()`, a newer sync or a `.notReady` reset) must not apply its result.
        queue.sync {
            guard generation == accountSyncGeneration else {
                return
            }

            accountSyncInFlight = false
            accountSyncTask = nil

            if let accountState {
                do {
                    try storage.save(accountState: accountState)
                } catch {
                    logger?.storageError(error, context: "Save account state")
                }

                delegateQueue.async { [weak self] in
                    self?.delegate?.onUpdate(accountState: accountState)
                }
            }

            _set(syncState: newSyncState)
        }
    }
}

extension RpcBlockchain {
    private struct AccountRequestFailure: Error {
        let error: Error
        let isRetryable: Bool
        let isTimeout: Bool
    }
}

extension RpcBlockchain: IRpcSyncerDelegate {
    func didUpdate(state: SyncerState) {
        switch state {
        case .preparing:
            set(syncState: .syncing(progress: nil))
        case .ready:
            set(syncState: .syncing(progress: nil))
            syncAccountState()
            syncLastBlockHeight()
        case let .notReady(error):
            cancelSync(stop: false)
            set(syncState: .notSynced(error: error))
        }
    }

    func didUpdate(lastBlockHeight: Int) {
        onUpdate(lastBlockHeight: lastBlockHeight)

        // A node has answered again; recover from a failed account sync without waiting for a manual refresh.
        startAccountSync(onlyIfNotSynced: true)
    }
}

extension RpcBlockchain: IBlockchain, INonceProvider {
    var source: String {
        "RPC \(syncer.source)"
    }

    var nodesStatus: [String] {
        syncer.nodesStatus
    }

    func start() {
        queue.sync { isStopped = false }

        set(syncState: .syncing(progress: nil))
        syncer.start()
    }

    func stop() {
        cancelSync(stop: true)
        syncer.stop()

        // Not left to the syncer, whose last callback may have been overtaken by an earlier one.
        set(syncState: .notSynced(error: Kit.SyncError.notStarted))
    }

    func refresh() {
        // `refresh()` also starts a stopped syncer, see `.notReady` below.
        queue.sync { isStopped = false }

        switch syncer.state {
        case .preparing:
            ()
        case .ready:
            syncAccountState()
            syncLastBlockHeight()
        case .notReady:
            syncer.start()
        }
    }

    func syncAccountState() {
        startAccountSync(onlyIfNotSynced: false)
    }

    var lastBlockHeight: Int? {
        get throws {
            try storage.lastBlockHeight
        }
    }

    var accountState: AccountState? {
        get throws {
            try storage.accountState
        }
    }

    func nonce(defaultBlockParameter: DefaultBlockParameter) async throws -> Int {
        try await syncer.fetch(rpc: GetTransactionCountJsonRpc(address: address, defaultBlockParameter: defaultBlockParameter))
    }

    func send(rawTransaction: RawTransaction, signature: Signature) async throws -> Transaction {
        let encoded = transactionBuilder.encode(rawTransaction: rawTransaction, signature: signature)

        _ = try await syncer.fetch(rpc: SendRawTransactionJsonRpc(signedTransaction: encoded))

        return transactionBuilder.transaction(rawTransaction: rawTransaction, signature: signature)
    }

    func transactionReceipt(transactionHash: Data) async throws -> RpcTransactionReceipt {
        try await syncer.fetch(rpc: GetTransactionReceiptJsonRpc(transactionHash: transactionHash))
    }

    func transaction(transactionHash: Data) async throws -> RpcTransaction {
        try await syncer.fetch(rpc: GetTransactionByHashJsonRpc(transactionHash: transactionHash))
    }

    func getStorageAt(contractAddress: Address, positionData: Data, defaultBlockParameter: DefaultBlockParameter) async throws -> Data {
        try await syncer.fetch(rpc: GetStorageAtJsonRpc(contractAddress: contractAddress, positionData: positionData, defaultBlockParameter: defaultBlockParameter))
    }

    func call(contractAddress: Address, data: Data, defaultBlockParameter: DefaultBlockParameter) async throws -> Data {
        try await syncer.fetch(rpc: Self.callRpc(contractAddress: contractAddress, data: data, defaultBlockParameter: defaultBlockParameter))
    }

    func estimateGas(to: Address?, amount: BigUInt?, gasLimit: Int?, gasPrice: GasPrice?, data: Data?) async throws -> Int {
        try await syncer.fetch(rpc: EstimateGasJsonRpc(from: address, to: to, amount: amount, gasLimit: gasLimit, gasPrice: gasPrice, data: data))
    }

    func getBlock(blockNumber: Int) async throws -> RpcBlock {
        try await syncer.fetch(rpc: GetBlockByNumberJsonRpc(number: blockNumber))
    }

    func fetch<T>(rpcRequest: JsonRpc<T>) async throws -> T {
        try await syncer.fetch(rpc: rpcRequest)
    }
}

extension RpcBlockchain {
    static func callRpc(contractAddress: Address, data: Data, defaultBlockParameter: DefaultBlockParameter) -> JsonRpc<Data> {
        CallJsonRpc(contractAddress: contractAddress, data: data, defaultBlockParameter: defaultBlockParameter)
    }

    static func getTransactionReceiptRpc(hash: Data) -> JsonRpc<RpcTransactionReceipt> {
        GetTransactionReceiptJsonRpc(transactionHash: hash)
    }
}

extension RpcBlockchain {
    static func instance(
        address: Address, storage: IApiStorage, syncer: IRpcSyncer, transactionBuilder: TransactionBuilder,
        accountSyncRetryDelays: [TimeInterval] = defaultAccountSyncRetryDelays,
        accountSyncRetryTimeLimit: TimeInterval = defaultAccountSyncRetryTimeLimit,
        logger: Logger? = nil
    ) -> RpcBlockchain {
        let blockchain = RpcBlockchain(
            address: address, storage: storage, syncer: syncer, transactionBuilder: transactionBuilder,
            accountSyncRetryDelays: accountSyncRetryDelays, accountSyncRetryTimeLimit: accountSyncRetryTimeLimit, logger: logger
        )
        syncer.delegate = blockchain
        return blockchain
    }

    static func estimateGas(networkManager: NetworkManager, rpcSource: RpcSource, from: Address, to: Address?, amount: BigUInt?, gasLimit: Int, gasPrice: GasPrice, data: Data?) async throws -> Int {
        let provider = try NodeApiProvider.instance(networkManager: networkManager, rpcSource: rpcSource)
        let rpcRequest = EstimateGasJsonRpc(from: from, to: to, amount: amount, gasLimit: gasLimit, gasPrice: gasPrice, data: data)
        return try await provider.fetch(rpc: rpcRequest)
    }

    static func call<T>(networkManager: NetworkManager, rpcSource: RpcSource, rpcRequest: JsonRpc<T>) async throws -> T {
        let provider = try NodeApiProvider.instance(networkManager: networkManager, rpcSource: rpcSource)
        return try await provider.fetch(rpc: rpcRequest)
    }
}
