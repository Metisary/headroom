import Foundation
import Testing

@testable import HeadroomCore

/// Check-now with the two phone channels switched separately: iCloud request keys are read
/// only while iCloud sync is on, Direct Sync requests arrive through `receiveDirectRequest`,
/// and receipt spacing counts only a receipt that was actually delivered.
@MainActor
@Suite
struct DirectSyncMacCheckNowTests {
    private typealias F = CompanionFixtures
    private let iPhone = "a1a1a1a1-0000-4000-8000-000000000001"
    private let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    private struct Rig {
        let coordinator: CheckNowCoordinator
        let host: ChannelCheckNowHost
        let store: CheckNowKeyValueStore
        let clock: ManualClock
        let delivered: ReceiptLog
    }

    @MainActor
    final class ReceiptLog {
        var receipts: [CompanionReceipt] = []
    }

    private func rig(iCloud: Bool, direct: Bool, store: CheckNowKeyValueStore = CheckNowKeyValueStore()) -> Rig {
        let clock = ManualClock(t0)
        let defaults = UserDefaults.makeEphemeral()
        let host = ChannelCheckNowHost(clock: clock)
        host.iCloudEnabled = iCloud
        host.directEnabled = direct
        let coordinator = CheckNowCoordinator(
            store: store, host: host, ledger: CheckNowLedger(defaults: defaults),
            configuration: .init(sourceID: F.macA, now: { clock.now }, sleep: { clock.advance($0) }))
        let log = ReceiptLog()
        coordinator.onReceipt = { log.receipts.append($0) }
        return Rig(
            coordinator: coordinator, host: host, store: store, clock: clock, delivered: log)
    }

    private func requestID(_ n: Int) -> String { String(format: "d0d0d0d0-0000-4000-8000-%012d", n) }

    private func direct(_ n: Int) -> DirectSyncCheckNowRequest {
        DirectSyncCheckNowRequest(
            requestID: requestID(n), deviceID: iPhone, requestedAt: CompanionWireDate(date: t0)!)
    }

    @discardableResult
    private func phoneWrites(_ id: String, into store: CheckNowKeyValueStore) -> String {
        let key = CompanionSyncKeys.request(deviceUUID: iPhone)!
        let request = try! CompanionRequest(
            requestID: id, requestedAt: CompanionWireDate(date: t0)!, sourceID: F.macA)
        store.seed(key, F.bytes(request))
        return key
    }

