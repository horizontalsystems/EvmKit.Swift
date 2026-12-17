@testable import EvmKit
import Foundation
import GRDB
import XCTest

/// Gives each test its own directory and raw SQL access to the database files in it.
class StorageTestCase: XCTestCase {
    private(set) var directoryUrl: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directoryUrl = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directoryUrl, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directoryUrl)
        directoryUrl = nil

        try super.tearDownWithError()
    }

    func databaseQueue(fileName: String) throws -> DatabaseQueue {
        try DatabaseQueue(path: directoryUrl.appendingPathComponent("\(fileName).sqlite").path)
    }

    func execute(sql: String, arguments: StatementArguments = StatementArguments(), fileName: String) throws {
        try databaseQueue(fileName: fileName).write { try $0.execute(sql: sql, arguments: arguments) }
    }

    func assertInvalidRow(column: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard case let StorageError.invalidRow(errorColumn) = error else {
                return XCTFail("Unexpected error \(error)", file: file, line: line)
            }

            XCTAssertEqual(errorColumn, column, file: file, line: line)
        }
    }
}
