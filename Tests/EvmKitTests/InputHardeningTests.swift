import BigInt
@testable import EvmKit
import Foundation
import XCTest

@available(*, deprecated)
final class InputHardeningTests: XCTestCase {
    private let privateKey = Data(repeating: 1, count: 32)
    private let address = Address(raw: Data(repeating: 0x11, count: 20))

    private func rawTransaction(gasPrice: GasPrice = .legacy(gasPrice: 1), gasLimit: Int = 21000, nonce: Int = 0) -> RawTransaction {
        RawTransaction(gasPrice: gasPrice, gasLimit: gasLimit, to: address, value: 1, data: Data(), nonce: nonce)
    }

    private func assertSignError(_ expected: Signer.SignError, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? Signer.SignError, expected, file: file, line: line)
        }
    }

    func testAddressFromWordSlice() {
        let data = Data(repeating: 0xFF, count: 8) + Data(repeating: 0, count: 12) + address.raw
        let result = Address(raw: data[8...])

        XCTAssertEqual(result, address)
        XCTAssertEqual(result.raw.startIndex, 0)
    }

    func testAddressWithNonAsciiDigitThrows() {
        // Mixed case takes the checksum path; U+0661 is a decimal digit that is not ASCII.
        XCTAssertThrowsError(try Address(hex: "0x\u{0661}" + "aB" + String(repeating: "0", count: 37))) { error in
            guard case Address.ValidationError.invalidSymbols = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testIntJsonRpcRejectsNegative() throws {
        let rpc = IntJsonRpc(method: "test")

        XCTAssertThrowsError(try rpc.parse(result: "-0x5"))
        XCTAssertThrowsError(try rpc.parse(result: "0x-5"))
        XCTAssertThrowsError(try rpc.parse(result: "-5"))
        XCTAssertEqual(try rpc.parse(result: "0x5"), 5)
    }

    func testRlpEncodesNegativeAsZero() {
        XCTAssertEqual(RLP.encode(-5), RLP.encode(0))
    }

    func testInvalidPrivateKeyThrows() throws {
        let order = "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141"
        let afterOrder = "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364142"

        for hex in [String(repeating: "0", count: 64), order, afterOrder, String(repeating: "f", count: 64)] {
            let key = try XCTUnwrap(hex.hs.hexData)

            assertSignError(.invalidPrivateKey) { _ = try Signer.privateKey(string: hex) }
            assertSignError(.invalidPrivateKey) { _ = try Signer.address(privateKey: key) }
            assertSignError(.invalidPrivateKey) { _ = try Signer.instance(privateKey: key, chain: .ethereum) }
            assertSignError(.invalidPrivateKey) { _ = try PrivateKeySigner(privateKey: key).signSync(digest: Data(repeating: 1, count: 32)) }
            assertSignError(.invalidPrivateKey) { _ = try Kit.sign(message: Data([1]), privateKey: key) }
        }

        for count in [0, 31, 33] {
            let key = Data(repeating: 1, count: count)

            assertSignError(.invalidPrivateKey) { _ = try Signer.address(privateKey: key) }
            assertSignError(.invalidPrivateKey) { _ = try Signer.instance(privateKey: key, chain: .ethereum) }
            XCTAssertThrowsError(try Signer.privateKey(string: key.hs.hex))
        }
    }

    func testValidPrivateKeys() throws {
        let one = Data(repeating: 0, count: 31) + Data([1])
        let last = try Signer.privateKey(string: "0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364140")

        XCTAssertEqual(try Signer.address(privateKey: one).eip55, "0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf")
        XCTAssertEqual(try Signer.address(privateKey: last).eip55, "0x80C0dbf239224071c59dD8970ab9d542E3414aB2")
        // The sender of the EIP-712 example, whose key is keccak256("cow").
        XCTAssertEqual(
            try Signer.address(privateKey: Signer.privateKey(string: "c85ef7d79691fe79573b1a7064c19c1a9819ebdbd1faaab1a8ec92344438aaf4")).eip55,
            "0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"
        )
        XCTAssertEqual(try Signer.instance(privateKey: one, chain: .ethereum).signed(message: Data([1])).count, 65)
        XCTAssertEqual(try Signer.instance(privateKey: last, chain: .ethereum).signed(message: Data([1])).count, 65)
    }

    func testLegacyMessageLength() throws {
        let signer = try Signer.instance(privateKey: privateKey, chain: .ethereum)

        assertSignError(.invalidMessageLength) { _ = try signer.signed(message: Data(repeating: 1, count: 5), isLegacy: true) }
        XCTAssertEqual(try signer.signed(message: Data(repeating: 1, count: 32), isLegacy: true).count, 65)
        XCTAssertEqual(try signer.signed(message: Data(repeating: 1, count: 5)).count, 65)
    }

    func testNegativeTransactionFieldsThrow() throws {
        let signer = try Signer.instance(privateKey: privateKey, chain: .ethereum)

        assertSignError(.invalidRawTransaction) { _ = try signer.signature(rawTransaction: rawTransaction(nonce: -1)) }
        assertSignError(.invalidRawTransaction) { _ = try signer.signature(rawTransaction: rawTransaction(gasLimit: -1)) }
        XCTAssertTrue(try [37, 38].contains(signer.signature(rawTransaction: rawTransaction()).v))
    }

    func testFeeHistoryNearIntMaxThrows() throws {
        XCTAssertThrowsError(try EIP1559GasPriceProvider.gasPrice(baseFeePerGas: [.max], gasUsedRatio: [0.5], reward: [[1]]))
        XCTAssertThrowsError(try EIP1559GasPriceProvider.gasPrice(baseFeePerGas: [1], gasUsedRatio: [0.5, 0.5], reward: [[.max], [.max]]))
        XCTAssertThrowsError(try EIP1559GasPriceProvider.gasPrice(baseFeePerGas: [100], gasUsedRatio: [0.5], reward: [[.max]]))
        XCTAssertThrowsError(try EIP1559GasPriceProvider.gasPrice(baseFeePerGas: [-1], gasUsedRatio: [0.5], reward: [[1]]))

        XCTAssertEqual(
            try EIP1559GasPriceProvider.gasPrice(baseFeePerGas: [100], gasUsedRatio: [0.5], reward: [[10]]),
            .eip1559(maxFeePerGas: 135, maxPriorityFeePerGas: 10)
        )
    }

    func testNextBlockNumberSaturates() {
        XCTAssertEqual(Int.max.nextBlockNumber, .max)
        XCTAssertEqual(5.nextBlockNumber, 6)
    }
}
