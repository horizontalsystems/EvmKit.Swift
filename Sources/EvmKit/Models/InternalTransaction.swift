import BigInt
import Foundation
import GRDB

public class InternalTransaction: Record {
    public let hash: Data
    public let blockNumber: Int
    public let from: Address
    public let to: Address
    public let value: BigUInt
    public let traceId: String

    public init(hash: Data, blockNumber: Int, from: Address, to: Address, value: BigUInt, traceId: String) {
        self.hash = hash
        self.blockNumber = blockNumber
        self.from = from
        self.to = to
        self.value = value
        self.traceId = traceId

        super.init()
    }

    override public class var databaseTableName: String {
        "internalTransactions"
    }

    enum Columns: String, ColumnExpression, CaseIterable {
        case hash
        case blockNumber
        case from
        case to
        case value
        case traceId
    }

    required init(row: Row) throws {
        hash = try row.required(Columns.hash)
        blockNumber = try row.required(Columns.blockNumber)
        from = try Address(raw: row.required(Columns.from))
        to = try Address(raw: row.required(Columns.to))
        value = try row.required(Columns.value)
        traceId = try row.required(Columns.traceId)

        try super.init(row: row)
    }

    override public func encode(to container: inout PersistenceContainer) throws {
        container[Columns.hash] = hash
        container[Columns.blockNumber] = blockNumber
        container[Columns.from] = from.raw
        container[Columns.to] = to.raw
        container[Columns.value] = value
        container[Columns.traceId] = traceId
    }
}
