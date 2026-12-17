import Foundation
import HsToolKit

class RpcWebSocket {
    weak var delegate: IRpcWebSocketDelegate?

    private let socket: IWebSocket
    private var logger: Logger?

    init(socket: IWebSocket, logger: Logger? = nil) {
        self.socket = socket
        self.logger = logger
    }
}

extension RpcWebSocket: IRpcWebSocket {
    var source: String {
        socket.source
    }

    func start() {
        socket.start()
    }

    func stop() {
        socket.stop()
    }

    func send(rpc: JsonRpc<some Any>, rpcId: Int) throws {
        let parameters = rpc.parameters(id: rpcId)

        // `data(withJSONObject:)` raises an Objective-C exception for an invalid object, `try` does not catch it.
        guard JSONSerialization.isValidJSONObject(parameters) else {
            throw SendError.invalidParameters
        }

        let data = try JSONSerialization.data(withJSONObject: parameters)

        try socket.send(data: data, completionHandler: nil)

        logger?.debug("Send RPC: \(String(data: data, encoding: .utf8) ?? "nil")")
    }
}

extension RpcWebSocket: IWebSocketDelegate {
    func didUpdate(state: WebSocketState) {
        delegate?.didUpdate(socketState: state)
    }

    func didReceive(data: Data) {
        do {
            let jsonObject = try JSONSerialization.jsonObject(with: data)

            if let rpcResponse = JsonRpcResponse.response(jsonObject: jsonObject) {
                delegate?.didReceive(rpcResponse: rpcResponse)
            } else if let subscriptionResponse = try? RpcSubscriptionResponse(JSONObject: jsonObject) {
                delegate?.didReceive(subscriptionResponse: subscriptionResponse)
            } else {
                throw ParseError.invalidResponse(jsonObject: jsonObject)
            }
        } catch {
            logger?.error("Handle Failed: \(error)")
        }
    }

    func didReceive(text: String) {
        if let data = text.data(using: .utf8) {
            didReceive(data: data)
        }
    }
}

extension RpcWebSocket {
    enum SendError: Error {
        case invalidParameters
    }

    enum ParseError: Error {
        case invalidResponse(jsonObject: Any)
    }
}
