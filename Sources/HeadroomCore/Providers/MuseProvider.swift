import Foundation

/// The one Muse account's subscription allowance, read through the official client's
/// `muse usage --json` (`MuseUsageSource`). The provider only turns a capture into a snapshot:
/// it never spawns, reads a credential or calls Meta itself.
public struct MuseProvider: UsageProvider {
    public let id = ProviderID.muse
    public let displayName = ProviderID.muse.displayName
    public let pollingLane: ProviderPollingLane = .serial("muse-cli")
    /// No per-account config isolation is proven yet, so Muse is single-account.
    public let accountCapacity = 1

    /// A session window that is not five hours keeps its own row under this stored label.
    public static let sessionLabel = "Session"

    private let source: any MuseUsageSource
    private let now: @Sendable () -> Date

    public init(source: any MuseUsageSource, now: @escaping @Sendable () -> Date = { Date() }) {
        self.source = source
        self.now = now
    }

    public func fetchSnapshot() async -> UsageSnapshot {
        switch await source.capture() {
        case .allowance(let allowance):
            return reading(allowance, at: now())
        case .noUsageReported:
            return Self.noReading(at: now())
        case .failed(let failure):
            return .stale(for: id, reason: failure.failureReason)
        }
    }

    /// Session first, weekly second. A live window carries no `observedAt`, so the footer
    /// ages from the poll, not from the reply's `asOfMs`.
    private func reading(_ allowance: MuseAllowance, at now: Date) -> UsageSnapshot {
        let sessionKind: WindowKind = allowance.sessionDurationMinutes == 300 ? .fiveHour : .other(Self.sessionLabel)
        let windows = [
            Self.window(sessionKind, allowance.session, at: now),
            Self.window(.weekly, allowance.weekly, at: now),
        ]
        return UsageSnapshot(providerID: id, windows: windows, planLabel: nil, capturedAt: now, freshness: .live)
    }

    private static func window(_ kind: WindowKind, _ muse: MuseAllowanceWindow, at now: Date) -> UsageWindow {
        guard muse.resetsAt > now else {
            return unavailable(kind, since: muse.resetsAt, resetSchedule: .unresolved(.elapsed))
        }
        return UsageWindow(kind: kind, utilization: muse.usedPercent, resetSchedule: .scheduled(muse.resetsAt))
    }

    /// `server_sent_no_usage`: live so setup completes and the card settles, with both rows
    /// unavailable ("No data from Muse"), never 0% used. The store's continuity keeps an earlier
    /// real reading instead while it is still valid (`UsageContinuityPolicy`).
    static func noReading(at now: Date) -> UsageSnapshot {
        UsageSnapshot(
            providerID: .muse,
            windows: [unavailable(.fiveHour, since: now), unavailable(.weekly, since: now)],
            planLabel: nil,
            capturedAt: now,
            freshness: .live
        )
    }

    static func unavailable(
        _ kind: WindowKind, since: Date, resetSchedule: ResetSchedule = .unresolved(.absent)
    ) -> UsageWindow {
        UsageWindow(kind: kind, utilization: 0, resetSchedule: resetSchedule, freshness: .unavailable(since: since))
    }
}
