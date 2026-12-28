import BigInt
import Foundation
import HsCryptoKit

/// A point on secp256k1, read from a serialized public key.
struct PublicKey {
    private static let fieldPrime = BigUInt("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F", radix: 16)!

    let compressed: Data
    let address: Address

    init(data: Data) throws {
        let data = Data(data)
        let p = Self.fieldPrime

        guard let prefix = data.first else {
            throw ExternalSigner.SignError.invalidPublicKey
        }

        let x: BigUInt
        let y: BigUInt

        switch (prefix, data.count) {
        case (0x02, 33), (0x03, 33):
            x = BigUInt(data[1 ..< 33])

            guard x < p else {
                throw ExternalSigner.SignError.invalidPublicKey
            }

            // p is 3 modulo 4, so a square root is a power of (p + 1) / 4.
            let root = Self.curveRight(x: x).power((p + 1) / 4, modulus: p)
            let isOdd = root & 1 == 1
            y = isOdd == (prefix == 0x03) ? root : (p - root) % p
        case (0x04, 65):
            x = BigUInt(data[1 ..< 33])
            y = BigUInt(data[33 ..< 65])
        default:
            throw ExternalSigner.SignError.invalidPublicKey
        }

        guard x < p, y < p, (y * y) % p == Self.curveRight(x: x) else {
            throw ExternalSigner.SignError.invalidPublicKey
        }

        let xData = Self.serialize(x)
        let yData = Self.serialize(y)

        compressed = Data([y & 1 == 1 ? 0x03 : 0x02]) + xData
        address = Address(raw: Data(Crypto.sha3(xData + yData).suffix(20)))
    }

    /// x³ + 7
    private static func curveRight(x: BigUInt) -> BigUInt {
        (x * x % fieldPrime * x + 7) % fieldPrime
    }

    private static func serialize(_ value: BigUInt) -> Data {
        let data = value.serialize()
        return Data(repeating: 0, count: 32 - data.count) + data
    }
}
