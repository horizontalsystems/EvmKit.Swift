import BigInt
import Foundation
import HdWalletKit
import HsCryptoKit
import HsToolKit

public class Signer {
    private let transactionBuilder: TransactionBuilder
    private let transactionSigner: TransactionSigner
    private let signer: PrivateKeySigner

    init(transactionBuilder: TransactionBuilder, transactionSigner: TransactionSigner, signer: PrivateKeySigner) {
        self.transactionBuilder = transactionBuilder
        self.transactionSigner = transactionSigner
        self.signer = signer
    }

    public func signature(rawTransaction: RawTransaction) throws -> Signature {
        let digest = try transactionSigner.digest(rawTransaction: rawTransaction)
        return try transactionSigner.signature(rawTransaction: rawTransaction, signatureData: signer.signSync(digest: digest))
    }

    public func signedTransaction(address: Address, value: BigUInt, transactionInput: Data = Data(), gasPrice: GasPrice, gasLimit: Int, nonce: Int) throws -> Data {
        let rawTransaction = RawTransaction(gasPrice: gasPrice, gasLimit: gasLimit, to: address, value: value, data: transactionInput, nonce: nonce)
        let signature = try signature(rawTransaction: rawTransaction)
        return transactionBuilder.encode(rawTransaction: rawTransaction, signature: signature)
    }

    public func signed(message: Data, isLegacy: Bool = false) throws -> Data {
        try signer.signSync(digest: EthSigner.digest(message: message, isLegacy: isLegacy))
    }

    public func sign(eip712TypedData: EIP712TypedData) throws -> Data {
        try signer.signSync(digest: EthSigner.digest(eip712TypedData: eip712TypedData))
    }
}

public extension Signer {
    @available(*, deprecated, message: "Use ExternalSigner with an ISigner, so that the kit does not receive the seed.")
    static func instance(seed: Data, chain: Chain) throws -> Signer {
        try instance(privateKey: privateKey(seed: seed, chain: chain), chain: chain)
    }

    @available(*, deprecated, message: "Use ExternalSigner with an ISigner, so that the kit does not receive the private key.")
    static func instance(privateKey: Data, chain: Chain) throws -> Signer {
        let address = try address(privateKey: privateKey)

        let transactionSigner = TransactionSigner(chain: chain)
        let transactionBuilder = TransactionBuilder(chain: chain, address: address)

        return Signer(transactionBuilder: transactionBuilder, transactionSigner: transactionSigner, signer: PrivateKeySigner(privateKey: privateKey))
    }

    static func address(seed: Data, chain: Chain) throws -> Address {
        try address(privateKey: privateKey(seed: seed, chain: chain))
    }

    static func address(privateKey: Data) throws -> Address {
        // libsecp256k1 aborts the process when the public key of an invalid private key is used.
        try validate(privateKey: privateKey)

        let publicKey = Data(Crypto.publicKey(privateKey: privateKey, compressed: false).dropFirst())
        return Address(raw: Data(Crypto.sha3(publicKey).suffix(20)))
    }

    /// The address of a public key: compressed (33 bytes) or uncompressed (65 bytes).
    static func address(publicKey: Data) throws -> Address {
        try PublicKey(data: publicKey).address
    }

    static func privateKey(string: String) throws -> Data {
        let hex = string.hs.stripHexPrefix()

        // Checked before the conversion, which ignores an odd last digit.
        guard hex.utf8.allSatisfy(\.isHexDigit) else {
            throw PrivateKeyValidationError.invalidDataString
        }

        guard hex.utf8.count == 64 else {
            throw PrivateKeyValidationError.invalidDataLength
        }

        guard let data = hex.hs.hexData else {
            throw PrivateKeyValidationError.invalidDataString
        }

        try validate(privateKey: data)

        return data
    }

    static func privateKey(seed: Data, chain: Chain) throws -> Data {
        let hdWallet = HDWallet(seed: seed, coinType: chain.coinType, xPrivKey: HDExtendedKeyVersion.xprv.rawValue)
        return try hdWallet.privateKey(account: 0, index: 0, chain: .external).raw
    }
}

extension Signer {
    /// The order of the secp256k1 group.
    private static let curveOrder = BigUInt(words: [0xBFD2_5E8C_D036_4141, 0xBAAE_DCE6_AF48_A03B, 0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF])

    /// A private key is a 32-byte number from 1 to the curve order minus 1.
    static func validate(privateKey: Data) throws {
        guard privateKey.count == 32 else {
            throw SignError.invalidPrivateKey
        }

        let value = BigUInt(Data(privateKey))

        guard value > 0, value < curveOrder else {
            throw SignError.invalidPrivateKey
        }
    }
}

public extension Signer {
    enum PrivateKeyValidationError: Error {
        case invalidDataString
        case invalidDataLength
    }

    enum SignError: Error {
        case invalidPrivateKey
        case invalidMessageLength
        case invalidRawTransaction
    }
}
