import BigInt
import Foundation
import HsCryptoKit

public struct EIP712Type: Codable {
    let name: String
    let type: String
}

public struct EIP712Domain: Codable {
    let name: String
    let version: String
    let chainId: Int
    let verifyingContract: String
}

public struct EIP712TypedData: Codable {
    public let types: [String: [EIP712Type]]
    public let primaryType: String
    public let domain: JSON
    public let message: JSON

    /// The limit of nested objects and arrays. The data comes from dApps and is processed recursively, so a deeply nested
    /// document could exhaust the stack.
    private static let maxDepth = 128

    public static func parseFrom(rawJson: Data) throws -> EIP712TypedData {
        try validateDepth(rawJson: rawJson)

        let decoder = JSONDecoder()
        return try decoder.decode(EIP712TypedData.self, from: rawJson)
    }

    private static func validateDepth(rawJson: Data) throws {
        var depth = 0
        var isString = false
        var isEscaped = false

        for byte in rawJson {
            switch byte {
            case 0:
                // Not UTF-8: `JSONDecoder` also accepts UTF-16 and UTF-32, where single bytes do not tell the structure.
                throw AbiError.invalidEncoding
            case _ where isEscaped:
                isEscaped = false
            case UInt8(ascii: "\\") where isString:
                isEscaped = true
            case UInt8(ascii: "\""):
                isString.toggle()
            case UInt8(ascii: "{") where !isString, UInt8(ascii: "[") where !isString:
                depth += 1

                guard depth <= maxDepth else {
                    throw AbiError.tooDeep
                }
            case UInt8(ascii: "}") where !isString, UInt8(ascii: "]") where !isString:
                depth -= 1
            default: ()
            }
        }
    }

    /// Splits the outermost (last) array level off a type: `Person[2][]` is a dynamic array of `Person[2]`.
    /// Returns nil when the type is not an array.
    private static func arrayType(_ type: String) throws -> (element: String, count: Int?)? {
        guard type.hasSuffix("]") else {
            return nil
        }

        guard let bracket = type.lastIndex(of: "["), bracket != type.startIndex else {
            throw AbiError.invalidArray
        }

        let element = String(type[..<bracket])
        let countString = type[type.index(after: bracket)...].dropLast()

        guard !countString.isEmpty else {
            return (element: element, count: nil)
        }

        guard countString.allSatisfy({ "0" ... "9" ~= $0 }), let count = Int(countString) else {
            throw AbiError.invalidArrayIndex
        }

        return (element: element, count: count)
    }

    /// Keeps what is hashed: the fields that are declared in `types`, at every level.
    private func sanitized(json: JSON, type: String, depth: Int = 0) -> JSON {
        // Such data is not signed either, see `encodeField`.
        guard depth <= Self.maxDepth else {
            return json
        }

        switch json {
        case let .object(object):
            var sanitizedObject = [String: JSON]()

            for (key, value) in object {
                if let currentTypes = types[type], let currentType = currentTypes.first(where: { $0.name == key }) {
                    sanitizedObject[key] = sanitized(json: value, type: currentType.type, depth: depth + 1)
                }
            }

            return .object(sanitizedObject)
        case let .array(array):
            let elementType = (try? Self.arrayType(type))?.element ?? type
            return .array(array.map { sanitized(json: $0, type: elementType, depth: depth + 1) })
        default:
            return json
        }
    }
}

public extension EIP712TypedData {
    var sanitizedMessage: JSON {
        sanitized(json: message, type: primaryType)
    }

    /// The domain with only the fields declared in `EIP712Domain`, which are the ones covered by the signature.
    var sanitizedDomain: JSON {
        sanitized(json: domain, type: "EIP712Domain")
    }

    var typeHash: Data {
        encodeType(primaryType: primaryType).sha3
    }

