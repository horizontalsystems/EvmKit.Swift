import BigInt
import Foundation

class EvmKitState {
    // Written from sync tasks and the web socket queue, read from any thread.
    private let lock = NSLock()
    private var _accountState: AccountState?
    private var _lastBlockHeight: Int?

    var accountState: AccountState? {
        lock.lock()
        defer { lock.unlock() }
        return _accountState
    }

    var lastBlockHeight: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _lastBlockHeight
    }

    /// Returns whether the value has changed.
    @discardableResult func update(accountState: AccountState?) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard _accountState != accountState else {
            return false
        }

        _accountState = accountState
        return true
    }

    /// Returns whether the value has changed.
    @discardableResult func update(lastBlockHeight: Int?) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard _lastBlockHeight != lastBlockHeight else {
            return false
        }

        _lastBlockHeight = lastBlockHeight
        return true
    }
}
