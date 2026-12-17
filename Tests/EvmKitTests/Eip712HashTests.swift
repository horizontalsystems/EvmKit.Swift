import BigInt
@testable import EvmKit
import Foundation
import HsExtensions
import XCTest

/// The expected hashes come from the EIP-712 specification ("Mail") and from MetaMask's `@metamask/eth-sig-util`, version V4.
final class Eip712HashTests: XCTestCase {
    private let cow = #"{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"}"#
    private let alice = #"{"name":"Alice","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"}"#
    private let bob = #"{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"}"#
    private let personType = #""Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}]"#

    private func typedData(type: String, value: String) throws -> EIP712TypedData {
        let json = """
        {
            "types": { "EIP712Domain": [{"name": "name", "type": "string"}], \(personType), "Order": [{"name": "field", "type": "\(type)"}] },
            "primaryType": "Order",
            "domain": {"name": "Test"},
            "message": {"field": \(value)}
        }
        """

        return try EIP712TypedData.parseFrom(rawJson: Data(json.utf8))
    }

    private func assertHash(_ type: String, _ value: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try typedData(type: type, value: value).signHash().hs.hexString, expected, "\(type) \(value)", file: file, line: line)
    }

    private func assertRejected(_ type: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let typedData = try typedData(type: type, value: value)
        XCTAssertThrowsError(try typedData.signHash(), "\(type) \(value)", file: file, line: line)
    }

    func testSpecificationExample() throws {
        let json = """
        {
            "types": {
                "EIP712Domain": [
                    {"name": "name", "type": "string"}, {"name": "version", "type": "string"},
                    {"name": "chainId", "type": "uint256"}, {"name": "verifyingContract", "type": "address"}
                ],
                \(personType),
                "Mail": [{"name": "from", "type": "Person"}, {"name": "to", "type": "Person"}, {"name": "contents", "type": "string"}]
            },
            "primaryType": "Mail",
            "domain": {"name": "Ether Mail", "version": "1", "chainId": 1, "verifyingContract": "0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},
            "message": {"from": \(cow), "to": \(bob), "contents": "Hello, Bob!"}
        }
        """

        let typedData = try EIP712TypedData.parseFrom(rawJson: Data(json.utf8))
        XCTAssertEqual(try typedData.signHash().hs.hexString, "0xbe609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2")
    }

    /// Data that was hashed correctly before the encoding fixes keeps its hash.
    func testHashesOfValidDataAreUnchanged() throws {
        try assertHash("uint256", "5", "0x7c6fdde595e97a1af83ccb2e2c24b1df7a67aa4eff26878825c6439266842ff7")
        try assertHash("uint256", "\"115792089237316195423570985008687907853269984665640564039457584007913129639935\"", "0x40cff507187f42c44ac61401fa18b481d566b9df4469d87a598a0cef0662cd64")
        try assertHash("int256", "-1", "0x4a5edabdedcc817977cd5bf62d715b27b53b69ea9cac0f32d61f36757e0f2a4f")
        try assertHash("int256", "-255", "0x80c8cf92869e0b158a7428fbc687637a65217bac746b135d769fbec68d2d81a3")
        try assertHash("int8", "-128", "0x7e16772dbcf32883a725e8eeb6d8882afa04b6596ab59b3d86b08e4dfe81e4c6")
        try assertHash("bool", "true", "0x5fd44df73cfa7070cee4772f84e0d4cf34728571d9874588a6a86fa62fd59803")
        try assertHash("string", "\"hello\"", "0xb0bce1d009f2b0a20c0875759bb0cb6265abeae3372e1207439590d69c1da1be")
        try assertHash("bytes", "\"0x0102\"", "0x3ccee4a32dcb83b66c9cc0c6a839435fef355acb97c39c8d5204965439e902e6")
        try assertHash("bytes", "\"0x\"", "0x166b23e0818544028d948045702206e4507ef5ff0aabf3e71411a54d82102a56")
        try assertHash("bytes4", "\"0x01020304\"", "0x298a76b3ff32efbc0c200cb85f2f2e06af1f98199b8902840ec7ea3014300817")
        try assertHash("bytes4", "\"0x0102\"", "0x97c8a88ba2619bb52b0262f980fa8270982168c8280e4cc008ff1bef919ad887")
        try assertHash("bytes32", "\"0x\(String(repeating: "ab", count: 32))\"", "0xb6257fad46ca7c9c9e0c19b723adef24ae13fffe6899dfcdf070507dcaab785a")
        try assertHash("address", "\"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826\"", "0xa352d70416599471561d2125403cff49f68c8d3c1d994fb080f346f3ca48815b")
        try assertHash("address[]", "[\"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826\", \"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB\"]", "0x1cac3565143770287d4e074fa1df0c0311d0442a0ee73783e03408be97d0a89c")
        try assertHash("uint256[2]", "[1, 2]", "0xbc7ee26d53971074eea4cfafeceb2fc51f78a7af2039beae50e62378e7f9bff9")
        try assertHash("uint256[]", "[]", "0x93f4dbf3a5baa629905f5ab889610dec2046cb032cd4b8d35795ce770fa436bc")
        try assertHash("Person", alice, "0x2a1dfa66fe63e38385264a9a6ced5ae66ee9c7eb67db5bae20fbaf5047c353f0")
        try assertHash("Person[]", "[\(alice), \(bob)]", "0x999ac0720bf355220e737ca5ad9d9f8ee6e30ef55b772e5cea968fa2f8ae06df")
        try assertHash("Person[2]", "[\(alice), \(bob)]", "0x4c8068b7050368f91ba9e6de02309850f5a35da66aa5af4b31274683248c4e51")
    }

    /// Cases that used to be rejected or hashed wrongly.
    func testHashesOfFixedCases() throws {
        try assertHash("int256", "-256", "0xe853300fe3c59fd7de7b7b150e7332401cf4a645d708e64adca9ad32b097a894")
        try assertHash("int256", "-65281", "0x9bbb77131247da6510755600ed4bd2fed440c892a60d5013136b01cd2e79974d")
        try assertHash("int256", "-65535", "0xef13bad71586b15abf2005b24dafd73272ca70c8e7cefba0c499d99f6759b06d")
        try assertHash("int256", "-65536", "0x51ac163e3713c24522fbf1309ff3b3606bf5135bf6debab0a88caa3a7369ce8e")
        try assertHash("int256", "-16777215", "0xf053cfa72f57609a080cc7c97bbd30158526136478f7ac24a4ee1ccf6bd237a1")
        try assertHash("int256", "\"-57896044618658097711785492504343953926634992332820282019728792003956564819968\"", "0x52e2118fa3d923605fc1d43e2fc4db396d7490ddd21d554d72813510c8d2d42f")
        try assertHash("int256", "\"57896044618658097711785492504343953926634992332820282019728792003956564819967\"", "0xde23368e1d86b20d9db11a78c83e438d078356003d87598afff45376ada32856")
        try assertHash("uint", "5", "0xaf8b63b757bbabd9137891326e790ca0dcc9abde5a7e70117490681377583807")
        try assertHash("int", "-5", "0x36d1e315e71149dd899ca8e6e3e14cd1c8b1a7eeb6e0e127e1de9d62bb3a8947")
        try assertHash("bytes32", "\"0x\"", "0x7dbad2b156e953d6520ca22bd2d0045344f12faad040d17f5b0503be457108ee")
        try assertHash("uint256[][]", "[[1, 2], [3]]", "0x4b7894ea6ec2be751c5f3850e21d7787e6a511bba6528514dfba61de266b2ed2")
        try assertHash("uint256[2][]", "[[1, 2], [3, 4]]", "0x885a4a95f18318eb95fac640c017d472ace888433b36ad3b954e8d7b4f80575c")
        try assertHash("Person[][]", "[[\(alice)], [\(bob)]]", "0x558d3c56339b3447466d392cdbd05669bb70f1683bcc1d7c8ab428dd47637b76")
        try assertHash("Person", "null", "0xe0c356f45d17b849dce6d891b0e31a793f3d4c7c3da632f8b2286b4fef252dd3")
    }

    func testSignedEncoding() {
        func hex(_ value: BigInt) -> String? {
            value.serialize(byteCount: 32)?.hs.hex
        }

        func padded(_ suffix: String) -> String {
            String(repeating: "f", count: 64 - suffix.count) + suffix
        }

        let limit = BigInt(1) << 255

        XCTAssertEqual(hex(0), String(repeating: "0", count: 64))
        XCTAssertEqual(hex(-1), padded(""))
        XCTAssertEqual(hex(-255), padded("01"))
        XCTAssertEqual(hex(-256), padded("00"))
        XCTAssertEqual(hex(-65281), padded("00ff"))
        XCTAssertEqual(hex(-65535), padded("0001"))
        XCTAssertEqual(hex(-65536), padded("0000"))
        XCTAssertEqual(hex(-16_777_215), padded("000001"))
        XCTAssertEqual(hex(-limit), "80" + String(repeating: "0", count: 62))
        XCTAssertEqual(hex(limit - 1), "7f" + String(repeating: "f", count: 62))
        XCTAssertNil(hex(limit))
        XCTAssertNil(hex(-limit - 1))
    }

    func testValuesOutOfRangeThrow() throws {
        try assertRejected("int8", "128")
        try assertRejected("int8", "-129")
        try assertRejected("uint8", "256")
        try assertRejected("int256", "\"57896044618658097711785492504343953926634992332820282019728792003956564819968\"")
        try assertRejected("uint256", "\"115792089237316195423570985008687907853269984665640564039457584007913129639936\"")
        XCTAssertNoThrow(try typedData(type: "int8", value: "127").signHash())
        XCTAssertNoThrow(try typedData(type: "uint8", value: "255").signHash())

        for type in ["uint0", "uint7", "uint264", "uint08", "int+8", "int-8", "intx"] {
            try assertRejected(type, "1")
        }
    }

    func testHexBytesWithoutPrefix() throws {
        // The same hash as for "0x0102".
        try assertHash("bytes", "\"0102\"", "0x3ccee4a32dcb83b66c9cc0c6a839435fef355acb97c39c8d5204965439e902e6")

        for value in ["010", "+f", "+f01", "hello"] {
            try assertRejected("bytes", "\"\(value)\"")
        }
    }

    func testNumberStringsWithSignThrow() throws {
        let values = [
            "+5", "0x+5", "0x-5", "--5", "-+5", "", "-", "0x",
            "1+000000000000000005", "1-000000000000000000", "0x1+000000000000005", "0x1-000000000000000",
        ]

        for value in values {
            try assertRejected("uint256", "\"\(value)\"")
            try assertRejected("int256", "\"\(value)\"")
        }

        try assertRejected("uint256", "\"-5\"")
        try assertRejected("int256", "\"-1+000000000000000005\"")
    }

    func testLongNumberStrings() throws {
        let uintMax = "0x40cff507187f42c44ac61401fa18b481d566b9df4469d87a598a0cef0662cd64"
        try assertHash("uint256", "\"115792089237316195423570985008687907853269984665640564039457584007913129639935\"", uintMax)
        try assertHash("uint256", "\"0x\(String(repeating: "f", count: 64))\"", uintMax)
        try assertHash("int256", "\"-57896044618658097711785492504343953926634992332820282019728792003956564819968\"", "0x52e2118fa3d923605fc1d43e2fc4db396d7490ddd21d554d72813510c8d2d42f")
        XCTAssertEqual(
            try typedData(type: "int256", value: "\"100000000000000000005\"").signHash(),
            try typedData(type: "int256", value: "\"0x56bc75e2d63100005\"").signHash()
        )
    }

    func testSanitizedDomainKeepsDeclaredFieldsOnly() throws {
        let json = #"{"types":{"EIP712Domain":[{"name":"name","type":"string"}],"Order":[]},"primaryType":"Order","domain":{"name":"Test","chainId":1},"message":{}}"#
        let typedData = try EIP712TypedData.parseFrom(rawJson: Data(json.utf8))

        XCTAssertEqual(typedData.sanitizedDomain, .object(["name": .string("Test")]))
        XCTAssertEqual(typedData.domain, .object(["name": .string("Test"), "chainId": .number(1)]))
    }

    func testOversizedBytesThrow() throws {
        try assertRejected("bytes4", "\"0x0102030405\"")
        try assertRejected("bytes4", "\"hello\"")
        try assertRejected("bytes32", "\"0x\(String(repeating: "ab", count: 33))\"")
    }

    func testFixedArrayCountMismatchThrows() throws {
        try assertRejected("uint256[2]", "[1]")
        try assertRejected("uint256[2]", "[1, 2, 3]")
        try assertRejected("uint256[2][]", "[[1, 2], [3]]")
        try assertRejected("Person[2]", "[\(alice)]")
    }

    func testStructsInArraysAreShown() throws {
        let person = JSON.object(["name": .string("Alice"), "wallet": .string("0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826")])
        let withExtra = alice.dropLast() + #","hidden":"not hashed"}"#

        XCTAssertEqual(try typedData(type: "Person[1]", value: "[\(withExtra)]").sanitizedMessage["field"], .array([person]))
        XCTAssertEqual(try typedData(type: "Person[]", value: "[\(withExtra)]").sanitizedMessage["field"], .array([person]))
        XCTAssertEqual(try typedData(type: "Person[2][]", value: "[[\(withExtra), \(withExtra)]]").sanitizedMessage["field"], .array([.array([person, person])]))
        XCTAssertEqual(try typedData(type: "Person", value: String(withExtra)).sanitizedMessage["field"], person)
    }
}
