import BigInt
import Combine
import Foundation
import HsExtensions
import HsToolKit

protocol ITransactionSyncHandler: AnyObject {
    @discardableResult func handle(transactions: [Transaction], initial: Bool) throws -> [FullTransaction]
}

extension TransactionManager: ITransactionSyncHandler {}

class TransactionSyncManager {
    /// The first new block after a direct sync does not start another sync when it is reported this soon after one finished.
    private static let newBlockSyncSkipInterval: TimeInterval = 5

    private let syncHandler: ITransactionSyncHandler
    private let logger: Logger?
    /// A monotonic clock that keeps counting while the device sleeps, so neither changes of the wall clock nor a sleep
    /// move the skip window.
    private let now: () -> TimeInterval
    /// The running sync, nil when there is none. The task holds this object until it finishes, so a fetched batch is saved
    /// even if the kit is released meanwhile.
    private var syncTask: AnyTask?
    private var lastSyncFinishTime: TimeInterval?
    /// Set by a direct sync (start or refresh), which is requested together with the block height; cleared by the first
    /// new block after it. Syncs on later blocks are never skipped.
    private var directSyncAwaitsNewBlock = false

    /// Identifies the running sync; a sync of an earlier generation was stopped and must not change the state.
    private var syncGeneration = 0
    /// Set by `stop()`, cleared by a direct sync. A block height that arrives late must not restart a stopped sync.
    private var isStopped = false

    /// Whether a syncer has reported that it is past its first sync. Remembered, so `initial` stays false when that syncer
    /// fails later. Used on `queue` only.
    private var isPastFirstSync = false

    private var _syncers = [ITransactionSyncer]()

    /// Internal for tests, which wait on it for the requests made so far.
    let queue = DispatchQueue(label: "io.horizontal-systems.ethereum-kit.transaction-sync-manager", qos: .userInitiated)

    private let stateSubject = PassthroughSubject<SyncState, Never>()

    // Guards `_state` only, which is written on `queue` and read from any thread. Not held while the subject sends, so a
    // subscriber may read `state`.
    private let stateLock = NSLock()
    private var _state: SyncState = .notSynced(error: Kit.SyncError.notStarted)

    init(transactionManager: ITransactionSyncHandler, logger: Logger? = nil, now: @escaping () -> TimeInterval = MonotonicClock.now) {
        syncHandler = transactionManager
        self.logger = logger
        self.now = now
    }

    /// Called on `queue` only, which keeps the published states in order.
    private func set(state: SyncState) {
        stateLock.lock()
        let changed = _state != state
        _state = state
        stateLock.unlock()

        if changed {
            stateSubject.send(state)
        }
    }

    private func _handle(resultArray: [([Transaction], Bool)]) throws {
        let transactions = Array(resultArray.map(\.0).joined())

        if !resultArray.allSatisfy(\.1) {
            isPastFirstSync = true
        }

        var dictionary = [Data: Transaction]()

        for transaction in transactions {
            if let existingTransaction = dictionary[transaction.hash] {
                dictionary[transaction.hash] = Self.merge(lhsTransaction: existingTransaction, rhsTransaction: transaction)
            } else {
                dictionary[transaction.hash] = transaction
            }
        }

        try syncHandler.handle(transactions: Array(dictionary.values), initial: !isPastFirstSync)
    }

