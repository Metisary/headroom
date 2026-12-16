import Foundation
import Testing
@testable import HeadroomCore

// Muse plan: the store around the continuity rule. A Muse reading kept through an empty
// `muse usage --json` reply is dimmed everywhere the store decides (menu bar, reminders,
// phone), costs the lane no backoff, and never blocks a sign-in's final check. All doubles.

private actor CountingMuseSource: MuseUsageSource {
    private(set) var count = 0
    func capture() async -> MuseCapture {
        count += 1
        return .noUsageReported
    }
}

@MainActor
@Suite struct MuseStoreTests {
    /// A populated reading: the session resets in four hours, the weekly in `weeklyResetIn`.
    private func populated(_ rig: DefaultLoginRig, weeklyUsed: Double, weeklyResetIn: TimeInterval) -> UsageSnapshot {
        let now = rig.clock.now()
        return UsageSnapshot(providerID: .muse, windows: [
            UsageWindow(kind: .fiveHour, utilization: 40, resetsAt: now.addingTimeInterval(4 * 3_600)),
            UsageWindow(kind: .weekly, utilization: weeklyUsed, resetsAt: now.addingTimeInterval(weeklyResetIn)),
        ], planLabel: nil, capturedAt: now, freshness: .live)
    }

    private func museRig() -> DefaultLoginRig {
        let rig = DefaultLoginRig(provider: .muse)
        rig.store.setSurfaceEnabled(true, for: .museSubscription)
        return rig
    }

    private func empty(_ rig: DefaultLoginRig) -> UsageSnapshot { MuseProvider.noReading(at: rig.clock.now()) }

    @Test func theSurfaceIsOffByDefaultAndNothingSpawnsUntilItIsOn() async {
        let suite = "headroom.muse-store.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let source = CountingMuseSource()
        let store = UsageStore(
            providers: [MuseProvider(source: source)],
            preferences: Preferences(defaults: defaults),
            accountRegistry: AccountRegistry(defaults: defaults)
        )
        #expect(!store.isSurfaceEnabled(.museSubscription))
        #expect(!UsageSurface.museSubscription.isEnabledByDefault)
        await store.refreshAll()
        #expect(await source.count == 0)

        store.setSurfaceEnabled(true, for: .museSubscription)
        await store.refreshAll()
        #expect(await source.count == 1)
    }

    /// Reviewer reminder: the menu bar reads a kept reading as not live, and use-it-up
    /// reminders never evaluate it, even once its numbers would be due. A live reading with
    /// the same numbers does fire, so the rig can see a reminder.
    @Test func aKeptReadingIsNotLiveInTheMenuBarAndNeverReminds() async {
        let rig = museRig()
        await rig.read(populated(rig, weeklyUsed: 73, weeklyResetIn: 30 * 3_600))
        #expect(rig.store.menuBarMeters.first?.isLiveReading == true)
        #expect(rig.poster.posted.isEmpty)

        // 25 hours on, the weekly is 27% left with five hours to its reset: due if live.
        rig.advance(25 * 3_600)
        await rig.read(empty(rig))
        #expect(rig.snapshot.freshness == .stale(UsageContinuityPolicy.museNoUsageReason))
        #expect(rig.snapshot.windows.first { $0.kind == .weekly }?.utilization == 73)
        #expect(rig.store.menuBarMeters.first?.isLiveReading == false)
        #expect(rig.poster.posted.isEmpty)

        await rig.read(empty(rig))
        #expect(rig.poster.posted.isEmpty)

        await rig.read(populated(rig, weeklyUsed: 73, weeklyResetIn: 5 * 3_600))
        #expect(rig.poster.posted.count == 1)
    }

    /// Reviewer reminder: repeated empty replies keep one content fingerprint for the phone,
    /// both with no reading at all and with a kept reading.
    @Test func repeatedEmptyRepliesKeepOnePhoneFingerprint() async throws {
        let rig = museRig()
        let sourceID = UUID().uuidString
        func fingerprint() throws -> String {
            let capture = rig.store.companionCapture(enabled: true)
            let muse = try #require(capture.providers.first { $0.providerID == "muse" })
            return CompanionPublishImage.fingerprint(try muse.payload(sourceID: sourceID, generation: 0))
        }

        await rig.read(empty(rig))
        let none = try fingerprint()
        for _ in 0..<3 {
            rig.advance(5 * 60)
            await rig.read(empty(rig))
            #expect(try fingerprint() == none)
        }

        rig.advance(5 * 60)
        await rig.read(populated(rig, weeklyUsed: 30, weeklyResetIn: 3 * 86_400))
        rig.advance(5 * 60)
        await rig.read(empty(rig))
        let kept = try fingerprint()
        #expect(kept != none)
        for _ in 0..<3 {
            rig.advance(5 * 60)
            await rig.read(empty(rig))
            #expect(try fingerprint() == kept)
        }
    }

    /// The lane judges the provider's own result, which is live for an empty reply, so the
    /// account keeps its normal cadence whether or not the store kept an older reading.
    @Test func anEmptyReplyIsASuccessForTheLane() {
        let result = UsageProviderFetchResult(snapshot: MuseProvider.noReading(at: Date()))
        #expect(LaneSchedule.outcome(of: result) == .success)
        #expect(LaneSchedule.consecutiveFailures(after: LaneSchedule.outcome(of: result), previous: 2) == 0)
    }

    /// Relaunch mid-handoff with a populated reading restored from the continuity cache: the
    /// empty reply that is the sign-in's final check completes setup instead of being turned
    /// into the kept, dimmed reading (reviewer reminder: the skip keys on the final check).
    @Test func anEmptyFinalCheckAfterRelaunchCompletesSetup() async {
        let rig = museRig()
        await rig.read(populated(rig, weeklyUsed: 30, weeklyResetIn: 3 * 86_400))
        rig.advance(60)
        rig.launch()
        #expect(rig.snapshot.windows.contains { $0.kind == .weekly && $0.utilization == 30 })

        let coordinator = SetupSessionCoordinator(
            prepare: { account, mode, purpose in
                .success(PreparedSetupHandoff(accountKey: account.key, mode: mode, purpose: purpose))
            },
            open: { _ in .success(()) },
            accountExists: { _ in true },
            requestRefresh: { _ in }
        )
        rig.store.attachSetupCoordinator(coordinator)
        coordinator.restoreActiveHandoff(rig.key, purpose: .setup, startedAt: rig.clock.now(), now: rig.clock.now())
        coordinator.handoffDidEnd(rig.key, completion: .succeeded, purpose: .setup)
        #expect(coordinator.state(for: rig.key) == .verifying)

        await rig.read(empty(rig))
        #expect(coordinator.state(for: rig.key) == .connected)
        #expect(rig.snapshot.freshness == .live)
        #expect(rig.snapshot.windows.allSatisfy { if case .unavailable = $0.freshness { true } else { false } })
    }
}
