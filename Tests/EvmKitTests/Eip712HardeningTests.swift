@testable import EvmKit
import Foundation
import XCTest

final class Eip712HardeningTests: XCTestCase {
    private let domainType = #""EIP712Domain":[{"name":"name","type":"string"}],"#

    private func signHash(domainType: String? = nil, primaryType: String = "Order", fieldType: String = "uint256", value: String) throws -> Data {
        let json = """
        {
            "types": { \(domainType ?? self.domainType) "Order": [{"name": "field", "type": "\(fieldType)"}] },
            "primaryType": "\(primaryType)",
            "domain": {"name": "Test"},
            "message": {"field": \(value)}
        }
        """

        return try EIP712TypedData.parseFrom(rawJson: Data(json.utf8)).signHash()
    }

    func testValidDataIsHashed() throws {
        XCTAssertEqual(try signHash(value: "5").count, 32)
        XCTAssertEqual(try signHash(value: "5"), try signHash(value: "\"5\""))
        XCTAssertEqual(try signHash(fieldType: "bytes4", value: "\"0x01020304\"").count, 32)
    }

    func testMissingDomainTypeThrows() {
        XCTAssertThrowsError(try signHash(domainType: "", value: "5"))
    }

    func testUnknownPrimaryTypeThrows() {
        XCTAssertThrowsError(try signHash(primaryType: "Missing", value: "5"))
    }

    func testWholeNumberAboveIntRangeIsHashed() throws {
        XCTAssertEqual(try signHash(value: "1e18"), try signHash(value: "\"1000000000000000000\""))
        XCTAssertEqual(try signHash(value: "9223372036854775808"), try signHash(value: "\"9223372036854775808\""))
        XCTAssertEqual(try signHash(value: "1e20"), try signHash(value: "\"100000000000000000000\""))
        XCTAssertEqual(try signHash(fieldType: "int256", value: "-1e20"), try signHash(fieldType: "int256", value: "\"-100000000000000000000\""))
        XCTAssertEqual(try signHash(value: "4503599627370497"), try signHash(value: "\"4503599627370497\""))
    }

    func testFractionOrTooLargeNumberThrows() {
        XCTAssertThrowsError(try signHash(value: "1.5"))
        XCTAssertThrowsError(try signHash(value: "0.5"))
        XCTAssertThrowsError(try signHash(fieldType: "int256", value: "-1.5"))
        XCTAssertThrowsError(try signHash(value: "1e78"))
    }

    func testNegativeUnsignedNumberThrows() {
        XCTAssertThrowsError(try signHash(value: "-5"))
    }

    func testInvalidBytesSizeThrows() {
        XCTAssertThrowsError(try signHash(fieldType: "bytes-1", value: "\"0x01\""))
    }
}
