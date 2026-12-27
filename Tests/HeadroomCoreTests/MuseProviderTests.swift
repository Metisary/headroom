import Foundation
import Testing
@testable import HeadroomCore

struct StubMuseSource: MuseUsageSource {
    let result: MuseCapture
    func capture() async -> MuseCapture { result }
}

struct MuseProviderTests {
    private let now = Date(timeIntervalSince1970: 1_797_210_000)

    private func provider(_ capture: MuseCapture) -> MuseProvider {
        let now = now
        return MuseProvider(source: StubMuseSource(result: capture), now: { now })
    }

    private func allowance(duration: Int = 300, sessionReset: TimeInterval = 3_600, weeklyReset: TimeInterval = 86_400) -> MuseAllowance {
        MuseAllowance(
            session: MuseAllowanceWindow(usedPercent: 42, resetsAt: now.addingTimeInterval(sessionReset)),
            sessionDurationMinutes: duration,
            weekly: MuseAllowanceWindow(usedPercent: 130, resetsAt: now.addingTimeInterval(weeklyReset)),
            observedAt: now.addingTimeInterval(-2 * 86_400)
        )
    }

    @Test func populatedReadingIsLiveSessionThenWeeklyWithNoAnchor() async {
        let snapshot = await provider(.allowance(allowance())).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.capturedAt == now)
        #expect(snapshot.windows.map(\.kind) == [.fiveHour, .weekly])
        #expect(snapshot.windows.map(\.utilization) == [42, 130])
        // The reply's asOfMs never ages the footer.
        #expect(snapshot.windows.allSatisfy { $0.observedAt == nil && $0.freshness == .live })
        #expect(snapshot.planLabel == nil)
    }

    @Test func nonFiveHourSessionKeepsALabelledRow() async {
        let snapshot = await provider(.allowance(allowance(duration: 240))).fetchSnapshot()
        #expect(snapshot.windows.first?.kind == .other(MuseProvider.sessionLabel))
    }

    @Test func passedResetIsUnavailable() async {
        let snapshot = await provider(.allowance(allowance(sessionReset: -60))).fetchSnapshot()
        #expect(snapshot.windows[0].freshness == .unavailable(since: now.addingTimeInterval(-60)))
        #expect(snapshot.windows[1].freshness == .live)
        let row = CompactAccountRowRecipe(snapshot: snapshot, meterStyle: .default, percentageMode: .used,
                                          now: now, requiresStandardSection: false, showsCodexSparkCounters: true)
        #expect(row.tooltip.hasPrefix("5-hour: No current reading\nWeekly: 100% used"))
        #expect(!row.accessibilityValue.contains("No data from Muse"))
    }

    @Test func repeatedExpiredAllowancesStillReportAnElapsedReset() async {
        let expired = await provider(.allowance(allowance(sessionReset: -60, weeklyReset: -60))).fetchSnapshot()
        let repeated = UsageContinuityPolicy.mergedSnapshot(expired, with: expired, at: now)
        #expect(repeated.windows.map(\.resetSchedule) == [.unresolved(.elapsed), .unresolved(.elapsed)])
    }

    @Test func emptyReplyIsLiveWithBothRowsUnavailable() async {
        let snapshot = await provider(.noUsageReported).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.map(\.kind) == [.fiveHour, .weekly])
        #expect(snapshot.windows.allSatisfy { $0.freshness == .unavailable(since: now) && $0.observedAt == nil })
    }

    @Test func failureIsStaleWithNoWindows() async {
        let snapshot = await provider(.failed(.signedOut)).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.museSignedOut)))
        #expect(snapshot.windows.isEmpty)
    }

    @Test func singleAccountSerialLane() {
        let provider = provider(.noUsageReported)
        #expect(provider.accountCapacity == 1)
        #expect(provider.pollingLane == .serial("muse-cli"))
        #expect(provider.id.displayName == "Muse")
    }
}
