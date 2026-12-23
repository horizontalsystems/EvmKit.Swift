import Alamofire
@testable import EvmKit
import Foundation
import HsCryptoKit
@testable import HsToolKit
import XCTest

final class RpcFailoverExecutorTests: XCTestCase {
    private let node1 = RpcNode(url: URL(string: "https://node1.example")!, auth: "secret1")
    private let node2 = RpcNode(url: URL(string: "https://node2.example")!, headers: ["X-API-Key": "key2"])
    private let node3 = RpcNode(url: URL(string: "https://node3.example")!)
    private let node4 = RpcNode(url: URL(string: "https://node4.example")!)
    private let userAdded = RpcNode(url: URL(string: "https://custom1.example")!, isUserAdded: true)
    private let userAdded2 = RpcNode(url: URL(string: "https://custom2.example")!, isUserAdded: true)

    private var health: RpcNodeHealth!

    override func setUp() {
        super.setUp()
        let now = Date()
        health = RpcNodeHealth(now: { now })
    }

    private func executor(nodes: [RpcNode], transport: FakeTransport) -> RpcFailoverExecutor {
        RpcFailoverExecutor(nodes: nodes, transport: transport, health: health)
    }

    private func blockNumberRpc() -> JsonRpc<Int> {
        IntJsonRpc(method: "eth_blockNumber")
    }

