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

        waitForQueue()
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
        waitForQueue()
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

    func testStoppedSyncSavesFinishedSyncerThoughAnotherIsCancelled() {
        let handler = FakeSyncHandler()
        let manager = TransactionSyncManager(transactionManager: handler)
        let finished = expectation(description: "finished")
        let hanging = expectation(description: "hanging")

        manager.set(syncers: [
            BlockSyncer { finished.fulfill(); return ([Self.transaction(1)], false) },
            BlockSyncer {
                hanging.fulfill()
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return ([], false)
            },
        ])

        manager.sync()
        wait(for: [finished, hanging], timeout: 5)

        manager.stop()

        wait(until: { handler.hashes == [Self.transaction(1).hash] })
        manager.queue.sync {}
        XCTAssertEqual(manager.state, .notSynced(error: Kit.SyncError.notStarted))
    }

    func testFailedSyncerDoesNotDropOthers() {
        let handler = FakeSyncHandler()
        let manager = TransactionSyncManager(transactionManager: handler)

        manager.set(syncers: [
            BlockSyncer { ([Self.transaction(1)], true) },
            BlockSyncer { throw SyncerError() },
            BlockSyncer { ([Self.transaction(2)], true) },
        ])

        manager.sync()
        wait(until: { manager.state.notSynced && !handler.hashes.isEmpty })

        XCTAssertEqual(handler.hashes, [Self.transaction(1).hash, Self.transaction(2).hash])
        XCTAssertEqual(handler.initials, [true])
        XCTAssertEqual(manager.state, .notSynced(error: SyncerError()))
    }

    func testRestartedSyncIsNotOverwrittenByStoppedOne() {
        let handler = FakeSyncHandler()
        let manager = TransactionSyncManager(transactionManager: handler)
        let calls = CountingSyncer()
        let oldGate = Gate()
        let newGate = Gate()

        manager.set(syncers: [
            BlockSyncer {
                _ = try await calls.transactions()

                if calls.count == 1 {
                    await oldGate.wait()
                    return ([Self.transaction(1)], false)
                }

                await newGate.wait()
                return ([Self.transaction(2)], false)
            },
        ])

        manager.sync()
        wait(until: { calls.count == 1 })

        manager.stop()
        manager.sync()
        wait(until: { calls.count == 2 })

        oldGate.open()
        wait(until: { handler.hashes == [Self.transaction(1).hash] })
        manager.queue.sync {}
        XCTAssertTrue(manager.state.syncing)

        newGate.open()
        wait(until: { manager.state == .synced })
        XCTAssertEqual(handler.hashes, [Self.transaction(1).hash, Self.transaction(2).hash])
    }

    // MARK: Helpers

    private static func transaction(_ byte: UInt8) -> Transaction {
        Transaction(hash: Data(repeating: byte, count: 32), timestamp: 1, isFailed: false)
    }

    private func wait(until condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)

        while !condition(), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }

        XCTAssertTrue(condition(), file: file, line: line)
    }

    /// Requests are handled on the manager's serial queue, so the ones made before this call are done after it.
    private func waitForQueue() {
        manager.queue.sync {}
    }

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

private struct SyncerError: Error {}

private struct BlockSyncer: ITransactionSyncer {
    let block: () async throws -> ([Transaction], Bool)

    func transactions() async throws -> ([Transaction], Bool) {
        try await block()
    }
}

private final class Flag {
    private let lock = NSLock()
    private var _value = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func set() {
        lock.lock()
        _value = true
        lock.unlock()
    }
}

/// Ignores cancellation, like a request that has already been answered.
private final class Gate {
    private let flag = Flag()

    func open() {
        flag.set()
    }

    func wait() async {
        while !flag.value {
            try? await Task.sleep(nanoseconds: 2_000_000)
            await Task.yield()
        }
    }
}

private final class FakeSyncHandler: ITransactionSyncHandler {
    private let lock = NSLock()
    private var _hashes = Set<Data>()
    private var _initials = [Bool]()

    var hashes: Set<Data> {
        lock.lock()
        defer { lock.unlock() }
        return _hashes
    }

    var initials: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return _initials
    }

    func handle(transactions: [Transaction], initial: Bool) throws -> [FullTransaction] {
        lock.lock()
        _hashes.formUnion(transactions.map(\.hash))
        _initials.append(initial)
        lock.unlock()
        return []
    }
}