    static func merge(lhsTransaction lhs: Transaction, rhsTransaction rhs: Transaction) -> Transaction {
        Transaction(
            hash: lhs.hash,
            timestamp: lhs.timestamp,
            isFailed: lhs.isFailed || rhs.isFailed,
            blockNumber: lhs.blockNumber ?? rhs.blockNumber,
            transactionIndex: lhs.transactionIndex ?? rhs.transactionIndex,
            from: lhs.from ?? rhs.from,
            to: lhs.to ?? rhs.to,
            value: lhs.value ?? rhs.value,
            input: lhs.input ?? rhs.input,
            nonce: lhs.nonce ?? rhs.nonce,
            gasPrice: lhs.gasPrice ?? rhs.gasPrice,
            maxFeePerGas: lhs.maxFeePerGas ?? rhs.maxFeePerGas,
            maxPriorityFeePerGas: lhs.maxPriorityFeePerGas ?? rhs.maxPriorityFeePerGas,
            gasLimit: lhs.gasLimit ?? rhs.gasLimit,
            gasUsed: lhs.gasUsed ?? rhs.gasUsed,
            replacedWith: lhs.replacedWith ?? rhs.replacedWith
        )
    }

    /// Saves the results of the syncers that succeeded, also when others failed or the sync was stopped: these syncers have
    /// already moved past the transactions and will not fetch them again.
    private func handle(results: [Result<([Transaction], Bool), Error>], generation: Int) {
        queue.async {
            var resultArray = [([Transaction], Bool)]()
            var firstError: Error?

            for result in results {
                switch result {
                case let .success(value): resultArray.append(value)
                case let .failure(error): firstError = firstError ?? error
                }
            }

            do {
                if !resultArray.isEmpty {
                    try self._handle(resultArray: resultArray)
                }
            } catch {
                self.logger?.storageError(error, context: "Handle synced transactions")
                firstError = error
            }

            self.finish(state: firstError.map { .notSynced(error: $0) } ?? .synced, generation: generation)
        }
    }

    private func finish(state: SyncState, generation: Int) {
        guard generation == syncGeneration else {
            return
        }

        syncTask = nil
        lastSyncFinishTime = now()
        set(state: state)
    }

    private func _sync() {
        guard !state.syncing else {
            return
        }

        set(state: .syncing(progress: nil))

        syncGeneration += 1
        let generation = syncGeneration

        syncTask = Task { [self, _syncers] in
            let results = await withTaskGroup(of: Result<([Transaction], Bool), Error>.self) { group in
                for syncer in _syncers {
                    group.addTask {
                        do {
                            return try await .success(syncer.transactions())
                        } catch {
                            return .failure(error)
                        }
                    }
                }

                var results = [Result<([Transaction], Bool), Error>]()

                for await result in group {
                    results.append(result)
                }

                return results
            }

            handle(results: results, generation: generation)
        }.erased()
    }
}

extension TransactionSyncManager {
    var statePublisher: AnyPublisher<SyncState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    var state: SyncState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    func add(syncer: ITransactionSyncer) {
        queue.async {
            self._syncers.append(syncer)
        }
    }

    func set(syncers: [ITransactionSyncer]) {
        queue.async {
            self._syncers = syncers
        }
    }

    func sync() {
        queue.async {
            self.isStopped = false
            self.directSyncAwaitsNewBlock = true
            self._sync()
        }
    }

    /// Cancels the running sync. The next `sync()` starts a new one.
    func stop() {
        queue.async {
            self.isStopped = true
            self.syncGeneration += 1
            // Releasing the task cancels it.
            self.syncTask = nil

            if self.state.syncing {
                self.set(state: .notSynced(error: Kit.SyncError.notStarted))
            }
        }
    }

    /// Syncs on a new block height. Only the first new block after a direct sync is skipped, and only when a sync finished
    /// moments ago: that block height was requested together with the direct sync, so its sync would repeat the same queries.
    func syncOnNewBlock() {
        queue.async {
            guard !self.isStopped else {
                return
            }

            let isFirstAfterDirectSync = self.directSyncAwaitsNewBlock
            self.directSyncAwaitsNewBlock = false

            if isFirstAfterDirectSync, let lastSyncFinishTime = self.lastSyncFinishTime {
                let elapsed = self.now() - lastSyncFinishTime

                if elapsed >= 0, elapsed < Self.newBlockSyncSkipInterval {
                    return
                }
            }

            self._sync()
        }
    }
}
