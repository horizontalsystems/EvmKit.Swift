import Alamofire
import BigInt
import Foundation
import HsToolKit

public class NodeApiProvider {
    private let nodes: [RpcNode]
    private let executor: RpcFailoverExecutor

    private let rpcIdQueue = DispatchQueue(label: "io.horizontalsystems.evm_kit.node_api_provider", qos: .userInitiated)
    private var currentRpcId = 0

    public init(networkManager: NetworkManager, nodes: [RpcNode]) {
        self.nodes = nodes
        executor = RpcFailoverExecutor(nodes: nodes, transport: NetworkTransport(networkManager: networkManager))
    }

    public convenience init(networkManager: NetworkManager, urls: [URL], auth: String?, headers customHeaders: [String: String] = [:]) {
        self.init(networkManager: networkManager, nodes: RpcNode.nodes(urls: urls, auth: auth, headers: customHeaders))
    }

    private func nextRpcId() -> Int {
        rpcIdQueue.sync {
            currentRpcId += 1
            return currentRpcId
        }
    }
}

extension NodeApiProvider {
    static func instance(
        networkManager: NetworkManager,
        rpcSource: RpcSource,
        websocketError: Error = Kit.RpcSourceError.websocketNotSupported
    ) throws -> NodeApiProvider {
        guard let nodes = rpcSource.nodes else {
            throw websocketError
        }

        return NodeApiProvider(networkManager: networkManager, nodes: nodes)
    }
}

extension NodeApiProvider: IRpcApiProvider {
    public var source: String {
        nodes.compactMap(\.url.host).joined(separator: ", ")
    }

    public var nodesStatus: [String] {
        executor.nodesStatus
    }

    public func fetch<T>(rpc: JsonRpc<T>) async throws -> T {
        try await executor.execute(rpc: rpc, parameters: rpc.parameters(id: nextRpcId()))
    }
}

public extension NodeApiProvider {
    enum RequestError: Error {
        case invalidProviderIndex
        case invalidResponse(jsonObject: Any)
    }
}

extension NodeApiProvider {
    private struct NetworkTransport: IRpcTransport {
        let networkManager: NetworkManager

        func send(node: RpcNode, parameters: [String: Any], timeout: TimeInterval?) async throws -> Any {
            var headers = HTTPHeaders()

            if let auth = node.auth {
                headers.add(.authorization(username: "", password: auth))
            }

            for (name, value) in node.headers {
                headers.add(name: name, value: value)
            }

            return try await networkManager.fetchJson(
                url: node.url,
                method: .post,
                parameters: parameters,
                encoding: JSONEncoding.default,
                headers: headers,
                interceptor: nil,
                responseCacherBehavior: .doNotCache,
                timeout: timeout
            )
        }
    }
}