    private func settle(until condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            await Task.yield()
        }
    }

    // MARK: iCloud intake follows the iCloud switch

    @Test func anICloudRequestKeyIsIgnoredWhileOnlyDirectSyncIsOn() async {
        let r = rig(iCloud: false, direct: true)
        let key = phoneWrites(requestID(1), into: r.store)
        r.coordinator.start()
        r.coordinator.receive(iCloudKeyValueChange(reason: .serverChange, changedKeys: [key]))
        await settle { r.host.refreshes > 0 }
        #expect(r.host.refreshes == 0)
        #expect(r.store.setKeys.isEmpty)
        #expect(r.delivered.receipts.isEmpty)
    }

    @Test func anICloudRequestKeyStillRunsWhileICloudSyncIsOn() async {
        let r = rig(iCloud: true, direct: false)
        r.coordinator.start()
        let key = phoneWrites(requestID(1), into: r.store)
        r.coordinator.receive(iCloudKeyValueChange(reason: .serverChange, changedKeys: [key]))
        await settle { r.host.refreshes > 0 }
        #expect(r.host.refreshes == 1)
    }

    // MARK: receiveDirectRequest

    @Test func aDirectRequestIsAcceptedAndRunsOneRefresh() async {
        let r = rig(iCloud: false, direct: true)
        r.coordinator.start()
        let response = r.coordinator.receiveDirectRequest(direct(1))
        #expect(response.accepted)
        await settle { r.host.waitingCount > 0 }
        #expect(r.host.refreshes == 1)
        #expect(r.delivered.receipts.last?.requestIDs == [requestID(1)])
        // Direct-only: nothing is written to iCloud KVS.
        #expect(r.store.setKeys.isEmpty)
        r.host.completeRefresh()
        await settle { !r.coordinator.hasPendingWork }
        #expect(r.delivered.receipts.last?.state == .finished)
        #expect(r.host.publishes == 1)
    }

    @Test func aDuplicateDirectRequestIDIsAcceptedWithoutASecondRun() async {
        let r = rig(iCloud: false, direct: true)
        r.coordinator.start()
        #expect(r.coordinator.receiveDirectRequest(direct(1)).accepted)
        await settle { r.host.waitingCount > 0 }
        // While the run is open.
        #expect(r.coordinator.receiveDirectRequest(direct(1)).accepted)
        r.host.completeRefresh()
        await settle { !r.coordinator.hasPendingWork }
        // After it finished and the ledger recorded it, past the cooldown.
        r.clock.advance(CheckNowTiming.cooldown + 1)
        let replay = r.coordinator.receiveDirectRequest(direct(1))
        #expect(replay.accepted)
        #expect(replay.receipt?.state == .finished)
        await settle { r.coordinator.hasPendingWork }
        #expect(r.host.refreshes == 1)
        #expect(r.host.publishes == 1)
    }

    @Test func aDirectRequestIsRefusedWhileBothChannelsAreOff() async {
        let r = rig(iCloud: false, direct: false)
        r.coordinator.start()
        let response = r.coordinator.receiveDirectRequest(direct(1))
        #expect(!response.accepted)
        #expect(response.receipt == nil)
        await settle { r.host.refreshes > 0 }
        #expect(r.host.refreshes == 0)
        #expect(r.delivered.receipts.isEmpty)
    }

    // MARK: Receipt spacing

    /// Before #285 the spacing stamp was set only after KVS accepted the receipt; an
    /// over-budget receipt is never written, so it must not delay the next one.
    @Test func anOverBudgetICloudReceiptDoesNotDelayTheNext() async {
        let store = CheckNowKeyValueStore()
        store.seed(
            CompanionSyncKeys.namespace + "filler",
            Data(repeating: 0x61, count: CompanionSyncBudget.namespaceBytes + 1))
        let r = rig(iCloud: true, direct: false, store: store)
        r.coordinator.start()
        let key = phoneWrites(requestID(1), into: store)
        r.coordinator.receive(iCloudKeyValueChange(reason: .serverChange, changedKeys: [key]))
        await settle { r.host.waitingCount > 0 }
        #expect(r.coordinator.lastFailure == "overBudget")
        #expect(r.delivered.receipts.count == 1)

        r.host.report(total: 2, completed: 1)
        await settle { r.delivered.receipts.count == 2 }
        #expect(r.delivered.receipts.count == 2)
        #expect(r.clock.now == t0)
        #expect(!store.setKeys.contains(CompanionSyncKeys.receipt))
    }

    @Test func directOnlyReceiptsAreStillSpaced() async {
        let r = rig(iCloud: false, direct: true)
        r.coordinator.start()
        _ = r.coordinator.receiveDirectRequest(direct(1))
        await settle { r.host.waitingCount > 0 }
        #expect(r.delivered.receipts.count == 1)

        r.host.report(total: 2, completed: 1)
        await settle { r.delivered.receipts.count == 2 }
        #expect(r.delivered.receipts.count == 2)
        #expect(r.clock.now == t0.addingTimeInterval(CheckNowTiming.receiptSpacing))
    }
}

/// A check-now host whose iCloud and Direct Sync switches are separate, unlike
/// `FakeCheckNowHost` (whose iCloud flag follows its one switch).
@MainActor
final class ChannelCheckNowHost: CheckNowHost {
    var iCloudEnabled = false
    var directEnabled = false
    private(set) var refreshes = 0
    private(set) var publishes = 0
    private var startedAt: Date?
    private var completedAt: Date?
    private var progress: CheckNowRunProgress?
    private var observer: (@MainActor () -> Void)?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var nextGeneration: Int64 = 10
    private let clock: ManualClock

    init(clock: ManualClock) { self.clock = clock }

    var checkNowSyncEnabled: Bool { iCloudEnabled || directEnabled }
    var checkNowICloudSyncEnabled: Bool { iCloudEnabled }
    var checkNowFullRefreshStartedAt: Date? { startedAt }
    var checkNowLastFullRefreshCompletedAt: Date? { completedAt }
    var checkNowProgress: CheckNowRunProgress? { progress }
    var waitingCount: Int { waiters.count }

    func checkNowRunFullRefresh() async {
        if startedAt == nil {
            startedAt = clock.now
            refreshes += 1
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func completeRefresh() {
        startedAt = nil
        completedAt = clock.now
        progress = nil
        let resumed = waiters
        waiters = []
        for waiter in resumed { waiter.resume() }
    }

    func report(total: Int, completed: Int) {
        progress = CheckNowRunProgress(total: total, completed: completed, lastLanded: nil)
        observer?()
    }

    func checkNowObserveProgress(_ observer: (@MainActor () -> Void)?) {
        self.observer = observer
    }

    func checkNowPublish(answering: (Int64) -> [CompanionAnsweredRequest]) async -> Int64? {
        let generation = nextGeneration
        nextGeneration += 1
        _ = answering(generation)
        publishes += 1
        return generation
    }

    func checkNowSetAnsweredHistory(_ answers: [CompanionAnsweredRequest]) {}
}
