@testable import EvmKit
import Foundation
import XCTest

private final class Clock {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

final class RpcNodeHealthTests: XCTestCase {
    private let clock = Clock()
    private var health: RpcNodeHealth!

    private let node1 = RpcNode(url: URL(string: "https://node1.example")!)
    private let node2 = RpcNode(url: URL(string: "https://node2.example")!)
    private let node3 = RpcNode(url: URL(string: "https://node3.example")!)
    private let plainSpelling = RpcNode(url: URL(string: "https://node1.example/rpc")!)
    private let otherSpelling = RpcNode(url: URL(string: "HTTPS://Node1.Example/rpc/")!)

    override func setUp() {
        super.setUp()
        health = RpcNodeHealth(now: { [clock] in clock.now })
    }

    private func advance(_ seconds: TimeInterval) {
        clock.now = clock.now.addingTimeInterval(seconds)
    }

    func testHealthyNodesKeepDeclaredOrder() {
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node2, node3])
    }

    func testFailedNodeMovesBehindHealthyNodes() {
        health.reportFailure(url: node1.url, rateLimited: false)

        XCTAssertEqual(health.ordered([node1, node2, node3]), [node2, node3, node1])
    }

    func testCooldownStartsAt30Seconds() {
        health.reportFailure(url: node1.url, rateLimited: false)

        advance(29)
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])

        advance(2)
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testCooldownDoublesOnConsecutiveFailures() {
        health.reportFailure(url: node1.url, rateLimited: false)
        advance(31)
        health.reportFailure(url: node1.url, rateLimited: false)

        advance(59)
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])

        advance(2)
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testCooldownIsCappedAt600Seconds() {
        for _ in 0 ..< 20 {
            advance(601)
            health.reportFailure(url: node1.url, rateLimited: false)
        }

        advance(599)
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])

        advance(2)
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testRateLimitCooldownStartsAt60Seconds() {
        health.reportFailure(url: node1.url, rateLimited: true)

        advance(59)
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])

        advance(2)
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testFailuresDuringCooldownDoNotEscalate() {
        health.reportFailure(url: node1.url, rateLimited: false)
        advance(5)
        health.reportFailure(url: node1.url, rateLimited: false)

        XCTAssertEqual(health.status([node1]), ["node1.example: failures 1, cooldown 25s"])

        advance(26)
        health.reportFailure(url: node1.url, rateLimited: false)

        XCTAssertEqual(health.status([node1]), ["node1.example: failures 2, cooldown 60s"])
    }

    func testSuccessClearsFailureCount() {
        health.reportFailure(url: node1.url, rateLimited: false)
        advance(31)
        health.reportFailure(url: node1.url, rateLimited: false)
        health.reportSuccess(url: node1.url)

        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])

        health.reportFailure(url: node1.url, rateLimited: false)

        advance(31)
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testNodeReturnsToItsPriorityAfterCooldown() {
        health.reportFailure(url: node2.url, rateLimited: false)
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node3, node2])

        advance(31)
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node2, node3])
    }

    func testSpellingsOfOneUrlShareHealth() {
        health.reportFailure(url: otherSpelling.url, rateLimited: false)

        XCTAssertEqual(health.ordered([plainSpelling, node2]), [node2, plainSpelling])

        health.reportSuccess(url: plainSpelling.url)

        XCTAssertEqual(health.ordered([otherSpelling, node2]), [otherSpelling, node2])
    }

    func testNormalizedKeyKeepsPortPathAndQuery() throws {
        let mixedCase = try XCTUnwrap(URL(string: "HTTPS://Host.Example:8545/Path/?Key=V"))
        let rootWithSlash = try XCTUnwrap(URL(string: "https://host.example/"))
        let root = try XCTUnwrap(URL(string: "https://host.example"))
        let lowerPath = try XCTUnwrap(URL(string: "https://host.example/a"))
        let upperPath = try XCTUnwrap(URL(string: "https://host.example/A"))

        XCTAssertEqual(RpcNode.normalizedKey(url: mixedCase), "https://host.example:8545/Path?Key=V")
        XCTAssertEqual(RpcNode.normalizedKey(url: rootWithSlash), RpcNode.normalizedKey(url: root))
        XCTAssertNotEqual(RpcNode.normalizedKey(url: lowerPath), RpcNode.normalizedKey(url: upperPath))
    }

    func testStatusListsNodesInDeclaredOrderWithLastError() {
        health.reportFailure(url: node1.url, rateLimited: false, error: URLError(.timedOut))
        advance(31)
        health.reportFailure(url: node1.url, rateLimited: false, error: URLError(.networkConnectionLost))
        health.reportFailure(url: node3.url, rateLimited: true)
        advance(10)

        XCTAssertEqual(health.status([node1, node2, node3]), [
            "node1.example: failures 2, cooldown 50s, last error URLError -1005 (10s ago)",
            "node2.example: ok",
            "node3.example: failures 1, cooldown 50s",
        ])
    }

    func testAllCoolingNodesAreOrderedBySoonestExpiry() {
        health.reportFailure(url: node1.url, rateLimited: true) // until +60
        health.reportFailure(url: node2.url, rateLimited: false) // until +30
        advance(10)
        health.reportFailure(url: node3.url, rateLimited: false) // until +40

        XCTAssertEqual(health.ordered([node1, node2, node3]), [node2, node3, node1])
    }
}