    func testFaultOnFirstNodeThenSuccessOnSecond() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.cannotConnectToHost))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testRequestErrorIsThrownWithoutTryingNextNode() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "execution reverted"))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(RpcErrorClassifier.classify(error), .requestError)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
    }

    func testRequestErrorDoesNotClearCooldown() async {
        // Both nodes cooling, node1 for less time, so it is tried first.
        health.reportFailure(url: node1.url, rateLimited: false)
        health.reportFailure(url: node2.url, rateLimited: true)

        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "execution reverted"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {}

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
        XCTAssertEqual(health.ordered([node1, node3]), [node3, node1])
    }

    func testUnrecognisedRpcErrorThenSuccessPenalisesFirstNode() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "made up error"))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])
    }

    func testSameUnrecognisedRpcErrorFromTwoNodesIsThrownWithoutPenalties() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "gas required exceeds allowance (0)"))],
            node2.url: [.success(Self.error(code: -32000, message: "  Gas required exceeds allowance (0) "))],
            node3.url: [.success(Self.result("0x10"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "gas required exceeds allowance (0)")
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node2, node3])
    }

    func testUnrecognisedErrorsDifferingInNumbersMatch() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "gas required exceeds allowance (123456)"))],
            node2.url: [.success(Self.error(code: -32000, message: "gas required exceeds allowance (654321)"))],
            node3.url: [.success(Self.result("0x10"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "gas required exceeds allowance (123456)")
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node2, node3])
    }

    func testUnrecognisedErrorsDifferingInAddressMatch() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "account 0xAbC123dEf456 is locked"))],
            node2.url: [.success(Self.error(code: -32000, message: "account   0x9f8e7d6c5b4a is locked"))],
            node3.url: [.success(Self.result("0x10"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "account 0xAbC123dEf456 is locked")
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node2, node3])
    }

    func testUnrecognisedErrorsWithDifferentWordsDoNotMatch() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "account 0xabc is locked"))],
            node2.url: [.success(Self.error(code: -32000, message: "account 0xabc is frozen"))],
            node3.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url, node3.url])
    }

    func testUserAddedSuccessDoesNotPenalisePredefinedNode() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "made up error"))],
            userAdded.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, userAdded], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, userAdded.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testPredefinedSuccessPenalisesUserAddedNode() async throws {
        let transport = FakeTransport([
            userAdded.url: [.success(Self.error(code: -32000, message: "made up error"))],
            node1.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [userAdded, node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [userAdded.url, node1.url])
        XCTAssertEqual(health.ordered([userAdded, node2]), [node2, userAdded])
    }

    func testUserAddedSuccessPenalisesUserAddedNode() async throws {
        let transport = FakeTransport([
            userAdded.url: [.success(Self.error(code: -32000, message: "made up error"))],
            userAdded2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [userAdded, userAdded2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(health.ordered([userAdded, node2]), [node2, userAdded])
    }

    func testSameMessageWithDifferentCodeIsNotAMatch() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "made up error"))],
            node2.url: [.success(Self.error(code: -32099, message: "made up error"))],
            node3.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url, node3.url])
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node3, node1, node2])
    }

    func testThirdNodeMatchingFirstUnrecognisedErrorIsThrownWithoutPenalties() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "first error"))],
            node2.url: [.success(Self.error(code: -32000, message: "second error"))],
            node3.url: [.success(Self.error(code: -32000, message: "first error"))],
            node4.url: [.success(Self.result("0x10"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2, node3, node4], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "first error")
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url, node3.url])
        XCTAssertEqual(health.ordered([node1, node2, node3, node4]), [node1, node2, node3, node4])
    }

    func testUnmatchedUnrecognisedErrorsThrowFirstWithoutPenalties() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "first error"))],
            node2.url: [.failure(URLError(.cannotConnectToHost))],
            node3.url: [.success(Self.error(code: -32000, message: "second error"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "first error")
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url, node3.url])
        // Only node2, which had a real fault, is in cooldown.
        XCTAssertEqual(health.ordered([node1, node2, node3]), [node1, node3, node2])
    }

    func testSingleNodeIsTriedOnceOnUnrecognisedError() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "made up error"))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "made up error")
        }

        XCTAssertEqual(transport.calls.count, 1)
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testUnrecognisedRpcErrorIsNotResentForBroadcast() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "made up error"))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "made up error")
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
    }

    func testCancelledTaskWithBrokenResponseDoesNotPenaliseNode() async {
        let transport = FakeTransport([
            node1.url: [.failure(NetworkManager.ResponseError(statusCode: 200, json: nil, rawData: nil))],
            node2.url: [.success(Self.result("0x10"))],
        ])
        transport.cancelCurrentTaskOnSend = true

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testCancellationErrorStopsLoop() async {
        let transport = FakeTransport([
            node1.url: [.failure(CancellationError())],
            node2.url: [.success(Self.result("0x10"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
    }

    func testCancelledTaskStopsLoopAfterNodeFault() async {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.cannotConnectToHost))],
            node2.url: [.success(Self.result("0x10"))],
        ])
        transport.cancelCurrentTaskOnSend = true

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
    }

    func testAllNodesFailThrowsLastErrorAfterOneAttemptPerNode() async {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.cannotConnectToHost))],
            node2.url: [.failure(URLError(.cannotFindHost))],
            node3.url: [.failure(URLError(.timedOut))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2, node3], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url, node3.url])
    }

    func testSingleNodeIsTriedThreeTimesOnFaults() async {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.timedOut))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {}

        XCTAssertEqual(transport.calls.count, 3)
        XCTAssertTrue(transport.calls.allSatisfy { $0.timeout == nil })
    }

    func testSingleNodeIsTriedOnceOnRequestError() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 3, message: "execution reverted"))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {}

        XCTAssertEqual(transport.calls.count, 1)
    }

    func testSingleNodeIsTriedOnceOnRateLimit() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(RpcErrorClassifier.classify(error), .nodeFault(.rateLimited))
        }

        XCTAssertEqual(transport.calls.count, 1)
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])
    }

    func testSingleNodeIsTriedThreeTimesOnRateLimitedBroadcast() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(RpcErrorClassifier.classify(error, isSafeToResend: false), .nodeFault(.rateLimited))
        }

        XCTAssertEqual(transport.calls.count, RpcFailoverExecutor.singleNodeAttempts)
    }

    func testSingleNodeIsTriedThreeTimesOnNotDeliveredFault() async {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.cannotConnectToHost))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }

        XCTAssertEqual(transport.calls.count, 3)
    }

    func testSingleNodeIsTriedThreeTimesOnAmbiguousFault() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32603, message: "internal error"))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(RpcErrorClassifier.classify(error), .nodeFault(.ambiguous))
        }

        XCTAssertEqual(transport.calls.count, 3)
    }

    func testRateLimitedNodeInPoolMovesToNextNode() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])
    }

    func testRateLimitedPoolTriesEachNodeOnce() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
            node2.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(RpcErrorClassifier.classify(error), .nodeFault(.rateLimited))
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testFaultRecorderTellsMixedFaultsFromRateLimits() async {
        let rateLimit = Self.error(code: 429, message: "Too Many Requests")
        let cases: [(first: Result<Any, Error>, isMixed: Bool)] = [
            (first: .failure(URLError(.timedOut)), isMixed: true),
            (first: .failure(NetworkManager.ResponseError(statusCode: 504, json: nil, rawData: nil)), isMixed: true),
            (first: .success(rateLimit), isMixed: false),
        ]

        for (first, isMixed) in cases {
            let now = Date()
            health = RpcNodeHealth(now: { now })

            let recorder = RpcFaultRecorder()
            let transport = FakeTransport([node1.url: [first], node2.url: [.success(rateLimit)]])
            let executor = executor(nodes: [node1, node2], transport: transport)

            do {
                _ = try await RpcFaultRecorder.$current.withValue(recorder) {
                    try await executor.execute(rpc: blockNumberRpc(), parameters: [:])
                }
                XCTFail("Expected an error")
            } catch {
                XCTAssertEqual(rpcErrorMessage(error), "Too Many Requests")
            }

            XCTAssertEqual(recorder.hasOtherThanRateLimit, isMixed)
            // The other fault of the mixed cases is a timeout.
            XCTAssertEqual(recorder.hasTimeout, isMixed)

            // A later rate limit of the same node replaces its fault, but the timeout is remembered.
            recorder.record(kind: .rateLimited, isTimeout: false, url: node1.url)
            XCTAssertFalse(recorder.hasOtherThanRateLimit)
            XCTAssertEqual(recorder.hasTimeout, isMixed)
        }
    }

    func testMultiNodeUsesShortTimeout() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.result("0x1"))],
        ])

        _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(transport.calls.first?.timeout, RpcFailoverExecutor.multiNodeTimeout)
    }

    func testNotSafeToResendIsNotResentAfterTimeout() async {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.timedOut))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node2, node1])
    }

    func testNotSafeToResendMovesOnAfterRateLimit() async throws {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])

        XCTAssertEqual(value, Data([0xAB, 0xCD]))
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testBroadcastAlreadyKnownAfterEarlierAttemptIsSuccess() async throws {
        let signedTransaction = Data([1, 2, 3])

        for message in ["already known", "Known transaction", "ALREADY_EXISTS: already exists"] {
            let now = Date()
            health = RpcNodeHealth(now: { now })

            let transport = FakeTransport([
                node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
                node2.url: [.success(Self.error(code: -32000, message: message))],
            ])

            let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: signedTransaction), parameters: [:])

            XCTAssertEqual(value, Crypto.sha3(signedTransaction), message)
            XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url], message)
        }
    }

    func testBroadcastNonceTooLowAfterEarlierAttemptIsThrown() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: 429, message: "Too Many Requests"))],
            node2.url: [.success(Self.error(code: -32000, message: "nonce too low"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1, 2, 3])), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(rpcErrorMessage(error), "nonce too low")
            XCTAssertEqual(RpcErrorClassifier.classify(error, isSafeToResend: false), .requestError)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testBroadcastAlreadyKnownOnFirstAttemptIsThrown() async {
        let transport = FakeTransport([
            node1.url: [.success(Self.error(code: -32000, message: "already known"))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(RpcErrorClassifier.isAlreadyBroadcast(error))
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
    }

    func testBroadcastIsNotResentAfterClientErrorWithoutBody() async {
        let transport = FakeTransport([
            node1.url: [.failure(NetworkManager.ResponseError(statusCode: 403, json: nil, rawData: nil))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? NetworkManager.ResponseError)?.statusCode, 403)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
    }

    func testBroadcastRejectionBehindRateLimitIsThrownAtOnce() async {
        for (code, message) in [(-32000, "insufficient funds for gas * price + value"), (-32602, "invalid params")] {
            let transport = FakeTransport([
                node1.url: [.failure(Self.rateLimitedError(code: code, message: message))],
                node2.url: [.success(Self.result("0xabcd"))],
            ])

            do {
                _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
                XCTFail("Expected an error")
            } catch {
                XCTAssertEqual((error as? NetworkManager.ResponseError)?.statusCode, 429, message)
            }

            XCTAssertEqual(transport.calls.map(\.node.url), [node1.url], message)
            XCTAssertEqual(health.ordered([node1, node2]), [node1, node2], message)
        }
    }

    func testBroadcastMovesOnAfterRateLimitWithUnrecognisedBody() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(Self.rateLimitedError(code: -32000, message: "something went wrong"))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])

        XCTAssertEqual(value, Data([0xAB, 0xCD]))
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testBroadcastMovesOnAfterRateLimitWithInvalidRequestCode() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(Self.rateLimitedError(code: -32600, message: "daily request allowance used up"))],
            node2.url: [.success(Self.result("0xabcd"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])

        XCTAssertEqual(value, Data([0xAB, 0xCD]))
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testBroadcastMovesOnAfterRateLimitWithAlreadyKnownBody() async throws {
        let signedTransaction = Data([1, 2, 3])
        let hash = Crypto.sha3(signedTransaction)
        let replies = [Self.result("0x" + hash.map { String(format: "%02x", $0) }.joined()), Self.error(code: -32000, message: "already known")]

        for reply in replies {
            let now = Date()
            health = RpcNodeHealth(now: { now })

            let transport = FakeTransport([
                node1.url: [.failure(Self.rateLimitedError(code: -32000, message: "already known"))],
                node2.url: [.success(reply)],
            ])

            let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: signedTransaction), parameters: [:])

            XCTAssertEqual(value, hash)
            XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
        }
    }

    func testReadIgnoresRejectionBehindRateLimit() async {
        let transport = FakeTransport([
            node1.url: [.failure(Self.rateLimitedError(code: -32000, message: "insufficient funds for gas * price + value"))],
            node2.url: [.failure(URLError(.cannotConnectToHost))],
        ])

        do {
            _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }

        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testSafeRequestMovesOnAfterClientErrorWithoutBody() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(NetworkManager.ResponseError(statusCode: 403, json: nil, rawData: nil))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testSystemCancelledRequestIsResentToSameNodeOnce() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(AFError.sessionTaskFailed(error: URLError(.cancelled))), .success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node1.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testConnectionLostIsResentToSameNodeOnce() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(AFError.sessionTaskFailed(error: URLError(.networkConnectionLost))), .success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node1.url])
        XCTAssertEqual(health.ordered([node1, node2]), [node1, node2])
    }

    func testInterruptedTwiceMovesToNextNode() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(AFError.sessionTaskFailed(error: URLError(.cancelled)))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node1.url, node2.url])
        XCTAssertEqual(health.status([node1, node2]), [
            "node1.example: failures 1, cooldown 30s, last error URLError -999 (0s ago)",
            "node2.example: ok",
        ])
    }

    func testInterruptedBroadcastIsNotResent() async {
        for code in [URLError.Code.cancelled, .networkConnectionLost] {
            let now = Date()
            health = RpcNodeHealth(now: { now })

            let transport = FakeTransport([
                node1.url: [.failure(URLError(code)), .success(Self.result("0xabcd"))],
                node2.url: [.success(Self.result("0xabcd"))],
            ])

            do {
                _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: SendRawTransactionJsonRpc(signedTransaction: Data([1])), parameters: [:])
                XCTFail("Expected an error")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, code)
            }

            XCTAssertEqual(transport.calls.map(\.node.url), [node1.url])
        }
    }

    func testSingleNodeResendKeepsAttemptBudget() async {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.cancelled))],
        ])

        do {
            _ = try await executor(nodes: [node1], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }

        // Only the first attempt is followed by a re-send.
        XCTAssertEqual(transport.calls.count, RpcFailoverExecutor.singleNodeAttempts + 1)
    }

    func testTimeoutIsNotResentToSameNode() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.timedOut))],
            node2.url: [.success(Self.result("0x10"))],
        ])

        let value = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(value, 16)
        XCTAssertEqual(transport.calls.map(\.node.url), [node1.url, node2.url])
    }

    func testPerNodeCredentialsReachTransportUnchanged() async throws {
        let transport = FakeTransport([
            node1.url: [.failure(URLError(.cannotConnectToHost))],
            node2.url: [.success(Self.result("0x1"))],
        ])

        _ = try await executor(nodes: [node1, node2], transport: transport).execute(rpc: blockNumberRpc(), parameters: [:])

        XCTAssertEqual(transport.calls.map(\.node), [node1, node2])
        XCTAssertEqual(transport.calls[0].node.auth, "secret1")
        XCTAssertEqual(transport.calls[0].node.headers, [:])
        XCTAssertNil(transport.calls[1].node.auth)
        XCTAssertEqual(transport.calls[1].node.headers, ["X-API-Key": "key2"])
    }

    func testEmptyNodeListThrowsInvalidProviderIndex() async {
        do {
            _ = try await executor(nodes: [], transport: FakeTransport([:])).execute(rpc: blockNumberRpc(), parameters: [:])
            XCTFail("Expected an error")
        } catch NodeApiProvider.RequestError.invalidProviderIndex {
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    // MARK: Helpers

    private func rpcErrorMessage(_ error: Error) -> String? {
        guard case let JsonRpcResponse.ResponseError.rpcError(rpcError) = error else {
            return nil
        }

        return rpcError.message
    }

    private static func rateLimitedError(code: Int, message: String) -> Error {
        NetworkManager.ResponseError(statusCode: 429, json: error(code: code, message: message), rawData: nil)
    }

    private static func result(_ value: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": 1, "result": value]
    }

    private static func error(code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": 1, "error": ["code": code, "message": message]]
    }
}

final class FakeTransport: IRpcTransport {
    struct Call {
        let node: RpcNode
        let timeout: TimeInterval?
    }

    // Responses per node, consumed in order; the last one repeats.
    private var responses: [URL: [Result<Any, Error>]]
    private(set) var calls = [Call]()
    var cancelCurrentTaskOnSend = false

    init(_ responses: [URL: [Result<Any, Error>]]) {
        self.responses = responses
    }

    func send(node: RpcNode, parameters _: [String: Any], timeout: TimeInterval?) async throws -> Any {
        calls.append(Call(node: node, timeout: timeout))

        if cancelCurrentTaskOnSend {
            withUnsafeCurrentTask { $0?.cancel() }
        }

        guard var nodeResponses = responses[node.url], let response = nodeResponses.first else {
            throw URLError(.cannotFindHost)
        }

        if nodeResponses.count > 1 {
            nodeResponses.removeFirst()
            responses[node.url] = nodeResponses
        }

        return try response.get()
    }
}