    func signHash() throws -> Data {
        guard types["EIP712Domain"] != nil, types[primaryType] != nil else {
            throw AbiError.missingType
        }

        let data = try Data(bytes: [0x19, 0x01]) + encodeData(data: domain, type: "EIP712Domain").sha3 + encodeData(data: message, type: primaryType).sha3
        return data.sha3
    }

    /// The type and all types reachable from it. Iterative, every type is visited once.
    internal func findDependencies(primaryType: String) -> Set<String> {
        var found = Set<String>()
        var pending = [primaryType]

        while let type = pending.popLast() {
            let baseType = String(type.prefix { $0 != "[" })

            guard !found.contains(baseType), let fields = types[baseType] else {
                continue
            }

            found.insert(baseType)
            pending.append(contentsOf: fields.map(\.type))
        }

        return found
    }

    func encodeType(primaryType: String) -> Data {
        var depSet = findDependencies(primaryType: primaryType)
        depSet.remove(primaryType)

        let sorted = [primaryType] + Array(depSet).sorted()
        let encoded: String = sorted.map { type in
            let param = (types[type] ?? []).map { "\($0.type) \($0.name)" }.joined(separator: ",")
            return "\(type)(\(param))"
        }.joined()

        return encoded.data(using: .utf8) ?? Data()
    }

    func encodeData(data: JSON, type: String) throws -> Data {
        try encodeData(data: data, type: type, context: EncodingContext(), depth: 0)
    }

    private func encodeData(data: JSON, type: String, context: EncodingContext, depth: Int) throws -> Data {
        guard depth <= Self.maxDepth else {
            throw AbiError.tooDeep
        }

        guard case .object = data else {
            throw AbiError.invalidStruct
        }

        let fields = types[type] ?? []

        // With a repeated name one value would be hashed by two types, but shown by one of them.
        guard Set(fields.map(\.name)).count == fields.count else {
            throw AbiError.invalidStruct
        }

        let typeHash: Data

        if let cachedHash = context.typeHashes[type] {
            typeHash = cachedHash
        } else {
            typeHash = encodeType(primaryType: type).sha3
            context.typeHashes[type] = typeHash
        }

        var values = try [ABIValue(typeHash, type: .bytes(32))]

        for field in fields {
            try values.append(encodeField(rawType: field.type, value: data[field.name] ?? JSON.null, context: context, depth: depth + 1))
        }

        let encoder = ABIEncoder()
        try encoder.encode(tuple: values)

        return encoder.data
    }

    private func encodeField(rawType: String, value: JSON, context: EncodingContext, depth: Int) throws -> ABIValue {
        guard depth <= Self.maxDepth else {
            throw AbiError.tooDeep
        }

        if types[rawType] != nil {
            let structHash = try value == .null
                ? Data(repeating: 0, count: 32)
                : encodeData(data: value, type: rawType, context: context, depth: depth).sha3

            return try ABIValue(structHash, type: .bytes(32))
        }

        if let arrayType = try Self.arrayType(rawType) {
            guard case let .array(elements) = value else {
                throw AbiError.invalidArray
            }

            if let count = arrayType.count, count != elements.count {
                throw AbiError.invalidArrayCount
            }

            let encoder = ABIEncoder()
            let values = try elements.map {
                try encodeField(rawType: arrayType.element, value: $0, context: context, depth: depth + 1)
            }
            try encoder.encode(tuple: values)

            return try ABIValue(encoder.data.sha3, type: .bytes(32))
        }

        return try makeABIValue(data: value, type: rawType)
    }

