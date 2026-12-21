import BigInt
import Foundation
import GRDB

class ApiStorage {
    private let dbPool: DatabasePool

    init(databaseDirectoryUrl: URL, databaseFileName: String) throws {
        let databaseURL = databaseDirectoryUrl.appendingPathComponent("\(databaseFileName).sqlite")

        dbPool = try .evmKitPool(path: databaseURL.path)

        try migrator.migrate(dbPool)
    }

    var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("createBlockchainStates") { db in
            try db.create(table: BlockchainState.databaseTableName) { t in
                t.column(BlockchainState.Columns.primaryKey.name, .text).notNull()
                t.column(BlockchainState.Columns.lastBlockHeight.name, .integer)

                t.primaryKey([BlockchainState.Columns.primaryKey.name], onConflict: .replace)
            }
        }

        migrator.registerMigration("createAccountStates") { db in
            if try db.tableExists("ethereumBalance") {
                try db.drop(table: "ethereumBalance")
            }

            try db.create(table: AccountState.databaseTableName) { t in
                t.column(AccountState.Columns.primaryKey.name, .text).notNull()
                t.column(AccountState.Columns.balance.name, .text).notNull()
                t.column(AccountState.Columns.nonce.name, .integer).notNull()

                t.primaryKey([AccountState.Columns.primaryKey.name], onConflict: .replace)
            }
        }

        return migrator
    }
}

extension ApiStorage: IApiStorage {
    var lastBlockHeight: Int? {
        get throws {
            try dbPool.read { db in
                try BlockchainState.fetchOne(db)?.lastBlockHeight
            }
        }
    }

    func save(lastBlockHeight: Int) throws {
        try dbPool.write { db in
            // Not read first: the row has no other value, and an unreadable one is replaced.
            let state = BlockchainState()
            state.lastBlockHeight = lastBlockHeight
            try state.insert(db)
        }
    }

    var accountState: AccountState? {
        get throws {
            try dbPool.read { db in
                try AccountState.fetchOne(db)
            }
        }
    }

    func save(accountState: AccountState) throws {
        try dbPool.write { db in
            try accountState.save(db)
        }
    }
}
