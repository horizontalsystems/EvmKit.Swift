import BigInt
import Combine
import Foundation
import HsToolKit

public class TransactionManager {
    private let userAddress: Address
    private let storage: TransactionStorage
    private let decorationManager: DecorationManager
    private let blockchain: IBlockchain
    private let transactionProvider: ITransactionProvider
    private let logger: Logger?

    /// Makes reading the stored transactions, merging and writing them back one step. Held only during storage calls.
    private let saveLock = NSLock()

    private let fullTransactionsSubject = PassthroughSubject<([FullTransaction], Bool), Never>()
    private let fullTransactionsWithTagsSubject = PassthroughSubject<[(transaction: FullTransaction, tags: [TransactionTag])], Never>()

    init(userAddress: Address, storage: TransactionStorage, decorationManager: DecorationManager, blockchain: IBlockchain, transactionProvider: ITransactionProvider, logger: Logger? = nil) {
        self.userAddress = userAddress
        self.storage = storage
        self.decorationManager = decorationManager
        self.blockchain = blockchain
        self.transactionProvider = transactionProvider
        self.logger = logger
    }

    private func save(transactions: [Transaction]) throws {
        let existingTransactions = try storage.transactions(hashes: transactions.map(\.hash))
        let existingTransactionMap = Dictionary(existingTransactions.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })

        let mergedTransactions = transactions.map { transaction in
            if let existingTransaction = existingTransactionMap[transaction.hash] {
                return TransactionSyncManager.merge(lhsTransaction: transaction, rhsTransaction: existingTransaction)
            } else {
                return transaction
            }
        }

        try storage.save(transactions: mergedTransactions)
    }

    private func failPendingTransactions() throws -> [Transaction] {
        let pendingTransactions = try storage.pendingTransactions()

        guard !pendingTransactions.isEmpty else {
            return []
        }

        let nonces = Array(Set(pendingTransactions.compactMap(\.nonce)))

        let nonPendingTransactions = try storage.nonPendingTransactions(from: userAddress, nonces: nonces)
        var processedTransactions = [Transaction]()

        for nonPendingTransaction in nonPendingTransactions {
            let duplicateTransactions = pendingTransactions.filter { $0.nonce == nonPendingTransaction.nonce && $0.hash != nonPendingTransaction.hash }
            for transaction in duplicateTransactions {
                transaction.isFailed = true
                transaction.replacedWith = nonPendingTransaction.hash
                processedTransactions.append(transaction)
            }
        }

        try save(transactions: processedTransactions)

        return processedTransactions
    }

    /// Returns pending transactions that failed because another transaction with the same nonce was mined.
    private func saveAndFailPending(transactions: [Transaction]) throws -> [Transaction] {
        saveLock.lock()
        defer { saveLock.unlock() }

        try save(transactions: transactions)

        return try failPendingTransactions()
    }
}

extension TransactionManager {
    var fullTransactionsPublisher: AnyPublisher<([FullTransaction], Bool), Never> {
        fullTransactionsSubject.eraseToAnyPublisher()
    }

    func etherTransferTransactionData(to: Address, value: BigUInt) -> TransactionData {
        TransactionData(
            to: to,
            value: value,
            input: Data()
        )
    }

    func fetchFullTransaction(hash: Data) async throws -> FullTransaction {
        let rpcTransaction = try await blockchain.transaction(transactionHash: hash)

        let fullRpcTransaction: FullRpcTransaction

        if let blockNumber = rpcTransaction.blockNumber {
            async let rpcTransactionReceipt = try blockchain.transactionReceipt(transactionHash: hash)
            async let rpcBlock = try blockchain.getBlock(blockNumber: blockNumber)
            async let providerInternalTransactions = try transactionProvider.internalTransactions(transactionHash: hash)

            fullRpcTransaction = try await FullRpcTransaction(
                rpcTransaction: rpcTransaction,
                rpcTransactionReceipt: rpcTransactionReceipt,
                rpcBlock: rpcBlock,
                providerInternalTransactions: providerInternalTransactions
            )
        } else {
            fullRpcTransaction = FullRpcTransaction(rpcTransaction: rpcTransaction)
        }

        return try decorationManager.decorate(fullRpcTransaction: fullRpcTransaction)
    }

