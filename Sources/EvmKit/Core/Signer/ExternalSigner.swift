import BigInt
import Foundation
import HsCryptoKit

/// Signs transactions, messages and typed data through an injected `ISigner`.
/// Hashing and encoding stay in the kit; the signer receives only the final digest.
public final class ExternalSigner: Sendable {
    /// Half of the order of the secp256k1 group.
    private static let halfCurveOrder = BigUInt("7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0", radix: 16)!

    public let address: Address
    private let chain: Chain
    private let signer: any ISigner
    private let publicKey: Data

    /// Throws `SignError.invalidPublicKey` when the public key of the signer is not a point on the curve.
    public init(chain: Chain, signer: any ISigner) throws {
        let publicKey = try PublicKey(data: signer.publicKey)

        self.chain = chain
        self.signer = signer
        self.publicKey = publicKey.compressed
        address = publicKey.address
    }

    public func signature(rawTransaction: RawTransaction) async throws -> Signature {
        let transactionSigner = TransactionSigner(chain: chain)
        let digest = try transactionSigner.digest(rawTransaction: rawTransaction)
        return try await transactionSigner.signature(rawTransaction: rawTransaction, signatureData: sign(digest: digest))
    }

    public func signedTransaction(address: Address, value: BigUInt, transactionInput: Data = Data(), gasPrice: GasPrice, gasLimit: Int, nonce: Int) async throws -> Data {
        let rawTransaction = RawTransaction(gasPrice: gasPrice, gasLimit: gasLimit, to: address, value: value, data: transactionInput, nonce: nonce)
        let signature = try await signature(rawTransaction: rawTransaction)
        return TransactionBuilder.encode(rawTransaction: rawTransaction, signature: signature, chainId: chain.id)
    }

    public func signed(message: Data, isLegacy: Bool = false) async throws -> Data {
        try await sign(digest: EthSigner.digest(message: message, isLegacy: isLegacy))
    }

    public func sign(eip712TypedData: EIP712TypedData) async throws -> Data {
        try await sign(digest: EthSigner.digest(eip712TypedData: eip712TypedData))
    }

    /// The signer is not trusted to return what was asked for: a signature of another key or another digest is an error.
    private func sign(digest: Data) async throws -> Data {
        let signature = try await Data(signer.sign(digest: digest))

        guard signature.count == 65 else {
            throw SignError.invalidSignatureLength
        }

        guard signature[64] <= 1, BigUInt(signature[32 ..< 64]) <= Self.halfCurveOrder else {
            throw SignError.invalidSignature
        }

        guard Crypto.ellipticPublicKey(signature: signature, of: digest, compressed: true) == publicKey else {
            throw SignError.invalidSignature
        }

        return signature
    }
}

public extension ExternalSigner {
    enum SignError: Error {
        case invalidPublicKey
        case invalidSignatureLength
        case invalidSignature
    }
}
