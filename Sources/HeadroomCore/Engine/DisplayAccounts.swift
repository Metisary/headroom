import Foundation

/// Default-login plan KTD8: which store a display row belongs to. An engine row is a
/// registry account the scheduler probes; a remembered row is an account the default login
/// left (R6), kept in the record store, never probed, never the main account and never a
/// reminder source (R12). Rename and remove follow the kind to the right store.
public enum DisplayAccountKind: Equatable, Hashable, Sendable {
    case engine
    case remembered

    /// R12: whether a row's retry, sign-in and recovery actions reach a provider. Only an
    /// engine row is ever probed, so a remembered row offers none. The popover section, its
    /// card and the Settings row all read this one decision.
    public var offersRetry: Bool { self == .engine }
}

/// One row as every user-visible surface lists it (KTD8). A remembered row carries a
/// `ProviderAccount` built from its record so the existing row views can draw it; that
/// account is never in the registry and never has a provider instance.
public struct DisplayAccount: Identifiable, Equatable, Hashable, Sendable {
    public let account: ProviderAccount
    public let kind: DisplayAccountKind

    public init(account: ProviderAccount, kind: DisplayAccountKind) {
        self.account = account
        self.kind = kind
    }

    public var id: AccountID { account.id }
    public var key: AccountKey { account.key }
    public var label: String { account.label }
    public var isRemembered: Bool { kind == .remembered }
}

/// The display list for one provider, its display primary and the merge map (KTD8).
/// `UsageStore.accounts(for:)` stays the engine list; this is what the popover, Settings,
/// the menu bar, notifications and the phone capture list.
public struct DisplayAccountsProjection: Equatable, Sendable {
    public let providerID: ProviderID
    /// Engine rows in Make Main order, then visible remembered rows in stored order.
    public let rows: [DisplayAccount]
    /// The row compact surfaces follow. Always an engine row: a remembered row is never
    /// the main account (R12). Nil only when the provider has no engine row.
    public let primaryKey: AccountKey?
    /// KTD11: a merged engine key (hidden from `rows`) to the display row that shows its
    /// reading. Decided by `DisplayMergePlanner`; empty for a setup with no merge.
    public let mergeMap: [AccountKey: AccountKey]

    public var accounts: [ProviderAccount] { rows.map(\.account) }

    public func row(for key: AccountKey) -> DisplayAccount? { rows.first { $0.key == key } }

    /// The engine side of "primary, following the merge map": the scheduler's primary
    /// lane priority and the never-signed-in exemption apply to the engine row behind the
    /// display primary, and to any engine row merged into it.
    public func isEnginePrimary(_ key: AccountKey) -> Bool {
        guard let primaryKey else { return false }
        return key == primaryKey || mergeMap[key] == primaryKey
    }
}

/// KTD8's pure decision, consumed by the store and the views like `AccountColumnsPlanner`.
public enum DisplayAccountsResolver {
    /// - Parameters:
    ///   - engine: `UsageStore.accounts(for:)`, already in Make Main order with the
    ///     registry's dangling-pointer fallback applied.
    ///   - remembered: the store's remembered rows for the provider, in stored order.
    ///     Hidden ones are dropped here (R11).
    ///   - mergeMap: engine key hidden by the one-row merge to the row standing for it.
    public static func resolve(
        providerID: ProviderID,
        engine: [ProviderAccount],
        remembered: [RememberedAccountSummary],
        mergeMap: [AccountKey: AccountKey] = [:]
    ) -> DisplayAccountsProjection {
        let engineRows = engine
            .filter { $0.providerID == providerID && mergeMap[$0.key] == nil }
            .map { DisplayAccount(account: $0, kind: .engine) }
        var seen = Set(engine.map(\.key))
        let rememberedRows = remembered.compactMap { summary -> DisplayAccount? in
            guard summary.providerID == providerID, !summary.isHidden,
                  seen.insert(summary.key).inserted
            else { return nil }
            return DisplayAccount(
                account: ProviderAccount(id: summary.id, providerID: providerID, label: summary.label),
                kind: .remembered
            )
        }
        // The engine list's first row is the registry's main choice, or its canonical
        // fallback when the pointer names a row that is not there, which is always the
        // case for a remembered account's local id. A merged main resolves to the row
        // that shows it.
        let primaryKey = engine.first.map { mergeMap[$0.key] ?? $0.key }
        return DisplayAccountsProjection(
            providerID: providerID,
            rows: engineRows + rememberedRows,
            primaryKey: primaryKey,
            mergeMap: mergeMap
        )
    }
}

// MARK: - One account, one row (default-login plan U10, KTD11)

