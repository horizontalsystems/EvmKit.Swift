// Copyright © 2017-2018 Trust.
//
// This file is part of Trust. The full Trust copyright notice, including
// terms governing use, modification, and redistribution, is contained in the
// file LICENSE at the root of the source code distribution tree.

import BigInt
import Foundation

extension BigInt {
    /// Whether the number fits into a two's complement integer of `bits` bits.
    func fitsSigned(bits: Int) -> Bool {
        let significant = sign == .plus ? magnitude : magnitude - 1
        return significant.bitWidth < bits
    }

    /// Serializes the `BigInt` as a two's complement number of `byteCount` bytes.
    ///
    /// - Returns: the serialized data or `nil` if the number doesn't fit.
    func serialize(byteCount: Int) -> Data? {
        guard fitsSigned(bits: byteCount * 8) else {
            return nil
        }

        // The complement may have leading zero bytes; `BigUInt.serialize` omits them, so they are restored by the padding.
        let value = sign == .plus ? magnitude : (BigUInt(1) << (byteCount * 8)) - magnitude
        let valueData = value.serialize()

        return Data(repeating: 0, count: byteCount - valueData.count) + valueData
    }
}
