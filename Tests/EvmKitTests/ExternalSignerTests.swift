import BigInt
@testable import EvmKit
import Foundation
import HsCryptoKit
import HsExtensions
import XCTest

/// `Signer` with a private key is the reference: `ExternalSigner` over a signer holding the same key has to return the same bytes.
@available(*, deprecated)
final class ExternalSignerTests: XCTestCase {
    private struct KeySigner: ISigner {
        let privateKey: Data
        var compressed = true

        var publicKey: Data {
            Crypto.publicKey(privateKey: privateKey, compressed: compressed)
        }

        func sign(digest: Data) async throws -> Data {
            try Crypto.ellipticSign(digest, privateKey: privateKey)
        }
    }

    private final class StubSigner: ISigner, @unchecked Sendable {
        let publicKey: Data
        private let handler: (Data) throws -> Data
        private(set) var digests = [Data]()

        init(publicKey: Data, handler: @escaping (Data) throws -> Data) {
            self.publicKey = publicKey
            self.handler = handler
        }

        func sign(digest: Data) async throws -> Data {
            digests.append(digest)
            return try handler(digest)
        }
    }

    private struct SignerFailure: Error {}

    private let privateKeys = [
        "4646464646464646464646464646464646464646464646464646464646464646",
        "0000000000000000000000000000000000000000000000000000000000000001",
        "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364140",
        "c85ef7d79691fe79573b1a7064c19c1a9819ebdbd1faaab1a8ec92344438aaf4",
    ].map { $0.hs.hexData! }

    private let chains = [Chain.ethereum, .binanceSmartChain, Chain(id: 0, coinType: 60, syncInterval: 15, isEIP1559Supported: false)]
    private let to = try! Address(hex: "0x3535353535353535353535353535353535353535")

    private var rawTransactions: [RawTransaction] {
        [
            RawTransaction(gasPrice: .legacy(gasPrice: 20_000_000_000), gasLimit: 21000, to: to, value: BigUInt("1000000000000000000"), data: Data(), nonce: 9),
            RawTransaction(gasPrice: .legacy(gasPrice: 1), gasLimit: 100_000, to: to, value: 0, data: Data(repeating: 0xAB, count: 68), nonce: 0),
            RawTransaction(gasPrice: .eip1559(maxFeePerGas: 30_000_000_000, maxPriorityFeePerGas: 1_500_000_000), gasLimit: 21000, to: to, value: 12345, data: Data(), nonce: 3),
            RawTransaction(gasPrice: .eip1559(maxFeePerGas: 1, maxPriorityFeePerGas: 0), gasLimit: 500_000, to: to, value: 0, data: Data(repeating: 0x01, count: 200), nonce: 1_000_000),
        ]
    }

    private let messages = [Data(), Data("Hello, world!".utf8), Data(repeating: 0x7F, count: 32), Data(repeating: 0xFF, count: 1000)]

    private func typedData() throws -> EIP712TypedData {
        let json = """
        {
            "types": {
                "EIP712Domain": [
                    {"name": "name", "type": "string"}, {"name": "version", "type": "string"},
                    {"name": "chainId", "type": "uint256"}, {"name": "verifyingContract", "type": "address"}
                ],
                "Person": [{"name": "name", "type": "string"}, {"name": "wallet", "type": "address"}],
                "Mail": [{"name": "from", "type": "Person"}, {"name": "to", "type": "Person"}, {"name": "contents", "type": "string"}]
            },
            "primaryType": "Mail",
            "domain": {"name": "Ether Mail", "version": "1", "chainId": 1, "verifyingContract": "0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},
            "message": {
                "from": {"name": "Cow", "wallet": "0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},
                "to": {"name": "Bob", "wallet": "0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},
                "contents": "Hello, Bob!"
            }
        }
        """

        return try EIP712TypedData.parseFrom(rawJson: Data(json.utf8))
    }

    private func externalSigner(privateKey: Data, chain: Chain = .ethereum) throws -> ExternalSigner {
        try ExternalSigner(chain: chain, signer: KeySigner(privateKey: privateKey))
    }