/// What the one-row merge reads about one engine row of a provider.
public struct DisplayMergeInput: Equatable, Sendable {
    public let key: AccountKey
    public let isBuiltIn: Bool
    /// The account the row's slot is bound to while its readings name it. Nil while the
    /// row has no binding, its login lapsed, or its identity is unreadable for now (R4):
    /// none of those is a Known identity.
    public let identity: AccountIdentity?
    /// The row's latest snapshot; nil when it has none.
    public let freshness: Freshness?
    /// A setup or recovery is in progress on the row (`SetupSessionState.holdsDisplayMerge`,
    /// or a removal under way).
    public let isInSetup: Bool

    public init(
        key: AccountKey,
        isBuiltIn: Bool,
        identity: AccountIdentity?,
        freshness: Freshness?,
        isInSetup: Bool
    ) {
        self.key = key
        self.isBuiltIn = isBuiltIn
        self.identity = identity
        self.freshness = freshness
        self.isInSetup = isInSetup
    }
}

/// KTD11's pure decision: whether the built-in row (the default login) shows through an
/// extra row that reads the same account. Display-only; both rows keep being read.
public enum DisplayMergePlanner {
    /// The built-in merges into extra E only when:
    /// - both identities are Known and equal, and the identity is strong (Claude and Codex;
    ///   Grok, Cursor and Copilot are weak and never merge, KTD13);
    /// - exactly one extra matches (R14);
    /// - E's latest snapshot is live or transient-stale;
    /// - neither row is in a setup state.
    /// Any other case returns an empty map and both rows show, as before (R15).
    public static func mergeMap(_ rows: [DisplayMergeInput]) -> [AccountKey: AccountKey] {
        guard let builtIn = rows.first(where: \.isBuiltIn),
              let identity = builtIn.identity, identity.strength == .strong,
              !builtIn.isInSetup
        else { return [:] }
        let matches = rows.filter { !$0.isBuiltIn && $0.identity == identity }
        guard matches.count == 1, let extra = matches.first, !extra.isInSetup,
              isReadable(extra.freshness)
        else { return [:] }
        return [builtIn.key: extra.key]
    }

    /// Live, or a transient failure that keeps the row's numbers. A permanent failure (a
    /// lapsed login, a setup the user must finish) or no reading yet is not readable.
    static func isReadable(_ freshness: Freshness?) -> Bool {
        switch freshness {
        case .live: true
        case .stale(let reason): !reason.isPermanent
        case .pending, nil: false
        }
    }
}

extension SetupSessionState {
    /// KTD11: the states during which a row is being set up or recovered, so the one-row
    /// merge stands aside and both rows show. Settled states (`idle`, `failed`,
    /// `cancelled`, `removalFailed`, `removed`) do not hold it.
    public var holdsDisplayMerge: Bool {
        switch self {
        case .preparing, .waiting, .verifying, .blockedByOpenHandoff, .blockedByProviderLogin,
             .connected, .removing:
            true
        case .idle, .failed, .cancelled, .removalFailed, .removed:
            false
        }
    }
}

// MARK: - Menu bar

public enum MenuBarPillID: Hashable, Sendable {
    case automatic
    case provider(ProviderID)
    case account(AccountKey)

    var loadingID: String {
        switch self {
        case .automatic: "automatic"
        case .provider(let id): id.raw
        case .account(let key): key.description
        }
    }
}

/// A provider's resolved figure before formatting. A combined figure has no single reset.
public struct MenuBarPill: Equatable, Sendable {
    public let id: MenuBarPillID
    public let providerID: ProviderID
    public let remaining: Double?
    public let kind: WindowKind?
    public let contributors: [AccountKey]
    public let isLiveReading: Bool
    public let needsAttention: Bool
    public let awaitingFirstReading: Bool
    let sources: [AccountKey]
    public let singleWindow: UsageWindow?

    /// Keep the KTD6.2 display contract for an individual window. For a mean, round
    /// remaining once before taking the complement so Left and Used add up to 100.
    func value(_ mode: UsagePercentageMode) -> Double? {
        if let singleWindow { return UsageMeterReading(window: singleWindow).percentage(for: mode) }
        guard let rounded = remaining?.rounded() else { return nil }
        return mode == .used ? 100 - rounded : rounded
    }

    public func percentage(_ mode: UsagePercentageMode) -> Int? {
        value(mode).map { Int($0.rounded()) }
    }
}

/// P2 takes the display projection after merging logins and the same visible windows as the popover.
public struct MenuBarAccountResolver {
    private struct Account {
        let key: AccountKey
        let snapshot: UsageSnapshot
    }

    private struct Reading {
        let key: AccountKey
        let window: UsageWindow
        let live: Bool
    }

    private let providerID: ProviderID
    private let accounts: [Account]

