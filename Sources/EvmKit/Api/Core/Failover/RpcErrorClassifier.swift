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
    ] + alreadyBroadcastPhrases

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
        "known transaction",
        "already exists",
        "already_exists",
    ]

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
        if let json, case let .error(errorResponse) = JsonRpcResponse.response(jsonObject: json) {
            return classify(rpcErrorCode: errorResponse.error.code, message: errorResponse.error.message, isSafeToResend: isSafeToResend)
        }

        guard let statusCode else {
            return .nodeFault(.ambiguous)
        }

        switch statusCode {
        case 429:
            return .nodeFault(.rateLimited)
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
        guard let message = rpcErrorMessage(from: error)?.lowercased() else {
            return false
        }

        return alreadyBroadcastPhrases.contains { message.contains($0) }
    }

    private static func isRequestError(code: Int, message: String) -> Bool {
        if code == 3 || code == -32000, message.contains("execution reverted") {
            return true
        }

        return requestErrorCodes.contains(code) || requestErrorPhrases.contains { message.contains($0) }
    }

    private static func rpcErrorMessage(from error: Error) -> String? {
        if case let JsonRpcResponse.ResponseError.rpcError(rpcError) = error {
            return rpcError.message
        }

        if let responseError = error as? NetworkManager.ResponseError,
           let json = responseError.json,
           case let .error(errorResponse) = JsonRpcResponse.response(jsonObject: json)
        {
            return errorResponse.error.message
        }

        return nil
    }

    private static func classify(urlError: URLError) -> RpcFailureClass {
        if urlError.code == .cancelled {
            return .cancelled
        }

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
