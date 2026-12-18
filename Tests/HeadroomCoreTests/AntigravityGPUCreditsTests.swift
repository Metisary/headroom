import Foundation
import Testing
@testable import HeadroomCore

private struct StubAntigravitySource: AntigravityUsageSource {
    let captureResult: AntigravityCapture
    func capture(home _: AntigravityAccountHome) async -> AntigravityCapture { captureResult }
}

private final class SpyGPUCreditsSource: AntigravityGPUCreditsSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    let reading: AntigravityGPUCreditsReading

    init(reading: AntigravityGPUCreditsReading) {
        self.reading = reading
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func capture() async -> AntigravityGPUCreditsReading {
        lock.withLock { _calls += 1 }
        return reading
    }
}

@Suite(.serialized)
struct AntigravityGPUCreditsTests {
    // MARK: - ColabUsageParser

    @Test func parsesStandardColabUsageOutput() {
        let raw = """
        Current balance: 2608.04 compute units
        Usage rate: 0.00/hr
        Active assignments: 0
        """
        let parsed = ColabUsageParser.parse(raw)
        #expect(parsed == AntigravityGPUCredits(balanceUnits: 2608.04, usageRatePerHour: 0, activeAssignments: 0))
    }

    @Test func parsesCommaFormattedBalanceAndActiveBurn() {
        let raw = """
        Current balance: 1,450.50 compute units
        Usage rate: 11.20/hr
        Active assignments: 1
        """
        let parsed = ColabUsageParser.parse(raw)
        #expect(parsed == AntigravityGPUCredits(balanceUnits: 1450.5, usageRatePerHour: 11.2, activeAssignments: 1))
    }

    @Test func parsesZeroBalanceAndRejectsGarbageOrNegative() {
        #expect(ColabUsageParser.parse("Current balance: 0.00 compute units")?.balanceUnits == 0)
        #expect(ColabUsageParser.parse("Current balance: -5.00 compute units") == nil)
        #expect(ColabUsageParser.parse("Error: not authenticated") == nil)
        #expect(ColabUsageParser.parse("") == nil)
    }

    // MARK: - ColabCLIGPUCreditsSource (injectable runner, zero real CLI spawns)

    /// Only an installed `colab` runs. There is no `uvx` fallback: it would run whatever
    /// PyPI serves on every poll, and the timeout stops `uvx` but not the `colab` it starts.
    @Test func cliSourceRunsOnlyAnInstalledColab() async {
        let capturedArgs = LockedBox<[String]>([])
        let colabSource = ColabCLIGPUCreditsSource(
            resolveExecutable: { $0 == "colab" ? "/opt/homebrew/bin/colab" : nil },
            runCommand: { exe, args, _, _ in
                capturedArgs.set([exe] + args)
                return .init(exitCode: 0, stdout: Data("Current balance: 2608.04 compute units\n".utf8))
            }
        )
        #expect(await colabSource.capture() == .balance(AntigravityGPUCredits(balanceUnits: 2608.04)))
        #expect(capturedArgs.get() == ["/opt/homebrew/bin/colab", "--auth=oauth2", "usage"])

        let ran = LockedBox(false)
        let uvxOnly = ColabCLIGPUCreditsSource(
            resolveExecutable: { $0 == "uvx" ? "/opt/homebrew/bin/uvx" : nil },
            runCommand: { _, _, _, _ in ran.set(true); return .init(exitCode: 0, stdout: Data()) }
        )
        #expect(await uvxOnly.capture() == .unavailable)
        #expect(ran.get() == false)

        let failSource = ColabCLIGPUCreditsSource(
            resolveExecutable: { _ in "/opt/homebrew/bin/colab" },
            runCommand: { _, _, _, _ in .init(exitCode: 1, stdout: Data()) }
        )
        #expect(await failSource.capture() == .unavailable)
    }

    // MARK: - Provider: a balance, never a window

