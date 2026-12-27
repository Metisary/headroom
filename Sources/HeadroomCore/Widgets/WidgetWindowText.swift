import Foundation

/// R15 / WCW1 / WCW8 (2026-10-02 widget-styles plan): the strings every widget style prints
/// or speaks for a window. Pure, so the wording is tested here rather than only on a device;
/// the shared UI reads it through the `HeadroomWidgetWindowText` alias.
public enum WidgetWindowText {
    /// WCW1: the bare countdown ("4d 6h", "now"); nothing when unresolved or unavailable.
    public static func countdown(_ window: WidgetWindowSummary?, now: Date) -> String? {
        guard let window, !window.freshness.isUnavailable else { return nil }
        return window.resetSchedule.meterResetLine(now: now)?.countdown
    }

    /// WCW8: an em dash, never "--".
    public static func percent(_ window: WidgetWindowSummary?) -> String {
        guard let value = window?.displayPercentRemaining else { return "—" }
        return "\(Int(value.rounded()))%"
    }

    /// R15: the spoken value for one window — shared by every style so the wording cannot
    /// drift between them.
    /// Audit C2: `providerName` names the provider in the needs-attention phrase; without it
    /// the phrase names none.
    public static func accessibilityValue(
        _ window: WidgetWindowSummary?, providerIsLive: Bool, providerName: String? = nil,
        providerID: String? = nil, now: Date
    ) -> String {
        guard let window else { return "no reading yet" }
        var parts: [String] = []
        if let value = window.displayPercentRemaining {
            parts.append("\(Int(value.rounded())) percent left")
        }
        if let readState = spokenReadState(window, providerID: providerID, now: now) { parts.append(readState) }
        if !providerIsLive { parts.append(needsAttention(providerName)) }
        if window.severity == .critical, providerIsLive, window.freshness.isLive { parts.append("low") }
        if !window.freshness.isUnavailable {
            parts.append(Countdown.resetText(
                schedule: window.resetSchedule,
                utilization: window.utilization,
                isLive: window.freshness.isLive,
                now: now
            ))
        }
        return parts.joined(separator: ", ")
    }

    /// R15: one element per provider — its name, then each window in visual order. With no
    /// `windows`, the hero-first order the styles draw: primary, then the rest in popover order.
    /// WCM5-v: a provider with nothing to read speaks its stale reason, never an empty value.
    public static func providerAccessibility(
        _ provider: WidgetStyleProviderRecipe,
        windows: [WidgetWindowSummary]? = nil,
        now: Date
    ) -> String {
        guard !provider.isWaiting else { return WidgetStyleCopy.waiting }
        let spoken = windows ?? ([provider.primary].compactMap { $0 } + provider.secondary)
        guard !spoken.isEmpty else {
            if let message = provider.staleMessage { return message }
            return provider.summary.freshness == .live
                ? "no reading yet" : needsAttention(provider.summary.displayName)
        }
        let isLive = provider.summary.freshness == .live
        let name = provider.summary.displayName
        return spoken.map {
            let value = accessibilityValue($0, providerIsLive: isLive, providerName: name, providerID: provider.id, now: now)
            return "\($0.widgetDisplayLabel): \(value)"
        }
        .joined(separator: "; ")
    }

    /// Audit C2 (CA-P3, CA-P4): the spoken form of a meter's state label, in the words the
    /// visible labels use. A stale window is "last read 14 min ago"; an unavailable one is
    /// "no reading yet" when nothing was ever observed and "no current reading" when a
    /// reading aged out (`Countdown.unavailableLabel`'s rule, on the observation the summary
    /// carries). Nil for a live window. Lock Screen speaks the same words.
    public static func spokenReadState(
        _ window: WidgetWindowSummary, providerID: String? = nil, now: Date
    ) -> String? {
        if window.freshness.isStale {
            return lowercasedFirst(Countdown.windowReadLabel(
                observedAt: window.freshness.observedAt ?? window.observedAt, now: now))
        }
        if window.freshness.isUnavailable {
            return Countdown.unavailableLabel(
                for: UsageWindow(widgetSummary: window), providerID: providerID.map(ProviderID.init)
            ).map(lowercasedFirst)
        }
        return nil
    }

    /// Audit C2: "provider needs attention" named nothing; the phone's sentence names the
    /// provider ("Codex needs attention on your Mac").
    static func needsAttention(_ providerName: String?) -> String {
        guard let providerName, !providerName.isEmpty else {
            return lowercasedFirst(CompanionAttentionCopy.generic)
        }
        return CompanionAttentionCopy.generic(providerName: providerName)
    }

    private static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }
}
