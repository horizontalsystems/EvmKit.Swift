import BigInt
import Foundation
import HsCryptoKit

class EthSigner {
    private let privateKey: Data

    init(privateKey: Data) {
        self.privateKey = privateKey
    }

    private func prefixed(message: Data) -> Data {
        let prefix = "\u{0019}Ethereum Signed Message:\n\(message.count)"

        guard let prefixData = prefix.data(using: .utf8) else {
            return message
        }

        return Crypto.sha3(prefixData + message)
    }

    func sign(message: Data, isLegacy: Bool = false) throws -> Data {
        // A legacy message is signed as it is, in place of a hash.
        guard !isLegacy || message.count == 32 else {
            throw Signer.SignError.invalidMessageLength
        }

        return try sign(hash: isLegacy ? message : prefixed(message: message))
    }

    func sign(eip712TypedData: EIP712TypedData) throws -> Data {
        let signHash = try eip712TypedData.signHash()
        return try sign(hash: signHash)
    }

    private func sign(hash: Data) throws -> Data {
        try Signer.validate(privateKey: privateKey)

        return try Crypto.ellipticSign(hash, privateKey: privateKey)
    }
}
