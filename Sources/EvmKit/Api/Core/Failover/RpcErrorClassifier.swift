import Alamofire
import Foundation
import HsToolKit

enum RpcErrorClassifier {
    private static let rateLimitPhrases = [
        "rate limit",
        "too many requests",
        "limit exceeded",
        "quota",
        "capacity exceeded",
        "request count exceeded",
    ]

    private static let nodeFaultPhrases = [
        "header not found",
        "missing trie node",
        "no state available",
        "upstream",
        "service unavailable",
        "timeout",
        "timed out",
    ]

    /// Replies another node would give the same way; the JSON-RPC errors that are thrown at once, without asking another node.
    private static let requestErrorPhrases = [
        "insufficient funds",
        "nonce too low",
        "intrinsic gas",
        "query returned more",
        // Listed here and not left to `isAlreadyBroadcast(message:)`: with a nonce in the message it does not mean "already
        // broadcast", but it is still a definite rejection.
        "already exists",
    ]

    private static let requestErrorCodes: Set<Int> = [
        -32602, // invalid params
        -32600, // invalid request
        -32700, // parse error
    ]

    /// Replies identifying this exact transaction as already in the node's mempool. "nonce too low" is not one of them:
    /// a broadcast is only re-sent after the earlier node provably did not take it, so that reply means another
    /// transaction used the nonce.
    private static let alreadyBroadcastPhrases = [
        "already known",
        "already_exists",
    ]

    /// Belongs to `alreadyBroadcastPhrases`; the word boundary keeps "unknown transaction" out.
    private static let knownTransactionPattern = "\\bknown transaction"

