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
                    let edit = Arrangement(columns: [Array(visible.reversed()), visible + visible])
                    let next = saved.normalized(visible: visible, edit: edit)
                    #expect(next.visibleColumns(for: visible) == [Array(visible.reversed()), []])
                    #expect(next.columns.joined().count == cards.count)
                    #expect(Set(next.columns.joined()) == Set(cards))
                    #expect(next.normalized(visible: cards) == next)
                }
            }
        }
        check([])
    }
}
