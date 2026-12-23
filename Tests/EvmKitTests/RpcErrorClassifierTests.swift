import Alamofire
@testable import EvmKit
import Foundation
@testable import HsToolKit
import XCTest

final class RpcErrorClassifierTests: XCTestCase {
    // MARK: Cancellation and connectivity

    func testTaskErrorIsCancelled() {
        XCTAssertEqual(RpcErrorClassifier.classify(NetworkManager.TaskError()), .cancelled)
    }

    func testCancellationErrorIsCancelled() {
        XCTAssertEqual(RpcErrorClassifier.classify(CancellationError()), .cancelled)
    }

    func testExplicitlyCancelledAFErrorIsCancelled() {
        XCTAssertEqual(RpcErrorClassifier.classify(AFError.explicitlyCancelled), .cancelled)
    }

    func testSystemCancelledUrlErrorIsAmbiguousNodeFault() {
        XCTAssertEqual(RpcErrorClassifier.classify(AFError.sessionTaskFailed(error: URLError(.cancelled))), .nodeFault(.ambiguous))
    }

    func testConnectionInterruptedCodes() {
        for code in [URLError.Code.cancelled, .networkConnectionLost] {
            XCTAssertTrue(RpcErrorClassifier.isConnectionInterrupted(URLError(code)))
            XCTAssertTrue(RpcErrorClassifier.isConnectionInterrupted(AFError.sessionTaskFailed(error: URLError(code))))
        }

        XCTAssertFalse(RpcErrorClassifier.isConnectionInterrupted(URLError(.timedOut)))
        XCTAssertFalse(RpcErrorClassifier.isConnectionInterrupted(AFError.explicitlyCancelled))
        XCTAssertFalse(RpcErrorClassifier.isConnectionInterrupted(CancellationError()))
    }

