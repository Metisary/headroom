import Foundation
import Testing
@testable import HeadroomCore

/// #14: ephemeral defaults stay off `cfprefsd` and never create preference plists.
struct EphemeralUserDefaultsTests {
    @Test func isolatesValuesFromStandardAndSiblingInstances() {
        let a = UserDefaults.makeEphemeral()
        let b = UserDefaults.makeEphemeral()
        let key = "ephemeral-isolation-\(UUID().uuidString)"

        a.set(1, forKey: key)
        b.set(2, forKey: key)

        #expect(a.integer(forKey: key) == 1)
        #expect(b.integer(forKey: key) == 2)
        #expect(UserDefaults.standard.object(forKey: key) == nil)
        #expect(a !== UserDefaults.standard)
        #expect(a !== b)
    }

    @Test func createsNoPreferencePlists() throws {
        let preferences = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: preferences.path))

        var held: [UserDefaults] = []
        for index in 0..<40 {
            let defaults = UserDefaults.makeEphemeral()
            defaults.set(index, forKey: "n")
            defaults.set("value-\(index)", forKey: "s")
            #expect(defaults.synchronize())
            held.append(defaults)
        }
        #expect(held.count == 40)

        let after = Set(try FileManager.default.contentsOfDirectory(atPath: preferences.path))
        #expect(after.subtracting(before).isEmpty)
    }

    @Test func preferencesRoundTripThroughEphemeralDefaults() {
        let prefs = Preferences(defaults: .makeEphemeral())
        #expect(prefs.pollIntervalMinutes == Preferences.defaultIntervalMinutes)
        prefs.pollIntervalMinutes = 9
        #expect(prefs.pollIntervalMinutes == 9)
        prefs.showMenuBarPercentage = true
        #expect(prefs.showMenuBarPercentage)
    }
}
