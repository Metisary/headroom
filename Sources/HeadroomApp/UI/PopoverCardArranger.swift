#if SWIFT_PACKAGE
import HeadroomSharedUI
#endif
import SwiftUI
import HeadroomCore

/// Only completed moves reach the draft. A close during a drag saves the previous drop.
@MainActor @Observable
final class PopoverCardEditor {
    private(set) var draft: PopoverCardArrangement?
    private var didMove = false
    private(set) var keepsWidth = false

    func begin(fragments: [PopoverCardFragment], in store: UsageStore) {
        let columns: [[PopoverCardArrangement.CardID]]
        if let saved = store.popoverCardArrangement {
            columns = saved.visibleColumns(for: store.visiblePopoverCards)
        } else {
            // A provider split by the automatic planner starts where its heading was.
            columns = (0..<2).map { column in
                fragments.filter { $0.column == column && $0.isFirstFragment }.map {
                    $0.providerID.map(PopoverCardArrangement.CardID.provider) ?? .spend
                }
            }
        }
        draft = PopoverCardArrangement(columns: columns)
        didMove = false
        keepsWidth = true
    }

    func commit(_ move: PopoverCardArrangement) {
        guard let draft, move != draft else { return }
        self.draft = move
        didMove = true
    }

    func save(in store: UsageStore) {
        guard let draft else { return }
        store.setPopoverCardArrangement(draft)
        self.draft = nil
    }

    func reset(in store: UsageStore) {
        store.setPopoverCardArrangement(nil)
        draft = nil
    }

    func close(in store: UsageStore) {
        // Just looking, or abandoning the first drag, keeps automatic layout automatic.
        if didMove { save(in: store) }
        draft = nil
        keepsWidth = false
    }
}

typealias PopoverCardID = PopoverCardArrangement.CardID

struct PopoverCardSlot: Equatable {
    var column: Int
    var row: Int

    func moved(_ direction: MoveCommandDirection) -> Self {
        switch direction {
        case .up: Self(column: column, row: row - 1)
        case .down: Self(column: column, row: row + 1)
        case .left: Self(column: 0, row: row)
        case .right: Self(column: 1, row: row)
        default: self
        }
    }
}

extension PopoverCardArrangement {
    func slot(of id: CardID) -> PopoverCardSlot? {
        for column in columns.indices {
            if let row = columns[column].firstIndex(of: id) { return PopoverCardSlot(column: column, row: row) }
        }
        return nil
    }

    func moving(_ id: CardID, to target: PopoverCardSlot) -> Self {
        guard let from = slot(of: id) else { return self }
        var next = columns
        next[from.column].remove(at: from.row)
        let index = min(max(target.row, 0), next[target.column].count)
        next[target.column].insert(id, at: index)
        return Self(columns: next)
    }
}

/// Reserve one insertion row when the longer column can grow. Hovering never resizes
/// the window or changes the coordinates used to interpret the next pointer event.
struct PopoverTileGrid {
    let metrics: AccountColumnsMetrics
    let tileHeight: CGFloat
    let gap: CGFloat

    var pitch: CGFloat { tileHeight + gap }

    func size(for draft: PopoverCardArrangement) -> CGSize {
        let counts = draft.columns.map(\.count)
        let rows = min(counts[0] + counts[1], max(counts[0], counts[1]) + 1)
        return CGSize(width: metrics.gridWidth(columns: 2), height: CGFloat(max(1, rows)) * pitch - gap)
    }

    func drop(at point: CGPoint) -> PopoverCardSlot {
        PopoverCardSlot(column: point.x < metrics.gridWidth(columns: 2) / 2 ? 0 : 1,
                        row: Int(floor((point.y + gap / 2) / pitch)))
    }

    func origin(_ slot: PopoverCardSlot) -> CGPoint {
        CGPoint(x: metrics.columnX(slot.column), y: CGFloat(slot.row) * pitch)
    }
}

private struct TileID: LayoutValueKey {
    static let defaultValue: PopoverCardID? = nil
}

private struct PopoverTileLayout: Layout {
    let grid: PopoverTileGrid
    let draft: PopoverCardArrangement
    let preview: PopoverCardArrangement
    let pointer: (id: PopoverCardID, travel: CGSize)?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        grid.size(for: draft)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tile = ProposedViewSize(width: grid.metrics.columnWidth, height: grid.tileHeight)
        for view in subviews {
            guard let id = view[TileID.self] else { continue }
            let held = pointer?.id == id
            guard let slot = (held ? draft : preview).slot(of: id) else { continue }
            let origin = grid.origin(slot)
            let travel = held ? pointer?.travel ?? .zero : .zero
            view.place(at: CGPoint(x: bounds.minX + origin.x + travel.width,
                                   y: bounds.minY + origin.y + travel.height), proposal: tile)
        }
    }
}

