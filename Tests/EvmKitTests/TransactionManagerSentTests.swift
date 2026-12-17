import BigInt
@testable import EvmKit
import Foundation
import XCTest

final class TransactionManagerSentTests: StorageTestCase {
    private let fileName = "transactions"
    private let address = Address(raw: Data(repeating: 0x11, count: 20))
    private let transaction = Transaction(hash: Data(repeating: 1, count: 32), timestamp: 10, isFailed: false, value: 3, nonce: 1)

    private func makeManager(storage: TransactionStorage) throws -> TransactionManager {
        let blockchain = try RpcBlockchain.instance(
            address: address,
            storage: ApiStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: "api"),
            syncer: FakeRpcSyncer(),
            transactionBuilder: TransactionBuilder(chain: .ethereum, address: address)
        )

        return TransactionManager(
            userAddress: address,
            storage: storage,
            decorationManager: DecorationManager(userAddress: address, storage: storage),
            blockchain: blockchain,
            transactionProvider: EtherscanTransactionProvider(baseUrl: "https://api.example", apiKeys: [], address: address, chainId: 1) { _, _ in [String: Any]() }
        )
    }

    func testSentTransactionIsStored() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let manager = try makeManager(storage: storage)

        XCTAssertEqual(manager.handleSent(transaction: transaction).transaction.hash, transaction.hash)
        XCTAssertNotNil(try storage.transaction(hash: transaction.hash))
    }

    func testSentTransactionIsReturnedWhenStorageFails() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let manager = try makeManager(storage: storage)

        try execute(sql: "DROP TABLE transactions", fileName: fileName)

        XCTAssertThrowsError(try manager.handle(transactions: [transaction]))
        XCTAssertEqual(manager.handleSent(transaction: transaction).transaction.hash, transaction.hash)
    }

    func testSentTransactionIsReturnedWhenWriteFails() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let manager = try makeManager(storage: storage)

        // The transaction has a tag to save only when it is the user's own.
        let transaction = Transaction(hash: transaction.hash, timestamp: 10, isFailed: false, from: address, to: Address(raw: Data(repeating: 0x22, count: 20)), value: 3, input: Data(), nonce: 1)

        try execute(sql: "DROP TABLE transactionTag", fileName: fileName)

        XCTAssertNoThrow(try storage.transactions(hashes: [transaction.hash]))
        XCTAssertThrowsError(try manager.handle(transactions: [transaction]))
        XCTAssertEqual(manager.handleSent(transaction: transaction).transaction.hash, transaction.hash)
    }

    func testMinedTransactionStaysMinedWhenHandledAsSent() throws {
        let storage = try TransactionStorage(databaseDirectoryUrl: directoryUrl, databaseFileName: fileName)
        let manager = try makeManager(storage: storage)

        func transaction(blockNumber: Int?) -> Transaction {
            Transaction(hash: Data(repeating: 1, count: 32), timestamp: 10, isFailed: false, blockNumber: blockNumber, from: address, value: 3, nonce: 1)
        }

        try manager.handle(transactions: [transaction(blockNumber: 100)])
        manager.handleSent(transaction: transaction(blockNumber: nil))

        let stored = try XCTUnwrap(storage.transaction(hash: Data(repeating: 1, count: 32)))
        XCTAssertEqual(stored.blockNumber, 100)
        XCTAssertFalse(stored.isFailed)
        XCTAssertNil(stored.replacedWith)
    }
}

private final class FakeRpcSyncer: IRpcSyncer {
    struct NotAvailable: Error {}

    weak var delegate: IRpcSyncerDelegate?
    let source = "fake"
    let state: SyncerState = .ready

    func start() {}
    func stop() {}

    func fetch<T>(rpc _: JsonRpc<T>) async throws -> T {
        throw NotAvailable()
    }
}
