import Foundation

public struct Chain: Sendable {
    public let id: Int
    public let coinType: UInt32
    public let gasLimit: Int
    public let syncInterval: TimeInterval
    public let isEIP1559Supported: Bool
    public let isMainNet: Bool

    /// `isMainNet` defaults to `coinType != 1`; pass it explicitly for a testnet that derives keys with the mainnet coin type.
    public init(id: Int, coinType: UInt32, syncInterval: TimeInterval, gasLimit: Int = 2_000_000, isEIP1559Supported: Bool, isMainNet: Bool? = nil) {
        self.id = id
        self.coinType = coinType
        self.gasLimit = gasLimit
        self.syncInterval = syncInterval
        self.isEIP1559Supported = isEIP1559Supported
        self.isMainNet = isMainNet ?? (coinType != 1)
    }
}

extension Chain: Hashable, Equatable {
    public static func == (lhs: Chain, rhs: Chain) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(coinType)
    }
}

public extension Chain {
    static var ethereum: Chain {
        Chain(
            id: 1,
            coinType: 60,
            syncInterval: 15,
            isEIP1559Supported: true
        )
    }

    static var binanceSmartChain: Chain {
        Chain(
            id: 56,
            coinType: 60, // actually Binance Smart Chain has coin type 9006
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: false
        )
    }

    static var polygon: Chain {
        Chain(
            id: 137,
            coinType: 60, // actually Matic has coin type 966
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var avalanche: Chain {
        Chain(
            id: 43114,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var optimism: Chain {
        Chain(
            id: 10,
            coinType: 60, // actually Optimism has coin type 614
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var arbitrumOne: Chain {
        Chain(
            id: 42161,
            coinType: 60, // actually Arbitrum One has coin type 9001
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var gnosis: Chain {
        Chain(
            id: 100,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var fantom: Chain {
        Chain(
            id: 250,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: false
        )
    }

    static var base: Chain {
        Chain(
            id: 8453,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 20_000_000,
            isEIP1559Supported: true
        )
    }

    static var zkSync: Chain {
        Chain(
            id: 324,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var robinhood: Chain {
        Chain(
            id: 4663,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    /// Circle's layer 1, with USDC as the native coin and the gas token.
    static var arc: Chain {
        Chain(
            id: 5042,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var ethereumRopsten: Chain {
        Chain(
            id: 3,
            coinType: 1,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var ethereumKovan: Chain {
        Chain(
            id: 42,
            coinType: 1,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var ethereumRinkeby: Chain {
        Chain(
            id: 4,
            coinType: 1,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    static var ethereumGoerli: Chain {
        Chain(
            id: 5,
            coinType: 1,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true
        )
    }

    /// Uses the mainnet coin type, so a seed resolves to the same address as on Ethereum (as MetaMask and other wallets do).
    static var ethereumSepolia: Chain {
        Chain(
            id: 11_155_111,
            coinType: 60,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: true,
            isMainNet: false
        )
    }

    static var binanceSmartChainTestNet: Chain {
        Chain(
            id: 97,
            coinType: 1,
            syncInterval: 15,
            gasLimit: 10_000_000,
            isEIP1559Supported: false
        )
    }
}
