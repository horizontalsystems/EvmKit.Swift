@testable import EvmKit
import Foundation
import XCTest

final class StorageInitTests: StorageTestCase {
    private let storages: [(name: String, open: (URL, String) throws -> AnyObject)] = [
        ("TransactionStorage", { try TransactionStorage(databaseDirectoryUrl: $0, databaseFileName: $1) }),
        ("TransactionSyncerStateStorage", { try TransactionSyncerStateStorage(databaseDirectoryUrl: $0, databaseFileName: $1) }),
        ("Eip20Storage", { try Eip20Storage(databaseDirectoryUrl: $0, databaseFileName: $1) }),
        ("ApiStorage", { try ApiStorage(databaseDirectoryUrl: $0, databaseFileName: $1) }),
    ]

    func testMissingDirectoryThrows() {
        let missingUrl = directoryUrl.appendingPathComponent("missing", isDirectory: true)

        for storage in storages {
            XCTAssertThrowsError(try storage.open(missingUrl, storage.name), storage.name)
        }
    }

    func testGarbageFileThrows() throws {
        for storage in storages {
            let url = directoryUrl.appendingPathComponent("\(storage.name).sqlite")
            try Data(repeating: 0xAB, count: 8192).write(to: url)

            XCTAssertThrowsError(try storage.open(directoryUrl, storage.name), storage.name)
        }
    }

    func testSecondPoolOnOpenFileSucceeds() throws {
        for storage in storages {
            let first = try storage.open(directoryUrl, storage.name)
            XCTAssertNoThrow(try storage.open(directoryUrl, storage.name), storage.name)
            withExtendedLifetime(first) {}
        }
    }
}
