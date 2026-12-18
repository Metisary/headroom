import Foundation
import Testing
@testable import HeadroomCore

/// D4: a surface that lists every Antigravity row (the Mac's Standard card, the phone's provider
/// card) reads Gemini 5-hour, Gemini weekly, Other 5-hour, Other weekly, whichever row is tighter.
/// The provider's stored order is untouched, so Compact and the single-slot surfaces still pick
/// the tightest row.
struct AntigravityRowOrderTests {
    private let now = Date(timeIntervalSince1970: 1_790_355_600)
    private static let listedOrder: [WindowKind] = [
        .other("Gemini 5h"), .other("Gemini weekly"), .other("Other 5h"), .other("Other weekly"),
    ]

    /// Every combination of which row is tighter in each pool, with the source reporting
    /// either pool first.
    struct Case: CustomTestStringConvertible, Sendable {
        let geminiFiveHourTighter: Bool
        let otherFiveHourTighter: Bool
        let otherPoolFirst: Bool
        var testDescription: String {
            "Gemini \(geminiFiveHourTighter ? "5h" : "wk") tighter, Other \(otherFiveHourTighter ? "5h" : "wk") tighter"
                + (otherPoolFirst ? ", Other reported first" : "")
        }
    }

    static let cases: [Case] = [false, true].flatMap { gemini in
        [false, true].flatMap { other in
            [false, true].map { Case(geminiFiveHourTighter: gemini, otherFiveHourTighter: other, otherPoolFirst: $0) }
        }
    }

    private func buckets(_ c: Case) -> [AntigravityBucket] {
        let gemini = [
            AntigravityBucket(pool: .gemini, window: .fiveHour, remainingFraction: c.geminiFiveHourTighter ? 0.30 : 0.70, resetsAt: now.addingTimeInterval(3_600)),
            AntigravityBucket(pool: .gemini, window: .weekly, remainingFraction: c.geminiFiveHourTighter ? 0.70 : 0.30, resetsAt: now.addingTimeInterval(86_400)),
        ]
        let other = [
            AntigravityBucket(pool: .claudeAndGPT, window: .fiveHour, remainingFraction: c.otherFiveHourTighter ? 0.20 : 0.90, resetsAt: now.addingTimeInterval(3_600)),
            AntigravityBucket(pool: .claudeAndGPT, window: .weekly, remainingFraction: c.otherFiveHourTighter ? 0.90 : 0.20, resetsAt: now.addingTimeInterval(86_400)),
        ]
        return c.otherPoolFirst ? other + gemini : gemini + other
    }

    private func snapshot(_ c: Case) -> UsageSnapshot {
        UsageSnapshot(
            providerID: .antigravity, windows: AntigravityProvider.windows(for: buckets(c)),
            planLabel: nil, capturedAt: now, freshness: .live)
    }

    private func tighterKind(pool: String, fiveHourTighter: Bool) -> WindowKind {
        .other("\(pool) \(fiveHourTighter ? "5h" : "weekly")")
    }

    @Test(arguments: cases)
    func everyFullListReadsFiveHourThenWeeklyPerPool(_ c: Case) {
        let windows = snapshot(c).windows
        #expect(AntigravityRowOrder.listed(windows, providerID: .antigravity).map(\.kind) == Self.listedOrder)
    }

    /// The stored order still leads each pool with its tighter row; the single-slot and
    /// one-per-pool surfaces depend on it.
    @Test(arguments: cases)
    func theProvidersStoredOrderStillLeadsEachPoolWithItsTighterRow(_ c: Case) {
        let kinds = snapshot(c).windows.map(\.kind)
        let gemini = kinds.filter { $0.displayName.hasPrefix("Gemini") }
        let other = kinds.filter { $0.displayName.hasPrefix("Other") }
        #expect(gemini.first == tighterKind(pool: "Gemini", fiveHourTighter: c.geminiFiveHourTighter))
        #expect(other.first == tighterKind(pool: "Other", fiveHourTighter: c.otherFiveHourTighter))
    }

