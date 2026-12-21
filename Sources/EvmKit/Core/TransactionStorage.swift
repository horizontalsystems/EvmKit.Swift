import Foundation
import GRDB
import HsToolKit

public class TransactionStorage {
    private let dbPool: DatabasePool
    private let logger: Logger?

    public init(databaseDirectoryUrl: URL, databaseFileName: String, logger: Logger? = nil) throws {
        self.logger = logger

        let databaseURL = databaseDirectoryUrl.appendingPathComponent("\(databaseFileName).sqlite")

        dbPool = try .evmKitPool(path: databaseURL.path)

        try migrator.migrate(dbPool)
    }

    var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("Remove old tables") { db in
            if try db.tableExists("transactions") {
                try db.drop(table: "transactions")
            }
            if try db.tableExists("internal_transactions") {
                try db.drop(table: "internal_transactions")
            }
            if try db.tableExists("transaction_receipts") {
                try db.drop(table: "transaction_receipts")
            }
            if try db.tableExists("transaction_logs") {
                try db.drop(table: "transaction_logs")
            }
            if try db.tableExists("not_synced_internal_transactions") {
                try db.drop(table: "not_synced_internal_transactions")
            }
            if try db.tableExists("not_synced_transactions") {
                try db.drop(table: "not_synced_transactions")
            }
            if try db.tableExists("transaction_syncer_states") {
                try db.drop(table: "transaction_syncer_states")
            }
            if try db.tableExists("dropped_transactions") {
                try db.drop(table: "dropped_transactions")
            }
            if try db.tableExists("transaction_tags") {
                try db.drop(table: "transaction_tags")
            }
        }

        migrator.registerMigration("Create Transaction") { db in
            try db.create(table: Transaction.databaseTableName) { t in
                t.column(Transaction.Columns.hash.name, .text).notNull()
                t.column(Transaction.Columns.timestamp.name, .integer).notNull()
                t.column(Transaction.Columns.isFailed.name, .boolean).notNull()
                t.column(Transaction.Columns.blockNumber.name, .integer)
                t.column(Transaction.Columns.transactionIndex.name, .integer)
                t.column(Transaction.Columns.from.name, .text)
                t.column(Transaction.Columns.to.name, .text)
                t.column(Transaction.Columns.value.name, .text)
                t.column(Transaction.Columns.input.name, .text)
                t.column(Transaction.Columns.nonce.name, .integer)
                t.column(Transaction.Columns.gasPrice.name, .integer)
                t.column(Transaction.Columns.maxFeePerGas.name, .integer)
                t.column(Transaction.Columns.maxPriorityFeePerGas.name, .integer)
                t.column(Transaction.Columns.gasLimit.name, .integer)
                t.column(Transaction.Columns.gasUsed.name, .integer)
                t.column(Transaction.Columns.replacedWith.name, .text)

                t.primaryKey([Transaction.Columns.hash.name], onConflict: .replace)
            }
        }

        migrator.registerMigration("create InternalTransaction") { db in
            try db.create(table: InternalTransaction.databaseTableName) { t in
                t.column(InternalTransaction.Columns.hash.name, .text).notNull()
                t.column(InternalTransaction.Columns.from.name, .text).notNull()
                t.column(InternalTransaction.Columns.to.name, .text).notNull()
                t.column(InternalTransaction.Columns.value.name, .text).notNull()
                t.column(InternalTransaction.Columns.traceId.name, .text).notNull()

                t.primaryKey([InternalTransaction.Columns.hash.name, InternalTransaction.Columns.traceId.name], onConflict: .replace)
            }
        }

