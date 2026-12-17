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

    func testTransactionWithWrongTypeThrows() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let hash = Data(repeating: 1, count: 32)
        try storage.save(transactions: [Transaction(hash: hash, timestamp: 10, isFailed: false, value: 3)])

        XCTAssertEqual(try storage.transaction(hash: hash)?.value, 3)

        try execute(sql: "UPDATE transactions SET timestamp = 'abc'", fileName: fileName)

        assertInvalidRow(column: "timestamp") { _ = try storage.transaction(hash: hash) }
        assertInvalidRow(column: "timestamp") { _ = try storage.transactionsBefore(tagQueries: [], hash: nil, limit: nil) }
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

    func testEventWithWrongTypeThrows() throws {
        let storage = try Eip20Storage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        try storage.save(events: [event(hash: Data(repeating: 1, count: 32))])

        // The number is stored as text in this column.
        XCTAssertEqual(try storage.events().first?.tokenDecimal, 18)

        try execute(sql: "UPDATE events SET tokenDecimal = 'abc'", fileName: fileName)
        assertInvalidRow(column: "tokenDecimal") { _ = try storage.events() }

        try execute(sql: "UPDATE events SET blockNumber = 'abc'", fileName: fileName)
        assertInvalidRow(column: "blockNumber") { _ = try storage.lastEvent() }
    }

    func testUnknownTagThrows() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let tag = TransactionTag(type: .incoming, protocol: .eip20, contractAddress: address, addresses: [address.hex])
        try storage.save(tags: [TransactionTagRecord(transactionHash: Data(repeating: 1, count: 32), tag: tag)])
        let queue = try databaseQueue(fileName: fileName)

        XCTAssertEqual(try queue.read { try TransactionTagRecord.fetchAll($0) }.first?.tag, tag)
        XCTAssertEqual(try storage.tagTokens().count, 1)

        try execute(sql: "UPDATE transactionTag SET type = 'unknown'", fileName: fileName)
        assertInvalidRow(column: "type") { _ = try queue.read { try TransactionTagRecord.fetchAll($0) } }

        try execute(sql: "UPDATE transactionTag SET protocol = 'unknown'", fileName: fileName)
        assertInvalidRow(column: "protocol") { _ = try storage.tagTokens() }
    }

    func testAccountStateWithWrongTypeThrows() throws {
        let storage = try ApiStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        try storage.save(accountState: AccountState(balance: 100, nonce: 2))

        XCTAssertEqual(try storage.accountState?.balance, 100)

        try execute(sql: "UPDATE account_states SET balance = 'abc'", fileName: fileName)
        assertInvalidRow(column: "balance") { _ = try storage.accountState }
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