    func testNotConnectedToInternetIsDeviceOffline() {
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.notConnectedToInternet)), .deviceOffline)
        XCTAssertEqual(RpcErrorClassifier.classify(AFError.sessionTaskFailed(error: URLError(.notConnectedToInternet))), .deviceOffline)
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.dataNotAllowed)), .deviceOffline)
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.internationalRoamingOff)), .deviceOffline)
    }

    func testUnreachableHostIsNotDelivered() {
        XCTAssertEqual(RpcErrorClassifier.classify(AFError.sessionTaskFailed(error: URLError(.cannotFindHost))), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.cannotConnectToHost)), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.dnsLookupFailed)), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.secureConnectionFailed)), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.serverCertificateUntrusted)), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.clientCertificateRequired)), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.appTransportSecurityRequiresSecureConnection)), .nodeFault(.notDelivered))
    }

    func testTimeoutInsideSessionTaskFailedIsAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(AFError.sessionTaskFailed(error: URLError(.timedOut))), .nodeFault(.ambiguous))
    }

    func testOtherUrlErrorsAreAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.networkConnectionLost)), .nodeFault(.ambiguous))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.badServerResponse)), .nodeFault(.ambiguous))
        XCTAssertEqual(RpcErrorClassifier.classify(URLError(.unknown)), .nodeFault(.ambiguous))
    }

    func testOtherAFErrorIsAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(AFError.sessionDeinitialized), .nodeFault(.ambiguous))
    }

    // MARK: HTTP responses

    func testStatus429IsRateLimited() {
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 429, json: nil), .nodeFault(.rateLimited))
    }

    func testStatus429WithErrorBodyIsRateLimited() {
        let json = errorResponseJson(code: -32603, message: "internal error")
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 429, json: json), .nodeFault(.rateLimited))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 429, json: json, isSafeToResend: false), .nodeFault(.rateLimited))
    }

    func testStatus429WithRejectionBodyFollowsSafety() {
        let json = errorResponseJson(code: -32000, message: "insufficient funds for gas * price + value")
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 429, json: json), .nodeFault(.rateLimited))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 429, json: json, isSafeToResend: false), .requestError)
    }

    func testTimeouts() {
        for statusCode in [408, 504, 522, 524] {
            XCTAssertTrue(RpcErrorClassifier.isTimeout(NetworkManager.ResponseError(statusCode: statusCode, json: nil, rawData: nil)))
        }

        for statusCode in [429, 521, 525] {
            XCTAssertFalse(RpcErrorClassifier.isTimeout(NetworkManager.ResponseError(statusCode: statusCode, json: nil, rawData: nil)))
        }
    }

    func testStatus5xxIsAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 503, json: nil), .nodeFault(.ambiguous))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 500, json: ["message": "internal"]), .nodeFault(.ambiguous))
    }

    func testStatus408IsAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 408, json: nil), .nodeFault(.ambiguous))
    }

    func testClientErrorStatusesAreNotDelivered() {
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 403, json: nil), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 401, json: nil), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 404, json: nil), .nodeFault(.notDelivered))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 400, json: nil), .nodeFault(.notDelivered))
    }

    func testClientErrorStatusesAreAmbiguousWhenNotSafeToResend() {
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 403, json: nil, isSafeToResend: false), .nodeFault(.ambiguous))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 400, json: nil, isSafeToResend: false), .nodeFault(.ambiguous))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 429, json: nil, isSafeToResend: false), .nodeFault(.rateLimited))
    }

    func testSuccessStatusWithoutJsonIsAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 200, json: nil), .nodeFault(.ambiguous))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: nil, json: nil), .nodeFault(.ambiguous))
    }

    func testStatus400WithExecutionRevertedBodyIsRequestError() {
        let json = errorResponseJson(code: -32000, message: "execution reverted")
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 400, json: json), .requestError)
    }

    func testStatus200WithRateLimitBodyIsRateLimited() {
        let json = errorResponseJson(code: -32000, message: "Too Many Requests")
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 200, json: json), .nodeFault(.rateLimited))
    }

    // MARK: JSON-RPC errors

    func testRateLimitCodesAndMessages() {
        XCTAssertEqual(classify(code: 429, message: "slow down"), .nodeFault(.rateLimited))
        XCTAssertEqual(classify(code: -32005, message: "rate exceeded"), .nodeFault(.rateLimited))
        XCTAssertEqual(classify(code: -32000, message: "Rate limit reached"), .nodeFault(.rateLimited))
        XCTAssertEqual(classify(code: -32000, message: "daily request count exceeded"), .nodeFault(.rateLimited))
        XCTAssertEqual(classify(code: -32001, message: "Quota used up"), .nodeFault(.rateLimited))
        XCTAssertEqual(classify(code: -32000, message: "capacity exceeded"), .nodeFault(.rateLimited))
    }

    func testQueryReturnedMoreIsRequestError() {
        XCTAssertEqual(classify(code: -32005, message: "query returned more than 10000 results"), .requestError)
    }

    func testExecutionRevertedIsRequestError() {
        XCTAssertEqual(classify(code: 3, message: "execution reverted"), .requestError)
        XCTAssertEqual(classify(code: -32000, message: "execution reverted"), .requestError)
    }

    func testOtherLegitimateErrorsAreRequestErrors() {
        XCTAssertEqual(classify(code: -32000, message: "insufficient funds for gas * price + value"), .requestError)
        XCTAssertEqual(classify(code: -32000, message: "nonce too low"), .requestError)
        XCTAssertEqual(classify(code: -32000, message: "intrinsic gas too low"), .requestError)
        XCTAssertEqual(classify(code: -32000, message: "already known"), .requestError)
        XCTAssertEqual(classify(code: -32010, message: "Transaction with the same hash was already imported (known transaction)"), .requestError)
        XCTAssertEqual(classify(code: -32602, message: "invalid params"), .requestError)
        XCTAssertEqual(classify(code: -32600, message: "invalid request"), .requestError)
        XCTAssertEqual(classify(code: -32700, message: "parse error"), .requestError)
    }

    func testUnrecognisedErrorIsUnrecognizedWhenSafeToResend() {
        XCTAssertEqual(classify(code: -32000, message: "something went wrong"), .unrecognizedError(code: -32000, message: "something went wrong"))
        XCTAssertEqual(classify(code: -32099, message: "Custom provider error"), .unrecognizedError(code: -32099, message: "Custom provider error"))
        XCTAssertEqual(classify(code: 3, message: "custom error"), .unrecognizedError(code: 3, message: "custom error"))
        XCTAssertEqual(classify(code: -32000, message: "gas required exceeds allowance (0)"), .unrecognizedError(code: -32000, message: "gas required exceeds allowance (0)"))
    }

    func testUnrecognisedErrorIsRequestErrorWhenNotSafeToResend() {
        XCTAssertEqual(classify(code: -32000, message: "something went wrong", isSafeToResend: false), .requestError)
        XCTAssertEqual(classify(code: -32000, message: "header not found", isSafeToResend: false), .nodeFault(.ambiguous))
        XCTAssertEqual(classify(code: 429, message: "slow down", isSafeToResend: false), .nodeFault(.rateLimited))
    }

    func testStatus200WithUnrecognisedErrorBodyFollowsSafety() {
        let json = errorResponseJson(code: -32000, message: "something went wrong")
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 200, json: json), .unrecognizedError(code: -32000, message: "something went wrong"))
        XCTAssertEqual(RpcErrorClassifier.classify(statusCode: 200, json: json, isSafeToResend: false), .requestError)
    }

    func testAlreadyBroadcastReplies() {
        XCTAssertTrue(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "already known")))
        XCTAssertTrue(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32010, message: "Known transaction")))
        XCTAssertTrue(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "ALREADY_EXISTS: already exists")))
        XCTAssertFalse(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "nonce too low")))
        XCTAssertFalse(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "insufficient funds")))
        XCTAssertFalse(RpcErrorClassifier.isAlreadyBroadcast(URLError(.timedOut)))
    }

    func testUnknownTransactionIsNotAlreadyBroadcast() {
        XCTAssertFalse(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "unknown transaction type")))
    }

    func testAlreadyExistsWithNonceIsNotAlreadyBroadcast() {
        XCTAssertFalse(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "Transaction with the same Nonce already exists")))
        XCTAssertTrue(RpcErrorClassifier.isAlreadyBroadcast(rpcError(code: -32000, message: "transaction already exists")))
    }

    func testHeaderNotFoundIsAmbiguous() {
        XCTAssertEqual(classify(code: -32000, message: "header not found"), .nodeFault(.ambiguous))
        XCTAssertEqual(classify(code: -32000, message: "missing trie node abc"), .nodeFault(.ambiguous))
        XCTAssertEqual(classify(code: -32000, message: "upstream error"), .nodeFault(.ambiguous))
        XCTAssertEqual(classify(code: -32000, message: "request timed out"), .nodeFault(.ambiguous))
    }

    func testInternalErrorIsAmbiguous() {
        XCTAssertEqual(classify(code: -32603, message: "internal error"), .nodeFault(.ambiguous))
    }

    func testMethodNotFoundIsUnsupported() {
        XCTAssertEqual(classify(code: -32601, message: "the method eth_feeHistory does not exist/is not available"), .unsupported)
    }

    // MARK: Other errors

    func testInvalidResponseIsAmbiguous() {
        XCTAssertEqual(RpcErrorClassifier.classify(NodeApiProvider.RequestError.invalidResponse(jsonObject: "garbage")), .nodeFault(.ambiguous))
    }

    func testInvalidResultIsRequestError() {
        XCTAssertEqual(RpcErrorClassifier.classify(JsonRpcResponse.ResponseError.invalidResult(value: nil)), .requestError)
    }

    func testUnknownErrorIsRequestError() {
        XCTAssertEqual(RpcErrorClassifier.classify(UnknownError()), .requestError)
    }

    // MARK: Helpers

    private struct UnknownError: Error {}

    private func classify(code: Int, message: String, isSafeToResend: Bool = true) -> RpcFailureClass {
        RpcErrorClassifier.classify(rpcError(code: code, message: message), isSafeToResend: isSafeToResend)
    }

    private func rpcError(code: Int, message: String) -> Error {
        guard case let .error(response) = JsonRpcResponse.response(jsonObject: errorResponseJson(code: code, message: message)) else {
            XCTFail("Invalid fixture")
            return UnknownError()
        }

        return JsonRpcResponse.ResponseError.rpcError(response.error)
    }

    private func errorResponseJson(code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": 1, "error": ["code": code, "message": message]]
    }
}
