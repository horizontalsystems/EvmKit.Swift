import Combine
@testable import EvmKit
import Foundation
import XCTest

final class TransactionSyncManagerTests: XCTestCase {
    private var clock: FakeClock!
    private var syncer: CountingSyncer!
    private var manager: TransactionSyncManager!

    override func setUp() {
        super.setUp()

        clock = FakeClock(now: 1000)
        syncer = CountingSyncer()
        manager = TransactionSyncManager(transactionManager: FakeSyncHandler(), now: { [clock] in clock!.now })
        manager.set(syncers: [syncer])
    }

    override func tearDown() {
        manager = nil
        syncer = nil
        clock = nil

        super.tearDown()
    }

    func testNewBlockSyncWithoutEarlierSyncRuns() {
        performAndWaitForSynced { manager.syncOnNewBlock() }

        XCTAssertEqual(syncer.count, 1)
    }

    func testFirstNewBlockSyncWithinWindowAfterDirectSyncIsSkipped() {
        performAndWaitForSynced { manager.sync() }

        clock.advance(by: 4)
        manager.syncOnNewBlock()

        // `state` reads on the manager's queue, so the new-block request has been handled by now.
        XCTAssertEqual(manager.state, .synced)
        XCTAssertEqual(syncer.count, 1)
    }

    func testNewBlockSyncAfterWindowRuns() {
        performAndWaitForSynced { manager.sync() }

        clock.advance(by: 6)
        performAndWaitForSynced { manager.syncOnNewBlock() }

        XCTAssertEqual(syncer.count, 2)
    }

    func testOnlyFirstNewBlockAfterDirectSyncIsSkipped() {
        performAndWaitForSynced { manager.sync() }

        clock.advance(by: 1)
        manager.syncOnNewBlock()
        XCTAssertEqual(manager.state, .synced)
        XCTAssertEqual(syncer.count, 1)

        clock.advance(by: 1)
        performAndWaitForSynced { manager.syncOnNewBlock() }

        XCTAssertEqual(syncer.count, 2)
    }

    func testNewBlockSyncWithinWindowAfterNewBlockSyncRuns() {
        performAndWaitForSynced { manager.syncOnNewBlock() }

        clock.advance(by: 1)
        performAndWaitForSynced { manager.syncOnNewBlock() }

        XCTAssertEqual(syncer.count, 2)
    }

    func testDirectSyncWithinWindowIsNotSkipped() {
        performAndWaitForSynced { manager.sync() }

        clock.advance(by: 1)
        performAndWaitForSynced { manager.sync() }

        XCTAssertEqual(syncer.count, 2)
    }

    // MARK: Helpers

    private func performAndWaitForSynced(_ action: () -> Void) {
        let synced = expectation(description: "synced")
        let cancellable = manager.statePublisher
            .filter { $0 == .synced }
            .first()
            .sink { _ in synced.fulfill() }

        action()

        wait(for: [synced], timeout: 5)
        cancellable.cancel()
    }
}

private final class FakeClock {
    private let lock = NSLock()
    private var _now: TimeInterval

    init(now: TimeInterval) {
        _now = now
    }

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return _now
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        _now += interval
        lock.unlock()
    }
}

private final class CountingSyncer: ITransactionSyncer {
    private let lock = NSLock()
    private var _count = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    func transactions() async throws -> ([Transaction], Bool) {
        increment()
        return ([], false)
    }

    private func increment() {
        lock.lock()
        _count += 1
        lock.unlock()
    }
}

private final class FakeSyncHandler: ITransactionSyncHandler {
    func handle(transactions _: [Transaction], initial _: Bool) -> [FullTransaction] {
        []
    }
}