    private static let deviceOfflineCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .dataNotAllowed,
        .internationalRoamingOff,
    ]

    private static let notDeliveredCodes: Set<URLError.Code> = [
        .cannotFindHost,
        .cannotConnectToHost,
        .dnsLookupFailed,
        .secureConnectionFailed,
        .serverCertificateHasBadDate,
        .serverCertificateUntrusted,
        .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid,
        .clientCertificateRejected,
        .clientCertificateRequired,
        .appTransportSecurityRequiresSecureConnection,
    ]

    private static let connectionInterruptedCodes: Set<URLError.Code> = [
        .cancelled,
        .networkConnectionLost,
    ]

    /// `isSafeToResend` is the request's `JsonRpc.isSafeToResend`: for a re-sendable request an unrecognised JSON-RPC error
    /// is `.unrecognizedError`, which the executor checks against another node before trusting or blaming either.
    static func classify(_ error: Error, isSafeToResend: Bool = true) -> RpcFailureClass {
        if error.isExplicitlyCancelled || error is CancellationError {
            return .cancelled
        }

        if let responseError = error as? NetworkManager.ResponseError {
            return classify(statusCode: responseError.statusCode, json: responseError.json, isSafeToResend: isSafeToResend)
        }

        if let responseError = error as? JsonRpcResponse.ResponseError {
            switch responseError {
            case let .rpcError(rpcError):
                return classify(rpcErrorCode: rpcError.code, message: rpcError.message, isSafeToResend: isSafeToResend)
            case .invalidResult:
                return .requestError
            }
        }

        if let requestError = error as? NodeApiProvider.RequestError {
            switch requestError {
            case .invalidResponse:
                return .nodeFault(.ambiguous)
            case .invalidProviderIndex:
                return .requestError
            }
        }

        if let urlError = urlError(from: error) {
            return classify(urlError: urlError)
        }

        if error is AFError {
            return .nodeFault(.ambiguous)
        }

        return .requestError
    }

    /// `NetworkManager.ResponseError` has no public initializer, so the HTTP response rows are reachable for tests through this entry point.
    static func classify(statusCode: Int?, json: Any?, isSafeToResend: Bool = true) -> RpcFailureClass {
        // The status alone says the node refused the request, whatever error it put in the body.
        if statusCode == 429 {
            return .nodeFault(.rateLimited)
        }

        if let json, case let .error(errorResponse) = JsonRpcResponse.response(jsonObject: json) {
            return classify(rpcErrorCode: errorResponse.error.code, message: errorResponse.error.message, isSafeToResend: isSafeToResend)
        }

        guard let statusCode else {
            return .nodeFault(.ambiguous)
        }

        switch statusCode {
        case 408:
            return .nodeFault(.ambiguous)
        case 400 ..< 500:
            // Without a JSON-RPC body a 4xx does not prove the node (or a proxy behind it) did not process the request.
            return isSafeToResend ? .nodeFault(.notDelivered) : .nodeFault(.ambiguous)
        default:
            return .nodeFault(.ambiguous)
        }
    }

    static func classify(rpcErrorCode code: Int, message originalMessage: String, isSafeToResend: Bool = true) -> RpcFailureClass {
        let message = originalMessage.lowercased()

        if code == 429 || rateLimitPhrases.contains(where: { message.contains($0) }) {
            return .nodeFault(.rateLimited)
        }

        if code == -32005, !message.contains("query returned more") {
            return .nodeFault(.rateLimited)
        }

        if code == -32601 {
            return .unsupported
        }

        if code == -32603 || nodeFaultPhrases.contains(where: { message.contains($0) }) {
            return .nodeFault(.ambiguous)
        }

        if isRequestError(code: code, message: message) {
            return .requestError
        }

        // A request that must not be repeated keeps an unrecognised error: it is thrown, not sent to another node.
        return isSafeToResend ? .unrecognizedError(code: code, message: originalMessage) : .requestError
    }

    /// Whether the error is a JSON-RPC reply saying the node already has the transaction.
    static func isAlreadyBroadcast(_ error: Error) -> Bool {
        guard let message = rpcError(from: error)?.message.lowercased() else {
            return false
        }

        return isAlreadyBroadcast(message: message)
    }

    /// Whether a rate-limit status came with a JSON-RPC error that is a known rejection of the request itself, going by the
    /// body alone. An unrecognised error does not count: next to that status it is more likely about the limit.
    static func isRejectionBehindRateLimit(_ error: Error) -> Bool {
        guard let responseError = error as? NetworkManager.ResponseError, responseError.statusCode == 429,
              let rpcError = rpcError(from: error)
        else {
            return false
        }

        return classify(rpcErrorCode: rpcError.code, message: rpcError.message) == .requestError
    }

    /// Whether the connection was dropped under a running request, as happens around app suspension: the system cancelled
    /// the request or the connection was lost. A cancellation of our own has another shape and does not count.
    /// An interruption after the response headers arrived is not recognised here, because HsToolKit's
    /// `NetworkManager.fetchData` replaces the original error with a `ResponseError`.
    static func isConnectionInterrupted(_ error: Error) -> Bool {
        guard !error.isExplicitlyCancelled, let urlError = urlError(from: error) else {
            return false
        }

        return connectionInterruptedCodes.contains(urlError.code)
    }

    /// Whether the node did not answer within the request's timeout.
    static func isTimeout(_ error: Error) -> Bool {
        urlError(from: error)?.code == .timedOut
    }

    /// A one-line text for status output. Leaves out the request URL, which may contain an API key, and the message of a
    /// JSON-RPC error, which is free text chosen by the node.
    static func shortDescription(_ error: Error) -> String {
        // The status decides here, as in `classify(statusCode:json:isSafeToResend:)`.
        if let responseError = error as? NetworkManager.ResponseError, responseError.statusCode == 429 {
            return "HTTP 429"
        }

        if let rpcError = rpcError(from: error) {
            return "RPC error \(rpcError.code) (\(title(of: classify(error))))"
        }

        if let responseError = error as? NetworkManager.ResponseError {
            return "HTTP \(responseError.statusCode.map { "\($0)" } ?? "n/a")"
        }

        if case NodeApiProvider.RequestError.invalidResponse = error {
            return "invalid response"
        }

        if let urlError = urlError(from: error) {
            return "URLError \(urlError.code.rawValue)"
        }

        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    private static func isRequestError(code: Int, message: String) -> Bool {
        if code == 3 || code == -32000, message.contains("execution reverted") {
            return true
        }

        return requestErrorCodes.contains(code) || requestErrorPhrases.contains { message.contains($0) } || isAlreadyBroadcast(message: message)
    }

    /// Expects a lowercased message.
    private static func isAlreadyBroadcast(message: String) -> Bool {
        if alreadyBroadcastPhrases.contains(where: { message.contains($0) }) || message.range(of: knownTransactionPattern, options: .regularExpression) != nil {
            return true
        }

        // A message that also mentions a nonce refers to a different transaction with the same nonce. That is still a
        // rejection, see `requestErrorPhrases`.
        return message.contains("already exists") && !message.contains("nonce")
    }

    private static func title(of failureClass: RpcFailureClass) -> String {
        switch failureClass {
        case .cancelled: return "cancelled"
        case .deviceOffline: return "device offline"
        case .requestError: return "request error"
        case .unsupported: return "unsupported"
        case .unrecognizedError: return "unrecognized"
        case .nodeFault(.notDelivered): return "not delivered"
        case .nodeFault(.ambiguous): return "node fault"
        case .nodeFault(.rateLimited): return "rate limited"
        }
    }

    private static func rpcError(from error: Error) -> JsonRpcResponse.RpcError? {
        if case let JsonRpcResponse.ResponseError.rpcError(rpcError) = error {
            return rpcError
        }

        if let responseError = error as? NetworkManager.ResponseError,
           let json = responseError.json,
           case let .error(errorResponse) = JsonRpcResponse.response(jsonObject: json)
        {
            return errorResponse.error
        }

        return nil
    }

    /// `URLError.cancelled` is not our own cancellation, which `classify(_:isSafeToResend:)` and the executor recognise earlier:
    /// the system cancelled the request, e.g. while the app was suspended. It is an ambiguous fault like a lost connection.
    private static func classify(urlError: URLError) -> RpcFailureClass {
        if deviceOfflineCodes.contains(urlError.code) {
            return .deviceOffline
        }

        if notDeliveredCodes.contains(urlError.code) {
            return .nodeFault(.notDelivered)
        }

        return .nodeFault(.ambiguous)
    }

    private static func urlError(from error: Error) -> URLError? {
        if let urlError = error as? URLError {
            return urlError
        }

        if let afError = error as? AFError, let urlError = afError.underlyingError as? URLError {
            return urlError
        }

        return nil
    }
}
