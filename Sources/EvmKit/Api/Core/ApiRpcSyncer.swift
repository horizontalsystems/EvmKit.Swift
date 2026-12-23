import BigInt
import Combine
import Foundation
import HsExtensions
import HsToolKit
import UIKit

public class ApiRpcSyncer {
    public weak var delegate: IRpcSyncerDelegate?

    private let rpcApiProvider: IRpcApiProvider
    private let reachabilityManager: ReachabilityManager
    private let syncInterval: TimeInterval
    private var cancellables = Set<AnyCancellable>()

    // Guards the three properties below. Never held while calling the delegate or cancelling tasks.
    private let lock = NSLock()
    private var _isStarted = false
    private var _state: SyncerState = .notReady(error: Kit.SyncError.notStarted)
    private var tasks = Set<AnyTask>()

    // Written only on the main queue, where the timer is scheduled; deinit reads `timer` once to invalidate it there.
    private var timer: Timer?
    private var isInBackground = false

    private var isStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isStarted
    }

    public var state: SyncerState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public init(rpcApiProvider: IRpcApiProvider, reachabilityManager: ReachabilityManager, syncInterval: TimeInterval) {
        self.rpcApiProvider = rpcApiProvider
        self.reachabilityManager = reachabilityManager
        self.syncInterval = syncInterval

        reachabilityManager.$isReachable
            .sink { [weak self] reachable in
                self?.handleUpdate(reachable: reachable)
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(self, selector: #selector(onEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    deinit {
        // The timer is captured by value: a block holding self would never run once self is gone.
        let timer = timer
        DispatchQueue.main.async {
            timer?.invalidate()
        }
    }

    @objc func onEnterBackground() {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            isInBackground = true
            updateTimerOnMain()
        }
    }

    @objc func onEnterForeground() {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            isInBackground = false
            updateTimerOnMain()
        }
    }

    @objc func onFireTimer() {
        guard isStarted else {
            return
        }

        let task = Task { [weak self, weak rpcApiProvider] in
            guard let rpcApiProvider else {
                return
            }

            let lastBlockHeight = try await rpcApiProvider.fetch(rpc: BlockNumberJsonRpc())
            self?.delegate?.didUpdate(lastBlockHeight: lastBlockHeight)
        }.erased()

        lock.lock()
        let stored = _isStarted
        if stored {
            tasks.insert(task)
        }
        lock.unlock()

        if !stored {
            task.cancel()
        }
    }

    private func updateTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            updateTimerOnMain()
        }
    }

    /// Brings the timer in line with the current state, so the order in which queued updates run does not matter.
    /// Reachability is read here, on main, where `ReachabilityManager` updates it.
    private func updateTimerOnMain() {
        let shouldRun = isStarted && !isInBackground && reachabilityManager.isReachable

        guard shouldRun else {
            timer?.invalidate()
            timer = nil
            return
        }

        // A running timer is kept, so its tick phase is not reset.
        guard timer == nil else {
            return
        }

        let timer = Timer.scheduledTimer(withTimeInterval: syncInterval, repeats: true) { [weak self] _ in
            self?.onFireTimer()
        }
        timer.tolerance = 0.5

        self.timer = timer
    }

    private func handleUpdate(reachable: Bool) {
        let newState: SyncerState = reachable ? .ready : .notReady(error: Kit.SyncError.noNetworkConnection)

        // Checked together with the write, so a concurrent `stop()` is not overwritten.
        lock.lock()
        guard _isStarted else {
            lock.unlock()
            return
        }
        let changed = _state != newState
        _state = newState
        lock.unlock()

        if changed {
            delegate?.didUpdate(state: newState)
        }

        updateTimer()
    }
}

extension ApiRpcSyncer: IRpcSyncer {
    public var source: String {
        "API \(rpcApiProvider.source)"
    }

    public var nodesStatus: [String] {
        rpcApiProvider.nodesStatus
    }

    public func start() {
        lock.lock()
        _isStarted = true
        lock.unlock()

        handleUpdate(reachable: reachabilityManager.isReachable)
    }

    public func stop() {
        let newState: SyncerState = .notReady(error: Kit.SyncError.notStarted)

        // The reachability subscription stays, it is needed after the next `start()` and does nothing while stopped.
        lock.lock()
        _isStarted = false
        let cancelledTasks = tasks
        tasks = Set()
        let changed = _state != newState
        _state = newState
        lock.unlock()

        cancelledTasks.forEach { $0.cancel() }

        if changed {
            delegate?.didUpdate(state: newState)
        }

        updateTimer()
    }

    public func fetch<T>(rpc: JsonRpc<T>) async throws -> T {
        try await rpcApiProvider.fetch(rpc: rpc)
    }
}
