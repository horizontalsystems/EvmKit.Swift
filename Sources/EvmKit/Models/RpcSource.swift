import Foundation

public enum RpcSource: Sendable {
    case webSocket(url: URL, auth: String?)
    case httpPool(nodes: [RpcNode])
}

public extension RpcSource {
    /// The HTTP nodes of the source, or nil for a WebSocket source.
    var nodes: [RpcNode]? {
        switch self {
        case let .httpPool(nodes):
            return nodes
        case .webSocket:
            return nil
        }
    }
}

public extension RpcSource {
    /// An HTTP pool with one node per URL, all sharing the same auth and headers.
    static func pool(urls: [URL], auth: String? = nil, headers: [String: String] = [:]) -> RpcSource {
        .httpPool(nodes: RpcNode.nodes(urls: urls, auth: auth, headers: headers))
    }

    /// The project id comes from the app's configuration and may contain characters that are not valid in a URL.
    private static func infuraUrl(host: String, path: String, projectId: String) -> URL {
        let encodedProjectId = projectId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        return URL(string: "\(host)\(path)\(encodedProjectId)") ?? URL(string: host)!
    }

    private static func infuraHttp(subdomain: String, projectId: String, projectSecret: String? = nil) -> RpcSource {
        pool(urls: [infuraUrl(host: "https://\(subdomain).infura.io", path: "/v3/", projectId: projectId)], auth: projectSecret)
    }

    private static func infuraWebsocket(subdomain: String, projectId: String, projectSecret: String? = nil) -> RpcSource {
        .webSocket(url: infuraUrl(host: "wss://\(subdomain).infura.io", path: "/ws/v3/", projectId: projectId), auth: projectSecret)
    }

    static func ethereumInfuraHttp(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraHttp(subdomain: "mainnet", projectId: projectId, projectSecret: projectSecret)
    }

    static func ethereumSepoliaHttp(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraHttp(subdomain: "sepolia", projectId: projectId, projectSecret: projectSecret)
    }

    static func ropstenInfuraHttp(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraHttp(subdomain: "ropsten", projectId: projectId, projectSecret: projectSecret)
    }

    static func kovanInfuraHttp(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraHttp(subdomain: "kovan", projectId: projectId, projectSecret: projectSecret)
    }

    static func rinkebyInfuraHttp(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraHttp(subdomain: "rinkeby", projectId: projectId, projectSecret: projectSecret)
    }

    static func goerliInfuraHttp(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraHttp(subdomain: "goerli", projectId: projectId, projectSecret: projectSecret)
    }

    static func ethereumInfuraWebsocket(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraWebsocket(subdomain: "mainnet", projectId: projectId, projectSecret: projectSecret)
    }

    static func ropstenInfuraWebsocket(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraWebsocket(subdomain: "ropsten", projectId: projectId, projectSecret: projectSecret)
    }

    static func kovanInfuraWebsocket(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraWebsocket(subdomain: "kovan", projectId: projectId, projectSecret: projectSecret)
    }

    static func rinkebyInfuraWebsocket(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraWebsocket(subdomain: "rinkeby", projectId: projectId, projectSecret: projectSecret)
    }

    static func goerliInfuraWebsocket(projectId: String, projectSecret: String? = nil) -> RpcSource {
        infuraWebsocket(subdomain: "goerli", projectId: projectId, projectSecret: projectSecret)
    }

    static func bscRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://bscrpc.com")!])
    }

    static func binanceSmartChainHttp() -> RpcSource {
        pool(urls: [
            URL(string: "https://bsc-dataseed.binance.org")!,
            URL(string: "https://bsc-dataseed1.binance.org")!,
            URL(string: "https://bsc-dataseed2.binance.org")!,
            URL(string: "https://bsc-dataseed3.binance.org")!,
            URL(string: "https://bsc-dataseed4.binance.org")!,
        ])
    }

    static func binanceSmartChainWebSocket() -> RpcSource {
        .webSocket(url: URL(string: "wss://bsc-ws-node.nariox.org:443")!, auth: nil)
    }

    static func bscTestNet() -> RpcSource {
        pool(urls: [URL(string: "https://data-seed-prebsc-1-s1.binance.org:8545")!])
    }

    static func polygonRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://polygon-rpc.com")!, URL(string: "https://polygon.drpc.org")!])
    }

    static func avaxNetworkHttp() -> RpcSource {
        pool(urls: [URL(string: "https://api.avax.network/ext/bc/C/rpc")!])
    }

    static func optimismRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://mainnet.optimism.io")!])
    }

    static func arbitrumOneRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://arb1.arbitrum.io/rpc")!])
    }

    static func gnosisRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://rpc.gnosischain.com")!])
    }

    static func fantomRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://rpc.fantom.network")!])
    }

    static func baseRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://mainnet.base.org")!])
    }

    static func zkSyncRpcHttp() -> RpcSource {
        pool(urls: [URL(string: "https://mainnet.era.zksync.io")!])
    }
}
