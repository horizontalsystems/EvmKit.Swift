import BigInt
@testable import EvmKit
import Foundation
import GRDB
import XCTest

final class StorageDecodingTests: StorageTestCase {
    private let fileName = "storage"
    private let address = Address(raw: Data(repeating: 0x11, count: 20))

    private func event(hash: Data) -> Event {
        Event(hash: hash, blockNumber: 5, contractAddress: address, from: address, to: address, value: 7, tokenName: "Token", tokenSymbol: "TKN", tokenDecimal: 18)
    }

    func testTransactionWithWrongTypeThrowsAloneAndIsSkippedInList() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let hash = Data(repeating: 1, count: 32)
        try storage.save(transactions: [Transaction(hash: hash, timestamp: 10, isFailed: false, value: 3)])

        XCTAssertEqual(try storage.transaction(hash: hash)?.value, 3)

        try execute(sql: "UPDATE transactions SET timestamp = 'abc'", fileName: fileName)

        assertInvalidRow(column: "timestamp") { _ = try storage.transaction(hash: hash) }
        // A list skips the row, so it does not fail on every read.
        XCTAssertEqual(try storage.transactionsBefore(tagQueries: [], hash: nil, limit: nil).count, 0)
    }

    /// A page skips an unreadable row and still has `limit` items, or the list would be taken as fully loaded.
    func testPageWithUnreadableRowIsFull() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let hashes = (1 ... 6).map { Data(repeating: UInt8($0), count: 32) }
        try storage.save(transactions: hashes.enumerated().map { index, hash in
            Transaction(hash: hash, timestamp: 100 - index, isFailed: false)
        })

        try execute(sql: "UPDATE transactions SET nonce = 'abc' WHERE hash = ?", arguments: [hashes[1]], fileName: fileName)

        let firstPage = try storage.transactionsBefore(tagQueries: [], hash: nil, limit: 3)
        XCTAssertEqual(firstPage.map(\.hash), [hashes[0], hashes[2], hashes[3]])

        let secondPage = try storage.transactionsBefore(tagQueries: [], hash: firstPage.last?.hash, limit: 3)
        XCTAssertEqual(secondPage.map(\.hash), [hashes[4], hashes[5]])
    }

    func testTransactionWithWrongTypeInOptionalColumnThrows() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let hash = Data(repeating: 1, count: 32)
        try storage.save(transactions: [Transaction(hash: hash, timestamp: 10, isFailed: false)])
        try execute(sql: "UPDATE transactions SET nonce = 'abc'", fileName: fileName)

        assertInvalidRow(column: "nonce") { _ = try storage.transaction(hash: hash) }
    }

    func testTransactionWithNullThrows() {
        assertInvalidRow(column: "hash") { _ = try Transaction(row: Row(["hash": nil, "timestamp": 1, "isFailed": false])) }
    }

    /// The table has no primary key and a sync never rewrites a row it has passed, so a bad row must not block the reads.
    func testUnreadableEventRowsAreSkipped() throws {
        let storage = try Eip20Storage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let hashes = (1 ... 4).map { Data(repeating: UInt8($0), count: 32) }
        try storage.save(events: hashes.enumerated().map { index, hash in
            Event(hash: hash, blockNumber: 10 + index, contractAddress: address, from: address, to: address, value: 7, tokenName: "Token", tokenSymbol: "TKN", tokenDecimal: 18)
        })

        // The number is stored as text in this column.
        XCTAssertEqual(try storage.events().first?.tokenDecimal, 18)

        // Text sorts above any integer, so this row would come first by block number. The next one has a bad other column.
        try execute(sql: "UPDATE events SET blockNumber = 'abc' WHERE hash = ?", arguments: [hashes[3]], fileName: fileName)
        try execute(sql: "UPDATE events SET tokenDecimal = 'abc' WHERE hash = ?", arguments: [hashes[2]], fileName: fileName)

        XCTAssertEqual(try storage.lastEvent()?.blockNumber, 11)
        XCTAssertEqual(try Set(storage.events().map(\.hash)), Set(hashes[0 ... 1]))
        XCTAssertEqual(try Set(storage.events(hashes: hashes).map(\.hash)), Set(hashes[0 ... 1]))
    }

    func testUnknownTagThrowsAsRecordAndIsSkippedInTagTokens() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let tag = TransactionTag(type: .incoming, protocol: .eip20, contractAddress: address, addresses: [address.hex])
        try storage.save(tags: [TransactionTagRecord(transactionHash: Data(repeating: 1, count: 32), tag: tag)])
        let queue = try databaseQueue(fileName: fileName)

        XCTAssertEqual(try queue.read { try TransactionTagRecord.fetchAll($0) }.first?.tag, tag)
        XCTAssertEqual(try storage.tagTokens().count, 1)

        try execute(sql: "UPDATE transactionTag SET type = 'unknown'", fileName: fileName)
        assertInvalidRow(column: "type") { _ = try queue.read { try TransactionTagRecord.fetchAll($0) } }

        try execute(sql: "UPDATE transactionTag SET protocol = 'unknown'", fileName: fileName)
        XCTAssertEqual(try storage.tagTokens().count, 0)
    }

    func testAccountStateWithWrongTypeThrows() throws {
        let storage = try ApiStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        try storage.save(accountState: AccountState(balance: 100, nonce: 2))

        XCTAssertEqual(try storage.accountState?.balance, 100)

        try execute(sql: "UPDATE account_states SET balance = 'abc'", fileName: fileName)
        assertInvalidRow(column: "balance") { _ = try storage.accountState }
    }

    /// A save after the kit has started without the cached values must replace an unreadable row, or every later read fails.
    func testSaveReplacesUnreadableApiRows() throws {
        let storage = try ApiStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        try storage.save(lastBlockHeight: 10)
        try storage.save(accountState: AccountState(balance: 100, nonce: 2))

        try execute(sql: "UPDATE blockchainStates SET lastBlockHeight = 'abc'", fileName: fileName)
        try execute(sql: "UPDATE account_states SET balance = 'abc'", fileName: fileName)

        assertInvalidRow(column: "lastBlockHeight") { _ = try storage.lastBlockHeight }
        assertInvalidRow(column: "balance") { _ = try storage.accountState }

        try storage.save(lastBlockHeight: 20)
        try storage.save(accountState: AccountState(balance: 300, nonce: 4))

        XCTAssertEqual(try storage.lastBlockHeight, 20)
        XCTAssertEqual(try storage.accountState?.balance, 300)
        XCTAssertEqual(try storage.accountState?.nonce, 4)
    }

    func testLargeHashListsAreRead() throws {
        let hashes = (0 ..< 2500).map { Data(BigUInt(1_000_000 + $0).serialize()) }

        let transactionStorage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: "transactions")
        try transactionStorage.save(transactions: hashes.map { Transaction(hash: $0, timestamp: 1, isFailed: false) })
        let transactions = try transactionStorage.transactions(hashes: hashes)
        XCTAssertEqual(transactions.count, hashes.count)
        XCTAssertEqual(Set(transactions.map(\.hash)), Set(hashes))

        let eip20Storage = try Eip20Storage(databaseDirectoryUrl: directoryUrl, databaseFileName: "events")
        try eip20Storage.save(events: hashes.map { event(hash: $0) })
        // Repeated hashes must not return an event twice.
        XCTAssertEqual(try eip20Storage.events(hashes: hashes + hashes).count, hashes.count)
    }
}
