import Foundation
import Testing
@testable import HeadroomCore

struct StandardCardRecipeTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let main = ProviderAccount.builtIn(for: .codex)
    private let work = ProviderAccount(id: AccountID("work"), providerID: .codex, label: "Work")

    private func limit(_ remaining: Double = 36, kind: WindowKind = .weekly) -> UsageWindow {
        UsageWindow(kind: kind, utilization: 100 - remaining, resetsAt: now.addingTimeInterval(9000))
    }

    private func reading(_ windows: [UsageWindow], freshness: Freshness = .live,
                         banked: Int? = nil, provider: ProviderID = .codex) -> UsageSnapshot {
        UsageSnapshot(providerID: provider, windows: windows, planLabel: "Pro", bankedResets: banked,
                      capturedAt: now, freshness: freshness)
    }

    private func recipe(_ rows: [(ProviderAccount, UsageSnapshot)], emails: Bool = false,
                        mode: MenuBarAccountMode = .average, percentage: UsagePercentageMode = .remaining,
                        setup: Set<AccountKey> = []) -> StandardCardRecipe {
        let display = DisplayAccountsResolver.resolve(providerID: .codex, engine: rows.map(\.0), remembered: [])
        let readings = Dictionary(uniqueKeysWithValues: rows.map { ($0.0.key, $0.1) })
        return StandardCardRecipe(display: display, providerName: "Codex", useEmailAsName: emails,
                                  mode: mode, choice: .closest, percentageMode: percentage, now: now,
                                  snapshots: readings, requiresSection: { setup.contains($0.key) })
    }

    @Test func loneProviderNameSurvivesNamesEmailsAndNumberedAccounts() {
        let plain = reading([limit()])
        let named = plain.withAccountEmail("  me@example.org ")
        let numbered = ProviderAccount(id: AccountID("2"), providerID: .codex, label: "Account 2")
        let same = ProviderAccount(id: .primary, providerID: .codex, label: "Codex")
        #expect(recipe([(same, plain)]).heading.secondary == nil)
        #expect(recipe([(main, plain)]).heading.title == "Codex")
        #expect(recipe([(main, plain)]).heading.secondary == nil)
        #expect(recipe([(main, named)]).heading.secondary == "me@example.org")
        #expect(recipe([(work, named)]).heading.secondary == "Work")
        #expect(recipe([(work, named)], emails: true).heading.secondary == "me@example.org")
        #expect(recipe([(numbered, plain)]).heading.secondary == "Account 2")
        #expect(recipe([(work, plain)]).collapsed.isEmpty)
        #expect(recipe([(work, plain)]).heading.percentage == nil)
    }

    @Test func theFirstFragmentShowsOnlyACombinedModeAndKeepsTheDirection() {
        let rows = [(main, reading([limit(0)])), (work, reading([limit()]))]
        let average = recipe(rows)
        #expect(average.heading.title == "Codex")
        #expect(average.heading.secondary == "2 accounts, average")
        #expect(average.heading.percentage == 18)
        #expect(average.headingForFragment(first: false).title == "Codex")
        #expect(average.headingForFragment(first: false).secondary == nil)
        #expect(average.headingForFragment(first: false).percentage == nil)
        #expect(recipe(rows, percentage: .used).heading.percentage == 82)
        #expect(recipe(rows, mode: .best).heading.percentage == 36)
        for mode in [MenuBarAccountMode.main, .each] {
            #expect(recipe(rows, mode: mode).heading.secondary == "2 accounts")
            #expect(recipe(rows, mode: mode).heading.percentage == nil)
        }
        let pending = UsageSnapshot.pending(for: .codex)
        #expect(recipe([(main, pending), (work, pending)]).heading.percentage == nil)
    }

    @Test func collapseRequiresTheSameSingleLimitAndNoOtherContent() {
        let live = reading([limit()])
        let old = reading([limit()], freshness: .stale(.transient("offline")))
        #expect(recipe([(main, live), (work, old)]).collapsed == [main.key, work.key])
        #expect(recipe([(main, live), (work, live)], setup: [work.key]).collapsed == [main.key])
        #expect(recipe([(main, live), (work, reading([limit(kind: .fiveHour)]))]).collapsed.isEmpty)
        #expect(recipe([(main, live), (work, reading([limit(), limit(kind: .fiveHour)]))]).collapsed.isEmpty)
        let limited = UsageWindow(kind: .weekly, utilization: 100,
                                  resetSchedule: .scheduled(now.addingTimeInterval(600)), isLimited: true)
        for snapshot in [
            reading([limit()], banked: 1), reading([limit()], freshness: .pending),
            reading([limit()], freshness: .stale(.needsReauth("sign in"))),
            reading([limit().withFreshness(.unavailable(since: now))]), reading([limit(.nan)]),
            reading([limit()], provider: .antigravity).withColabComputeUnits(0),
            UsageSnapshot(providerID: .opencode, windows: [limit()], planLabel: nil, capturedAt: now,
                          freshness: .live, planStatus: .noActivePlan),
            reading([limited], provider: .opencode)
        ] {
            #expect(!recipe([(main, live), (work, snapshot)]).collapsed.contains(work.key))
        }
    }

    @Test func theFigureSaysHowManyAccountsItCountsAndWhenItIsOld() {
        let third = ProviderAccount(id: AccountID("third"), providerID: .codex, label: "Third")
        let pending = UsageSnapshot.pending(for: .codex)
        let some = recipe([(main, reading([limit(20)])), (work, reading([limit(40)])), (third, pending)]).heading
        #expect(some.secondary == "3 accounts, average of 2")
        #expect(some.percentage == 30)
        #expect(!some.isDimmed)
        #expect(some.spoken(.remaining) == "Codex, 3 accounts, average of 2, 30% left")
        let old = reading([limit(20)], freshness: .stale(.transient("offline")))
        let stale = recipe([(main, old), (work, old)]).heading
        #expect(stale.percentage == 20)
        #expect(stale.isDimmed)
        #expect(stale.spoken(.remaining) == "Codex, 2 accounts, average, 20% left, not live")
        #expect(recipe([(main, pending), (work, pending)]).heading.spoken(.remaining) == "Codex, 2 accounts")
    }

    @Test func monthsOfDifferentLengthsAreStillTheSameLimit() {
        func period(_ label: String, _ days: Double) -> UsageSnapshot {
            reading([limit(kind: .billingPeriod(label: label, duration: days * 86400))])
        }
        #expect(recipe([(main, period("Monthly", 30)), (work, period("Monthly", 31))]).collapsed == [main.key, work.key])
        #expect(recipe([(main, period("Monthly", 30)), (work, period("Included", 30))]).collapsed.isEmpty)
    }

    @Test func aOneLineRowShowsTheEmailWhenTheNameDoesNotTellAccountsApart() {
        let numbered = ProviderAccount(id: AccountID("2"), providerID: .codex, label: "Account 2")
        func name(_ account: ProviderAccount, email: String? = "me@example.org", shows: Bool = true) -> [String?] {
            let name = StandardCardRecipe.singleLineName(for: account, title: account.label, email: email, showsEmail: shows)
            return [name.title, name.secondary]
        }
        #expect(name(main) == ["me@example.org", nil])
        #expect(name(numbered) == ["me@example.org", nil])
        #expect(name(work) == ["Work", "me@example.org"])
        #expect(name(work, shows: false) == ["Work", nil])
        #expect(name(numbered, email: nil) == ["Account 2", nil])
    }

    @Test func rememberedMeterExpandsAfterItsResetAndNeverContributes() {
        let display = DisplayAccountsProjection(providerID: .codex, rows: [
            DisplayAccount(account: main, kind: .engine), DisplayAccount(account: work, kind: .remembered)
        ], primaryKey: main.key, mergeMap: [:])
        func card(at date: Date) -> StandardCardRecipe {
            StandardCardRecipe(display: display, providerName: "Codex", useEmailAsName: false,
                               mode: .average, choice: .weekly, percentageMode: .remaining, now: date,
                               snapshots: [main.key: reading([limit()]), work.key: reading([limit(0)])],
                               requiresSection: { _ in false })
        }
        #expect(card(at: now).collapsed == [main.key, work.key])
        #expect(card(at: now).heading.percentage == 36)
        #expect(card(at: now).heading.secondary == "2 accounts, 1 reading")
        #expect(card(at: now.addingTimeInterval(9000)).collapsed == [main.key])
    }

    @Test func spendHeadingSharesThePeriodOnlyWithPeriodAmounts() {
        let mixed = StandardCardRecipe.spendHeading(kinds: [.balance, .periodSpend], period: "Dec")
        #expect(mixed.title == "API spend")
        #expect(mixed.secondary == "Dec")
        #expect(mixed.percentage == nil)
        #expect(StandardCardRecipe.spendHeading(kinds: [.balance], period: "Dec").secondary == nil)
    }

    @Test func staleResetSlotUsesTheWindowsOwnAgeOnlyWhenThereIsNoReset() {
        let old = now.addingTimeInterval(-7200)
        let window = UsageWindow(kind: .weekly, utilization: 100, resetSchedule: .unresolved(.absent),
                                 freshness: .stale(observedAt: old))
        let slot = Countdown.standardMeterResetLine(for: window, now: now)
        #expect(slot?.countdown == "Last read 2 hr ago")
        #expect(slot?.shortCountdown == "2h ago")
        #expect(Countdown.standardMeterResetLine(for: limit().withFreshness(.stale(observedAt: old)),
                                                now: now)?.countdown == "2h 30m")
        #expect(Countdown.standardMeterResetLine(for: window.withFreshness(.live), now: now) == nil)
        #expect(Countdown.standardMeterResetLine(for: window.withFreshness(.unavailable(since: old)), now: now) == nil)
    }
}
