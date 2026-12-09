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
    private var tasks = Set<AnyTask>()

    private let isStartedLock = NSLock()
    private var _isStarted = false

    // Written only on the main queue, where the timer is scheduled; deinit reads `timer` once to invalidate it there.
    private var timer: Timer?
    private var isInBackground = false

    private var isStarted: Bool {
        get {
            isStartedLock.lock()
            defer { isStartedLock.unlock() }
            return _isStarted
        }
        set {
            isStartedLock.lock()
            _isStarted = newValue
            isStartedLock.unlock()
        }
    }

    public private(set) var state: SyncerState = .notReady(error: Kit.SyncError.notStarted) {
        didSet {
            if state != oldValue {
                delegate?.didUpdate(state: state)
            }
        }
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

        Task { [weak self, weak rpcApiProvider] in
            guard let rpcApiProvider else {
                return
            }

            let lastBlockHeight = try await rpcApiProvider.fetch(rpc: BlockNumberJsonRpc())
            self?.delegate?.didUpdate(lastBlockHeight: lastBlockHeight)
        }.store(in: &tasks)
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
        guard isStarted else {
            return
        }

        if reachable {
            state = .ready
        } else {
            state = .notReady(error: Kit.SyncError.noNetworkConnection)
        }

        updateTimer()
    }
}

extension ApiRpcSyncer: IRpcSyncer {
    public var source: String {
        "API \(rpcApiProvider.source)"
    }

    public func start() {
        isStarted = true

        handleUpdate(reachable: reachabilityManager.isReachable)
    }

    public func stop() {
        isStarted = false

        cancellables = Set()
        tasks = Set()

        state = .notReady(error: Kit.SyncError.notStarted)
        updateTimer()
    }

    public func fetch<T>(rpc: JsonRpc<T>) async throws -> T {
        try await rpcApiProvider.fetch(rpc: rpc)
    }
}
