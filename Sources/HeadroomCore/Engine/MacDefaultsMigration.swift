import Foundation

public enum MacDefaultsMigration {
    private static let upstreamID = "com.kylezantos.headroom"
    private static let marker = "upstreamDefaultsImported.v1"

    public static func copyIfNeeded(to bundleID: String?, defaults: UserDefaults = .standard) {
        guard let bundleID, bundleID != upstreamID else { return }
        // A probe, a demo or AppKit can write here before the first regular launch,
        // so the marker decides, not an empty domain.
        let existing = defaults.persistentDomain(forName: bundleID) ?? [:]
        guard existing[marker] == nil else { return }

        // Sparkle's state belongs to the upstream app, and the sync lineage to its iCloud store.
        var settings = (defaults.persistentDomain(forName: upstreamID) ?? [:])
            .filter { !$0.key.hasPrefix("SU") && !$0.key.hasPrefix("companionSync.") }
            .merging(existing) { _, current in current }
        // One domain write commits the marker with the settings, so an interrupted launch retries.
        settings[marker] = true
        defaults.setPersistentDomain(settings, forName: bundleID)
    }
}
