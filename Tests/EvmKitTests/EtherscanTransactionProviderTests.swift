@testable import EvmKit
import Foundation
import XCTest

final class EtherscanTransactionProviderTests: XCTestCase {
    private func provider(apiKeys: [String] = ["key"], fetch: FakeFetch) throws -> EtherscanTransactionProvider {
        try EtherscanTransactionProvider(
            baseUrl: "https://api.example",
            apiKeys: apiKeys,
            address: Address(hex: "0x0000000000000000000000000000000000000001"),
            chainId: 1,
            fetchJson: fetch.fetchJson
        )
    }

    func testLimitReachedIsThrownAfterSingleRequest() async throws {
        let fetch = FakeFetch(response: [
            "status": "0",
            "message": "NOTOK",
            "result": "Max calls per sec rate limit reached (3/sec)",
        ])

        do {
            _ = try await provider(fetch: fetch).transactions(startBlock: 1)
            XCTFail("Expected an error")
        } catch EtherscanTransactionProvider.RequestError.rateLimitExceeded {
        } catch {
            XCTFail("Unexpected error \(error)")
        }

        XCTAssertEqual(fetch.parameters.count, 1)
    }

    func testEmptyApiKeyListSendsRequestWithoutKey() async throws {
        let fetch = FakeFetch(response: ["status": "0", "message": "No transactions found", "result": [Any]()])

        let transactions = try await provider(apiKeys: [], fetch: fetch).transactions(startBlock: 1)

        XCTAssertTrue(transactions.isEmpty)
        XCTAssertEqual(fetch.parameters.count, 1)
        XCTAssertNil(fetch.parameters.first?["apikey"])
    }
}

private final class FakeFetch {
    private let response: Any
    private let lock = NSLock()
    private var _parameters = [[String: Any]]()

    var parameters: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return _parameters
    }

    init(response: Any) {
        self.response = response
    }

    func fetchJson(url _: String, parameters: [String: Any]) async throws -> Any {
        record(parameters: parameters)
        return response
    }

    private func record(parameters: [String: Any]) {
        lock.lock()
        _parameters.append(parameters)
        lock.unlock()
    }
}
