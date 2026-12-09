import Alamofire
import BigInt
import Foundation
import HsToolKit

class EtherscanTransactionProvider {
    typealias FetchJson = (_ url: String, _ parameters: [String: Any]) async throws -> Any

    private let fetchJson: FetchJson
    private let baseUrl: String
    private let address: Address
    private let chainId: Int
    private let syncedState: SyncedState

    convenience init(baseUrl: String, apiKeys: [String], address: Address, chainId: Int, logger: Logger) {
        let networkManager = NetworkManager(logger: logger)

        self.init(baseUrl: baseUrl, apiKeys: apiKeys, address: address, chainId: chainId) { url, parameters in
            try await networkManager.fetchJson(url: url, method: .get, parameters: parameters, responseCacherBehavior: .doNotCache)
        }
    }

    init(baseUrl: String, apiKeys: [String], address: Address, chainId: Int, fetchJson: @escaping FetchJson) {
        self.fetchJson = fetchJson
        self.baseUrl = baseUrl
        self.address = address
        self.chainId = chainId

        syncedState = .init(apiKeys: apiKeys)
    }

    private func fetch(params: [String: Any]) async throws -> [[String: Any]] {
        // Waits until no other request of this provider is due and no rate-limit pause is running, then takes the slot.
        while let delay = await syncedState.getDelay() {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }

        let urlString = "\(baseUrl)/api"

        var parameters = params
        parameters["apikey"] = await syncedState.getApiKey()
        parameters["chainid"] = chainId

        let json = try await fetchJson(urlString, parameters)

        guard let map = json as? [String: Any] else {
            throw RequestError.invalidResponse
        }

        guard let status = map["status"] as? String else {
            throw RequestError.invalidStatus
        }

        guard status != "0" else {
            let message = map["message"] as? String
            let result = map["result"] as? String

            // Etherscan API returns status 0 if no transactions found.
            // It is not error case, so we should not throw an error.
            if message == "No transactions found" {
                return []
            }

            // Not repeated at once: the syncers ignore the error and the next sync asks again. The pause keeps the other
            // requests of this sync from being rejected as well.
            if message == "NOTOK", let result, result.contains("limit reached") {
                await syncedState.pauseAfterRateLimit()
                throw RequestError.rateLimitExceeded
            }

            throw RequestError.responseError(message: message, result: result)
        }

        guard let result = map["result"] as? [[String: Any]] else {
            throw RequestError.invalidResult
        }

        return result
    }
}

extension EtherscanTransactionProvider: ITransactionProvider {
    func transactions(startBlock: Int) async throws -> [ProviderTransaction] {
        let params: [String: Any] = [
            "module": "account",
            "action": "txlist",
            "address": address.hex,
            "startblock": startBlock,
            "sort": "desc",
        ]

        let array = try await fetch(params: params)
        return array.compactMap { try? ProviderTransaction(JSON: $0) }
    }

    func internalTransactions(startBlock: Int) async throws -> [ProviderInternalTransaction] {
        let params: [String: Any] = [
            "module": "account",
            "action": "txlistinternal",
            "address": address.hex,
            "startblock": startBlock,
            "sort": "desc",
        ]

        let array = try await fetch(params: params)
        return array.compactMap { try? ProviderInternalTransaction(JSON: $0) }
    }

    func internalTransactions(transactionHash: Data) async throws -> [ProviderInternalTransaction] {
        let params: [String: Any] = [
            "module": "account",
            "action": "txlistinternal",
            "txhash": transactionHash.hs.hexString,
            "sort": "desc",
        ]

        let array = try await fetch(params: params)
        return array.compactMap { try? ProviderInternalTransaction(JSON: $0) }
    }

    func tokenTransactions(startBlock: Int) async throws -> [ProviderTokenTransaction] {
        let params: [String: Any] = [
            "module": "account",
            "action": "tokentx",
            "address": address.hex,
            "startblock": startBlock,
            "sort": "desc",
        ]

        let array = try await fetch(params: params)
        return array.compactMap { try? ProviderTokenTransaction(JSON: $0) }
    }

    func eip721Transactions(startBlock: Int) async throws -> [ProviderEip721Transaction] {
        let params: [String: Any] = [
            "module": "account",
            "action": "tokennfttx",
            "address": address.hex,
            "startblock": startBlock,
            "sort": "desc",
        ]

        let array = try await fetch(params: params)
        return array.compactMap { try? ProviderEip721Transaction(JSON: $0) }
    }

    func eip1155Transactions(startBlock: Int) async throws -> [ProviderEip1155Transaction] {
        let params: [String: Any] = [
            "module": "account",
            "action": "token1155tx",
            "address": address.hex,
            "startblock": startBlock,
            "sort": "desc",
        ]

        let array = try await fetch(params: params)
        return array.compactMap { try? ProviderEip1155Transaction(JSON: $0) }
    }
}

extension EtherscanTransactionProvider {
    enum RequestError: Error {
        case invalidResponse
        case invalidStatus
        case responseError(message: String?, result: String?)
        case invalidResult
        case rateLimitExceeded
    }

    actor SyncedState {
        private static let requestInterval: TimeInterval = 1
        private static let rateLimitPause: TimeInterval = 5

        private let apiKeys: [String]
        private var index = 0
        private var nextRequestTime: TimeInterval = 0

        init(apiKeys: [String]) {
            self.apiKeys = apiKeys
        }

        func getApiKey() -> String? {
            guard !apiKeys.isEmpty else {
                return nil
            }

            index = (index + 1) % apiKeys.count
            return apiKeys[index]
        }

        /// Returns nil and takes the request slot when a request may be sent now, otherwise the time to wait before asking
        /// again. A single wait never exceeds the rate-limit pause.
        func getDelay() -> TimeInterval? {
            let now = Self.now()

            guard now >= nextRequestTime else {
                return min(nextRequestTime - now, Self.rateLimitPause)
            }

            nextRequestTime = now + Self.requestInterval
            return nil
        }

        func pauseAfterRateLimit() {
            nextRequestTime = max(nextRequestTime, Self.now() + Self.rateLimitPause)
        }

        /// A monotonic clock that keeps counting while the device sleeps, so neither changes of the wall clock nor a sleep
        /// stretch a wait.
        private static func now() -> TimeInterval {
            MonotonicClock.now()
        }
    }
}
