import BigInt
import HsToolKit

class EthereumTransactionSyncer {
    private let syncerId = "ethereum-transaction-syncer"

    private let provider: ITransactionProvider
    private let storage: TransactionSyncerStateStorage
    private let logger: Logger?

    init(provider: ITransactionProvider, storage: TransactionSyncerStateStorage, logger: Logger? = nil) {
        self.provider = provider
        self.storage = storage
        self.logger = logger
    }

    private func lastBlockNumber() -> Int {
        do {
            return try storage.syncerState(syncerId: syncerId)?.lastBlockNumber ?? 0
        } catch {
            logger?.storageError(error, context: "Read ethereum transaction syncer state")
            return 0
        }
    }

    private func handle(providerTransactions: [ProviderTransaction]) {
        guard let maxBlockNumber = providerTransactions.map(\.blockNumber).max() else {
            return
        }

        let syncerState = TransactionSyncerState(syncerId: syncerId, lastBlockNumber: maxBlockNumber)

        do {
            try storage.save(syncerState: syncerState)
        } catch {
            // The next sync fetches the same blocks again; throwing would drop the fetched transactions.
            logger?.storageError(error, context: "Save ethereum transaction syncer state")
        }
    }
}

extension EthereumTransactionSyncer: ITransactionSyncer {
    func transactions() async throws -> ([Transaction], Bool) {
        let lastBlockNumber = lastBlockNumber()
        let initial = lastBlockNumber == 0

        do {
            let transactions = try await provider.transactions(startBlock: lastBlockNumber.nextBlockNumber)
                .filter { $0.blockNumber >= 0 }

            handle(providerTransactions: transactions)

            let array = transactions.map { tx -> Transaction in
                var isFailed: Bool

                if let status = tx.txReceiptStatus {
                    isFailed = status != 1
                } else if let isError = tx.isError {
                    isFailed = isError != 0
                } else if let gasUsed = tx.gasUsed {
                    isFailed = tx.gasLimit == gasUsed
                } else {
                    isFailed = false
                }

                return Transaction(
                    hash: tx.hash,
                    timestamp: tx.timestamp,
                    isFailed: isFailed,
                    blockNumber: tx.blockNumber,
                    transactionIndex: tx.transactionIndex,
                    from: tx.from,
                    to: tx.to,
                    value: tx.value,
                    input: tx.input,
                    nonce: tx.nonce,
                    gasPrice: tx.gasPrice,
                    gasUsed: tx.gasUsed
                )
            }

            return (array, initial)
        } catch {
            return ([], initial)
        }
    }
}