    private func assertSignError(_ expected: ExternalSigner.SignError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("No error", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ExternalSigner.SignError, expected, file: file, line: line)
        }
    }

    func testAddressFromPublicKey() throws {
        // The EIP-155 example key and its address.
        let known = try ExternalSigner(chain: .ethereum, signer: KeySigner(privateKey: privateKeys[0]))
        XCTAssertEqual(known.address.hex, "0x9d8a62f656a8d1615c1294fd71e9cfb3e4855a4f")

        for privateKey in privateKeys {
            let expected = try Signer.address(privateKey: privateKey)

            XCTAssertEqual(try Signer.address(publicKey: Crypto.publicKey(privateKey: privateKey, compressed: true)), expected)
            XCTAssertEqual(try Signer.address(publicKey: Crypto.publicKey(privateKey: privateKey, compressed: false)), expected)
            XCTAssertEqual(try ExternalSigner(chain: .ethereum, signer: KeySigner(privateKey: privateKey, compressed: false)).address, expected)
        }
    }

    func testInvalidPublicKeyThrows() throws {
        let compressed = Crypto.publicKey(privateKey: privateKeys[0], compressed: true)
        var uncompressed = Crypto.publicKey(privateKey: privateKeys[0], compressed: false)
        uncompressed[64] ^= 1

        let invalid = [
            Data(),
            Data(compressed.dropLast()),
            Data(compressed.dropFirst()),
            Data([0x04]) + compressed.dropFirst(),
            Data([0x02]) + Data(repeating: 0xFF, count: 32),
            // No point of the curve has x = 5.
            Data([0x02]) + Data(repeating: 0, count: 31) + Data([5]),
            uncompressed,
        ]

        for publicKey in invalid {
            XCTAssertThrowsError(try Signer.address(publicKey: publicKey), publicKey.hs.hex) { error in
                XCTAssertEqual(error as? ExternalSigner.SignError, .invalidPublicKey)
            }
            XCTAssertThrowsError(try ExternalSigner(chain: .ethereum, signer: StubSigner(publicKey: publicKey) { _ in Data() }))
        }
    }

    func testEip155SpecificationExample() async throws {
        let signer = try externalSigner(privateKey: privateKeys[0])
        let signed = try await signer.signedTransaction(address: to, value: BigUInt("1000000000000000000"), gasPrice: .legacy(gasPrice: 20_000_000_000), gasLimit: 21000, nonce: 9)

        XCTAssertEqual(
            signed.hs.hex,
            "f86c098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a76400008025a028ef61340bd939bc2195fe537567866003e1a15d3c71ff63e1590620aa636276a067cbe9d8997f761aecb703304b3800ccf555c9f3dc64214b297fb1966a3b6d83"
        )
    }

    func testTransactionSignaturesMatchSigner() async throws {
        for privateKey in privateKeys {
            for chain in chains {
                let reference = try Signer.instance(privateKey: privateKey, chain: chain)
                let signer = try externalSigner(privateKey: privateKey, chain: chain)

                for rawTransaction in rawTransactions {
                    let expected = try reference.signature(rawTransaction: rawTransaction)
                    let actual = try await signer.signature(rawTransaction: rawTransaction)

                    XCTAssertEqual(actual.v, expected.v)
                    XCTAssertEqual(actual.r, expected.r)
                    XCTAssertEqual(actual.s, expected.s)

                    let expectedEncoded = try reference.signedTransaction(address: rawTransaction.to, value: rawTransaction.value, transactionInput: rawTransaction.data, gasPrice: rawTransaction.gasPrice, gasLimit: rawTransaction.gasLimit, nonce: rawTransaction.nonce)
                    let actualEncoded = try await signer.signedTransaction(address: rawTransaction.to, value: rawTransaction.value, transactionInput: rawTransaction.data, gasPrice: rawTransaction.gasPrice, gasLimit: rawTransaction.gasLimit, nonce: rawTransaction.nonce)

                    XCTAssertEqual(actualEncoded, expectedEncoded)
                }
            }
        }
    }

    func testMessageSignaturesMatchSigner() async throws {
        for privateKey in privateKeys {
            let reference = try Signer.instance(privateKey: privateKey, chain: .ethereum)
            let signer = try externalSigner(privateKey: privateKey)

            for message in messages {
                let expected = try reference.signed(message: message)
                let actual = try await signer.signed(message: message)

                XCTAssertEqual(actual, expected)
                XCTAssertEqual(try Kit.sign(message: message, privateKey: privateKey), expected)
            }

            let hash = Data(repeating: 0x7F, count: 32)
            let expectedLegacy = try reference.signed(message: hash, isLegacy: true)
            let actualLegacy = try await signer.signed(message: hash, isLegacy: true)
            XCTAssertEqual(actualLegacy, expectedLegacy)

            do {
                _ = try await signer.signed(message: Data(repeating: 1, count: 5), isLegacy: true)
                XCTFail("No error")
            } catch {
                XCTAssertEqual(error as? Signer.SignError, .invalidMessageLength)
            }
        }
    }

    func testTypedDataSignaturesMatchSigner() async throws {
        let typedData = try typedData()

        for privateKey in privateKeys {
            let expected = try Signer.instance(privateKey: privateKey, chain: .ethereum).sign(eip712TypedData: typedData)
            let actual = try await externalSigner(privateKey: privateKey).sign(eip712TypedData: typedData)

            XCTAssertEqual(actual, expected)
        }
    }

    /// The EIP-712 specification example: the "Mail" message signed with the key keccak256("cow").
    func testTypedDataSpecificationExample() async throws {
        let signer = try externalSigner(privateKey: privateKeys[3])
        let signature = try await signer.sign(eip712TypedData: typedData())

        XCTAssertEqual(signer.address.hex, "0xcd2a3d9f938e13cd947ec05abc7fe734df8dd826")
        XCTAssertEqual(
            signature.hs.hex,
            "4355c47d63924e8a72e509b65029052eb6c299d53a04e167c5775fd466751c9d07299936d304c153f6443dfa05f40ff007d72911b6f72307f996231605b9156201"
        )
    }

    func testOnlyDigestReachesSigner() async throws {
        let key = KeySigner(privateKey: privateKeys[0])
        let stub = StubSigner(publicKey: key.publicKey) { try Crypto.ellipticSign($0, privateKey: key.privateKey) }
        let signer = try ExternalSigner(chain: .ethereum, signer: stub)

        _ = try await signer.signature(rawTransaction: rawTransactions[0])
        _ = try await signer.signed(message: messages[1])
        _ = try await signer.sign(eip712TypedData: typedData())

        XCTAssertEqual(stub.digests.map(\.hs.hex), [
            // The signing hash of the EIP-155 specification example.
            "daf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53",
            Crypto.sha3(Data("\u{19}Ethereum Signed Message:\n13Hello, world!".utf8)).hs.hex,
            "be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2",
        ])
    }

    func testSignerErrorIsRethrown() async throws {
        let stub = StubSigner(publicKey: KeySigner(privateKey: privateKeys[0]).publicKey) { _ in throw SignerFailure() }
        let signer = try ExternalSigner(chain: .ethereum, signer: stub)
        let typedData = try typedData()

        let calls: [() async throws -> Void] = [
            { _ = try await signer.signature(rawTransaction: self.rawTransactions[0]) },
            { _ = try await signer.signedTransaction(address: self.to, value: 1, gasPrice: .legacy(gasPrice: 1), gasLimit: 21000, nonce: 0) },
            { _ = try await signer.signed(message: self.messages[1]) },
            { _ = try await signer.sign(eip712TypedData: typedData) },
        ]

        for call in calls {
            do {
                try await call()
                XCTFail("No error")
            } catch {
                XCTAssertTrue(error is SignerFailure, "\(error)")
            }
        }

        let cancelling = try ExternalSigner(chain: .ethereum, signer: StubSigner(publicKey: stub.publicKey) { _ in throw CancellationError() })

        do {
            _ = try await cancelling.signature(rawTransaction: rawTransactions[0])
            XCTFail("No error")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testWrongLengthSignatureThrows() async throws {
        let key = KeySigner(privateKey: privateKeys[0])

        for count in [0, 1, 64, 66, 130] {
            let stub = StubSigner(publicKey: key.publicKey) { digest in
                let signature = try Crypto.ellipticSign(digest, privateKey: key.privateKey)
                return Data((signature + signature).prefix(count))
            }
            let signer = try ExternalSigner(chain: .ethereum, signer: stub)

            await assertSignError(.invalidSignatureLength) { _ = try await signer.signature(rawTransaction: self.rawTransactions[0]) }
            await assertSignError(.invalidSignatureLength) { _ = try await signer.signature(rawTransaction: self.rawTransactions[2]) }
            await assertSignError(.invalidSignatureLength) { _ = try await signer.signedTransaction(address: self.to, value: 1, gasPrice: .legacy(gasPrice: 1), gasLimit: 21000, nonce: 0) }
            await assertSignError(.invalidSignatureLength) { _ = try await signer.signed(message: self.messages[1]) }
            await assertSignError(.invalidSignatureLength) { _ = try await signer.sign(eip712TypedData: self.typedData()) }
        }
    }

    func testWrongSignatureThrows() async throws {
        let key = KeySigner(privateKey: privateKeys[0])
        let curveOrder = BigUInt("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141", radix: 16)!

        let handlers: [(Data) throws -> Data] = [
            // Another key.
            { try Crypto.ellipticSign($0, privateKey: self.privateKeys[1]) },
            // Another digest.
            { _ in try Crypto.ellipticSign(Data(repeating: 9, count: 32), privateKey: key.privateKey) },
            // The other recovery id.
            { var signature = try Crypto.ellipticSign($0, privateKey: key.privateKey); signature[64] ^= 1; return signature },
            // A recovery id out of range, as Ethereum's 27 or 28.
            { var signature = try Crypto.ellipticSign($0, privateKey: key.privateKey); signature[64] += 27; return signature },
            // The same signature with s in the upper half of the curve order.
            { digest in
                let signature = try Crypto.ellipticSign(digest, privateKey: key.privateKey)
                let s = (curveOrder - BigUInt(signature[32 ..< 64])).serialize()
                return signature[..<32] + Data(repeating: 0, count: 32 - s.count) + s + Data([signature[64] ^ 1])
            },
            { _ in Data(repeating: 0, count: 65) },
            { _ in Data(repeating: 0xFF, count: 64) + Data([0]) },
        ]

        for (index, handler) in handlers.enumerated() {
            let signer = try ExternalSigner(chain: .ethereum, signer: StubSigner(publicKey: key.publicKey, handler: handler))

            do {
                _ = try await signer.signature(rawTransaction: rawTransactions[0])
                XCTFail("No error for \(index)")
            } catch {
                XCTAssertEqual(error as? ExternalSigner.SignError, .invalidSignature, "\(index)")
            }

            do {
                _ = try await signer.signed(message: messages[1])
                XCTFail("No error for \(index)")
            } catch {
                XCTAssertEqual(error as? ExternalSigner.SignError, .invalidSignature, "\(index)")
            }
        }
    }

    func testInvalidTransactionDoesNotReachSigner() async throws {
        let key = KeySigner(privateKey: privateKeys[0])
        let stub = StubSigner(publicKey: key.publicKey) { try Crypto.ellipticSign($0, privateKey: key.privateKey) }
        let signer = try ExternalSigner(chain: .ethereum, signer: stub)

        do {
            _ = try await signer.signature(rawTransaction: RawTransaction(gasPrice: .legacy(gasPrice: 1), gasLimit: 21000, to: to, value: 1, data: Data(), nonce: -1))
            XCTFail("No error")
        } catch {
            XCTAssertEqual(error as? Signer.SignError, .invalidRawTransaction)
        }

        XCTAssertTrue(stub.digests.isEmpty)
    }
}