        migrator.registerMigration("add blockNumber column to InternalTransaction") { db in
            try db.alter(table: InternalTransaction.databaseTableName) { t in
                t.add(column: InternalTransaction.Columns.blockNumber.name, .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("truncate Transaction, InternalTransaction, TransactionTag") { db in
            try Transaction.deleteAll(db)
            try InternalTransaction.deleteAll(db)
        }

        migrator.registerMigration("create TransactionTagRecord") { db in
            if try db.tableExists("transactionTags") {
                try db.drop(table: "transactionTags")
            }

            try Transaction.deleteAll(db)
            try InternalTransaction.deleteAll(db)

            try db.create(table: TransactionTagRecord.databaseTableName) { t in
                t.column(TransactionTagRecord.Columns.transactionHash.name, .blob).notNull()
                t.column(TransactionTagRecord.Columns.type.name, .text).notNull()
                t.column(TransactionTagRecord.Columns.protocol.name, .text)
                t.column(TransactionTagRecord.Columns.contractAddress.name, .blob)
            }
        }

        migrator.registerMigration("add addresses to TransactionTagRecord") { db in
            try Transaction.deleteAll(db)
            try InternalTransaction.deleteAll(db)

            try db.alter(table: TransactionTagRecord.databaseTableName) { t in
                t.add(column: TransactionTagRecord.Columns.addresses.name, .text)
            }
        }

        migrator.registerMigration("recreate TransactionTagRecord") { db in
            if try db.tableExists("transactionTag") {
                try db.drop(table: "transactionTag")
            }

            try Transaction.deleteAll(db)
            try InternalTransaction.deleteAll(db)

            try db.create(table: TransactionTagRecord.databaseTableName) { t in
                t.column(TransactionTagRecord.Columns.transactionHash.name, .blob).notNull()
                t.column(TransactionTagRecord.Columns.type.name, .text).notNull()
                t.column(TransactionTagRecord.Columns.protocol.name, .text)
                t.column(TransactionTagRecord.Columns.contractAddress.name, .blob)
                t.column(TransactionTagRecord.Columns.addresses.name, .text).notNull()
            }
        }

        return migrator
    }
}

extension TransactionStorage {
    func transaction(hash: Data) throws -> Transaction? {
        try dbPool.read { db in
            try Transaction
                .filter(Transaction.Columns.hash == hash)
                .fetchOne(db)
        }
    }

    func transactions(hashes: [Data]) throws -> [Transaction] {
        try dbPool.read { db in
            try StorageChunk.chunks(hashes: hashes).flatMap { chunk in
                try StorageRecords.decode(Row.fetchAll(db, Transaction.filter(chunk.contains(Transaction.Columns.hash))), logger: logger) as [Transaction]
            }
        }
    }

    func transactionsBefore(tagQueries: [TransactionTagQuery], hash: Data?, limit: Int?) throws -> [Transaction] {
        try dbPool.read { db in
            var arguments = [DatabaseValueConvertible]()
            var whereConditions = [String]()
            let queries = tagQueries.filter { !$0.isEmpty }
            var joinClause = ""

            if !queries.isEmpty {
                let tagConditions = queries
                    .map { (tagQuery: TransactionTagQuery) -> String in
                        var statements = [String]()

                        if let type = tagQuery.type {
                            statements.append("\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.type.name)' = ?")
                            arguments.append(type)
                        }
                        if let `protocol` = tagQuery.protocol {
                            statements.append("\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.protocol.name)' = ?")
                            arguments.append(`protocol`)
                        }
                        if let contractAddress = tagQuery.contractAddress {
                            statements.append("\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.contractAddress.name)' = ?")
                            arguments.append(contractAddress)
                        }
                        if let address = tagQuery.address {
                            statements.append("LOWER(\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.addresses.name)') LIKE ?")
                            arguments.append("%" + address + "%")
                        }

                        return "(\(statements.joined(separator: " AND ")))"
                    }
                    .joined(separator: " OR ")

                whereConditions.append(tagConditions)
                joinClause = "INNER JOIN \(TransactionTagRecord.databaseTableName) ON \(Transaction.databaseTableName).\(Transaction.Columns.hash.name) = \(TransactionTagRecord.databaseTableName).\(TransactionTagRecord.Columns.transactionHash.name)"
            }

            if let fromHash = hash,
               let fromTransaction = try Transaction.filter(Transaction.Columns.hash == fromHash).fetchOne(db)
            {
                let transactionIndex = fromTransaction.transactionIndex ?? 0

                let fromCondition = """
                (
                 \(Transaction.Columns.timestamp.name) < ? OR
                     (
                         \(Transaction.databaseTableName).\(Transaction.Columns.timestamp.name) = ? AND
                         \(Transaction.databaseTableName).\(Transaction.Columns.transactionIndex.name) < ?
                     ) OR
                     (
                         \(Transaction.databaseTableName).\(Transaction.Columns.timestamp.name) = ? AND
                         \(Transaction.databaseTableName).\(Transaction.Columns.transactionIndex.name) IS ? AND
                         \(Transaction.databaseTableName).\(Transaction.Columns.hash.name) < ?
                     )
                )
                """

                arguments.append(fromTransaction.timestamp)
                arguments.append(fromTransaction.timestamp)
                arguments.append(transactionIndex)
                arguments.append(fromTransaction.timestamp)
                arguments.append(transactionIndex)
                arguments.append(fromTransaction.hash)

                whereConditions.append(fromCondition)
            }

            let orderClause = """
            ORDER BY \(Transaction.databaseTableName).\(Transaction.Columns.timestamp.name) DESC,
            \(Transaction.databaseTableName).\(Transaction.Columns.transactionIndex.name) DESC,
            \(Transaction.databaseTableName).\(Transaction.Columns.hash.name) DESC
            """

            let whereClause = whereConditions.count > 0 ? "WHERE \(whereConditions.joined(separator: " AND "))" : ""

            let sql = """
            SELECT DISTINCT \(Transaction.databaseTableName).*
            FROM \(Transaction.databaseTableName)
            \(joinClause)
            \(whereClause)
            \(orderClause)
            """

            // Without a SQL `LIMIT`: rows are decoded until `limit` of them can be read.
            let cursor = try Row.fetchCursor(db.makeStatement(sql: sql), arguments: StatementArguments(arguments))
            return try StorageRecords.decode(cursor, limit: limit, logger: logger)
        }
    }

    func transactionsAfter(transactionHash: Data?) throws -> [Transaction] {
        try dbPool.read { db in
            var transactions = Transaction
                .filter(Transaction.Columns.blockNumber != nil && Transaction.Columns.isFailed == false)

            if let fromHash = transactionHash,
               let fromTransaction = try Transaction.filter(Transaction.Columns.hash == fromHash).fetchOne(db)
            {
                var arguments = [DatabaseValueConvertible]()
                let fromCondition = """
                (
                 \(Transaction.Columns.timestamp.name) > ? OR
                     (
                         \(Transaction.Columns.timestamp.name) = ? AND
                         \(Transaction.Columns.transactionIndex.name) > ?
                     ) OR
                     (
                         \(Transaction.Columns.timestamp.name) = ? AND
                         \(Transaction.Columns.transactionIndex.name) IS ? AND
                         \(Transaction.Columns.hash.name) > ?
                     )
                )
                """

                let transactionIndex = fromTransaction.transactionIndex ?? 0
                arguments.append(fromTransaction.timestamp)
                arguments.append(fromTransaction.timestamp)
                arguments.append(transactionIndex)
                arguments.append(fromTransaction.timestamp)
                arguments.append(transactionIndex)
                arguments.append(fromTransaction.hash)

                transactions = transactions.filter(sql: fromCondition, arguments: StatementArguments(arguments))
            }

            return try StorageRecords.decode(Row.fetchAll(db, transactions), logger: logger)
        }
    }

    func save(transactions: [Transaction]) throws {
        try dbPool.write { db in
            for transaction in transactions {
                try transaction.save(db)
            }
        }
    }

    func pendingTransactions() throws -> [Transaction] {
        try dbPool.read { db in
            try StorageRecords.decode(Row.fetchAll(db, Transaction.filter(Transaction.Columns.blockNumber == nil && Transaction.Columns.isFailed == false)), logger: logger)
        }
    }

    func pendingTransactions(tagQueries: [TransactionTagQuery]) throws -> [Transaction] {
        try dbPool.read { db in
            var arguments = [DatabaseValueConvertible]()
            var whereConditions = [String]()
            let queries = tagQueries.filter { !$0.isEmpty }
            var joinClause = ""

            if !queries.isEmpty {
                let tagConditions = queries
                    .map { (tagQuery: TransactionTagQuery) -> String in
                        var statements = [String]()

                        if let type = tagQuery.type {
                            statements.append("\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.type.name)' = ?")
                            arguments.append(type)
                        }
                        if let `protocol` = tagQuery.protocol {
                            statements.append("\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.protocol.name)' = ?")
                            arguments.append(`protocol`)
                        }
                        if let contractAddress = tagQuery.contractAddress {
                            statements.append("\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.contractAddress.name)' = ?")
                            arguments.append(contractAddress)
                        }

                        if let address = tagQuery.address {
                            statements.append("LOWER(\(TransactionTagRecord.databaseTableName).'\(TransactionTagRecord.Columns.addresses.name)') LIKE ?")
                            arguments.append("%" + address + "%")
                        }

                        return "(\(statements.joined(separator: " AND ")))"
                    }
                    .joined(separator: " OR ")

                whereConditions.append(tagConditions)
                joinClause = "INNER JOIN \(TransactionTagRecord.databaseTableName) ON \(Transaction.databaseTableName).\(Transaction.Columns.hash.name) = \(TransactionTagRecord.databaseTableName).\(TransactionTagRecord.Columns.transactionHash.name)"
            }

            whereConditions.append("\(Transaction.databaseTableName).\(Transaction.Columns.blockNumber.name) IS NULL")

            let whereClause = whereConditions.count > 0 ? "WHERE \(whereConditions.joined(separator: " AND "))" : ""

            let sql = """
            SELECT \(Transaction.databaseTableName).*
            FROM \(Transaction.databaseTableName)
            \(joinClause)
            \(whereClause)
            """

            let rows = try Row.fetchAll(db.makeStatement(sql: sql), arguments: StatementArguments(arguments))
            return StorageRecords.decode(rows, logger: logger)
        }
    }

    func nonPendingTransactions(from: Address, nonces: [Int]) throws -> [Transaction] {
        try dbPool.read { db in
            let request = Transaction
                .filter(Transaction.Columns.from == from.raw && Transaction.Columns.blockNumber != nil && nonces.contains(Transaction.Columns.nonce))

            return try StorageRecords.decode(Row.fetchAll(db, request), logger: logger)
        }
    }

    /// A block number of another type is ignored, as in `Eip20Storage.lastEvent`.
    public func lastInternalTransaction() throws -> InternalTransaction? {
        try dbPool.read { db in
            let request = InternalTransaction
                .filter(sql: "typeof(\(InternalTransaction.Columns.blockNumber.name)) = 'integer'")
                .order(InternalTransaction.Columns.blockNumber.desc)

            return try StorageRecords.first(Row.fetchCursor(db, request), logger: logger)
        }
    }

    public func internalTransactions() throws -> [InternalTransaction] {
        try dbPool.read { db in
            try StorageRecords.decode(Row.fetchAll(db, InternalTransaction.all()), logger: logger)
        }
    }

    public func internalTransactions(hashes: [Data]) throws -> [InternalTransaction] {
        try dbPool.read { db in
            try StorageChunk.chunks(hashes: hashes).flatMap { chunk in
                try StorageRecords.decode(Row.fetchAll(db, InternalTransaction.filter(chunk.contains(InternalTransaction.Columns.hash))), logger: logger) as [InternalTransaction]
            }
        }
    }

    public func save(internalTransactions: [InternalTransaction]) throws {
        try dbPool.write { db in
            for internalTransaction in internalTransactions {
                try internalTransaction.save(db)
            }
        }
    }

    func tagTokens() throws -> [TagToken] {
        try dbPool.read { db in
            let request = TransactionTagRecord
                .filter(TransactionTagRecord.Columns.protocol != nil)
                .select(TransactionTagRecord.Columns.protocol, TransactionTagRecord.Columns.contractAddress)
                .distinct()
            let rows = try Row.fetchAll(db, request)

            var tagTokens = [TagToken]()
            var skippedCount = 0

            for row in rows {
                do {
                    try tagTokens.append(TagToken(
                        protocol: row.required(TransactionTagRecord.Columns.protocol),
                        contractAddress: row.optional(TransactionTagRecord.Columns.contractAddress)
                    ))
                } catch {
                    skippedCount += 1
                }
            }

            if skippedCount > 0 {
                logger?.error("Skipped \(skippedCount) unreadable tag tokens")
            }

            return tagTokens
        }
    }

    func save(tags: [TransactionTagRecord]) throws {
        try dbPool.write { db in
            for tag in tags {
                try tag.save(db)
            }
        }
    }
}
