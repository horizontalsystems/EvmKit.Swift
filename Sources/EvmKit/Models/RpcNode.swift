import Foundation

public struct RpcNode: Equatable, Sendable {
    public let url: URL
    public let auth: String?
    public let headers: [String: String]
    /// A node the user added; its success is not trusted enough to blame a predefined node for an error reply.
    public let isUserAdded: Bool

    public init(url: URL, auth: String? = nil, headers: [String: String] = [:], isUserAdded: Bool = false) {
        self.url = url
        self.auth = auth
        self.headers = headers
        self.isUserAdded = isUserAdded
    }

    /// One node per URL, all sharing the same auth and headers.
    static func nodes(urls: [URL], auth: String?, headers: [String: String]) -> [RpcNode] {
        urls.map { RpcNode(url: $0, auth: auth, headers: headers) }
    }

    /// Identifies the node's backend: spellings of one URL that differ only in scheme or host letter case, or in a
    /// trailing slash on the path, give the same key.
    public var normalizedKey: String {
        Self.normalizedKey(url: url)
    }

    /// The URL with its scheme and host lowercased and a single trailing slash on the path dropped; the port, path and
    /// query are unchanged.
    public static func normalizedKey(url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }

        components.scheme = components.scheme?.lowercased()
        components.percentEncodedHost = components.percentEncodedHost?.lowercased()

        if components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath = String(components.percentEncodedPath.dropLast())
        }

        return components.string ?? url.absoluteString
    }
}
