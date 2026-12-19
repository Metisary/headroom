import Foundation
import Observation
import HeadroomCore

/// One entry in the popover's column flow (KTD1): an account section of a multi-account card,
/// a whole single-account card, or the API spend card. `headerID` names the capability-recovery
/// header that the provider's first fragment draws above this item (R9).
struct PopoverColumnSlot: Equatable {
    static let spendID = "spend"

    let id: String
    let providerID: ProviderID?
    var headerID: String? = nil
    /// The header each piece of this item's card repeats (Standard heading or Compact column labels).
    var fragmentHeader: Double = 0

    var isSpend: Bool { providerID == nil }
    var groupID: String { providerID?.raw ?? Self.spendID }

    /// The slot as a planner item with no height: enough to carry or place a plan.
    var placeholderItem: AccountColumnsItem {
        AccountColumnsItem(id: id, groupID: groupID, height: 0, isSpend: isSpend, fragmentHeader: fragmentHeader)
    }

    static let spend = PopoverColumnSlot(id: spendID, providerID: nil)
}

/// A saved arrangement supplies the split directly. One slot per card keeps every
/// account and its recovery header together, even when an entire column scrolls.
@MainActor
struct ArrangedPopoverColumns {
    let slots: [PopoverColumnSlot]
    let plan: AccountColumnsPlan

    init(_ arrangement: PopoverCardArrangement, visible: [PopoverCardID], allowsHorizontalExpansion: Bool) {
        let columns = arrangement.visibleColumns(for: visible)
        let split = allowsHorizontalExpansion && columns.allSatisfy { !$0.isEmpty }
        slots = columns.joined().map { card in
            switch card {
            case .provider(let id): PopoverColumnSlot(id: ProviderCardView.wholeCardSlotID(id), providerID: id)
            case .spend: .spend
            }
        }
        plan = AccountColumnsPlan(columnCount: split ? 2 : 1, splitIndex: split ? columns[0].count : slots.count,
                                  itemIDs: slots.map(\.id), generation: 0)
    }

    static func current(in store: UsageStore) -> Self? {
        store.popoverCardArrangement.map {
            Self($0, visible: store.visiblePopoverCards, allowsHorizontalExpansion: store.expandAccountsHorizontally)
        }
    }
}

/// KTD3 / KTD10: the popover's column plan, owned by `PopoverView`. Measured heights stay out of
/// observation, and so does the plan itself: the body observes only `drawnRevision`, which moves
/// when a new plan draws differently. A height report never re-runs the popover body, and nor
/// does a first plan that draws the one column already on screen.
///
/// Replan triggers (KTD2, amended by the U1 spike): the popover closing, an account-set change,
/// and a layout preference change. The U1 spike found the popover's view state survives close
/// and reopen, and that a width change made on open shows the old width for ~116ms first, so the
/// plan for the next open is made as the popover closes, from the heights it last drew.
///
/// GF2 (Kyle, 2026-11-24: the first open "flashes the vertical list first, then switches to the
/// horizontal"). After a launch the model had no heights, so the first open drew one column,
/// measured, and redrew as two. The heights are now saved on every close
/// (`PopoverColumnHeightsStore`) and loaded on the first draw, which plans from them before the
/// first frame. Saved heights are only a starting point: the open's own measurements replace
/// them, and the next close replans from those as before.
@MainActor
@Observable
final class PopoverPlanModel {
    @ObservationIgnored private(set) var plan: AccountColumnsPlan?
    private var drawnRevision = 0

    @ObservationIgnored private var slots: [PopoverColumnSlot] = []
    @ObservationIgnored private var slotIDs: [String] = []
    @ObservationIgnored private var heights: [String: Double] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var replanScheduled = false
    @ObservationIgnored private let cap: Double
    @ObservationIgnored private var layout: AccountLayout?
    private var allowsHorizontalExpansion = true
    private var metrics: AccountColumnsMetrics { Self.metrics(for: layout ?? .standard, format: format) }
    @ObservationIgnored private let savedHeights: @MainActor (PopoverHeightsKey) -> [String: Double]
    @ObservationIgnored private let saveHeights: @MainActor ([String: Double], PopoverHeightsKey) -> Void
    @ObservationIgnored private var hasSeeded = false
    @ObservationIgnored private var arranged = false
    /// The meter format the heights were drawn in, so they are saved under the right key.
    @ObservationIgnored private var format: GaugeFormat = MeterStyle.default.format
    @ObservationIgnored private var plannedFormat: GaugeFormat?

