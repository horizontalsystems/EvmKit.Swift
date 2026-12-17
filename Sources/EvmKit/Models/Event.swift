import BigInt
import Foundation
import GRDB

public class Event: Record {
    public let hash: Data
    public let blockNumber: Int
    public let contractAddress: Address
    public let from: Address
    public let to: Address
    public let value: BigUInt
    public let tokenName: String
    public let tokenSymbol: String
    public let tokenDecimal: Int

    public init(hash: Data, blockNumber: Int, contractAddress: Address, from: Address, to: Address, value: BigUInt, tokenName: String, tokenSymbol: String, tokenDecimal: Int) {
        self.hash = hash
        self.blockNumber = blockNumber
        self.contractAddress = contractAddress
        self.from = from
        self.to = to
        self.value = value
        self.tokenName = tokenName
        self.tokenSymbol = tokenSymbol
        self.tokenDecimal = tokenDecimal

        super.init()
    }

    override public class var databaseTableName: String {
        "events"
    }

    enum Columns: String, ColumnExpression {
        case hash
        case blockNumber
        case contractAddress
        case from
        case to
        case value
        case tokenName
        case tokenSymbol
        case tokenDecimal
    }

    public required init(row: Row) throws {
        hash = try row.required(Columns.hash)
        blockNumber = try row.required(Columns.blockNumber)
        contractAddress = try Address(raw: row.required(Columns.contractAddress))
        from = try Address(raw: row.required(Columns.from))
        to = try Address(raw: row.required(Columns.to))
        value = try row.required(Columns.value)
        tokenName = try row.required(Columns.tokenName)
        tokenSymbol = try row.required(Columns.tokenSymbol)
        tokenDecimal = try Self.tokenDecimal(row: row)

        try super.init(row: row)
    }

    /// The column has text affinity, so SQLite stores the number as text and `Int.fromDatabaseValue` does not accept it.
    private static func tokenDecimal(row: Row) throws -> Int {
        let string: String = try row.required(Columns.tokenDecimal)

        guard let value = Int(string) else {
            throw StorageError.invalidRow(column: Columns.tokenDecimal.name)
        }

        return value
    }

    override public func encode(to container: inout PersistenceContainer) throws {
        container[Columns.hash] = hash
        container[Columns.blockNumber] = blockNumber
        container[Columns.contractAddress] = contractAddress.raw
        container[Columns.from] = from.raw
        container[Columns.to] = to.raw
        container[Columns.value] = value
        container[Columns.tokenName] = tokenName
        container[Columns.tokenSymbol] = tokenSymbol
        container[Columns.tokenDecimal] = tokenDecimal
    }
}
