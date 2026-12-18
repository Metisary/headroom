import Foundation
import Testing
@testable import HeadroomCore

struct MenuBarAccountResolverTests {
    private let main = ProviderAccount.builtIn(for: .codex)
    private let work = ProviderAccount(id: AccountID("work"), providerID: .codex, label: "Work")
    private let reset = Date(timeIntervalSince1970: 2_000_000_000)

    private func limit(_ remaining: Double, _ kind: WindowKind = .weekly,
                       freshness: UsageWindowFreshness = .live) -> UsageWindow {
        UsageWindow(kind: kind, utilization: 100 - remaining, resetsAt: reset, freshness: freshness)
    }

    private func snapshot(_ windows: [UsageWindow], _ freshness: Freshness = .live) -> UsageSnapshot {
        UsageSnapshot(providerID: .codex, windows: windows, planLabel: nil, capturedAt: reset, freshness: freshness)
    }

    private func resolver(_ a: UsageSnapshot, _ b: UsageSnapshot? = nil) -> MenuBarAccountResolver {
        let display = DisplayAccountsResolver.resolve(providerID: .codex, engine: b == nil ? [main] : [main, work],
                                                      remembered: [])
        return MenuBarAccountResolver(display: display) { $0 == main.key ? a : b! }
    }

    @Test func exhaustedMainAndUsableSecondAccount() {
        let source = resolver(snapshot([limit(0)]), snapshot([limit(36)]))
        let average = source.pills(mode: .average, choice: .weekly)
        #expect(average.map(\.remaining) == [18])
        #expect(average.first?.percentage(.used) == 82)
        #expect(average.first?.contributors == [main.key, work.key])
        #expect(average.first?.kind == .weekly)
        #expect(average.first?.id == .provider(.codex))
        let best = source.pills(mode: .best, choice: .weekly)
        #expect(best.map(\.remaining) == [36])
        #expect(best.first?.contributors == [work.key])
        let each = source.pills(mode: .each, choice: .weekly)
        #expect(each.map(\.remaining) == [0, 36])
        #expect(each.map(\.id) == [.account(main.key), .account(work.key)])
        #expect(source.pills(mode: .main, choice: .weekly).map(\.remaining) == [0])
    }

    @Test func closestChoosesWithinEachAccountBeforeAveraging() {
        let source = resolver(snapshot([limit(0, .fiveHour), limit(100)]),
                              snapshot([limit(100, .fiveHour), limit(0)]))
        let average = source.pills(mode: .average, choice: .closest)
        #expect(average.map(\.remaining) == [0])
        #expect(average.first?.kind == nil)
        #expect(source.pills(mode: .best, choice: .closest).first?.contributors == [main.key])
    }

    @Test func namedLimitExcludesFallbacksOnlyWhenSomeoneReportsIt() {
        let source = resolver(snapshot([limit(85, .fiveHour)]), snapshot([limit(22), limit(7, .fiveHour)]))
        for mode in [MenuBarAccountMode.average, .best] {
            #expect(source.pills(mode: mode, choice: .weekly).map(\.remaining) == [22])
        }
        #expect(source.pills(mode: .each, choice: .weekly).map(\.remaining) == [85, 22])
        #expect(source.pills(mode: .main, choice: .weekly).map(\.remaining) == [85])
        #expect(source.pills(mode: .average, choice: .window(id: "other:Missing")).map(\.remaining) == [46])
        #expect(source.windows.map(\.kind) == [.fiveHour, .weekly])
    }

    @Test func persistentIDUnifiesBillingPeriodsWithDifferentDurations() {
        let short = WindowKind.billingPeriod(label: "Monthly", duration: 28 * 86400)
        let long = WindowKind.billingPeriod(label: "Monthly", duration: 31 * 86400)
        let source = resolver(snapshot([limit(45, short)]), snapshot([limit(35, long), limit(5)]))
        let pills = source.pills(mode: .average, choice: .window(id: short.persistentID))
        #expect(pills.map(\.remaining) == [40])
        #expect(pills.first?.kind?.persistentID == short.persistentID)
        #expect(source.windows.count == 2)
    }

    @Test func meanRoundsOnceBeforeUsedConversion() {
        let half = resolver(snapshot([limit(0)]), snapshot([limit(37)]))
        let pill = half.pills(mode: .average, choice: .weekly).first
        #expect(pill?.remaining == 18.5)
        #expect(pill?.percentage(.remaining) == 19)
        #expect(pill?.percentage(.used) == 81)
        let below = resolver(snapshot([limit(0.48)]), snapshot([limit(36.49)]))
        #expect(below.pills(mode: .average, choice: .weekly).first?.percentage(.remaining) == 18)
    }