    private static let usage = AntigravityUsage(
        buckets: [
            AntigravityBucket(pool: .gemini, window: .weekly, remainingFraction: 0.63, resetsAt: nil),
            AntigravityBucket(pool: .claudeAndGPT, window: .weekly, remainingFraction: 1.0, resetsAt: nil),
        ]
    )

    private func provider(
        _ reading: AntigravityGPUCreditsReading, shows: Bool,
        home: AntigravityAccountHome = .builtIn
    ) -> (AntigravityProvider, SpyGPUCreditsSource) {
        let spy = SpyGPUCreditsSource(reading: reading)
        return (AntigravityProvider(
            source: StubAntigravitySource(captureResult: .usage(Self.usage)),
            home: home,
            gpuCreditsSource: spy,
            showsColabCredits: { shows },
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        ), spy)
    }

    @Test func offNeverRunsColab() async {
        let (p, spy) = provider(.balance(AntigravityGPUCredits(balanceUnits: 2_608)), shows: false)
        let snapshot = await p.fetchSnapshot()
        #expect(spy.calls == 0)
        #expect(snapshot.colabComputeUnits == nil)
        #expect(snapshot.windows.count == 2)
    }

    /// The balance rides on the reading, not in its windows, so no meter, menu bar, widget,
    /// phone key or reminder can pick it up.
    @Test func onCarriesTheBalanceAndAddsNoWindow() async {
        let (p, spy) = provider(.balance(AntigravityGPUCredits(balanceUnits: 2_349)), shows: true)
        let snapshot = await p.fetchSnapshot()
        #expect(spy.calls == 1)
        #expect(snapshot.colabComputeUnits == 2_349)
        #expect(snapshot.windows.map(\.kind) == [
            AntigravityProvider.windowKind(.gemini, .weekly),
            AntigravityProvider.windowKind(.claudeAndGPT, .weekly),
        ])
    }

    @Test func aColabFailureLeavesTheReadingLiveWithNoBalance() async {
        let (p, spy) = provider(.unavailable, shows: true)
        let snapshot = await p.fetchSnapshot()
        #expect(spy.calls == 1)
        #expect(snapshot.freshness == .live)
        #expect(snapshot.colabComputeUnits == nil)
        #expect(snapshot.windows.count == 2)
    }

    @Test func aFailedAntigravityReadNeverRunsColab() async {
        let spy = SpyGPUCreditsSource(reading: .balance(AntigravityGPUCredits(balanceUnits: 1)))
        let p = AntigravityProvider(
            source: StubAntigravitySource(captureResult: .failed(.signedOut)),
            home: .builtIn,
            gpuCreditsSource: spy,
            showsColabCredits: { true }
        )
        _ = await p.fetchSnapshot()
        #expect(spy.calls == 0)
    }

    @Test func snapshotTransformsKeepTheBalance() {
        let snapshot = UsageSnapshot(
            providerID: .antigravity, windows: [], planLabel: nil, capturedAt: Date(),
            freshness: .live, colabComputeUnits: 12
        )
        #expect(snapshot.markedStale(.transient("x")).colabComputeUnits == 12)
        #expect(snapshot.replacingWindows([]).colabComputeUnits == 12)
        #expect(snapshot.withAccountEmail("a@b.c").colabComputeUnits == 12)
        #expect(snapshot.withIdentity(nil).colabComputeUnits == 12)
        #expect(snapshot.withColabComputeUnits(nil).colabComputeUnits == nil)
    }

    /// KTD2: Colab's running report rides beside the balance for the Mac tooltip only.
    @Test func onCarriesTheRunningReportBesideTheBalance() async {
        let (p, _) = provider(
            .balance(AntigravityGPUCredits(balanceUnits: 1_450.5, usageRatePerHour: 11.2, activeAssignments: 1)),
            shows: true
        )
        let snapshot = await p.fetchSnapshot()
        #expect(snapshot.colabComputeUnits == 1_450.5)
        #expect(snapshot.colabActiveRuntimes == 1)
        #expect(snapshot.colabUnitsPerHour == 11.2)
    }

    @Test func offOrAColabFailureCarriesNoRunningReport() async {
        let reading = AntigravityGPUCreditsReading.balance(
            AntigravityGPUCredits(balanceUnits: 1, usageRatePerHour: 3, activeAssignments: 2)
        )
        let off = await provider(reading, shows: false).0.fetchSnapshot()
        #expect(off.colabActiveRuntimes == nil)
        #expect(off.colabUnitsPerHour == nil)
        let failed = await provider(.unavailable, shows: true).0.fetchSnapshot()
        #expect(failed.colabActiveRuntimes == nil)
        #expect(failed.colabUnitsPerHour == nil)
    }

    @Test func snapshotTransformsKeepTheRunningReportAndClearingTheBalanceClearsIt() {
        let snapshot = UsageSnapshot(
            providerID: .antigravity, windows: [], planLabel: nil, capturedAt: Date(),
            freshness: .live, colabComputeUnits: 12, colabActiveRuntimes: 2, colabUnitsPerHour: 26.4
        )
        for transformed in [
            snapshot.markedStale(.transient("x")),
            snapshot.replacingWindows([]),
            snapshot.withAccountEmail("a@b.c"),
            snapshot.withIdentity(nil),
            snapshot.withColabComputeUnits(13),
        ] {
            #expect(transformed.colabActiveRuntimes == 2)
            #expect(transformed.colabUnitsPerHour == 26.4)
        }
        let cleared = snapshot.withColabComputeUnits(nil)
        #expect(cleared.colabComputeUnits == nil)
        #expect(cleared.colabActiveRuntimes == nil)
        #expect(cleared.colabUnitsPerHour == nil)
    }

    /// R4: the running report describes the moment of the read, so a kept balance (relaunch,
    /// failed poll) has the balance and none of it.
    @Test func continuityKeepsTheBalanceAndDropsTheRunningReport() throws {
        let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let window = UsageWindow(
            kind: .other("Gemini weekly"), utilization: 30, resetsAt: capturedAt.addingTimeInterval(86_400)
        )
        let snapshot = UsageSnapshot(
            providerID: .antigravity, windows: [window], planLabel: nil, capturedAt: capturedAt,
            freshness: .live, colabComputeUnits: 12, colabActiveRuntimes: 1, colabUnitsPerHour: 13.1
        )
        let key = AccountKey(providerID: .antigravity, accountID: .primary)
        let stored = try #require(StoredSnapshot(key: key, snapshot: snapshot).snapshot)
        #expect(stored.colabComputeUnits == 12)
        #expect(stored.colabActiveRuntimes == nil)
        #expect(stored.colabUnitsPerHour == nil)

        let restored = UsageContinuityPolicy.restoredSnapshot(
            snapshot, for: .antigravity, at: capturedAt.addingTimeInterval(60)
        )
        #expect(restored.colabComputeUnits == 12)
        #expect(restored.colabActiveRuntimes == nil)
        #expect(restored.colabUnitsPerHour == nil)

        let kept = UsageContinuityPolicy.mergedSnapshot(
            .stale(for: .antigravity, reason: .transient("x")), with: snapshot, at: capturedAt.addingTimeInterval(60)
        )
        #expect(kept.colabComputeUnits == 12)
        #expect(kept.colabActiveRuntimes == nil)
        #expect(kept.colabUnitsPerHour == nil)
    }

    @Test func balanceTextRoundsDownAndGroups() {
        let us = Locale(identifier: "en_US")
        #expect(ColabBalanceText.units(2_734.54, locale: us) == "2,734")
        #expect(ColabBalanceText.units(2_349, locale: us) == "2,349")
        #expect(ColabBalanceText.units(0.9, locale: us) == "0")
        #expect(ColabBalanceText.units(-3, locale: us) == "0")
        #expect(ColabBalanceText.spoken(2_349, locale: us) == "Colab GPU balance, 2,349 compute units")
    }

    // MARK: - Preferences Round-Trip

    @Test func preferencesDefaultOffAndPersistRoundTrip() {
        let defaults = UserDefaults.makeEphemeral()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.showsAntigravityColabCredits == false)
        prefs.showsAntigravityColabCredits = true
        #expect(Preferences(defaults: defaults).showsAntigravityColabCredits == true)
    }

    // MARK: - Per-account Colab command

    @Test func colabCommandsArePerAccountAndClearOnEmpty() {
        let defaults = UserDefaults.makeEphemeral()
        let prefs = Preferences(defaults: defaults)
        let extra = AccountID("extra")
        #expect(prefs.antigravityColabCommand(for: .primary) == nil)
        prefs.setAntigravityColabCommand("  ~/.local/bin/colab-second  ", for: extra)
        #expect(prefs.antigravityColabCommand(for: extra) == "~/.local/bin/colab-second")
        #expect(prefs.antigravityColabCommand(for: .primary) == nil)
        prefs.setAntigravityColabCommand("", for: extra)
        #expect(prefs.antigravityColabCommand(for: extra) == nil)
    }

    // MARK: - Per-account billing day (KTD3)

    @Test func billingDaysArePerAccountAndClearOutOfRange() {
        let defaults = UserDefaults.makeEphemeral()
        let prefs = Preferences(defaults: defaults)
        let extra = AccountID("extra")
        #expect(prefs.antigravityColabBillingDay(for: .primary) == nil)
        prefs.setAntigravityColabBillingDay(10, for: extra)
        #expect(prefs.antigravityColabBillingDay(for: extra) == 10)
        #expect(prefs.antigravityColabBillingDay(for: .primary) == nil)
        #expect(Preferences(defaults: defaults).antigravityColabBillingDays == [extra: 10])
        prefs.setAntigravityColabBillingDay(31, for: .primary)
        #expect(prefs.antigravityColabBillingDays == [extra: 10, .primary: 31])
        prefs.setAntigravityColabBillingDay(0, for: extra)
        #expect(prefs.antigravityColabBillingDay(for: extra) == nil)
        prefs.setAntigravityColabBillingDay(32, for: .primary)
        #expect(prefs.antigravityColabBillingDay(for: .primary) == nil)
        prefs.setAntigravityColabBillingDay(5, for: .primary)
        prefs.setAntigravityColabBillingDay(nil, for: .primary)
        #expect(prefs.antigravityColabBillingDays.isEmpty)
        #expect(defaults.object(forKey: "antigravityColabBillingDays") == nil)
    }

    /// An added account reads only its own command and never falls back to `colab`, so its
    /// card can't show the main account's balance. The built-in account keeps `colab`.
    @Test func anExtraAccountUsesOnlyItsOwnColabCommand() throws {
        let resolve: ColabCLIGPUCreditsSource.ResolveExecutable = { name in "/opt/homebrew/bin/\(name)" }
        let builtIn = ColabCLIGPUCreditsSource(resolveExecutable: resolve, isBuiltIn: true)
        #expect(builtIn.resolvedInvocation()?.executable == "/opt/homebrew/bin/colab")

        let unconfigured = ColabCLIGPUCreditsSource(resolveExecutable: resolve, command: { nil }, isBuiltIn: false)
        #expect(unconfigured.resolvedInvocation() == nil)

        let named = ColabCLIGPUCreditsSource(resolveExecutable: resolve, command: { "colab-second" }, isBuiltIn: false)
        let invocation = try #require(named.resolvedInvocation())
        #expect(invocation.executable == "/opt/homebrew/bin/colab-second")
        #expect(invocation.arguments == ["--auth=oauth2", "usage"])

        let missingPath = ColabCLIGPUCreditsSource(
            resolveExecutable: resolve, command: { "/nonexistent/colab-second" }, isBuiltIn: false
        )
        #expect(missingPath.resolvedInvocation() == nil)

        let script = FileManager.default.temporaryDirectory.appendingPathComponent("colab-\(UUID().uuidString)")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }
        let path = ColabCLIGPUCreditsSource(resolveExecutable: resolve, command: { script.path }, isBuiltIn: false)
        #expect(path.resolvedInvocation()?.executable == script.path)
    }

    /// Each account's card gets the balance its own source read.
    @Test func eachAccountShowsItsOwnColabBalance() async {
        let main = await provider(.balance(AntigravityGPUCredits(balanceUnits: 2_349)), shows: true).0.fetchSnapshot()
        let extra = await provider(
            .balance(AntigravityGPUCredits(balanceUnits: 2_734.54)), shows: true,
            home: .isolated(root: "/tmp/headroom-agy/extra")
        ).0.fetchSnapshot()
        #expect(main.colabComputeUnits == 2_349)
        #expect(extra.colabComputeUnits == 2_734.54)
    }

    // MARK: - ColabCLIGPUCreditsSource.runProcess (sleep-safe uptime timeout + SIGTERM grace)

    @Test func runProcessUsesUptimeClockInsteadOfWallClock() throws {
        // Synthetic uptime clock stays frozen while the child runs for 0.3s of wall time,
        // simulating a Mac sleep/wake jump that must not prematurely kill `colab`.
        let out = ColabCLIGPUCreditsSource.runProcess(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 0.3; printf 'Current balance: 1234.50 compute units\\n'"],
            timeout: 0.1,
            termGrace: 0.5,
            maxBytes: 4_096,
            uptime: { 100.0 }
        )
        #expect(out.exitCode == 0)
        #expect(String(data: out.stdout, encoding: .utf8)?.contains("1234.50") == true)
    }

    @Test func runProcessAllowsTermGraceBeforeSigkill() throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-colab-grace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }

        // Child traps SIGTERM and takes 0.3s to finish (simulating an in-flight Keychain save).
        // With the old 0.1s SIGKILL delay this marker was never written.
        let script = """
        trap 'sleep 0.3; printf done > "$1"; exit 0' TERM
        while true; do sleep 0.05; done
        """
        let out = ColabCLIGPUCreditsSource.runProcess(
            executable: "/bin/sh",
            arguments: ["-c", script, "sh", marker.path],
            // Long enough for `sh` to install its trap under a loaded parallel run: at 0.15 s
            // the SIGTERM could land before the trap existed, and the marker was never written.
            timeout: 1.0,
            termGrace: 1.5,
            maxBytes: 4_096
        )
        #expect(out.exitCode == nil)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "done")
    }

    @Test func runProcessEscalatesToSigkillWhenChildIgnoresTerm() {
        let start = ProcessInfo.processInfo.systemUptime
        let out = ColabCLIGPUCreditsSource.runProcess(
            executable: "/bin/sh",
            arguments: ["-c", "trap '' TERM; while true; do sleep 0.05; done"],
            timeout: 0.15,
            termGrace: 0.25,
            maxBytes: 4_096
        )
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(out.exitCode == nil)
        #expect(elapsed < 3.0)
    }

    @Test func runProcessDrainsLargeStdoutAndCapsBytes() {
        // Print > 80 KB (larger than macOS's 64 KB pipe buffer) so blocking-after-exit would deadlock.
        let out = ColabCLIGPUCreditsSource.runProcess(
            executable: "/bin/sh",
            arguments: ["-c", "head -c 81920 /dev/zero | tr '\\0' 'A'"],
            timeout: 5.0,
            termGrace: 0.5,
            maxBytes: 128
        )
        #expect(out.exitCode == 0)
        #expect(out.stdout.count == 128)
        #expect(out.stdout == Data(repeating: UInt8(ascii: "A"), count: 128))
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ next: Value) { lock.lock(); defer { lock.unlock() }; value = next }
}
