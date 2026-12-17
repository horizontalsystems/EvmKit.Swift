import BigInt
import Foundation

class DecorationManager {
    private let userAddress: Address
    private let storage: TransactionStorage

    // Guards the decorator lists. Decorators are called only on a copy, outside the lock.
    private let lock = NSLock()
    private var _methodDecorators = [IMethodDecorator]()
    private var _eventDecorators = [IEventDecorator]()
    private var _transactionDecorators = [ITransactionDecorator]()
    private var _extraDecorators = [IExtraDecorator]()

    init(userAddress: Address, storage: TransactionStorage) {
        self.userAddress = userAddress
        self.storage = storage
    }

    private var methodDecorators: [IMethodDecorator] {
        lock.lock()
        defer { lock.unlock() }
        return _methodDecorators
    }

    private var eventDecorators: [IEventDecorator] {
        lock.lock()
        defer { lock.unlock() }
        return _eventDecorators
    }

    private var transactionDecorators: [ITransactionDecorator] {
        lock.lock()
        defer { lock.unlock() }
        return _transactionDecorators
    }

    private var extraDecorators: [IExtraDecorator] {
        lock.lock()
        defer { lock.unlock() }
        return _extraDecorators
    }

    private func internalTransactionsMap(transactions: [Transaction]) throws -> [Data: [InternalTransaction]] {
        let internalTransactions: [InternalTransaction]

        if transactions.count > 100 {
            internalTransactions = try storage.internalTransactions()
        } else {
            let hashes = transactions.map(\.hash)
            internalTransactions = try storage.internalTransactions(hashes: hashes)
        }

        var map = [Data: [InternalTransaction]]()

        for internalTransaction in internalTransactions {
            map[internalTransaction.hash] = (map[internalTransaction.hash] ?? []) + [internalTransaction]
        }

        return map
    }

    private func contractMethod(input: Data?) -> ContractMethod? {
        guard let input else {
            return nil
        }

        guard !input.isEmpty else {
            return EmptyMethod()
        }

        for decorator in methodDecorators {
            if let contractMethod = decorator.contractMethod(input: input) {
                return contractMethod
            }
        }

        return nil
    }

    private func decoration(from: Address?, to: Address?, value: BigUInt?, contractMethod: ContractMethod?, internalTransactions: [InternalTransaction] = [], eventInstances: [ContractEventInstance] = []) -> TransactionDecoration {
        for decorator in transactionDecorators {
            if let decoration = decorator.decoration(from: from, to: to, value: value, contractMethod: contractMethod, internalTransactions: internalTransactions, eventInstances: eventInstances) {
                return decoration
            }
        }

        return UnknownTransactionDecoration(
            userAddress: userAddress,
            fromAddress: from,
            toAddress: to,
            value: value,
            internalTransactions: internalTransactions,
            eventInstances: eventInstances
        )
    }

    private func extra(hash: Data) -> [String: Any] {
        var extra: [String: Any] = [:]
        for extraDecorator in extraDecorators {
            let extraFields = extraDecorator.extra(hash: hash)
            extra = extra.merging(extraFields) { $1 }
        }

        return extra
    }

    private func eventInstances(logs: [TransactionLog]) -> [ContractEventInstance] {
        var eventInstances = [ContractEventInstance]()

        for decorator in eventDecorators {
            eventInstances.append(contentsOf: decorator.contractEventInstances(logs: logs))
        }

        return eventInstances
    }

    private func decorate(transaction: Transaction, internalTransactions: [InternalTransaction], eventInstances: [ContractEventInstance]) -> FullTransaction {
        let decoration = decoration(
            from: transaction.from,
            to: transaction.to,
            value: transaction.value,
            contractMethod: contractMethod(input: transaction.input),
            internalTransactions: internalTransactions,
            eventInstances: eventInstances
        )

        let extra = extra(hash: transaction.hash)

        return FullTransaction(transaction: transaction, decoration: decoration, extra: extra)
    }
}

extension DecorationManager {
    func add(methodDecorator: IMethodDecorator) {
        lock.lock()
        _methodDecorators.append(methodDecorator)
        lock.unlock()
    }

    func add(eventDecorator: IEventDecorator) {
        lock.lock()
        _eventDecorators.append(eventDecorator)
        lock.unlock()
    }

    func add(transactionDecorator: ITransactionDecorator) {
        lock.lock()
        _transactionDecorators.append(transactionDecorator)
        lock.unlock()
    }

    func add(extraDecorator: IExtraDecorator) {
        lock.lock()
        _extraDecorators.append(extraDecorator)
        lock.unlock()
    }

    func decorateTransaction(from: Address, transactionData: TransactionData) -> TransactionDecoration? {
        guard let contractMethod = contractMethod(input: transactionData.input) else {
            return nil
        }

        for decorator in transactionDecorators {
            if let decoration = decorator.decoration(from: from, to: transactionData.to, value: transactionData.value, contractMethod: contractMethod, internalTransactions: [], eventInstances: []) {
                return decoration
            }
        }

        return nil
    }

    func decorate(transactions: [Transaction]) throws -> [FullTransaction] {
        let internalTransactionsMap = try internalTransactionsMap(transactions: transactions)
        var eventInstancesMap = [Data: [ContractEventInstance]]()

        for decorator in eventDecorators {
            for (hash, eventInstances) in try decorator.contractEventInstancesMap(transactions: transactions) {
                eventInstancesMap[hash] = (eventInstancesMap[hash] ?? []) + eventInstances
            }
        }

        return transactions.map { transaction in
            decorate(
                transaction: transaction,
                internalTransactions: internalTransactionsMap[transaction.hash] ?? [],
                eventInstances: eventInstancesMap[transaction.hash] ?? []
            )
        }
    }

    /// Decorates from the transaction's own fields only, for when the storage cannot be read.
    func decorateWithoutStorage(transaction: Transaction) -> FullTransaction {
        decorate(transaction: transaction, internalTransactions: [], eventInstances: [])
    }

    func decorate(fullRpcTransaction: FullRpcTransaction) throws -> FullTransaction {
        let timestamp: Int

        if let rpcBlock = fullRpcTransaction.rpcBlock {
            timestamp = rpcBlock.timestamp
        } else if let transaction = try storage.transaction(hash: fullRpcTransaction.rpcTransaction.hash) {
            timestamp = transaction.timestamp
        } else {
            throw RpcTransactionError.noTimestamp
        }

        let transaction = fullRpcTransaction.transaction(timestamp: timestamp)

        let internalTransactions = fullRpcTransaction.providerInternalTransactions.map(\.internalTransaction)
        let events = fullRpcTransaction.rpcTransactionReceipt.map { eventInstances(logs: $0.logs) } ?? []

        return decorate(transaction: transaction, internalTransactions: internalTransactions, eventInstances: events)
    }
}

extension DecorationManager {
    enum RpcTransactionError: Error {
        case noTimestamp
    }
}
