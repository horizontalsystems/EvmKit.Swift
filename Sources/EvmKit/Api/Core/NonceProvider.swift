import Foundation

class NonceProvider: INonceProvider {
    private let lock = NSLock()
    private var _providers: [INonceProvider] = []

    private var providers: [INonceProvider] {
        lock.lock()
        defer { lock.unlock() }
        return _providers
    }

    func add(provider: INonceProvider) {
        lock.lock()
        _providers.append(provider)
        lock.unlock()
    }
}

extension NonceProvider {
    func nonce(defaultBlockParameter: DefaultBlockParameter) async throws -> Int {
        var maxNonce = -1

        for provider in providers {
            // avoid downtime for some rpc-nodes
            if let nonce = try? await provider.nonce(defaultBlockParameter: defaultBlockParameter) {
                maxNonce = max(maxNonce, nonce)
            }
        }

        guard maxNonce > -1 else {
            throw NonceError.noAnyNonceProvider
        }

        return maxNonce
    }
}

extension NonceProvider {
    enum NonceError: Error {
        case noAnyNonceProvider
    }
}
