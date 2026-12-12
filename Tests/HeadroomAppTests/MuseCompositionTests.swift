import Foundation
import Testing
import HeadroomCore
@testable import Headroom

/// Muse registration: one built-in account on its own CLI lane, the launches that never start
/// `muse`, and the Terminal sign-in handoff.
@MainActor
struct MuseCompositionTests {
    private let realLaunch: [String: String] = [:]

    @Test func theRegistryListsMuseLastWithOneAccount() throws {
        let registry = AppComposition.subscriptionProviderRegistry
        #expect(registry.last?.id == .muse)
        let muse = try #require(registry.first { $0.id == .muse })
        #expect(muse.accountCapacity == 1)
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-muse-\(UUID().uuidString)/ClaudeProbe", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent()) }
        let provider = AppComposition.provider(
            for: .builtIn(for: .muse), credentials: CredentialStore(), builtInClaudeWorkspace: workspace
        )
        #expect(provider is MuseProvider)
        #expect(provider.accountCapacity == 1)
        #expect(provider.pollingLane == .serial("muse-cli"))
        #expect(provider.accountKey == AccountKey(providerID: .muse, accountID: .primary))
    }

    @Test func demosHarnessesAndTheTestHostNeverStartMuse() {
        for arguments in [
            ["Headroom", "--demo"],
            ["Headroom", "--demo", "muse-no-reading"],
            ["Headroom", "--render-popover", "/tmp/out"],
            ["Headroom", "--render-widgets", "/tmp/out"],
            ["Headroom", "--bench-ui", "settings"],
        ] {
            #expect(AppComposition.usesInertMuse(arguments: arguments, environment: realLaunch), "\(arguments)")
            #expect(AppComposition.makeMuseCLISource(arguments: arguments, environment: realLaunch)
                is InertMuseUsageSource)
        }
        let testHost = ["XCTestConfigurationFilePath": "/tmp/probe.xctestconfiguration"]
        #expect(AppComposition.makeMuseCLISource(arguments: ["Headroom"], environment: testHost)
            is InertMuseUsageSource)
        #expect(AppComposition.usesInertMuse())
        #expect(AppComposition.museUsageSource is InertMuseUsageSource)
        #expect(!AppComposition.usesInertMuse(arguments: ["Headroom"], environment: realLaunch))
        #expect(AppComposition.makeMuseCLISource(arguments: ["Headroom"], environment: realLaunch)
            is MuseCLIUsageSource)
    }

    @Test func theInertSourceIsARetryRowNeverSignedOut() async {
        let snapshot = await MuseProvider(source: InertMuseUsageSource()).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.museTransientCapture)))
    }

    @Test func signInAndInstallRouteThroughTheSharedHandoff() {
        #expect(SetupSessions.recoveryRoute(for: .connectMuse) == .setup(.standard))
        #expect(SetupSessions.recoveryRoute(for: .installMuseCLI) == .documentation(MuseCLI.installationURL))
        #expect(neverSignedInOutcome(for: .muse) == .museSignedOut)
    }

    /// Muse plan step 4: only Sign Out & Set Up Again asks first, because it runs
    /// `muse logout` on the CLI's one login; a first sign-in opens Terminal directly.
    @Test func onlyTheResetAsksBeforeOpeningTerminal() {
        let builtIn = ProviderAccount.builtIn(for: .muse)
        #expect(SetupSessions.needsBuiltInSignInConfirmation(for: builtIn, purpose: .reset))
        #expect(!SetupSessions.needsBuiltInSignInConfirmation(for: builtIn, purpose: .setup))
        #expect(BuiltInSignInConfirmation.message(for: .reset, providerID: .muse) == SettingsCopy.museBuiltInResetWarning)
        #expect(AccountsSettingsInteractions.resetDialogMessage(for: builtIn, providerDisplayName: "Muse")
            == SettingsCopy.museBuiltInResetWarning)
        #expect(SettingsCopy.museBuiltInResetWarning.contains("Terminal normally uses"))
    }
}
