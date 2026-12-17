import BigInt
import Foundation
import HsCryptoKit

class TransactionSigner {
    private let chainId: Int
    private let privateKey: Data

    init(chain: Chain, privateKey: Data) {
        chainId = chain.id
        self.privateKey = privateKey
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

    private func sign(hash: Data) throws -> Data {
        try Signer.validate(privateKey: privateKey)

        return try Crypto.ellipticSign(hash, privateKey: privateKey)
    }

    func sign(rawTransaction: RawTransaction) throws -> Data {
        try validate(rawTransaction: rawTransaction)

        switch rawTransaction.gasPrice {
        case let .legacy(legacyGasPrice):
            return try signEip155(rawTransaction: rawTransaction, legacyGasPrice: legacyGasPrice)
        case let .eip1559(maxFeePerGas, maxPriorityFeePerGas):
            return try signEip1559(rawTransaction: rawTransaction, maxFeePerGas: maxFeePerGas, maxPriorityFeePerGas: maxPriorityFeePerGas)
        }
    }

    func signEip155(rawTransaction: RawTransaction, legacyGasPrice: Int) throws -> Data {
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
        let rawTransactionHash = Crypto.sha3(encodedData)

        return try sign(hash: rawTransactionHash)
    }

    func signEip1559(rawTransaction: RawTransaction, maxFeePerGas: Int, maxPriorityFeePerGas: Int) throws -> Data {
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
        let rawTransactionHash = Crypto.sha3(Data([0x02]) + encodedData)

        return try sign(hash: rawTransactionHash)
    }

    func signature(rawTransaction: RawTransaction) throws -> Signature {
        let signatureData: Data = try sign(rawTransaction: rawTransaction)

        switch rawTransaction.gasPrice {
        case .legacy:
            return try signatureLegacy(from: signatureData)
        case .eip1559:
            return signatureEip1559(from: signatureData)
        }
    }

    func signatureLegacy(from data: Data) throws -> Signature {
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

    func signatureEip1559(from data: Data) -> Signature {
        Signature(
            v: Int(data[64]),
            r: BigUInt(data[..<32].hs.hex, radix: 16)!,
            s: BigUInt(data[32 ..< 64].hs.hex, radix: 16)!
        )
    }
}
