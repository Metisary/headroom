import Foundation

/// P3. Resolve once for the whole provider. Both columns must agree on the accounts,
/// the shared limit kind and which fragment owns the menu bar figure.
public struct StandardCardRecipe: Equatable, Sendable {
    public struct Heading: Equatable, Sendable {
        public let title: String
        public var secondary: String?
        public var percentage: Int?
        public var severity: UsageSeverity?
        public var isDimmed = false

        public func spoken(_ mode: UsagePercentageMode) -> String {
            let figure = percentage.map { "\($0)% \(mode.term)" }
            return [title, secondary, figure, figure != nil && isDimmed ? "not live" : nil]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// A one-line row has room for one identifier, so an email replaces a name nobody chose.
    /// A name the user typed stays, with the email after it.
    public static func singleLineName(
        for account: ProviderAccount, title: String, email: String?, showsEmail: Bool
    ) -> (title: String, secondary: String?) {
        guard showsEmail, let email = AccountEmail.normalized(email) else { return (title, nil) }
        return ProviderAccount.isDefaultLabel(account.label) ? (email, nil) : (title, email)
    }

    public static let spendTitle = "API spend"

    public static func spendHeading(kinds: [APISpendKind], period: String) -> Heading {
        Heading(title: spendTitle, secondary: kinds.contains(.periodSpend) ? period : nil)
    }

    public let heading: Heading
    public let collapsed: Set<AccountKey>

    public func headingForFragment(first: Bool) -> Heading {
        first ? heading : Heading(title: heading.title)
    }

    public init(
        display: DisplayAccountsProjection, providerName: String, useEmailAsName: Bool,
        mode: MenuBarAccountMode, choice: MenuBarWindowChoice, percentageMode: UsagePercentageMode,
        now: Date, snapshots: [AccountKey: UsageSnapshot], requiresSection: (ProviderAccount) -> Bool
    ) {
        func snapshot(_ key: AccountKey) -> UsageSnapshot {
            snapshots[key] ?? .pending(for: key.providerID)
        }
        let rows = display.rows
        var header = Heading(title: providerName)
        guard rows.count > 1 else {
            if let row = rows.first {
                let address = AccountEmail.normalized(snapshot(row.key).accountEmail)
                let name = row.label == ProviderAccount.builtInDefaultLabel || row.label == providerName
                    ? nil : row.label
                header.secondary = useEmailAsName ? (address ?? name) : (name ?? address)
            }
            heading = header
            collapsed = []
            return
        }

        header.secondary = "\(rows.count) accounts"
        if mode == .average || mode == .best {
            let resolver = MenuBarAccountResolver(display: display, snapshot: snapshot)
            if let pill = resolver.pills(mode: mode, choice: choice).first,
               let value = pill.percentage(percentageMode) {
                let method: String
                if mode == .best {
                    method = "best"
                } else if pill.contributors.count == 1 {
                    method = "1 reading"
                } else if pill.contributors.count < rows.count {
                    method = "average of \(pill.contributors.count)"
                } else {
                    method = "average"
                }
                header.secondary = "\(rows.count) accounts, \(method)"
                header.percentage = value
                header.severity = pill.singleWindow.flatMap { UsageMeterReading(window: $0).severity }
                    ?? pill.remaining.map { UsageSeverity(percentRemaining: $0.rounded()) }
                header.isDimmed = !pill.isLiveReading
            }
        }
        heading = header

        // A name can replace the limit label only if the label means the same thing
        // throughout the card. Billing periods can vary in duration between accounts.
        guard let first = rows.first, let kind = snapshot(first.key).windows.first?.kind,
              rows.allSatisfy({ row in
                  let windows = snapshot(row.key).windows
                  return windows.count == 1 && windows[0].kind.persistentID == kind.persistentID
              }) else {
            collapsed = []
            return
        }
        collapsed = Set(rows.compactMap { row in
            let reading = snapshot(row.key)
            let window = reading.windows[0]
            guard DisplayMergePlanner.isReadable(reading.freshness),
                  !window.freshness.isUnavailable, window.utilization.isFinite,
                  reading.planStatusRecovery == nil, reading.colabComputeUnits == nil,
                  (reading.bankedResets ?? 0) == 0,
                  UsageLimitSentence(snapshot: reading, now: now) == nil,
                  !requiresSection(row.account) else { return nil }
            if case .stale(.providerSetup) = reading.freshness { return nil }
            if row.isRemembered, let deadline = window.resetSchedule.deadline, !(deadline > now) { return nil }
            return row.key
        })
    }
}
