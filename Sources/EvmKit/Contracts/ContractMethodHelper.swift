import BigInt
import Foundation
import HsCryptoKit
import HsExtensions

public struct Data32 {
    let data: Data
}

public class ContractMethodHelper {
    public struct DynamicStructParameter {
        let arguments: [Any]

        public init(_ arguments: [Any]) {
            self.arguments = arguments
        }
    }

    public struct StaticStructParameter {
        let arguments: [Any]

        public init(_ arguments: [Any]) {
            self.arguments = arguments
        }
    }

    public struct MulticallParameters {
        let arguments: [Any]

        public init(_ arguments: [Any]) {
            self.arguments = arguments
        }
    }

    public static func encodedABI(methodId: Data, arguments: [Any]) -> Data {
        var data = methodId
        var arraysData = Data()

        for argument in arguments {
            switch argument {
            case let argument as BigUInt:
                data += prePad(data32: argument.serialize())
            case let argument as String:
                data += prePad(data32: BigUInt(arguments.count * 32 + arraysData.count).serialize())
                arraysData += encode(string: argument) ?? Data()
            case let argument as Address:
                data += prePad(data32: argument.raw)
            case let argument as Data32:
                data += prePad(data32: argument.data)
            case let argument as [Address]:
                data += prePad(data32: BigUInt(arguments.count * 32 + arraysData.count).serialize())
                arraysData += encode(data32Array: argument.map(\.raw))
            case let argument as Data:
                data += prePad(data32: BigUInt(arguments.count * 32 + arraysData.count).serialize())
                arraysData += prePad(data32: BigUInt(argument.count).serialize()) + argument
            case let argument as DynamicStructParameter:
                data += prePad(data32: BigUInt(arguments.count * 32 + arraysData.count).serialize())
                arraysData += encodedABI(methodId: Data(), arguments: argument.arguments)
            case let argument as MulticallParameters:
                data += prePad(data32: BigUInt(arguments.count * 32 + arraysData.count).serialize())
                arraysData += encode(dataArray: argument.arguments.compactMap { $0 as? Data })
            default:
                ()
            }
        }

        return data + arraysData
    }

    /// Decodes like `decodeABIThrowing`. When the data is malformed, every element of the result is `NSNull`, so a caller that
    /// reads an element by index and casts it with `as?` gets `nil`.
    public class func decodeABI(inputArguments: Data, argumentTypes: [Any]) -> [Any] {
        (try? decodeABIThrowing(inputArguments: inputArguments, argumentTypes: argumentTypes)) ?? [Any](repeating: NSNull(), count: argumentTypes.count)
    }

    /// The data comes from contracts, nodes and dApps, so every offset and length in it is checked.
    public class func decodeABIThrowing(inputArguments: Data, argumentTypes: [Any]) throws -> [Any] {
        let reader = DecodeReader(data: inputArguments)
        var position = 0
        var parsedArguments = [Any]()

        for type in argumentTypes {
            switch type {
            case is BigUInt.Type:
                try parsedArguments.append(BigUInt(reader.word(at: position)))
                position += 32

            case is [BigUInt].Type:
                let words = try reader.wordArray(at: reader.int(at: position))
                parsedArguments.append(words.map { BigUInt($0) })
                position += 32

            case is Address.Type:
                try parsedArguments.append(Address(raw: reader.word(at: position)))
                position += 32

            case is [Address].Type:
                let words = try reader.wordArray(at: reader.int(at: position))
                parsedArguments.append(words.map { Address(raw: $0) })
                position += 32

            case is Data.Type:
                try parsedArguments.append(reader.data(at: reader.int(at: position)))
                position += 32

            case is [Data].Type:
                try parsedArguments.append(reader.wordArray(at: reader.int(at: position)))
                position += 32

            case is MulticallParameters.Type:
                try parsedArguments.append(reader.dataArray(at: reader.int(at: position)))
                position += 32

            case let object as DynamicStructParameter:
                let data = try reader.suffix(from: reader.int(at: position))
                try parsedArguments.append(decodeABIThrowing(inputArguments: data, argumentTypes: object.arguments))
                position += 32

            case let object as StaticStructParameter:
                let data = try reader.suffix(from: position)
                try parsedArguments.append(decodeABIThrowing(inputArguments: data, argumentTypes: object.arguments))
                position += 32 * object.arguments.count

            default: ()
            }
        }

        return parsedArguments
    }

