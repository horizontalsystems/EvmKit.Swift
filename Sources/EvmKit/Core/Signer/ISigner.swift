import Foundation

/// Signs digests for one secp256k1 key that the implementation holds; the kit never sees the key.
public protocol ISigner: Sendable {
    /// The public key that is signed for: compressed (33 bytes) or uncompressed (65 bytes).
    var publicKey: Data { get }

    /// Signs a 32-byte digest as it is, without hashing it again.
    /// Returns 65 bytes: `r` (32), `s` (32, in the lower half of the curve order), recovery id (0 or 1).
    func sign(digest: Data) async throws -> Data
}
