import BigInt
import Foundation
import HsCryptoKit

/// Digests of messages and typed data, as they are given to a signer.
enum EthSigner {
    private static func prefixed(message: Data) -> Data {
        let prefix = "\u{0019}Ethereum Signed Message:\n\(message.count)"

        guard let prefixData = prefix.data(using: .utf8) else {
            return message
        }

        return Crypto.sha3(prefixData + message)
    }

    static func digest(message: Data, isLegacy: Bool = false) throws -> Data {
        // A legacy message is signed as it is, in place of a hash.
        guard !isLegacy || message.count == 32 else {
            throw Signer.SignError.invalidMessageLength
        }

        return isLegacy ? message : prefixed(message: message)
    }

    static func digest(eip712TypedData: EIP712TypedData) throws -> Data {
        try eip712TypedData.signHash()
    }
}
