import Foundation
import GRDB
import HsToolKit

public enum StorageError: Error {
    /// A column is missing, or holds a value that cannot be converted to the expected type.
    case invalidRow(column: String)
}

extension DatabasePool {
    /// How long an access waits for a lock held by another connection, e.g. by the pool of a previous kit instance that is still closing.
    private static let busyTimeout: TimeInterval = 1

    static func evmKitPool(path: String) throws -> DatabasePool {
        var configuration = Configuration()
        configuration.busyMode = .timeout(busyTimeout)

        return try DatabasePool(path: path, configuration: configuration)
    }
}

extension Row {
    /// The value of a non-optional column. GRDB's subscript traps on NULL and on a value of another type, this one throws.
    func required<T: DatabaseValueConvertible>(_ column: some ColumnExpression) throws -> T {
        guard let value: T = try optional(column) else {
            throw StorageError.invalidRow(column: column.name)
        }

        return value
    }

    /// The value of an optional column, `nil` for NULL. Throws on a value of another type.
    func optional<T: DatabaseValueConvertible>(_ column: some ColumnExpression) throws -> T? {
        let databaseValue: DatabaseValue? = self[column]

        guard let databaseValue, !databaseValue.isNull else {
            return nil
        }

        guard let value = T.fromDatabaseValue(databaseValue) else {
            throw StorageError.invalidRow(column: column.name)
        }

        return value
    }
}

enum StorageChunk {
    /// The lowest limit of variables in one SQLite statement among the supported systems.
    private static let maxVariablesCount = 999

    /// Unique hashes split into lists that fit into an `IN` clause. Without duplicates no row is returned by two chunks.
    static func chunks(hashes: [Data]) -> [[Data]] {
        let hashes = Array(Set(hashes))

        return stride(from: 0, to: hashes.count, by: maxVariablesCount).map {
            Array(hashes[$0 ..< min($0 + maxVariablesCount, hashes.count)])
        }
    }
}

extension Logger {
    /// Logs a storage error without row data or SQL arguments: `DatabaseError.description` may include them, its message does not.
    func storageError(_ error: Error, context: String) {
        let description: String

        if let databaseError = error as? DatabaseError {
            description = "DatabaseError(\(databaseError.extendedResultCode.rawValue)): \(databaseError.message ?? "no message")"
        } else if case let StorageError.invalidRow(column) = error {
            description = "StorageError.invalidRow(\(column))"
        } else {
            description = String(reflecting: type(of: error))
        }

        self.error(description, context: [context])
    }
}
