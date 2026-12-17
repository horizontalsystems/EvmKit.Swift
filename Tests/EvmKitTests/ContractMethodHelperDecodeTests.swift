import BigInt
@testable import EvmKit
import Foundation
import XCTest

final class ContractMethodHelperDecodeTests: XCTestCase {
    private func word(_ value: BigUInt) -> Data {
        let data = value.serialize()
        return Data(repeating: 0, count: 32 - data.count) + data
    }

    private func assertMalformed(_ data: Data, type: Any, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try ContractMethodHelper.decodeABIThrowing(inputArguments: data, argumentTypes: [type]), file: file, line: line) { error in
            XCTAssertEqual(error as? ContractMethodHelper.DecodeError, .outOfBounds, file: file, line: line)
        }

        let arguments = ContractMethodHelper.decodeABI(inputArguments: data, argumentTypes: [type, BigUInt.self])
        XCTAssertEqual(arguments.count, 2, file: file, line: line)
        XCTAssertTrue(arguments.allSatisfy { $0 is NSNull }, file: file, line: line)
    }

    func testShortData() {
        for count in [0, 1, 31] {
            assertMalformed(Data(repeating: 0, count: count), type: BigUInt.self)
            assertMalformed(Data(repeating: 0, count: count), type: Data.self)
        }
    }

    func testDynamicTypesWithSingleWord() {
        let dynamicTypes: [Any] = [
            Data.self, [BigUInt].self, [Address].self, [Data].self,
            ContractMethodHelper.MulticallParameters.self,
            ContractMethodHelper.DynamicStructParameter([BigUInt.self]),
        ]

        for type in dynamicTypes {
            assertMalformed(word(32), type: type)
        }
    }

    func testHostileOffset() {
        for offset in [BigUInt(1) << 63, BigUInt(1) << 64, BigUInt(1) << 255, BigUInt(Int.max), 1000] {
            assertMalformed(word(offset) + word(0), type: Data.self)
            assertMalformed(word(offset) + word(0), type: [Address].self)
            assertMalformed(word(offset) + word(0), type: ContractMethodHelper.DynamicStructParameter([BigUInt.self]))
        }
    }

    func testHostileLength() {
        for length in [BigUInt(33), BigUInt(Int.max), BigUInt(1) << 63, BigUInt(1) << 255] {
            assertMalformed(word(32) + word(length) + word(0), type: Data.self)
            assertMalformed(word(32) + word(length) + word(0), type: [BigUInt].self)
            assertMalformed(word(32) + word(length) + word(0), type: ContractMethodHelper.MulticallParameters.self)
        }
    }

    func testHostileMulticallItem() {
        assertMalformed(word(32) + word(1) + word(BigUInt(Int.max)), type: ContractMethodHelper.MulticallParameters.self)
        assertMalformed(word(32) + word(1) + word(32) + word(1), type: ContractMethodHelper.MulticallParameters.self)
    }

    func testValidString() throws {
        let data = ContractMethodHelper.encodedABI(methodId: Data(), arguments: ["Tether USD"])
        let arguments = try ContractMethodHelper.decodeABIThrowing(inputArguments: data, argumentTypes: [Data.self])

        XCTAssertEqual(arguments.first as? Data, Data("Tether USD".utf8))
    }

    func testValidArraysAndStructs() throws {
        let addresses = [Address(raw: Data(repeating: 1, count: 20)), Address(raw: Data(repeating: 2, count: 20))]
        let calls = [Data([1, 2, 3]), Data(repeating: 4, count: 40)]
        let data = ContractMethodHelper.encodedABI(methodId: Data(), arguments: [
            BigUInt(5), addresses, ContractMethodHelper.MulticallParameters(calls), ContractMethodHelper.DynamicStructParameter([BigUInt(6)]),
        ])
        let types: [Any] = [BigUInt.self, [Address].self, ContractMethodHelper.MulticallParameters.self, ContractMethodHelper.DynamicStructParameter([BigUInt.self])]

        let arguments = try ContractMethodHelper.decodeABIThrowing(inputArguments: data, argumentTypes: types)

        XCTAssertEqual(arguments[0] as? BigUInt, 5)
        XCTAssertEqual(arguments[1] as? [Address], addresses)
        XCTAssertEqual(arguments[2] as? [Data], calls)
        XCTAssertEqual((arguments[2] as? [Data])?.map(\.startIndex), [0, 0])
        XCTAssertEqual((arguments[3] as? [Any])?.first as? BigUInt, 6)
    }

    func testSliceInput() {
        let data = Data(repeating: 0xFF, count: 4) + ContractMethodHelper.encodedABI(methodId: Data(), arguments: [BigUInt(9), Data([1, 2])])
        let slice = data.dropFirst(4)
        XCTAssertEqual(slice.startIndex, 4)

        let arguments = ContractMethodHelper.decodeABI(inputArguments: slice, argumentTypes: [BigUInt.self, Data.self])

        XCTAssertEqual(arguments[0] as? BigUInt, 9)
        XCTAssertEqual(arguments[1] as? Data, Data([1, 2]))
    }
}