    init(
        cap: Double,
        savedHeights: @escaping @MainActor (PopoverHeightsKey) -> [String: Double] = { _ in [:] },
        saveHeights: @escaping @MainActor ([String: Double], PopoverHeightsKey) -> Void = { _, _ in }
    ) {
        self.cap = cap
        self.savedHeights = savedHeights
        self.saveHeights = saveHeights
    }

    /// What to draw for `slots`: the plan, carried across an account-set change until the new
    /// items have been measured.
    func drawnPlan(
        for slots: [PopoverColumnSlot],
        allowsHorizontalExpansion: Bool = true,
        layout: AccountLayout = .standard,
        format: GaugeFormat = MeterStyle.default.format,
        estimatedHeights: () -> [String: Double] = { [:] }
    ) -> AccountColumnsPlan {
        _ = drawnRevision
        if arranged {
            // Reset plans its first frame from the heights the last automatic close saved.
            arranged = false
            heights = [:]
            hasSeeded = false
            self.layout = nil
            plan = nil
        }
        self.format = format
        seedIfNeeded(slots: slots, allowsHorizontalExpansion: allowsHorizontalExpansion,
                     key: PopoverHeightsKey(layout: layout, format: format),
                     estimatedHeights: estimatedHeights)
        // The preference can draw before onChange runs, including when new rows have
        // not reported heights yet. Never carry a former two-column plan in vertical-only mode.
        return Self.drawn(self.allowsHorizontalExpansion && allowsHorizontalExpansion ? plan : nil, for: slots)
    }

    private static func drawn(_ plan: AccountColumnsPlan?, for slots: [PopoverColumnSlot]) -> AccountColumnsPlan {
        AccountColumnsPlanner.carried(plan, to: slots.map(\.placeholderItem))
    }

    func update(slots newSlots: [PopoverColumnSlot], arranged: Bool = false) {
        guard newSlots != slots || self.arranged != arranged else { return }
        self.arranged = arranged
        slots = newSlots
        slotIDs = newSlots.map(\.id)
        // Removed accounts' heights would otherwise linger for the life of the popover.
        let live = Set(slotIDs + newSlots.compactMap(\.headerID))
        heights = heights.filter { live.contains($0.key) }
        replanIfNeeded()
    }

