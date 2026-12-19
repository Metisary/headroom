import Foundation
import Testing
@testable import HeadroomCore

struct MacDefaultsMigrationTests {
    private let defaults = DomainDefaults()
    private let upstreamID = "com.kylezantos.headroom"
    private let bundleID = "org.example.headroom"

    @Test func copiesOnceWithoutUpdaterOrSyncStateAndLeavesUpstreamIntact() {
        defaults.domains[upstreamID] = [
            "appearancePreference": "dark",
            "accounts": Data([1, 2]),
            "syncToIPhoneEnabled": true,
            "SUEnableAutomaticChecks": true,
            "companionSync.sourceID.v1": "upstream",
            "companionSync.generation.v1": 9,
        ]
        MacDefaultsMigration.copyIfNeeded(to: bundleID, defaults: defaults)

        #expect(defaults.domains[bundleID]?.keys.sorted() == [
            "accounts", "appearancePreference", "syncToIPhoneEnabled", "upstreamDefaultsImported.v1",
        ])
        #expect(defaults.domains[bundleID]?["appearancePreference"] as? String == "dark")
        #expect(defaults.domains[bundleID]?["accounts"] as? Data == Data([1, 2]))
        #expect(defaults.domains[upstreamID]?.count == 6)

        defaults.domains[bundleID]?["appearancePreference"] = nil
        MacDefaultsMigration.copyIfNeeded(to: bundleID, defaults: defaults)
        #expect(defaults.domains[bundleID]?["appearancePreference"] == nil)
    }

    @Test func stillCopiesAfterAnEarlierProbeAndKeepsWhatIsThere() {
        defaults.domains[bundleID] = ["cliExecutableHint.v1.claude": "/new", "meterShape": "tube"]
        defaults.domains[upstreamID] = ["meterShape": "chip", "accounts": "saved"]
        MacDefaultsMigration.copyIfNeeded(to: bundleID, defaults: defaults)
        #expect(defaults.domains[bundleID]?["cliExecutableHint.v1.claude"] as? String == "/new")
        #expect(defaults.domains[bundleID]?["meterShape"] as? String == "tube")
        #expect(defaults.domains[bundleID]?["accounts"] as? String == "saved")
    }

    @Test(arguments: ["com.kylezantos.headroom", nil] as [String?])
    func skipsUpstreamAndUnbundledLaunches(identifier: String?) {
        defaults.domains[upstreamID] = ["enabled": true]
        MacDefaultsMigration.copyIfNeeded(to: identifier, defaults: defaults)
        #expect(defaults.domains.count == 1)
        #expect(defaults.domains[upstreamID]?.count == 1)
    }

    @Test func firstLaunchWithoutUpstreamDoesNotImportLaterSettings() {
        MacDefaultsMigration.copyIfNeeded(to: bundleID, defaults: defaults)
        defaults.domains[upstreamID] = ["enabled": true]
        MacDefaultsMigration.copyIfNeeded(to: bundleID, defaults: defaults)
        #expect(defaults.domains[bundleID]?["enabled"] == nil)
    }
}

/// `makeEphemeral()` keeps one store and ignores domain names, which would hide a swapped domain.
private final class DomainDefaults: UserDefaults {
    var domains: [String: [String: Any]] = [:]

    override func persistentDomain(forName name: String) -> [String: Any]? { domains[name] }
    override func setPersistentDomain(_ domain: [String: Any], forName name: String) { domains[name] = domain }
}