    public static func methodId(signature: String) -> Data {
        Crypto.sha3(Data(signature.utf8))[0 ... 3]
    }

    private static func encode(data32Array: [Data]) -> Data {
        var data = prePad(data32: BigUInt(data32Array.count).serialize())

        for item in data32Array {
            data += prePad(data32: item)
        }

        return data
    }

    private static func encode(string: String) -> Data? {
        guard let stringData = string.data(using: .utf8) else {
            return nil
        }

        let count = stringData.count
        var data = prePad(data32: BigUInt(count).serialize())
        let pack32Count = (count / 32) + (count % 32 == 0 ? 0 : 1)
        data += stringData + Data(repeating: 0, count: max(0, pack32Count * 32 - count))

        return data
    }

    private static func encode(dataArray: [Data]) -> Data {
        var data = prePad(data32: BigUInt(dataArray.count).serialize())

        let correctedArray = dataArray.map { postPad(data: $0) }

        for index in 0 ..< correctedArray.count {
            let previousData = correctedArray.prefix(index)
            let previousDataLength = previousData.reduce(0) { $0 + $1.count + 32 }
            data += prePad(data32: BigUInt(32 * correctedArray.count + previousDataLength).serialize())
        }

        for index in 0 ..< correctedArray.count {
            data += prePad(data32: BigUInt(dataArray[index].count).serialize())
            data += correctedArray[index]
        }

        return data
    }

    private static func prePad(data32: Data) -> Data {
        Data(repeating: 0, count: max(0, 32 - data32.count)) + data32
    }

    private static func postPad(data: Data) -> Data {
        guard (data.count % 32) != 0 else {
            return data
        }

        return data + Data(repeating: 0, count: max(0, 32 - data.count % 32))
    }
}

public extension ContractMethodHelper {
    enum DecodeError: Error {
        case outOfBounds
    }
}

extension ContractMethodHelper {
    /// Reads ABI words, throwing `DecodeError.outOfBounds` for every position or length that does not fit into the data.
    private struct DecodeReader {
        private static let wordSize = 32

        private let data: Data

        init(data: Data) {
            // A copy with indices from zero; the input may be a slice.
            self.data = Data(data)
        }

        private func sum(_ lhs: Int, _ rhs: Int) throws -> Int {
            let (result, overflow) = lhs.addingReportingOverflow(rhs)

            guard !overflow else {
                throw DecodeError.outOfBounds
            }

            return result
        }

        private func slice(from position: Int, length: Int) throws -> Data {
            guard position >= 0, length >= 0, try sum(position, length) <= data.count else {
                throw DecodeError.outOfBounds
            }

            return Data(data[position ..< position + length])
        }

        func word(at position: Int) throws -> Data {
            try slice(from: position, length: Self.wordSize)
        }

        func int(at position: Int) throws -> Int {
            guard let value = try Int(exactly: BigUInt(word(at: position))) else {
                throw DecodeError.outOfBounds
            }

            return value
        }

        func suffix(from position: Int) throws -> Data {
            guard position >= 0, position <= data.count else {
                throw DecodeError.outOfBounds
            }

            return Data(data[position...])
        }

        /// Length-prefixed bytes.
        func data(at position: Int) throws -> Data {
            let length = try int(at: position)
            return try slice(from: sum(position, Self.wordSize), length: length)
        }

        /// Length-prefixed array of words.
        func wordArray(at position: Int) throws -> [Data] {
            let count = try int(at: position)
            let start = try sum(position, Self.wordSize)

            // Checked before the loop: the count itself may be anything.
            guard count <= (data.count - start) / Self.wordSize else {
                throw DecodeError.outOfBounds
            }

            return try (0 ..< count).map { try word(at: start + $0 * Self.wordSize) }
        }

        /// Length-prefixed array of offsets, relative to the first of them, each pointing to length-prefixed bytes.
        func dataArray(at position: Int) throws -> [Data] {
            let start = try sum(position, Self.wordSize)
            var totalLength = 0

            return try wordArray(at: position).indices.map { index in
                let offset = try int(at: start + index * Self.wordSize)
                let itemPosition = try sum(start, offset)

                // Many offsets may point to the same large item; without the limit a small input would expand into gigabytes.
                totalLength = try sum(totalLength, int(at: itemPosition))

                guard totalLength <= data.count else {
                    throw DecodeError.outOfBounds
                }

                return try data(at: itemPosition)
            }
        }
    }
}
