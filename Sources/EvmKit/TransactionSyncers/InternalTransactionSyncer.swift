import BigInt

class InternalTransactionSyncer {
    private let provider: ITransactionProvider
    private let storage: TransactionStorage

    init(provider: ITransactionProvider, storage: TransactionStorage) {
        self.provider = provider
        self.storage = storage
    }

    private func handle(transactions: [ProviderInternalTransaction]) throws {
        guard !transactions.isEmpty else {
            return
        }

        let internalTransactions = transactions.map { tx in
            InternalTransaction(
                hash: tx.hash,
                blockNumber: tx.blockNumber,
                from: tx.from,
                to: tx.to,
                value: tx.value,
                traceId: tx.traceId
            )
        }

        try storage.save(internalTransactions: internalTransactions)
    }
}

extension InternalTransactionSyncer: ITransactionSyncer {
    func transactions() async throws -> ([Transaction], Bool) {
        let lastBlockNumber = try storage.lastInternalTransaction()?.blockNumber ?? 0
        let initial = lastBlockNumber == 0

        let transactions: [ProviderInternalTransaction]

        do {
            transactions = try await provider.internalTransactions(startBlock: lastBlockNumber.nextBlockNumber)
                .filter { $0.blockNumber >= 0 }
        } catch {
            return ([], initial)
        }

        // Outside the provider's `catch`, so a failed write is reported as a failed sync.
        try handle(transactions: transactions)

        let array = transactions.map { tx in
            Transaction(
                hash: tx.hash,
                timestamp: tx.timestamp,
                isFailed: false,
                blockNumber: tx.blockNumber
            )
        }

        return (array, initial)
    }
}
