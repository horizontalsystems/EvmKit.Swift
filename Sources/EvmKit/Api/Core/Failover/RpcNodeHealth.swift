import Foundation

/// Process-wide, in-memory record of recent node failures, keyed by the node's normalised URL (`RpcNode.normalizedKey`).
/// A failed node is put into a cooldown that only moves it behind healthy nodes; it is never excluded.
final class RpcNodeHealth {
    static let shared = RpcNodeHealth()

    private let now: () -> Date
    private let queue = DispatchQueue(label: "io.horizontalsystems.evm_kit.rpc_node_health", qos: .userInitiated)
    private var states = [String: NodeState]()

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// Healthy nodes in their declared order, then the nodes in cooldown, soonest-expiring first.
    func ordered(_ nodes: [RpcNode]) -> [RpcNode] {
        let now = now()

        return queue.sync {
            var healthy = [RpcNode]()
            var cooling = [(index: Int, node: RpcNode, until: Date)]()

            for (index, node) in nodes.enumerated() {
                if let state = states[Self.key(node.url)], state.cooldownUntil > now {
                    cooling.append((index: index, node: node, until: state.cooldownUntil))
                } else {
                    healthy.append(node)
                }
            }

            let sortedCooling = cooling.sorted { lhs, rhs in
                lhs.until == rhs.until ? lhs.index < rhs.index : lhs.until < rhs.until
            }

            return healthy + sortedCooling.map(\.node)
        }
    }

    func reportSuccess(url: URL) {
        queue.sync {
            _ = states.removeValue(forKey: Self.key(url))
        }
    }

    func reportFailure(url: URL, rateLimited: Bool) {
        let now = now()

        queue.sync {
            let key = Self.key(url)
            let failures = (states[key]?.failures ?? 0) + 1
            let base = rateLimited ? Constants.rateLimitedBaseCooldown : Constants.baseCooldown
            let exponent = Double(min(failures - 1, Constants.maxExponent))
            let cooldown = min(base * pow(2, exponent), Constants.maxCooldown)

            states[key] = NodeState(failures: failures, cooldownUntil: now.addingTimeInterval(cooldown))
        }
    }

    private static func key(_ url: URL) -> String {
        RpcNode.normalizedKey(url: url)
    }
}

extension RpcNodeHealth {
    private struct NodeState {
        let failures: Int
        let cooldownUntil: Date
    }

    private enum Constants {
        static let baseCooldown: TimeInterval = 30
        static let rateLimitedBaseCooldown: TimeInterval = 60
        static let maxCooldown: TimeInterval = 600
        /// Keeps `pow` well inside range; the cap is reached long before.
        static let maxExponent = 16
    }
}