    @Test(arguments: cases)
    func compactStillShowsEachPoolsTighterRow(_ c: Case) {
        let recipe = CompactAccountRowRecipe(
            snapshot: snapshot(c), meterStyle: .default, percentageMode: .remaining, now: now,
            requiresStandardSection: false, showsCodexSparkCounters: false)
        let shown = Set(recipe.shownWindows.map(\.window.kind))
        #expect(shown == [
            tighterKind(pool: "Gemini", fiveHourTighter: c.geminiFiveHourTighter),
            tighterKind(pool: "Other", fiveHourTighter: c.otherFiveHourTighter),
        ])
    }

    /// The widgets, the Lock Screen and the phone's projection still headline the row with
    /// the least left overall (the Other pool's tighter row, at 20%).
    @Test(arguments: cases)
    func singleSlotSurfacesStillHeadlineTheTightestRow(_ c: Case) throws {
        let tightest = tighterKind(pool: "Other", fiveHourTighter: c.otherFiveHourTighter)
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [.antigravity: snapshot(c)],
            providerOrder: [.antigravity],
            displayNames: [.antigravity: "Antigravity"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            antigravityRowVisibility: .all,
            generatedAt: now,
            context: .phoneSync(attention: [:])
        )
        let provider = try #require(envelope.providers.first)
        #expect(WidgetStyleProviderRecipe(summary: provider).primary?.kind == WidgetWindowKind(tightest))
        let lock = LockScreenWidgetRecipe(
            style: .liquidLevel, family: .circle, providerChoice: .antigravity,
            state: .content(envelope), now: now)
        #expect(lock.slots.first?.primary.window?.kind == WidgetWindowKind(tightest))
    }

    @MainActor
    @Test(arguments: cases)
    func theMenuBarPillStillFollowsTheTightestRow(_ c: Case) async {
        let defaults = UserDefaults.makeEphemeral()
        let preferences = Preferences(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let store = UsageStore(
            providers: [StubProvider(id: .antigravity, displayName: "Antigravity", snapshot: snapshot(c))],
            preferences: preferences
        )
        await store.refreshAll()
        #expect(store.resolvedMenuBarWindowKind(for: .antigravity)
            == tighterKind(pool: "Other", fiveHourTighter: c.otherFiveHourTighter))
    }

    /// A row a switch hides is simply absent; the rest keep the listed order.
    @Test func hiddenRowsLeaveTheRestInListedOrder() {
        let windows = snapshot(Case(geminiFiveHourTighter: false, otherFiveHourTighter: false, otherPoolFirst: true)).windows
        let visible = AntigravityFiveHourWindows.visibleWindows(
            windows, providerID: .antigravity,
            visibility: AntigravityRowVisibility(showsFiveHourWindows: true, showsOtherWeeklyRow: false))
        #expect(AntigravityRowOrder.listed(visible, providerID: .antigravity).map(\.kind)
            == [.other("Gemini 5h"), .other("Gemini weekly"), .other("Other 5h")])
    }

    /// Only Antigravity is reordered, and a row whose label is not one of its four keeps its slot.
    @Test func otherProvidersAndUnknownRowsKeepTheirSlots() {
        let windows = [
            UsageWindow(kind: .other("Other weekly"), utilization: 10, resetsAt: now),
            UsageWindow(kind: .other("Model X"), utilization: 10, resetsAt: now),
            UsageWindow(kind: .other("Gemini 5h"), utilization: 10, resetsAt: now),
        ]
        #expect(AntigravityRowOrder.listed(windows, providerID: .claude) == windows)
        #expect(AntigravityRowOrder.listed(windows, providerID: .antigravity).map(\.kind)
            == [.other("Gemini 5h"), .other("Model X"), .other("Other weekly")])
    }

    /// The phone lists synced rows, which carry the same stored labels.
    @Test(arguments: cases)
    func thePhonesSyncedRowsListInTheSameOrder(_ c: Case) {
        let rows = CompanionPhoneProjection.windows(of: snapshot(c)).map {
            CompanionResolvedWindow(summary: $0.widgetSummary, isSpark: $0.isSpark)
        }
        let listed = AntigravityRowOrder.listed(rows, providerID: .antigravity) { row in
            if case .other(let label) = row.summary.kind { return label }
            return nil
        }
        #expect(CompanionCardPresentation.meterRows(listed, now: now).map(\.window.kind)
            == Self.listedOrder.map(WidgetWindowKind.init))
    }
}

private extension WidgetWindowKind {
    init(_ kind: WindowKind) {
        guard case .other(let label) = kind else { preconditionFailure("Antigravity rows are .other") }
        self = .other(label)
    }
}
