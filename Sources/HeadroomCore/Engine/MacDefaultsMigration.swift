import Foundation

public enum MacDefaultsMigration {
    private static let upstreamID = "com.kylezantos.headroom"

    public static func copyIfNeeded(
        to bundleID: String?,
        source: UserDefaults = .standard,
        destination: UserDefaults = .standard
    ) {
        guard let bundleID, bundleID != upstreamID,
              destination.persistentDomain(forName: bundleID)?.isEmpty != false else { return }

        // Commit the marker with the settings. A launch interrupted before this
        // one domain write can retry without mistaking a partial copy for user data.
        let upstream = source.persistentDomain(forName: upstreamID) ?? [:]
        var settings = upstream.filter { !$0.key.hasPrefix("SU") }
        settings["upstreamDefaultsImported.v1"] = true
        destination.setPersistentDomain(settings, forName: bundleID)
    }
}
