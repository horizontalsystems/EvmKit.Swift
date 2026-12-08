import Foundation
import HsCryptoKit
import HsExtensions

public class SendRawTransactionJsonRpc: DataJsonRpc {
    private let signedTransaction: Data

    public init(signedTransaction: Data) {
        self.signedTransaction = signedTransaction

        super.init(
            method: "eth_sendRawTransaction",
            params: [signedTransaction.hs.hexString]
        )
    }

    override public var isSafeToResend: Bool {
        false
    }
}

extension SendRawTransactionJsonRpc: IBroadcastJsonRpc {
    /// The hash of a transaction is the hash of its signed encoding, the same value a node returns for it.
    var alreadyBroadcastResult: Any {
        Crypto.sha3(signedTransaction)
    }
}
