import Foundation
import Testing
@testable import HeadroomCore

/// The Muse-only continuity branch: an empty reply keeps a still-valid real reading, dimmed
/// and with its own anchors, fills only the roles that reading lost, and carries nothing out
/// of a permanent state or a setup handoff.
struct MuseContinuityTests {
    private let t0 = Date(timeIntervalSince1970: 1_797_200_000)
    private var sessionReset: Date { t0.addingTimeInterval(3 * 3_600) }
    private var weeklyReset: Date { t0.addingTimeInterval(3 * 86_400) }

    private func populated(at date: Date, session: Double = 95, weekly: Double = 60) -> UsageSnapshot {
        UsageSnapshot(
            providerID: .muse,
            windows: [
                UsageWindow(kind: .fiveHour, utilization: session, resetSchedule: .scheduled(sessionReset)),
                UsageWindow(kind: .weekly, utilization: weekly, resetSchedule: .scheduled(weeklyReset)),
            ],
            planLabel: nil,
            capturedAt: date,
            freshness: .live
        )
    }

    private func merge(_ fresh: UsageSnapshot, _ prior: UsageSnapshot?, at date: Date, awaiting: Bool = false) -> UsageSnapshot {
        UsageContinuityPolicy.mergedSnapshot(fresh, with: prior, at: date, awaitingSetupFinalRefresh: awaiting)
    }

    private func empty(at date: Date) -> UsageSnapshot { MuseProvider.noReading(at: date) }

    private func failed(_ outcome: ProviderSetupOutcome) -> UsageSnapshot {
        .stale(for: .muse, reason: .providerSetup(outcome))
    }

    private func roles(_ snapshot: UsageSnapshot) -> [WindowKind] { snapshot.windows.map(\.kind) }

    private func compact(_ snapshot: UsageSnapshot, at date: Date) -> CompactAccountRowRecipe {
        CompactAccountRowRecipe(snapshot: snapshot, meterStyle: .default, percentageMode: .remaining,
                                now: date, requiresStandardSection: false, showsCodexSparkCounters: true)
    }

