import Foundation
import HsCryptoKit

/// Signs with a private key held in memory. Backs the deprecated `Signer`.
final class PrivateKeySigner: ISigner {
    private let privateKey: Data

    init(privateKey: Data) {
        self.privateKey = privateKey
    }

    var publicKey: Data {
        // libsecp256k1 aborts the process when the public key of an invalid private key is used.
        guard (try? Signer.validate(privateKey: privateKey)) != nil else {
            return Data()
        }

        return Crypto.publicKey(privateKey: privateKey, compressed: true)
    }

    func sign(digest: Data) async throws -> Data {
        try signSync(digest: digest)
    }

    func signSync(digest: Data) throws -> Data {
        try Signer.validate(privateKey: privateKey)

        return try Crypto.ellipticSign(digest, privateKey: privateKey)
    }
}
