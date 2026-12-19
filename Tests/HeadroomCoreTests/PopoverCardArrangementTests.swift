import Foundation
import Testing
@testable import HeadroomCore

struct PopoverCardArrangementTests {
    typealias Arrangement = PopoverCardArrangement
    typealias Card = Arrangement.CardID
    let a = Card.provider(.claude), b = Card.provider(.codex)
    let c = Card.provider(.grok), d = Card.spend

    @Test func existingInstallsStayAutomaticAndResetRemovesTheKey() {
        let defaults = UserDefaults.makeEphemeral()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.popoverCardArrangement == nil)
        defaults.set("invalid", forKey: "popoverCardArrangement")
        #expect(preferences.popoverCardArrangement == nil)
        defaults.set([["codex", "unknown", "codex"], ["claude", "codex", "spend"], ["grok"]],
                     forKey: "popoverCardArrangement")
        #expect(preferences.popoverCardArrangement?.columns == [[b], [a, d]])
        for nothingKnown in [[], [[], []], [["unknown"]]] as [[[String]]] {
            defaults.set(nothingKnown, forKey: "popoverCardArrangement")
            #expect(preferences.popoverCardArrangement == nil)
        }
        preferences.popoverCardArrangement = Arrangement(columns: [[d, c, a]])
        #expect(Preferences(defaults: defaults).popoverCardArrangement?.columns == [[d, c, a], []])
        preferences.popoverCardArrangement = nil
        #expect(defaults.object(forKey: "popoverCardArrangement") == nil)
    }

    @Test func newCardsJoinTheShorterVisibleColumnStartingOnTheLeftForTies() {
        let saved = Arrangement(columns: [[b, a], []])
        let result = saved.normalized(visible: [b, c, d])
        #expect(result.columns == [[b, a, d], [c]])
        #expect(result.visibleColumns(for: [b, c, d]) == [[b, d], [c]])
        #expect(result.normalized(visible: [a, b, c, d]) == result)
    }

    @Test func anEditKeepsHiddenSlotsEvenWhenAllTheirNeighboursLeave() {
        let saved = Arrangement(columns: [[a, b, c], [d]])
        let changed = saved.normalized(visible: [a, c], edit: Arrangement(columns: [[c], [a]]))
        #expect(changed.columns == [[c, b], [d, a]])
        #expect(changed.visibleColumns(for: [a, c]) == [[c], [a]])
        #expect(changed.normalized(visible: []) == changed)
        let empty = saved.normalized(visible: [a, c], edit: Arrangement(columns: [[], [a, c]]))
        #expect(empty.columns == [[b], [d, a, c]])
    }

    @MainActor @Test func relaunchAndProviderChangesPersistWithoutExportingLayout() {
        let defaults = UserDefaults.makeEphemeral()
        let preferences = Preferences(defaults: defaults)
        preferences.syncToIPhoneEnabled = true
        let widgets = SpyWidgetExporter()
        let phone = SpyPhoneSync()
        let providers = [ProviderID.claude, .codex, .grok].map {
            StubProvider(id: $0, displayName: $0.displayName, snapshot: .pending(for: $0))
        }
        let store = UsageStore(providers: providers, preferences: preferences,
                               widgetExporter: widgets, phoneSyncExporter: phone)
        #expect(store.popoverCardArrangement == nil)
        store.setPopoverCardArrangement(Arrangement(columns: [[b], [a]]))
        #expect(widgets.exports.isEmpty)
        #expect(phone.captures.isEmpty)
        store.setSurfaceEnabled(false, for: .codexSubscription)
        store.setSurfaceEnabled(true, for: .grokSubscription)
        #expect(preferences.popoverCardArrangement?.columns == [[b, c], [a]])
        store.setSurfaceEnabled(true, for: .codexSubscription)
        let relaunched = UsageStore(providers: providers, preferences: Preferences(defaults: defaults))
        #expect(relaunched.popoverCardArrangement?.columns == [[b, c], [a]])
        relaunched.setPopoverCardArrangement(nil)
        #expect(preferences.popoverCardArrangement == nil)
    }

    @MainActor @Test func savingWithNoCardsStaysAutomatic() {
        let defaults = UserDefaults.makeEphemeral()
        let store = UsageStore(providers: [], preferences: Preferences(defaults: defaults))
        store.setPopoverCardArrangement(Arrangement(columns: [[], []]))
        #expect(store.popoverCardArrangement == nil)
        #expect(defaults.object(forKey: "popoverCardArrangement") == nil)
    }

    /// A spend card appears with its first amount, after the arrangement was saved without it.
    @MainActor @Test func aSpendCardThatAppearsLaterTakesAndKeepsAPlace() async {
        let preferences = Preferences(defaults: .makeEphemeral())
        let spend = LateSpend()
        let store = UsageStore(
            providers: [ProviderID.claude, .codex].map {
                StubProvider(id: $0, displayName: $0.displayName, snapshot: .pending(for: $0))
            },
            apiSpendProviders: [spend], preferences: preferences
        )
        store.setSurfaceEnabled(true, for: .openAIAPI)
        await store.refreshAPISpendOnly()
        #expect(store.visiblePopoverCards == [a, b])
        store.setPopoverCardArrangement(Arrangement(columns: [[a, b], []]))
        spend.amount = 12
        await store.refreshAPISpendOnly()
        #expect(store.visiblePopoverCards == [a, b, d])
        #expect(preferences.popoverCardArrangement?.columns == [[a, b], [d]])
    }

    @Test func everyPermutationAndSplitKeepsAllCardsExactlyOnceAfterEditing() {
        let cards = [a, b, c, d]
        func check(_ order: [Card]) {
            if order.count < cards.count {
                for card in cards where !order.contains(card) { check(order + [card]) }
                return
            }
            for split in 0...cards.count {
                let saved = Arrangement(columns: [Array(order.prefix(split)), Array(order.dropFirst(split))])
                for mask in 0..<(1 << cards.count) {
                    let visible = cards.indices.filter { mask & (1 << $0) != 0 }.map { cards[$0] }
                    let half = visible.count / 2
                    let left = Array(visible.reversed().prefix(half)), right = Array(visible.reversed().dropFirst(half))
                    // The repeated cards in the second column must not be placed twice.
                    let next = saved.normalized(visible: visible, edit: Arrangement(columns: [left, right + visible]))
                    #expect(next.visibleColumns(for: visible) == [left, right])
                    #expect(next.columns.joined().count == cards.count)
                    #expect(Set(next.columns.joined()) == Set(cards))
                    #expect(next.normalized(visible: cards) == next)
                }
            }
        }
        check([])
    }
}

private final class LateSpend: APISpendProvider, @unchecked Sendable {
    let id = ProviderID.codex
    let displayName = "OpenAI API"
    @MainActor var amount: Double?

    func fetchSpend(period: APISpendPeriod) async -> APISpendSnapshot {
        APISpendSnapshot(providerID: id, displayName: displayName, amount: await amount, currency: "usd",
                         periodLabel: period.label, capturedAt: Date(), freshness: .live)
    }
}