struct PopoverCardArranger: View {
    let draft: PopoverCardArrangement
    let metrics: AccountColumnsMetrics
    let onChange: (PopoverCardArrangement) -> Void
    let onReset: () -> Void
    let onDone: () -> Void

    @Environment(\.headroomTuning) private var tuning
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: PopoverCardID?
    @State private var pointer: (id: PopoverCardID, travel: CGSize)?
    @State private var preview: PopoverCardArrangement?
    /// The last tile picked up stays in front while it settles into its slot.
    @State private var front: PopoverCardID?
    @GestureState private var isDragging = false
    @Namespace private var gridSpace

    private var grid: PopoverTileGrid {
        PopoverTileGrid(metrics: metrics, tileHeight: tuning.titleSize + 2 * tuning.cardPadding, gap: tuning.microRowGap)
    }

    var body: some View {
        VStack(spacing: tuning.headerGap) {
            HStack {
                Text("Arrange Cards").font(Font(PopoverView.titleFont))
                Spacer()
                Button("Reset", action: onReset)
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            PopoverTileLayout(grid: grid, draft: draft, preview: preview ?? draft, pointer: pointer) {
                ForEach(Array(draft.columns.joined()), id: \.self) { id in
                    if let slot = draft.slot(of: id) {
                        tile(id, slot: slot)
                            .layoutValue(key: TileID.self, value: id)
                            .zIndex(front == id ? 1 : 0)
                    }
                }
            }
            .coordinateSpace(.named(gridSpace))
            // SwiftUI skips `onEnded` when a drag is cancelled. Put the tile back, or every
            // later move would find a drag still in progress.
            .onChange(of: isDragging) {
                guard !isDragging, pointer != nil else { return }
                withAnimation(HeadroomMotion.resolved(HeadroomMotion.dragSettle, .movement, reduceMotion: reduceMotion)) {
                    pointer = nil
                    preview = nil
                }
            }
            .background {
                HStack(spacing: metrics.cardGap) {
                    ForEach(0..<2, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: tuning.cardCornerRadius)
                            .fill(ProviderStyle.recessedWell(dark: scheme == .dark))
                    }
                }
            }
        }
    }

    private func tile(_ id: PopoverCardID, slot: PopoverCardSlot) -> some View {
        let name = switch id {
        case .provider(let provider): provider.displayName
        case .spend: "API spend"
        }
        return HStack(spacing: tuning.markGap) {
            switch id {
            case .provider(let provider):
                ProviderLogoView(providerID: provider, size: tuning.markSlotWidth)
            case .spend:
                Image(systemName: "creditcard")
                    .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                    .frame(width: tuning.markSlotWidth)
            }
            Text(name).font(.system(size: tuning.titleSize, weight: .semibold))
            Spacer()
            Image(systemName: "line.3.horizontal").foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
        }
        .padding(.horizontal, tuning.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .raisedTile(cornerRadius: tuning.cardCornerRadius)
        // The dark card fill is translucent. A held tile must hide the ones it passes over.
        .background(Color(nsColor: .windowBackgroundColor),
                    in: RoundedRectangle(cornerRadius: tuning.cardCornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .focusable()
        .focused($focus, equals: id)
        .onTapGesture { focus = id }
        .onMoveCommand { move(id, to: slot.moved($0)) }
        .gesture(drag(id))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("Column \(slot.column + 1), row \(slot.row + 1) of \(draft.columns[slot.column].count)")
        .accessibilityActions {
            if slot.row > 0 { Button("Move Up") { move(id, to: slot.moved(.up)) } }
            if slot.row + 1 < draft.columns[slot.column].count {
                Button("Move Down") { move(id, to: slot.moved(.down)) }
            }
            Button("Move to Other Column") { move(id, to: slot.moved(slot.column == 0 ? .right : .left)) }
        }
    }

    private func move(_ id: PopoverCardID, to slot: PopoverCardSlot) {
        guard pointer == nil else { return }
        withAnimation(HeadroomMotion.resolved(HeadroomMotion.reorder, .movement, reduceMotion: reduceMotion)) {
            onChange(draft.moving(id, to: slot))
        }
    }

    private func drag(_ id: PopoverCardID) -> some Gesture {
        // Match the pill shelf's three-point threshold. Travel is relative to the stationary grid.
        DragGesture(minimumDistance: 3, coordinateSpace: .named(gridSpace))
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                front = id
                pointer = (id, value.translation)
                let next = draft.moving(id, to: grid.drop(at: value.location))
                if next != preview {
                    withAnimation(HeadroomMotion.resolved(HeadroomMotion.dragNudge, .movement, reduceMotion: reduceMotion)) {
                        preview = next
                    }
                }
            }
            .onEnded { value in
                withAnimation(HeadroomMotion.resolved(HeadroomMotion.dragSettle, .movement, reduceMotion: reduceMotion)) {
                    pointer = nil
                    preview = nil
                    onChange(draft.moving(id, to: grid.drop(at: value.location)))
                }
            }
    }
}
