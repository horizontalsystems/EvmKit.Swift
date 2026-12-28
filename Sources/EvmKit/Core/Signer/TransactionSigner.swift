import BigInt
import Foundation
import HsCryptoKit

class TransactionSigner {
    private let chainId: Int

    init(chain: Chain) {
        chainId = chain.id
    }

    private func validate(rawTransaction: RawTransaction) throws {
        guard chainId >= 0, rawTransaction.nonce >= 0, rawTransaction.gasLimit >= 0 else {
            throw Signer.SignError.invalidRawTransaction
        }

        switch rawTransaction.gasPrice {
        case let .legacy(gasPrice):
            guard gasPrice >= 0 else {
                throw Signer.SignError.invalidRawTransaction
            }
        case let .eip1559(maxFeePerGas, maxPriorityFeePerGas):
            guard maxFeePerGas >= 0, maxPriorityFeePerGas >= 0 else {
                throw Signer.SignError.invalidRawTransaction
            }
        }
    }

    /// The hash that is signed for the transaction.
    func digest(rawTransaction: RawTransaction) throws -> Data {
        try validate(rawTransaction: rawTransaction)

        switch rawTransaction.gasPrice {
        case let .legacy(legacyGasPrice):
            return digestEip155(rawTransaction: rawTransaction, legacyGasPrice: legacyGasPrice)
        case let .eip1559(maxFeePerGas, maxPriorityFeePerGas):
            return digestEip1559(rawTransaction: rawTransaction, maxFeePerGas: maxFeePerGas, maxPriorityFeePerGas: maxPriorityFeePerGas)
        }
    }

    private func digestEip155(rawTransaction: RawTransaction, legacyGasPrice: Int) -> Data {
        var toEncode: [Any] = [
            rawTransaction.nonce,
            legacyGasPrice,
            rawTransaction.gasLimit,
            rawTransaction.to.raw,
            rawTransaction.value,
            rawTransaction.data,
        ]

        if chainId != 0 {
            toEncode.append(contentsOf: [chainId, 0, 0]) // EIP155
        }

        let encodedData = RLP.encode(toEncode)
        return Crypto.sha3(encodedData)
    }

    private func digestEip1559(rawTransaction: RawTransaction, maxFeePerGas: Int, maxPriorityFeePerGas: Int) -> Data {
        let toEncode: [Any] = [
            chainId,
            rawTransaction.nonce,
            maxPriorityFeePerGas,
            maxFeePerGas,
            rawTransaction.gasLimit,
            rawTransaction.to.raw,
            rawTransaction.value,
            rawTransaction.data,
            [],
        ]

        let encodedData = RLP.encode(toEncode)
        return Crypto.sha3(Data([0x02]) + encodedData)
    }

    /// The signature of the transaction from the 65 bytes a signer returned for its digest.
    func signature(rawTransaction: RawTransaction, signatureData: Data) throws -> Signature {
        let signatureData = Data(signatureData)

        guard signatureData.count == 65 else {
            throw ExternalSigner.SignError.invalidSignatureLength
        }

        switch rawTransaction.gasPrice {
        case .legacy:
            return try signatureLegacy(from: signatureData)
        case .eip1559:
            return signatureEip1559(from: signatureData)
        }
    }

    private func signatureLegacy(from data: Data) throws -> Signature {
        try Signature(
            v: legacyV(recoveryId: Int(data[64])),
            r: BigUInt(data[..<32].hs.hex, radix: 16)!,
            s: BigUInt(data[32 ..< 64].hs.hex, radix: 16)!
        )
    }

    private func legacyV(recoveryId: Int) throws -> Int {
        guard chainId != 0 else {
            return recoveryId + 27
        }

        // EIP155
        let (doubledChainId, multiplyOverflow) = chainId.multipliedReportingOverflow(by: 2)
        let (v, addOverflow) = doubledChainId.addingReportingOverflow(35 + recoveryId)

        guard !multiplyOverflow, !addOverflow else {
            throw Signer.SignError.invalidRawTransaction
        }

        return v
    }

    private func signatureEip1559(from data: Data) -> Signature {
        Signature(
            v: Int(data[64]),
            r: BigUInt(data[..<32].hs.hex, radix: 16)!,
            s: BigUInt(data[32 ..< 64].hs.hex, radix: 16)!
        )
    }
}
