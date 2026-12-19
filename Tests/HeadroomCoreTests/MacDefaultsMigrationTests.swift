import Foundation
import Testing
@testable import HeadroomCore

struct MacDefaultsMigrationTests {
    private let upstream = UserDefaults.makeEphemeral()
    private let local = UserDefaults.makeEphemeral()
    private let bundleID = "org.example.headroom"

    @Test func copiesOnlyOnceAndLeavesUpstreamIntact() {
        upstream.set("dark", forKey: "appearancePreference")
        upstream.set(Data([1, 2]), forKey: "accounts")
        upstream.set(true, forKey: "SUEnableAutomaticChecks")
        upstream.set(1, forKey: "SUFutureSetting")
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)

        #expect(local.string(forKey: "appearancePreference") == "dark")
        #expect(local.data(forKey: "accounts") == Data([1, 2]))
        #expect(local.object(forKey: "SUEnableAutomaticChecks") == nil)
        #expect(local.object(forKey: "SUFutureSetting") == nil)
        #expect(upstream.bool(forKey: "SUEnableAutomaticChecks"))
        #expect(upstream.dictionaryRepresentation().count == 4)

        local.removeObject(forKey: "appearancePreference")
        local.removeObject(forKey: "accounts")
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)
        #expect(local.object(forKey: "appearancePreference") == nil)
        #expect(local.object(forKey: "accounts") == nil)
    }

    @Test func neverOverwritesOrMergesIntoAnExistingDomain() {
        local.set("light", forKey: "appearancePreference")
        upstream.set("dark", forKey: "appearancePreference")
        upstream.set(true, forKey: "anotherKey")
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)
        #expect(local.dictionaryRepresentation() as? [String: String] == ["appearancePreference": "light"])
    }

    @Test(arguments: ["com.kylezantos.headroom", nil] as [String?])
    func skipsUpstreamAndUnbundledLaunches(identifier: String?) {
        upstream.set(true, forKey: "enabled")
        MacDefaultsMigration.copyIfNeeded(to: identifier, source: upstream, destination: local)
        #expect(local.dictionaryRepresentation().isEmpty)
    }

    @Test func emptyFirstLaunchDoesNotImportLaterSettings() {
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)
        upstream.set(true, forKey: "enabled")
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)
        #expect(local.object(forKey: "enabled") == nil)
    }

    @Test func retriesIfInterruptedBeforeTheDomainWritePersists() {
        upstream.set(12, forKey: "pollIntervalMinutes")
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)
        local.removePersistentDomain(forName: bundleID)
        MacDefaultsMigration.copyIfNeeded(to: bundleID, source: upstream, destination: local)
        #expect(local.integer(forKey: "pollIntervalMinutes") == 12)
    }
}
