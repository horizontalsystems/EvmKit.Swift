import HsExtensions

public class IntJsonRpc: JsonRpc<Int> {
    override public func parse(result: Any) throws -> Int {
        guard let hexString = result as? String, let value = Int(hexString.hs.stripHexPrefix(), radix: 16), value >= 0 else {
            throw JsonRpcResponse.ResponseError.invalidResult(value: result)
        }

        return value
    }
}
