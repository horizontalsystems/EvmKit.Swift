import BigInt
import Combine
import Foundation
import HsExtensions

protocol ITransactionSyncHandler: AnyObject {
    @discardableResult func handle(transactions: [Transaction], initial: Bool) -> [FullTransaction]
}

extension TransactionManager: ITransactionSyncHandler {}

class TransactionSyncManager {
    /// The first new block after a direct sync does not start another sync when it is reported this soon after one finished.
    private static let newBlockSyncSkipInterval: TimeInterval = 5

    private let syncHandler: ITransactionSyncHandler
    /// A monotonic clock that keeps counting while the device sleeps, so neither changes of the wall clock nor a sleep
    /// move the skip window.
    private let now: () -> TimeInterval
    private var tasks = Set<AnyTask>()
    private var lastSyncFinishTime: TimeInterval?
    /// Set by a direct sync (start or refresh), which is requested together with the block height; cleared by the first
    /// new block after it. Syncs on later blocks are never skipped.
    private var directSyncAwaitsNewBlock = false

    private var _syncers = [ITransactionSyncer]()

    private let queue = DispatchQueue(label: "io.horizontal-systems.ethereum-kit.transaction-sync-manager", qos: .userInitiated)

    private let stateSubject = PassthroughSubject<SyncState, Never>()
    private var _state: SyncState = .notSynced(error: Kit.SyncError.notStarted) {
        didSet {
            if _state != oldValue {
                stateSubject.send(_state)
            }
        }
    }

    init(transactionManager: ITransactionSyncHandler, now: @escaping () -> TimeInterval = MonotonicClock.now) {
        syncHandler = transactionManager
        self.now = now
    }

    private func _handle(resultArray: [([Transaction], Bool)]) {
        let transactions = Array(resultArray.map(\.0).joined())
        let initial = resultArray.map(\.1).allSatisfy { $0 }

        var dictionary = [Data: Transaction]()

        for transaction in transactions {
            if let existingTransaction = dictionary[transaction.hash] {
                dictionary[transaction.hash] = Self.merge(lhsTransaction: existingTransaction, rhsTransaction: transaction)
            } else {
                dictionary[transaction.hash] = transaction
            }
        }

        syncHandler.handle(transactions: Array(dictionary.values), initial: initial)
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

    private func handleSuccess(resultArray: [([Transaction], Bool)]) {
        queue.async {
            self._handle(resultArray: resultArray)
            self.lastSyncFinishTime = self.now()
            self._state = .synced
        }
    }

    private func handleError(error: Error) {
        queue.async {
            self.lastSyncFinishTime = self.now()
            self._state = .notSynced(error: error)
        }
    }

    private func _sync() {
        guard !_state.syncing else {
            return
        }

        _state = .syncing(progress: nil)

        Task { [weak self, _syncers] in
            do {
                let resultArray = try await withThrowingTaskGroup(of: ([Transaction], Bool).self) { group in
                    for syncer in _syncers {
                        group.addTask {
                            try await syncer.transactions()
                        }
                    }

                    var array = [([Transaction], Bool)]()

                    for try await result in group {
                        array.append(result)
                    }

                    return array
                }

                self?.handleSuccess(resultArray: resultArray)
            } catch {
                self?.handleError(error: error)
            }
        }.store(in: &tasks)
    }
}

extension TransactionSyncManager {
    var statePublisher: AnyPublisher<SyncState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    var state: SyncState {
        queue.sync {
            _state
        }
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
            self.directSyncAwaitsNewBlock = true
            self._sync()
        }
    }

    /// Syncs on a new block height. Only the first new block after a direct sync is skipped, and only when a sync finished
    /// moments ago: that block height was requested together with the direct sync, so its sync would repeat the same queries.
    func syncOnNewBlock() {
        queue.async {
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