    @Test func emptyReplyNamesMuseWithoutClaimingAUsageValue() {
        let merged = merge(empty(at: t0), nil, at: t0)
        #expect(merged == empty(at: t0))
        #expect(merged.freshness == .live)
        #expect(merged.windows.allSatisfy { $0.freshness == .unavailable(since: t0) })
        let row = compact(merged, at: t0)
        #expect(row.tooltip == "5-hour: No data from Muse\nWeekly: No data from Muse")
        #expect(row.accessibilityValue == "5-hour: No data from Muse; Weekly: No data from Muse")
        #expect(Countdown.unavailableHelp(for: merged.windows[0], providerID: .muse)
            == "Muse sent no usage data for this limit.")
    }

    @Test func emptyReplyNamesMuseOnThePhoneAndLockScreen() throws {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [.muse: empty(at: t0)], providerOrder: [.muse], displayNames: [:],
            renewalDate: { _ in nil }, widgetsEnabled: true, generatedAt: t0, context: .phoneSync(attention: [:]))
        let provider = try #require(envelope.providers.first)
        let session = try #require(provider.windows.first)
        let lock = LockScreenWindowRecipe(provider: provider, window: session, family: .circle,
                                          isDemo: false, demoCaption: false, now: t0)
        #expect(lock.accessibilityText == "5-hour, no data from Muse")
        let widget = WidgetStyleProviderRecipe(summary: provider)
        #expect(WidgetWindowText.providerAccessibility(widget, windows: [session], now: t0)
            == "5-hour: no data from Muse")
        #expect(Countdown.unavailableHelp(for: UsageWindow(widgetSummary: session), providerID: .muse)
            == "Muse sent no usage data for this limit.")
    }

    @Test func repeatedEmptyRepliesAreIdentical() {
        let first = merge(empty(at: t0), nil, at: t0)
        let later = t0.addingTimeInterval(600)
        let second = merge(empty(at: later), first, at: later)
        #expect(second.windows == first.windows)
        #expect(second.capturedAt == later)
    }

    @Test func validPriorIsKeptDimmedWithItsOwnAnchors() {
        let prior = populated(at: t0)
        let later = t0.addingTimeInterval(600)
        let merged = merge(empty(at: later), prior, at: later)
        #expect(merged.freshness == .stale(UsageContinuityPolicy.museNoUsageReason))
        #expect(merged.capturedAt == t0)
        #expect(roles(merged) == [.fiveHour, .weekly])
        #expect(merged.windows.map(\.utilization) == [95, 60])
        #expect(merged.windows.allSatisfy { $0.freshness == .stale(observedAt: t0) })
        // Byte-identical across further empty replies: "Last read" never advances.
        let again = t0.addingTimeInterval(1_200)
        #expect(merge(empty(at: again), merged, at: again) == merged)
    }

    @Test func emptySessionKeepsTheStaleWeeklyReadingUntilRecovery() {
        let prior = populated(at: t0)
        let after = sessionReset.addingTimeInterval(60)
        let merged = merge(empty(at: after), prior, at: after)
        #expect(roles(merged) == [.fiveHour, .weekly])
        #expect(merged.windows[0].freshness == .unavailable(since: after))
        #expect(merged.windows[1].freshness == .stale(observedAt: t0))
        #expect(merged.freshness == .stale(UsageContinuityPolicy.museNoUsageReason))
        let row = compact(merged, at: after)
        #expect(row.shownWindows.map(\.displayedPercentage) == [nil, 40])
        #expect(row.tooltip.hasPrefix("5-hour: No data from Muse\nWeekly: 40% left · Last read"))
        #expect(row.accessibilityValue.hasPrefix("5-hour: No data from Muse; Weekly: 40 percent left, Last read"))
        let later = after.addingTimeInterval(600)
        let again = merge(empty(at: later), merged, at: later)
        #expect(again == merged)
        #expect(Set(roles(again)).count == again.windows.count)

        let fresh = UsageSnapshot(providerID: .muse, windows: [
            UsageWindow(kind: .fiveHour, utilization: 7, resetsAt: later.addingTimeInterval(3_600)),
            UsageWindow(kind: .weekly, utilization: 64, resetsAt: weeklyReset),
        ], planLabel: nil, capturedAt: later, freshness: .live)
        let recovered = merge(fresh, again, at: later)
        #expect(recovered == fresh)
        let current = compact(recovered, at: later)
        #expect(current.shownWindows.map(\.displayedPercentage) == [93, 36])
        #expect(!current.accessibilityValue.contains("No data from Muse"))
    }

    @Test func afterBothResetsTheEmptyReplyWins() {
        let after = weeklyReset.addingTimeInterval(60)
        let merged = merge(empty(at: after), populated(at: t0), at: after)
        #expect(merged == empty(at: after))
    }

    @Test func relaunchBeforeAndAfterEachDeadline() {
        let cached = populated(at: t0)
        // Before the session reset both rows survive the launch and stay through an empty poll.
        let early = t0.addingTimeInterval(3_600)
        let restoredEarly = UsageContinuityPolicy.restoredSnapshot(cached, for: .muse, at: early)
        #expect(restoredEarly.windows.map(\.freshness) == [.stale(observedAt: t0), .stale(observedAt: t0)])
        let mergedEarly = merge(empty(at: early), restoredEarly, at: early)
        #expect(mergedEarly.windows.map(\.utilization) == [95, 60])

        // After the session reset launch drops that row; the empty poll fills only it.
        let mid = sessionReset.addingTimeInterval(60)
        let restoredMid = UsageContinuityPolicy.restoredSnapshot(cached, for: .muse, at: mid)
        #expect(roles(restoredMid) == [.weekly])
        let mergedMid = merge(empty(at: mid), restoredMid, at: mid)
        #expect(roles(mergedMid) == [.fiveHour, .weekly])
        #expect(mergedMid.windows[0].freshness == .unavailable(since: mid))
        #expect(mergedMid.windows[1].freshness == .stale(observedAt: t0))

        // After both, nothing survives: pending, then the empty reply.
        let late = weeklyReset.addingTimeInterval(60)
        let restoredLate = UsageContinuityPolicy.restoredSnapshot(cached, for: .muse, at: late)
        #expect(restoredLate.freshness == .pending)
        #expect(merge(empty(at: late), restoredLate, at: late) == empty(at: late))
    }

    @Test func permanentNonSignInStateCarriesNothing() {
        let later = t0.addingTimeInterval(600)
        let update = merge(failed(.museUpdateRequired), populated(at: t0), at: later)
        #expect(update.windows.isEmpty)
        #expect(update.freshness == .stale(.providerSetup(.museUpdateRequired)))
        let next = t0.addingTimeInterval(1_200)
        #expect(merge(empty(at: next), update, at: next) == empty(at: next))
    }

    @Test func signedOutThenTimeoutThenEmptyNeverShowsOldNumbers() {
        let signedOut = merge(failed(.museSignedOut), populated(at: t0), at: t0.addingTimeInterval(60))
        #expect(signedOut.windows.isEmpty)
        let timeout = merge(failed(.museTransientCapture), signedOut, at: t0.addingTimeInterval(120))
        #expect(timeout.windows.isEmpty)
        let emptyAt = t0.addingTimeInterval(180)
        let emptyReply = merge(empty(at: emptyAt), timeout, at: emptyAt)
        #expect(emptyReply == empty(at: emptyAt))
    }

    @Test func aTransientFailureStillKeepsAValidReading() {
        let later = t0.addingTimeInterval(600)
        let merged = merge(failed(.museTransientCapture), populated(at: t0), at: later)
        #expect(merged.windows.map(\.utilization) == [95, 60])
    }

    @Test func whileSetupWaitsForItsFinalRefreshNothingIsCarried() {
        let later = t0.addingTimeInterval(600)
        let restored = UsageContinuityPolicy.restoredSnapshot(populated(at: t0), for: .muse, at: later)
        #expect(merge(empty(at: later), restored, at: later, awaiting: true) == empty(at: later))
        let timeout = merge(failed(.museTransientCapture), restored, at: later, awaiting: true)
        #expect(timeout.windows.isEmpty)
        // The empty reply that follows has nothing to carry, so setup sees a live reading.
        let next = later.addingTimeInterval(60)
        #expect(merge(empty(at: next), timeout, at: next).freshness == .live)
    }

    @Test func otherProvidersLiveUnavailableSnapshotsAreUnchanged() {
        let reset = t0.addingTimeInterval(86_400)
        let noGo = UsageSnapshot(
            providerID: .opencode,
            windows: [UsageWindow(kind: OpenCodeProvider.monthlyKind, utilization: 0,
                                  resetSchedule: .unresolved(.absent), freshness: .unavailable(since: t0))],
            planLabel: nil, capturedAt: t0, freshness: .live, planStatus: .noActivePlan
        )
        let goPrior = UsageSnapshot(
            providerID: .opencode,
            windows: [UsageWindow(kind: .fiveHour, utilization: 50, resetSchedule: .scheduled(reset))],
            planLabel: nil, capturedAt: t0, freshness: .live
        )
        #expect(UsageContinuityPolicy.mergedSnapshot(noGo, with: goPrior, at: t0) == noGo)

        let copilot = UsageSnapshot(
            providerID: .copilot,
            windows: [UsageWindow(kind: CopilotProvider.window, utilization: 0,
                                  resetSchedule: .unresolved(.absent), freshness: .unavailable(since: t0))],
            planLabel: nil, capturedAt: t0, freshness: .live
        )
        let copilotPrior = UsageSnapshot(
            providerID: .copilot,
            windows: [UsageWindow(kind: CopilotProvider.window, utilization: 40, resetSchedule: .scheduled(reset))],
            planLabel: nil, capturedAt: t0, freshness: .live
        )
        #expect(UsageContinuityPolicy.mergedSnapshot(copilot, with: copilotPrior, at: t0) == copilot)
    }
}
