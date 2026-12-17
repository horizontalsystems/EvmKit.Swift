import BigInt
import Foundation
import GRDB

public class Transaction: Record {
    public let hash: Data
    public let timestamp: Int
    public var isFailed: Bool

    public let blockNumber: Int?
    public let transactionIndex: Int?
    public let from: Address?
    public let to: Address?
    public let value: BigUInt?
    public let input: Data?
    public let nonce: Int?
    public let gasPrice: Int?
    public let maxFeePerGas: Int?
    public let maxPriorityFeePerGas: Int?
    public let gasLimit: Int?
    public let gasUsed: Int?

    public var replacedWith: Data?

    public init(hash: Data, timestamp: Int, isFailed: Bool, blockNumber: Int? = nil, transactionIndex: Int? = nil, from: Address? = nil, to: Address? = nil, value: BigUInt? = nil, input: Data? = nil, nonce: Int? = nil, gasPrice: Int? = nil, maxFeePerGas: Int? = nil, maxPriorityFeePerGas: Int? = nil, gasLimit: Int? = nil, gasUsed: Int? = nil, replacedWith: Data? = nil) {
        self.hash = hash
        self.timestamp = timestamp
        self.isFailed = isFailed
        self.blockNumber = blockNumber
        self.transactionIndex = transactionIndex
        self.from = from
        self.to = to
        self.value = value
        self.input = input
        self.nonce = nonce
        self.gasPrice = gasPrice
        self.maxFeePerGas = maxFeePerGas
        self.maxPriorityFeePerGas = maxPriorityFeePerGas
        self.gasLimit = gasLimit
        self.gasUsed = gasUsed
        self.replacedWith = replacedWith

        super.init()
    }

    override public class var databaseTableName: String {
        "transactions"
    }

    enum Columns: String, ColumnExpression {
        case hash
        case timestamp
        case isFailed
        case blockNumber
        case transactionIndex
        case from
        case to
        case value
        case input
        case nonce
        case gasPrice
        case maxFeePerGas
        case maxPriorityFeePerGas
        case gasLimit
        case gasUsed
        case replacedWith
    }

    required init(row: Row) throws {
        hash = try row.required(Columns.hash)
        timestamp = try row.required(Columns.timestamp)
        isFailed = try row.required(Columns.isFailed)
        blockNumber = try row.optional(Columns.blockNumber)
        transactionIndex = try row.optional(Columns.transactionIndex)
        from = try row.optional(Columns.from).map { Address(raw: $0) }
        to = try row.optional(Columns.to).map { Address(raw: $0) }
        value = try row.optional(Columns.value)
        input = try row.optional(Columns.input)
        nonce = try row.optional(Columns.nonce)
        gasPrice = try row.optional(Columns.gasPrice)
        maxFeePerGas = try row.optional(Columns.maxFeePerGas)
        maxPriorityFeePerGas = try row.optional(Columns.maxPriorityFeePerGas)
        gasLimit = try row.optional(Columns.gasLimit)
        gasUsed = try row.optional(Columns.gasUsed)
        replacedWith = try row.optional(Columns.replacedWith)

        try super.init(row: row)
    }

    override public func encode(to container: inout PersistenceContainer) throws {
        container[Columns.hash] = hash
        container[Columns.timestamp] = timestamp
        container[Columns.isFailed] = isFailed
        container[Columns.blockNumber] = blockNumber
        container[Columns.transactionIndex] = transactionIndex
        container[Columns.from] = from?.raw
        container[Columns.to] = to?.raw
        container[Columns.value] = value
        container[Columns.input] = input
        container[Columns.nonce] = nonce
        container[Columns.gasPrice] = gasPrice
        container[Columns.maxFeePerGas] = maxFeePerGas
        container[Columns.maxPriorityFeePerGas] = maxPriorityFeePerGas
        container[Columns.gasLimit] = gasLimit
        container[Columns.gasUsed] = gasUsed
        container[Columns.replacedWith] = replacedWith
    }
}

public extension Transaction {
    var description: String {
        "[hash: \(hash.hs.hexString); nonce: \(nonce?.description ?? "nil"); blockNumber: \(blockNumber.map { "\($0)" } ?? "nil"); transactionIndex: \(transactionIndex.map { "\($0)" } ?? "nil"); from: \(from?.hex ?? "nil"); to: \(to?.hex ?? "nil"); value: \(value); gasPrice: \(gasPrice); gas: \(gasLimit)]"
    }
}