    private func makeABIValue(data: JSON, type: String) throws -> ABIValue {
        if type == "string", let value = data.stringValue {
            return try ABIValue(Data(value.utf8).sha3, type: .bytes(32))
        } else if type == "bytes", let value = data.stringValue {
            return try ABIValue(Self.hexData(value).sha3, type: .bytes(32))
        } else if type == "bool", let value = data.boolValue {
            return try ABIValue(value, type: .bool)
        } else if type == "address", let value = data.stringValue {
            guard let address = try EthereumAddress(data: Self.hexData(value)) else {
                throw AbiError.invalidAddress
            }
            return .address(address)
        } else if type.hasPrefix("uint") {
            let size = try parseIntSize(type: type, prefix: "uint")
            if let value = data.doubleValue.flatMap({ BigUInt(exactly: $0) }) ?? data.stringValue.flatMap({ BigUInt(value: $0) }) {
                return try ABIValue(value, type: .uint(bits: size))
            }
        } else if type.hasPrefix("int") {
            let size = try parseIntSize(type: type, prefix: "int")
            if let value = data.doubleValue.flatMap({ BigInt(exactly: $0) }) ?? data.stringValue.flatMap({ BigInt(value: $0) }) {
                return try ABIValue(value, type: .int(bits: size))
            }
        } else if type.hasPrefix("bytes"), let length = Int(type.dropFirst("bytes".count)), type == "bytes\(length)", 1 ... 32 ~= length, let value = data.stringValue {
            let bytes = try value.hasPrefix("0x") ? Self.hexData(value) : Data(value.utf8)

            guard bytes.count <= length else {
                throw AbiError.invalidBytesLength
            }

            return try ABIValue(bytes + Data(repeating: 0, count: 32 - bytes.count), type: .bytes(32))
        }

        throw AbiError.invalidAbi
    }

    /// Strict, unlike `hs.hexData`, which ignores an odd last digit and accepts a sign in a pair.
    private static func hexData(_ string: String) throws -> Data {
        let hex = string.hs.stripHexPrefix()

        guard hex.utf8.count % 2 == 0, hex.utf8.allSatisfy(\.isHexDigit), let data = hex.hs.hexData else {
            throw AbiError.invalidHex
        }

        return data
    }

    private func parseIntSize(type: String, prefix: String) throws -> Int {
        let sizeString = type.dropFirst(prefix.count)

        // `int` and `uint` are aliases of the 256-bit types.
        guard !sizeString.isEmpty else {
            return 256
        }

        // Compared as a string, so `uint08` and `uint+8` are rejected.
        guard let size = Int(sizeString), String(size) == sizeString, 8 ... 256 ~= size, size % 8 == 0 else {
            throw AbiError.invalidIntSize
        }

        return size
    }

    /// Shared by one encoding, so the type hash is calculated once and not for each value of the type.
    private final class EncodingContext {
        var typeHashes = [String: Data]()
    }

    internal enum AbiError: Error {
        case invalidIntSize
        case invalidArray
        case invalidArrayIndex
        case invalidAbi
        case missingType
        case invalidEncoding
        case tooDeep
        case invalidStruct
        case invalidArrayCount
        case invalidAddress
        case invalidBytesLength
        case invalidHex
    }
}

private extension BigInt {
    /// A decimal number with an optional leading minus, or a hexadecimal one with `0x` and no sign.
    init?(value: String) {
        let isNegative = value.hasPrefix("-")
        let unsigned = isNegative ? String(value.dropFirst()) : value

        guard !isNegative || !unsigned.hasPrefix("0x"), let magnitude = BigUInt(value: unsigned) else {
            return nil
        }

        self.init(sign: isNegative ? .minus : .plus, magnitude: magnitude)
    }
}

private extension BigUInt {
    /// A decimal number, or a hexadecimal one with `0x`. Only digits are accepted: `BigUInt` parses a long string in chunks
    /// and allows a sign in each of them, so `1+000000000000000005` would become another number.
    init?(value: String) {
        if value.hasPrefix("0x") {
            let digits = value.dropFirst(2)

            guard digits.utf8.allSatisfy(\.isHexDigit) else {
                return nil
            }

            self.init(digits, radix: 16)
        } else {
            guard value.utf8.allSatisfy({ UInt8(ascii: "0") ... UInt8(ascii: "9") ~= $0 }) else {
                return nil
            }

            self.init(value)
        }
    }
}

private extension Data {
    var sha3: Data {
        Crypto.sha3(self)
    }
}