    @Test func pendingAndFailedRetainedNumbersNeverContribute() {
        let pending = snapshot([limit(99)], .pending)
        let failed = snapshot([limit(89)], .stale(.needsReauth("sign in")))
        let source = resolver(pending, failed)
        let neutral = source.pills(mode: .each, choice: .weekly)
        #expect(neutral.count == 1)
        #expect(neutral.first?.remaining == nil)
        #expect(neutral.first?.contributors == [])
        #expect(neutral.first?.awaitingFirstReading == true)
        #expect(neutral.first?.needsAttention == true)
        #expect(neutral.first?.isLiveReading == false)
        let stale = snapshot([limit(31)], .stale(.transient("offline")))
        for unreadable in [pending, failed] {
            let other = resolver(unreadable, stale)
            let pill = other.pills(mode: .average, choice: .weekly).first
            #expect(pill?.remaining == 31)
            #expect(pill?.contributors == [work.key])
            #expect(pill?.isLiveReading == false)
            #expect(pill?.awaitingFirstReading == false)
            #expect(other.pills(mode: .main, choice: .weekly).first?.remaining == nil)
        }
        let mixed = resolver(stale, snapshot([limit(59)])).pills(mode: .average, choice: .weekly)
        #expect(mixed.first?.remaining == 45)
        #expect(mixed.first?.isLiveReading == true)
        let retained = resolver(snapshot([limit(31, freshness: .stale(observedAt: reset))]))
        #expect(retained.pills(mode: .average, choice: .weekly).first?.isLiveReading == false)
    }

    @Test func unavailableAndNonFiniteLimitsCannotWinOrDiluteAverage() {
        for bad in [limit(90, freshness: .unavailable(since: reset)), limit(.nan), limit(.infinity), limit(-.infinity)] {
            let source = resolver(snapshot([bad]), snapshot([limit(44, .fiveHour)]))
            #expect(source.pills(mode: .average, choice: .weekly).map(\.remaining) == [44])
            #expect(source.pills(mode: .each, choice: .closest).map(\.remaining) == [44])
        }
    }

    @Test func mergedMainLeadsEvenWhenItsRowComesLastAndRememberedNeverCounts() {
        let other = ProviderAccount(id: AccountID("third"), providerID: .codex, label: "Third")
        let display = DisplayAccountsProjection(providerID: .codex, rows: [
            DisplayAccount(account: other, kind: .engine),
            DisplayAccount(account: work, kind: .engine),
            DisplayAccount(account: .init(id: AccountID("old"), providerID: .codex, label: "Old"), kind: .remembered),
        ], primaryKey: work.key, mergeMap: [main.key: work.key])
        let source = MenuBarAccountResolver(display: display) { _ in snapshot([limit(53)]) }
        #expect(source.pills(mode: .each, choice: .weekly).map(\.contributors) == [[work.key], [other.key]])
        #expect(source.pills(mode: .best, choice: .weekly).first?.contributors == [work.key])
        #expect(source.pills(mode: .average, choice: .weekly).first?.contributors == [work.key, other.key])
    }

    @Test func oneAccountIsIdenticalInEveryMode() {
        let source = resolver(snapshot([limit(15.05)]))
        let mainOnly = source.pills(mode: .main, choice: .weekly)
        for mode in MenuBarAccountMode.allCases {
            #expect(source.pills(mode: mode, choice: .weekly) == mainOnly)
        }
    }

    @Test func failedAccountFlagsOnlyTheFirstVisiblePill() {
        let third = ProviderAccount(id: AccountID("third"), providerID: .codex, label: "Third")
        let display = DisplayAccountsResolver.resolve(providerID: .codex, engine: [main, work, third], remembered: [])
        let source = MenuBarAccountResolver(display: display) { key in
            key == main.key ? snapshot([limit(99)], .stale(.needsReauth("expired"))) : snapshot([limit(36)])
        }
        let each = source.pills(mode: .each, choice: .weekly)
        #expect(each.map(\.contributors) == [[work.key], [third.key]])
        #expect(each.map(\.needsAttention) == [true, false])
    }

    @MainActor @Test func sixPillsLeaveOneAccountOutAndOneProviderCard() async throws {
        let suite = "headroom.menu-bar-cap.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        defaults.set("unknown", forKey: "menuBarAccountMode")
        #expect(prefs.menuBarAccountMode == .average)
        prefs.menuBarAccountMode = .each
        prefs.menuBarFillSource = .codex
        let accounts = [main] + (1...6).map { ProviderAccount(id: AccountID("\($0)"), providerID: .codex, label: "\($0)") }
        let providers = accounts.map {
            DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: snapshot([limit(38)]), accountID: $0.id)
        }
        let store = UsageStore(providers: providers, preferences: prefs, accounts: accounts)
        await store.refreshAll()
        #expect(store.menuBarMeters.count == 6)
        #expect(store.selectedMenuBarProviders == [.codex])
        #expect(store.hiddenMenuBarAccountCount == 1)
        store.setMenuBarAccountMode(.average)
        #expect(store.hiddenMenuBarAccountCount == 0)
        #expect(store.menuBarMeters.first?.contributors.count == 7)
    }

    @Test func reserveEveryProviderBeforeFillingExtraSlotsInOrder() {
        let providers: [ProviderID] = [.codex, .claude, .grok, .cursor, .copilot, .muse]
        let groups = providers.map { id in
            let accounts = (0..<3).map { ProviderAccount(id: AccountID("\($0)"), providerID: id, label: "\($0)") }
            let display = DisplayAccountsResolver.resolve(providerID: id, engine: accounts, remembered: [])
            return MenuBarAccountResolver(display: display) { _ in
                id == .cursor ? .pending(for: id) : .live(id, windows: [limit(12)])
            }.pills(mode: .each, choice: .weekly)
        }
        let full = MenuBarAccountResolver.capped(groups)
        #expect(full.map(\.providerID) == providers)
        #expect(full[3].remaining == nil)
        let four = MenuBarAccountResolver.capped(Array(groups.prefix(4)))
        #expect(four.map(\.providerID) == [.codex, .codex, .codex, .claude, .grok, .cursor])
    }
}
