/// The Mac popover keeps a place for a card even while its surface is switched off.
public struct PopoverCardArrangement: Equatable, Sendable {
    public enum CardID: Hashable, Sendable {
        case provider(ProviderID)
        case spend

        init?(stored: String) {
            if stored == "spend" {
                self = .spend
            } else {
                let id = ProviderID(stored)
                guard UsageSurface.subscription(for: id) != nil else { return nil }
                self = .provider(id)
            }
        }

        var stored: String {
            switch self {
            case .provider(let id): id.raw
            case .spend: "spend"
            }
        }
    }

    public let columns: [[CardID]]
    public var isEmpty: Bool { columns.allSatisfy(\.isEmpty) }

    public init(columns: [[CardID]]) {
        var seen = Set<CardID>()
        self.columns = (0..<2).map { index in
            columns.indices.contains(index) ? columns[index].filter { seen.insert($0).inserted } : []
        }
    }

    /// Keep each unedited card in its old column at its old index, or at the end if
    /// the column got shorter. A new surface joins the less crowded visible column.
    public func normalized(visible: [CardID], edit: Self? = nil) -> Self {
        var result = edit?.columns ?? columns
        var placed = Set(result.joined())
        if edit != nil {
            for column in columns.indices {
                for (index, card) in columns[column].enumerated() where placed.insert(card).inserted {
                    result[column].insert(card, at: min(index, result[column].count))
                }
            }
        }
        let shown = Set(visible)
        var counts = result.map { $0.count(where: shown.contains) }
        for card in visible where placed.insert(card).inserted {
            let target = counts[0] <= counts[1] ? 0 : 1
            result[target].append(card)
            counts[target] += 1
        }
        return Self(columns: result)
    }

    public func visibleColumns(for visible: [CardID]) -> [[CardID]] {
        let shown = Set(visible)
        return columns.map { $0.filter(shown.contains) }
    }
}