    /// A measured content height, without card padding. Height changes alone never replan (R6);
    /// they only complete a replan that was waiting on them. Heights arrive from inside layout
    /// (`ColumnItemsStack`), so a replan they complete runs after the pass, not during it.
    func record(_ height: CGFloat, for id: String) {
        // A saved arrangement needs no heights, so it keeps none.
        guard !arranged else { return }
        let value = Double(height)
        if let old = heights[id], abs(old - value) <= AccountColumnsPlanner.heightTolerance { return }
        heights[id] = value
        guard !replanScheduled, needsReplan else { return }
        replanScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            replanScheduled = false
            replanIfNeeded()
        }
    }

    @discardableResult
    func popoverDidClose(arrangement: ArrangedPopoverColumns? = nil) -> Int {
        generation += 1
        if let arrangement {
            update(slots: arrangement.slots, arranged: true)
            return arrangement.plan.columnCount
        }
        replanIfNeeded()
        saveHeights(heights, PopoverHeightsKey(layout: layout ?? .standard, format: format))
        return Self.drawn(allowsHorizontalExpansion ? plan : nil, for: slots).columnCount
    }

    /// GF2: the first draw takes the heights saved at the last close and plans from them, so the
    /// first open already has its columns. A slot with no saved height (a new install, an
    /// account added since) takes `PopoverHeightEstimate`'s instead. An estimate can never
    /// flash: a made plan holds while the popover is open (R6), so the worst a wrong one does
    /// is lay out one open less well, and the close replans from what was really drawn.
    ///
    /// Only observation-ignored state changes here, and no revision moves: the body is
    /// mid-pass, and it reads the plan right after this returns. The observed expansion
    /// preference is left for its `onChange` to set; the plan is made with the value the body
    /// passed, so that handler's replan draws the same columns. A pass with no slots yet does
    /// not use up the seed.
    private func seedIfNeeded(
        slots newSlots: [PopoverColumnSlot],
        allowsHorizontalExpansion: Bool,
        key: PopoverHeightsKey,
        estimatedHeights: () -> [String: Double]
    ) {
        guard !hasSeeded, !newSlots.isEmpty else { return }
        hasSeeded = true
        guard plan == nil, self.layout == nil else { return }
        let saved = savedHeights(key)
        let estimates = estimatedHeights()
        let ids = newSlots.map(\.id) + newSlots.compactMap(\.headerID)
        for id in ids where heights[id] == nil {
            if let height = saved[id] ?? estimates[id] { heights[id] = height }
        }
        slots = newSlots
        slotIDs = newSlots.map(\.id)
        self.layout = key.layout
        guard needsReplan, let items = measuredItems() else { return }
        plan = AccountColumnsPlanner.plan(
            items: items, cap: cap, generation: generation, previous: nil,
            allowsHorizontalExpansion: allowsHorizontalExpansion, metrics: metrics
        )
    }

    /// A different layout draws different heights and a different account gap, so it opens a new
    /// generation (KTD2). The heights stay: clearing them stranded the plan, because the spend
    /// card and whole cards report only when their height changes, so an unchanged one never
    /// came back. Every height the new layout changes is re-reported in its first pass (account
    /// sections always, the others because they changed), and the replan those reports complete
    /// runs on the next main turn, after the whole pass; the heights it leaves alone still hold.
    func setLayout(_ newLayout: AccountLayout) {
        guard newLayout != layout else { return }
        let isFirst = layout == nil
        layout = newLayout
        guard !isFirst else { return }
        generation += 1
    }

    /// P3: Micro and Full draw different heights and gaps in Standard, as two layouts do.
    /// `format` follows every draw, so it can't tell a change from the first one.
    func setFormat(_ newFormat: GaugeFormat) {
        guard newFormat != plannedFormat else { return }
        let isFirst = plannedFormat == nil
        plannedFormat = newFormat
        format = newFormat
        guard !isFirst else { return }
        generation += 1
    }

    func setAllowsHorizontalExpansion(_ enabled: Bool) {
        guard allowsHorizontalExpansion != enabled else { return }
        allowsHorizontalExpansion = enabled
        generation += 1
        replanIfNeeded()
    }

    static func metrics(for layout: AccountLayout, format: GaugeFormat) -> AccountColumnsMetrics {
        var metrics = AccountColumnsMetrics.popover
        if layout == .compact {
            metrics.accountGap = Double(CompactAccountRow.rowGap)
        } else if format == .micro {
            metrics.accountGap = PopoverHeightEstimate.microGap
        }
        return metrics
    }

    private var needsReplan: Bool {
        !arranged && AccountColumnsPlanner.needsReplan(previous: plan, itemIDs: slotIDs, generation: generation)
    }

    private func replanIfNeeded() {
        guard needsReplan, let items = measuredItems() else { return }
        let next = AccountColumnsPlanner.plan(
            items: items, cap: cap, generation: generation, previous: plan,
            allowsHorizontalExpansion: allowsHorizontalExpansion, metrics: metrics
        )
        guard next != plan else { return }
        let before = Self.drawn(plan, for: slots)
        plan = next
        let after = Self.drawn(next, for: slots)
        if before.columnCount != after.columnCount || before.splitIndex != after.splitIndex {
            drawnRevision &+= 1
        }
    }

    /// Every slot's height, with a capability header folded into its provider's first item
    /// (KTD1), or nil while any is unmeasured.
    private func measuredItems() -> [AccountColumnsItem]? {
        var items: [AccountColumnsItem] = []
        for slot in slots {
            guard var height = heights[slot.id] else { return nil }
            if let headerID = slot.headerID {
                guard let header = heights[headerID] else { return nil }
                // The capability card's header sits a Standard account gap above its accounts.
                height += header + (slot.fragmentHeader > 0 ? metrics.accountGap : AccountColumnsMetrics.popover.accountGap)
            }
            items.append(AccountColumnsItem(
                id: slot.id, groupID: slot.groupID, height: height, isSpend: slot.isSpend,
                fragmentHeader: slot.fragmentHeader
            ))
        }
        return items
    }
}

/// One card, or one piece of a provider card split across the two columns (KTD6).
struct PopoverCardFragment: Identifiable, Equatable {
    /// Stable per provider and piece, so a moved split updates the same two cards.
    let id: String
    let providerID: ProviderID?
    /// Indices into the provider's drawn accounts; nil draws the whole card.
    let accountRange: Range<Int>?
    let isFirstFragment: Bool
    let column: Int

    var isSpend: Bool { providerID == nil }

