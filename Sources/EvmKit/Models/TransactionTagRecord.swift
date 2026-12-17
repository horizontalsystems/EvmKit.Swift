import Foundation
import GRDB

class TransactionTagRecord: Record {
    let transactionHash: Data
    let tag: TransactionTag

    init(transactionHash: Data, tag: TransactionTag) {
        self.transactionHash = transactionHash
        self.tag = tag

        super.init()
    }

    override class var databaseTableName: String {
        "transactionTag"
    }

    enum Columns: String, ColumnExpression, CaseIterable {
        case transactionHash
        case type
        case `protocol`
        case contractAddress
        case addresses
    }

    required init(row: Row) throws {
        transactionHash = try row.required(Columns.transactionHash)
        tag = try TransactionTag(
            type: row.required(Columns.type),
            protocol: row.optional(Columns.protocol),
            contractAddress: row.optional(Columns.contractAddress),
            addresses: Self.split(row.required(Columns.addresses))
        )

        try super.init(row: row)
    }

    override func encode(to container: inout PersistenceContainer) throws {
        container[Columns.transactionHash] = transactionHash
        container[Columns.type] = tag.type
        container[Columns.protocol] = tag.protocol
        container[Columns.contractAddress] = tag.contractAddress
        container[Columns.addresses] = Self.join(tag.addresses)
    }
}

extension TransactionTagRecord {
    static func split(_ value: String) -> [String] {
        value.split(separator: "|").compactMap { .init(String($0)) }
    }

    static func join(_ values: [String]) -> String {
        values.joined(separator: "|")
    }
}