    func fullTransactionsPublisher(tagQueries: [TransactionTagQuery]) -> AnyPublisher<[FullTransaction], Never> {
        fullTransactionsWithTagsSubject
            .map { transactionsWithTags in
                transactionsWithTags.compactMap { (transaction: FullTransaction, tags: [TransactionTag]) -> FullTransaction? in
                    for tagQuery in tagQueries {
                        for tag in tags {
                            if tag.conforms(tagQuery: tagQuery) {
                                return transaction
                            }
                        }
                    }

                    return nil
                }
            }
            .filter { transactions in
                transactions.count > 0
            }
            .eraseToAnyPublisher()
    }

    func fullTransactions(tagQueries: [TransactionTagQuery], fromHash: Data?, limit: Int?) throws -> [FullTransaction] {
        let transactions = try storage.transactionsBefore(tagQueries: tagQueries, hash: fromHash, limit: limit)
        return try decorationManager.decorate(transactions: transactions)
    }

    func fullTransactionsAfter(transactionHash: Data?) throws -> [FullTransaction] {
        let transactions = try storage.transactionsAfter(transactionHash: transactionHash)
        return try decorationManager.decorate(transactions: transactions)
    }

    func pendingFullTransactions(tagQueries: [TransactionTagQuery]) throws -> [FullTransaction] {
        try decorationManager.decorate(transactions: storage.pendingTransactions(tagQueries: tagQueries))
    }

    func fullTransactions(byHashes hashes: [Data]) throws -> [FullTransaction] {
        try decorationManager.decorate(transactions: storage.transactions(hashes: hashes))
    }

    public func fullTransaction(hash: Data) throws -> FullTransaction? {
        try storage.transaction(hash: hash).flatMap { try decorationManager.decorate(transactions: [$0]).first }
    }

    @discardableResult public func handle(transactions: [Transaction], initial: Bool = false) throws -> [FullTransaction] {
        guard !transactions.isEmpty else {
            return []
        }

        let failedTransactions = try saveAndFailPending(transactions: transactions)
        let transactions = transactions + failedTransactions

        let fullTransactions = try decorationManager.decorate(transactions: transactions)

        var fullTransactionsWithTags = [(transaction: FullTransaction, tags: [TransactionTag])]()
        var tagRecords = [TransactionTagRecord]()

        for fullTransaction in fullTransactions {
            let tags = fullTransaction.decoration.tags()
            tagRecords.append(contentsOf: tags.map { TransactionTagRecord(transactionHash: fullTransaction.transaction.hash, tag: $0) })
            fullTransactionsWithTags.append((transaction: fullTransaction, tags: tags))
        }

        try storage.save(tags: tagRecords)

        fullTransactionsSubject.send((fullTransactions, initial))
        fullTransactionsWithTagsSubject.send(fullTransactionsWithTags)

        return fullTransactions
    }

    /// Handles a transaction that has just been broadcast. Never throws: an error here would report a sent transaction as
    /// failed, and it could be sent twice. When the storage fails, the transaction is returned without its stored details.
    @discardableResult public func handleSent(transaction: Transaction) -> FullTransaction {
        do {
            // The handled list also includes transactions replaced by this one.
            if let fullTransaction = try handle(transactions: [transaction]).first(where: { $0.transaction.hash == transaction.hash }) {
                return fullTransaction
            }
        } catch {
            logger?.storageError(error, context: "Handle sent transaction")
        }

        return decorationManager.decorateWithoutStorage(transaction: transaction)
    }

    func tagTokens() throws -> [TagToken] {
        try storage.tagTokens()
    }
}
