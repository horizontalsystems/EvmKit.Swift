import BigInt
import Foundation
import GRDB
import HsToolKit

public class Eip20Storage {
    private let dbPool: DatabasePool
    private let logger: Logger?

    init(databaseDirectoryUrl: URL, databaseFileName: String, logger: Logger? = nil) throws {
        self.logger = logger

        let databaseURL = databaseDirectoryUrl.appendingPathComponent("\(databaseFileName).sqlite")

        dbPool = try .evmKitPool(path: databaseURL.path)

        try migrator.migrate(dbPool)
    }

    var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("createEip20Balances") { db in
            try db.create(table: Eip20Balance.databaseTableName) { t in
                t.column(Eip20Balance.Columns.contractAddress.name, .text).notNull()
                t.column(Eip20Balance.Columns.value.name, .text)

                t.primaryKey([Eip20Balance.Columns.contractAddress.name], onConflict: .replace)
            }
        }

        migrator.registerMigration("create Event") { db in
            try db.create(table: Event.databaseTableName) { t in
                t.column(Event.Columns.hash.name, .text).notNull()
                t.column(Event.Columns.contractAddress.name, .text).notNull()
                t.column(Event.Columns.from.name, .text).notNull()
                t.column(Event.Columns.to.name, .text).notNull()
                t.column(Event.Columns.value.name, .text).notNull()
                t.column(Event.Columns.tokenName.name, .text).notNull()
                t.column(Event.Columns.tokenSymbol.name, .text).notNull()
                t.column(Event.Columns.tokenDecimal.name, .text).notNull()
            }
        }

        migrator.registerMigration("add blockNumber to Event") { db in
            try db.alter(table: Event.databaseTableName) { t in
                t.add(column: Event.Columns.blockNumber.name, .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("truncate Event 2") { db in
            try Event.deleteAll(db)
        }

        return migrator
    }
}

public extension Eip20Storage {
    func balance(contractAddress: Address) throws -> BigUInt? {
        try dbPool.read { db in
            try Eip20Balance.filter(Eip20Balance.Columns.contractAddress == contractAddress.hex).fetchOne(db)?.value
        }
    }

    func save(balance: BigUInt, contractAddress: Address) throws {
        try dbPool.write { db in
            try Eip20Balance(contractAddress: contractAddress.hex, value: balance).insert(db)
        }
    }

    /// The event with the highest block number. A block number of another type is ignored: SQLite sorts text above any
    /// integer, so such a row would be returned every time.
    func lastEvent() throws -> Event? {
        try dbPool.read { db in
            let request = Event
                .filter(sql: "typeof(\(Event.Columns.blockNumber.name)) = 'integer'")
                .order(Event.Columns.blockNumber.desc)

            return try StorageRecords.first(Row.fetchCursor(db, request), logger: logger)
        }
    }

    func events() throws -> [Event] {
        try dbPool.read { db in
            try StorageRecords.decode(Row.fetchAll(db, Event.all()), logger: logger)
        }
    }

    func events(hashes: [Data]) throws -> [Event] {
        try dbPool.read { db in
            try StorageChunk.chunks(hashes: hashes).flatMap { chunk in
                try StorageRecords.decode(Row.fetchAll(db, Event.filter(chunk.contains(Event.Columns.hash))), logger: logger) as [Event]
            }
        }
    }

    func save(events: [Event]) throws {
        try dbPool.write { db in
            for event in events {
                try event.save(db)
            }
        }
    }
}