    /// The fragments to draw for `plan`, in reading order (R5).
    static func fragments(slots: [PopoverColumnSlot], plan: AccountColumnsPlan) -> [PopoverCardFragment] {
        var groupStart: [String: Int] = [:]
        var groupCount: [String: Int] = [:]
        for (index, slot) in slots.enumerated() {
            if groupStart[slot.groupID] == nil { groupStart[slot.groupID] = index }
            groupCount[slot.groupID, default: 0] += 1
        }
        return AccountColumnsPlanner.placement(of: plan, items: slots.map(\.placeholderItem)).fragments.map { fragment in
            let slot = slots[fragment.itemRange.lowerBound]
            let start = groupStart[fragment.groupID] ?? 0
            let isWholeCard = slot.isSpend || fragment.itemRange.count == groupCount[fragment.groupID]
            return PopoverCardFragment(
                id: "\(fragment.groupID)#\(fragment.isFirstFragmentOfGroup ? 0 : 1)",
                providerID: slot.providerID,
                accountRange: isWholeCard
                    ? nil
                    : (fragment.itemRange.lowerBound - start)..<(fragment.itemRange.upperBound - start),
                isFirstFragment: fragment.isFirstFragmentOfGroup,
                column: fragment.column
            )
        }
    }
}

/// GF2: which saved heights apply. Layout and meter format both change how tall a row draws
/// (Full rows are 23pt taller per window than Micro).
struct PopoverHeightsKey: Hashable {
    let layout: AccountLayout
    let format: GaugeFormat

    var defaultsKey: String { "\(layout.rawValue).\(format.rawValue)" }
}

/// GF2: the popover's measured content heights, saved per layout and format on every close so the
/// first open after a launch plans its columns before it draws. Keys are column slot IDs
/// (account keys, whole-card and spend IDs), which survive a relaunch. Demos, the render and
/// bench harnesses and the XCTest host keep them in memory only, so a fixture's heights never
/// seed the user's real popover.
@MainActor
enum PopoverColumnHeightsStore {
    private static let keyPrefix = "popoverColumnHeights.v2."
    private static var inMemory: [PopoverHeightsKey: [String: Double]] = [:]
    private static let persists = !AppComposition.usesInertPhoneSync()

    static func load(_ key: PopoverHeightsKey) -> [String: Double] {
        guard persists else { return inMemory[key] ?? [:] }
        return (UserDefaults.standard.dictionary(forKey: keyPrefix + key.defaultsKey) as? [String: Double]) ?? [:]
    }

    static func save(_ heights: [String: Double], _ key: PopoverHeightsKey) {
        guard persists else {
            inMemory[key] = heights
            return
        }
        UserDefaults.standard.set(heights, forKey: keyPrefix + key.defaultsKey)
    }
}

/// GF2: a first-open stand-in for a slot nobody has measured yet, from the heights the popover
/// draws in multi-7, six-providers, banked-resets and multi-mixed. Standard sections grow by 25pt in
/// Micro and 48pt in Full. A Compact row is one line; an account showing a state instead of
/// meters (sign-in, setup) is a short sentence block. It only has to pick the right column
/// count; it never draws anything.
@MainActor
enum PopoverHeightEstimate {
    // P3. A 25pt row pitch leaves 7pt between 18pt lines. The heading includes its gap.
    static let singleLine: Double = 18
    static let microGap: Double = 7
    static let standardHeader = singleLine + microGap
    static let stateBlock: Double = 51
    static let compactRow: Double = 26
    static let compactStateBlock: Double = 73
    /// A reading still pending at launch is estimated as two meter rows.
    static let pendingWindows = 2

    static func account(windows: Int, layout: AccountLayout, format: GaugeFormat) -> Double {
        switch layout {
        case .compact:
            return windows > 0 ? compactRow : compactStateBlock
        case .standard:
            guard windows > 0 else { return stateBlock }
            return format == .full ? 11 + 48 * Double(windows) : 15 + (singleLine + microGap) * Double(windows)
        }
    }

    /// A card that does not split: its accounts stacked one account gap apart.
    static func card(windows: [Int], layout: AccountLayout, format: GaugeFormat) -> Double {
        guard !windows.isEmpty else { return stateBlock }
        let gap = PopoverPlanModel.metrics(for: layout, format: format).accountGap
        return windows.map { account(windows: $0, layout: layout, format: format) }.reduce(0, +)
            + gap * Double(windows.count - 1)
    }

    static func spend(providers: Int, layout: AccountLayout, format: GaugeFormat) -> Double {
        let rows = Double(max(providers, 1))
        if layout == .compact { return 41 * rows }
        if format == .full { return 25.5 * rows }
        return standardHeader + rows * singleLine + (rows - 1) * microGap
    }
}