    public init(display: DisplayAccountsProjection, snapshot: (AccountKey) -> UsageSnapshot) {
        providerID = display.providerID
        var rows = display.rows.filter { !$0.isRemembered }
        if let index = rows.firstIndex(where: { $0.key == display.primaryKey }), index != 0 {
            let main = rows.remove(at: index)
            rows.insert(main, at: 0)
        }
        accounts = rows.map { Account(key: $0.key, snapshot: snapshot($0.key)) }
    }

    private static func usableWindows(in snapshot: UsageSnapshot) -> [UsageWindow] {
        guard DisplayMergePlanner.isReadable(snapshot.freshness) else { return [] }
        return snapshot.windows.filter { !$0.freshness.isUnavailable && $0.utilization.isFinite }
    }

    /// The Settings removal animation drains the same individual limit as the menu bar.
    public static func window(in snapshot: UsageSnapshot, choice: MenuBarWindowChoice) -> UsageWindow? {
        let windows = usableWindows(in: snapshot)
        return windows.first(where: { choice.matches($0.kind) })
            ?? windows.min(by: { $0.percentRemaining < $1.percentRemaining })
    }

    var hasPending: Bool { accounts.contains { $0.snapshot.freshness == .pending } }
    var hasMultipleAccounts: Bool { accounts.count > 1 }

    /// Every limit a readable account reports, unavailable ones included so the picker can say so.
    /// An account that has a number for a limit stands in for one that doesn't.
    var windows: [UsageWindow] {
        let readable = accounts.map(\.snapshot).filter { DisplayMergePlanner.isReadable($0.freshness) }
        let usable = readable.flatMap(Self.usableWindows)
        var seen = Set<String>()
        let union = readable.flatMap(\.windows).filter { seen.insert($0.kind.persistentID).inserted }
            .map { window in usable.first { $0.kind.persistentID == window.kind.persistentID } ?? window }
        return accounts.first?.snapshot.replacingWindows(union).fiveHourFirst().windows ?? []
    }

    public func pills(mode: MenuBarAccountMode, choice: MenuBarWindowChoice) -> [MenuBarPill] {
        let attention = accounts.contains { account in
            if case .stale(let reason) = account.snapshot.freshness { return reason.isPermanent }
            return false
        }
        let separate = mode == .each && hasMultipleAccounts
        let candidates = mode == .main ? accounts.prefix(1) : accounts[...]
        var readings = candidates.compactMap { account -> Reading? in
            guard let window = Self.window(in: account.snapshot, choice: choice) else { return nil }
            return Reading(key: account.key, window: window,
                           live: account.snapshot.freshness == .live && window.freshness.isLive)
        }
        if mode == .average || mode == .best {
            let matches = readings.filter { choice.matches($0.window.kind) }
            if !matches.isEmpty { readings = matches }
        }
        if mode == .best, let best = readings.max(by: { $0.window.percentRemaining < $1.window.percentRemaining }) {
            readings = [best]
        }

        guard !readings.isEmpty else {
            let pending = candidates.filter { $0.snapshot.freshness == .pending }.map(\.key)
            let sources = pending.isEmpty ? candidates.map(\.key) : pending
            let accountID = separate ? sources.first.map(MenuBarPillID.account) : nil
            return [MenuBarPill(id: accountID ?? .provider(providerID), providerID: providerID,
                                remaining: nil, kind: nil, contributors: [],
                                isLiveReading: false, needsAttention: attention, awaitingFirstReading: !pending.isEmpty,
                                sources: sources, singleWindow: nil)]
        }
        let groups = separate ? readings.map { [$0] } : [readings]
        return groups.enumerated().map { index, group in
            let first = group[0]
            let kind = first.window.kind
            let shared = group.allSatisfy { $0.window.kind.persistentID == kind.persistentID }
            let remaining = group.reduce(0.0) { $0 + $1.window.percentRemaining } / Double(group.count)
            let keys = group.map(\.key)
            return MenuBarPill(id: separate ? .account(first.key) : .provider(providerID),
                               providerID: providerID, remaining: remaining, kind: shared ? kind : nil,
                               contributors: keys, isLiveReading: group.contains(where: \.live),
                               needsAttention: index == 0 && attention, awaitingFirstReading: false,
                               sources: keys, singleWindow: group.count == 1 ? first.window : nil)
        }
    }

    /// Reserve one slot per selected provider, including a provider waiting for its first reading.
    static func capped(_ groups: [[MenuBarPill]]) -> [MenuBarPill] {
        let selected = groups.prefix(UsageStore.maximumMenuBarPills)
        var extras = UsageStore.maximumMenuBarPills - selected.count
        return selected.flatMap { group in
            let shown = group.prefix(1 + extras)
            extras -= shown.count - 1
            return shown
        }
    }
}
