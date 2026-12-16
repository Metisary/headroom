import Foundation
import Testing
@testable import HeadroomCore

// Classification is pinned to captures of Muse Code 1.4.28 and 1.5.0 (`Fixtures/muse`, labelled
// live or synthetic in `muse-fixtures.json`). Process tests run a fake `muse` as `/bin/sh <script>`, so
// the real client and its credential are never touched.

private enum MuseFixture {
    static func data(_ name: String, _ ext: String) throws -> Data {
        try #require(optionalData(name, ext))
    }

    /// Nil for a file the fixture does not have (most have no `.stderr`).
    static func optionalData(_ name: String, _ ext: String) -> Data? {
        url(name, ext).flatMap { try? Data(contentsOf: $0) }
    }

    private static func url(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: "muse-\(name)", withExtension: ext)
    }

    static func output(_ name: String) throws -> MuseRunOutput {
        let exit = try #require(Int32(String(decoding: try data(name, "exit"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        let stderr = optionalData(name, "stderr").map { String(decoding: $0, as: UTF8.self) } ?? ""
        return MuseRunOutput(
            exitCode: exit,
            stdout: try data(name, "stdout"),
            overflowed: false,
            timedOut: false,
            printedSignedOutLine: MuseUsageClassifier.isSignedOutStderr(Data(stderr.utf8))
        )
    }
}

private func output(exit: Int32?, _ text: String, signedOutLine: Bool = false) -> MuseRunOutput {
    MuseRunOutput(exitCode: exit, stdout: Data(text.utf8), overflowed: false, timedOut: false,
                  printedSignedOutLine: signedOutLine)
}

struct MuseUsageClassifierTests {
    @Test func liveEmptyReplyIsNoUsageReported() throws {
        #expect(MuseUsageClassifier.classifyUsage(try MuseFixture.output("usage-no-usage")) == .noUsageReported)
    }

    @Test func liveSignedOutLineIsSignedOut() throws {
        #expect(MuseUsageClassifier.classifyUsage(try MuseFixture.output("usage-signed-out")) == .failed(.signedOut))
    }

    @Test func livePopulatedReplyReadsBothWindows() throws {
        let capture = MuseUsageClassifier.classifyUsage(try MuseFixture.output("usage-populated-live"))
        #expect(capture == .allowance(MuseAllowance(
            session: MuseAllowanceWindow(usedPercent: 0, resetsAt: Date(timeIntervalSince1970: 1_797_402_969)),
            sessionDurationMinutes: 300,
            weekly: MuseAllowanceWindow(usedPercent: 0, resetsAt: Date(timeIntervalSince1970: 1_797_811_200)),
            observedAt: Date(timeIntervalSince1970: 1_797_393_626.025)
        )))
    }

    @Test func syntheticPopulatedReplyReadsBothWindows() throws {
        let capture = MuseUsageClassifier.classifyUsage(try MuseFixture.output("usage-populated-synthetic"))
        #expect(capture == .allowance(MuseAllowance(
            session: MuseAllowanceWindow(usedPercent: 42, resetsAt: Date(timeIntervalSince1970: 1_797_224_400)),
            sessionDurationMinutes: 300,
            weekly: MuseAllowanceWindow(usedPercent: 61, resetsAt: Date(timeIntervalSince1970: 1_797_724_800)),
            observedAt: Date(timeIntervalSince1970: 1_797_206_400)
        )))
    }

    @Test func liveVersionPassesTheFloor() throws {
        #expect(MuseUsageClassifier.classifyVersion(try MuseFixture.output("version-live")) == nil)
        #expect(MuseVersion(versionOutput: "Muse Code 1.4.28 (1.4.28-R10562.1)") == MuseCLIUsageSource.minimumVersion)
    }

    @Test func olderOrUnreadableVersionIsRefused() {
        #expect(MuseUsageClassifier.classifyVersion(output(exit: 0, "Muse Code 1.4.27 (x)")) == .updateRequired)
        #expect(MuseUsageClassifier.classifyVersion(output(exit: 0, "warning\nMuse Code 1.4.28")) == .transient(.unreadableVersion))
        #expect(MuseUsageClassifier.classifyVersion(output(exit: 1, "Muse Code 1.4.28")) == .transient(.unreadableVersion))
        #expect(MuseUsageClassifier.classifyVersion(nil) == .transient(.unreadableVersion))
    }

    @Test func emptyReplyReasonsAreTransientUntilSeenLive() {
        func empty(_ reason: String) -> MuseRunOutput {
            output(exit: 0, #"{"allowance":null,"reason":"\#(reason)","schemaVersion":1}"#)
        }
        #expect(MuseUsageClassifier.classifyUsage(empty("no_allowance")) == .failed(.transient(.noAllowance)))
        #expect(MuseUsageClassifier.classifyUsage(empty("api_key")) == .failed(.transient(.apiKey)))
        #expect(MuseUsageClassifier.classifyUsage(empty("something_new")) == .failed(.transient(.unrecognizedReason)))
        // A failing exit never yields numbers, but its reason still names the empty reply.
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 1, #"{"allowance":null,"reason":"api_key","schemaVersion":1}"#))
            == .failed(.transient(.apiKey)))
    }

    @Test func unknownShapesAreDecodeFailures() {
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 0, "not json")) == .failed(.formatChanged(.usageOutput)))
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 0, #"{"allowance":null,"schemaVersion":2}"#))
            == .failed(.formatChanged(.schemaVersion)))
        let negative = #"{"allowance":{"window":{"usedPercent":-1,"windowDurationMins":300,"resetsAtMs":1},"weekly":{"usedPercent":1,"resetsAtMs":1}},"schemaVersion":1}"#
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 0, negative)) == .failed(.formatChanged(.usageValues)))
        #expect(MuseCaptureFailure.formatChanged(.usageOutput).failureReason == .decode("Couldn’t read Muse usage response"))
        #expect(!MuseCaptureFailure.formatChanged(.usageOutput).failureReason.isPermanent)
    }

    @Test func overQuotaIsKept() {
        let over = #"{"allowance":{"window":{"usedPercent":130,"windowDurationMins":300,"resetsAtMs":1},"weekly":{"usedPercent":100,"resetsAtMs":1}},"schemaVersion":1}"#
        guard case .allowance(let allowance) = MuseUsageClassifier.classifyUsage(output(exit: 0, over)) else {
            Issue.record("over-quota reply did not read")
            return
        }
        #expect(allowance.session.usedPercent == 130)
    }

    @Test func otherExitsAndDeadlinesAreTransient() {
        // The signed-out line only counts with empty stdout on exit 1.
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 1, "x", signedOutLine: true)) == .failed(.transient(.clientFailed)))
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 1, "")) == .failed(.transient(.clientFailed)))
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 2, "", signedOutLine: true)) == .failed(.transient(.unexpectedExit)))
        let late = MuseRunOutput(exitCode: nil, stdout: Data(), overflowed: false, timedOut: true)
        #expect(MuseUsageClassifier.classifyUsage(late) == .failed(.transient(.deadline)))
        let huge = MuseRunOutput(exitCode: 0, stdout: Data(), overflowed: true, timedOut: false)
        #expect(MuseUsageClassifier.classifyUsage(huge) == .failed(.formatChanged(.outputTooLarge)))
    }

    @Test func aFailingExitIsNeverNoReadingYet() {
        let empty = #"{"allowance":null,"reason":"server_sent_no_usage","schemaVersion":1}"#
        #expect(MuseUsageClassifier.classifyUsage(output(exit: 1, empty)) == .failed(.transient(.clientFailed)))
    }

    @Test func onlyTheWholeSignedOutLineIsASignOut() {
        let line = "muse usage: not logged in: run `muse login` first"
        #expect(MuseUsageClassifier.isSignedOutStderr(Data("\(line)\n".utf8)))
        #expect(MuseUsageClassifier.isSignedOutStderr(Data("warning: x\n\(line)\n".utf8)))
        #expect(!MuseUsageClassifier.isSignedOutStderr(Data("error: server said \"\(line)\"\n".utf8)))
        #expect(!MuseUsageClassifier.isSignedOutStderr(Data("not logged in: run `muse login` first\n".utf8)))
    }

    @Test func absurdButFiniteValuesAreAFormatChangeNotACrash() {
        func reply(duration: String, resetsAtMs: String) -> MuseRunOutput {
            output(exit: 0, #"{"allowance":{"observedAtMs":1797206400000,"tier":"t","window":{"usedPercent":1,"windowDurationMins":"# + duration + #","resetsAtMs":"# + resetsAtMs + #"},"weekly":{"usedPercent":1,"resetsAtMs":1797724800000}},"schemaVersion":1}"#)
        }
        #expect(MuseUsageClassifier.classifyUsage(reply(duration: "1e300", resetsAtMs: "1797224400000")) == .failed(.formatChanged(.usageValues)))
        #expect(MuseUsageClassifier.classifyUsage(reply(duration: "300", resetsAtMs: "1e300")) == .failed(.formatChanged(.usageValues)))
        #expect(MuseUsageClassifier.classifyUsage(reply(duration: "300", resetsAtMs: "-5")) == .failed(.formatChanged(.usageValues)))
    }

    @Test func onlyAMissingDurationIsTheFiveHourWindow() {
        func reply(_ duration: String) -> MuseCapture {
            MuseUsageClassifier.classifyUsage(output(exit: 0, #"{"allowance":{"window":{"usedPercent":7,"# + duration
                + #""resetsAtMs":1797402969000},"weekly":{"usedPercent":3,"resetsAtMs":1797811200000}},"schemaVersion":1}"#))
        }
        func minutes(_ capture: MuseCapture) -> Int? {
            if case .allowance(let allowance) = capture { allowance.sessionDurationMinutes } else { nil }
        }
        #expect(minutes(reply("")) == 300)
        #expect(minutes(reply(#""windowDurationMins":180,"#)) == 180)
        #expect(reply(#""windowDurationMins":0,"#) == .failed(.formatChanged(.usageValues)))
    }

    @Test func permanentStatesAreExactlyTheSetupOnes() {
        #expect(MuseCaptureFailure.signedOut.failureReason.isPermanent)
        #expect(MuseCaptureFailure.cliMissing.failureReason.isPermanent)
        #expect(MuseCaptureFailure.updateRequired.failureReason.isPermanent)
        #expect(!MuseCaptureFailure.transient(.deadline).failureReason.isPermanent)
    }
}

struct MuseCommandTests {
    @Test func commandSetIsClosed() {
        #expect(MuseCommand.allCases.map(\.arguments) == [["--version"], ["usage", "--json"]])
    }

    @Test func environmentClearsKeysAndSetsReadFlags() {
        let env = MuseCLI.environment(
            inherited: ["XDG_CONFIG_HOME": "/elsewhere", "META_API_KEY": "k", "MUSE_AUTH_PATH": "/x", "MUSE_CHANNEL": "beta", "HOME": "/h", "PATH": "/old"],
            loginPath: "/login"
        )
        #expect(env == ["HOME": "/h", "PATH": "/login", "MUSE_NO_AUTO_UPDATE": "1", "MUSE_LOGIN": "0"])
    }

    @Test func signInScriptRunsOnlyLoginAndEndsWithItsStatus() {
        let script = MuseCLI.loginScript(executablePath: "/bin/muse")
        #expect(script.contains("'/bin/muse' login"))
        #expect(!script.contains("logout"))
        #expect(!script.contains("MUSE_LOGIN"))
        #expect(script.contains("unset META_API_KEY XDG_CONFIG_HOME"))
        #expect(script.contains("( exit $headroom_signin_status )"))
        let reset = MuseCLI.loginScript(executablePath: "/bin/muse", purpose: .reset)
        #expect(reset.contains("'/bin/muse' logout\necho\n'/bin/muse' login"))
    }
}

// MARK: - Process

private struct FakeMuse {
    static let body = """
    dir="$FAKE_MUSE_DIR"
    printf '%s\\n' "$*" >> "$dir/argv.log"
    case "$*" in
      "--version") name=version ;;
      "usage --json") name=usage ;;
      *) name=unknown ;;
    esac
    env > "$dir/$name.env"
    if [ -f "$dir/$name.stdout" ]; then cat "$dir/$name.stdout"; fi
    if [ -f "$dir/$name.stderr" ]; then cat "$dir/$name.stderr" >&2; fi
    if [ -f "$dir/$name.exit" ]; then exit "$(cat "$dir/$name.exit")"; fi
    exit 0
    """

    let directory: URL
    let script: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-muse-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("muse")
        try Data(("#!/bin/sh\n" + Self.body + "\n").utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try set("version", fixture: "version-live")
    }

    func set(_ command: String, fixture name: String) throws {
        for ext in ["stdout", "exit", "stderr"] {
            if let data = MuseFixture.optionalData(name, ext) {
                try data.write(to: directory.appendingPathComponent("\(command).\(ext)"))
            }
        }
    }

    func source(inherited: [String: String] = [:]) -> MuseCLIUsageSource {
        let script = script.path
        let dir = directory.path
        return MuseCLIUsageSource(
            resolveExecutable: { script },
            resolveLoginPath: { "/usr/bin:/bin" },
            inheritedEnvironment: { inherited.merging(["FAKE_MUSE_DIR": dir]) { $1 } },
            workingDirectory: directory.appendingPathComponent("MuseProbe").path,
            deadline: 10,
            versionDeadline: 5,
            interpreter: "/bin/sh"
        )
    }

    var argv: [String] {
        ((try? String(contentsOf: directory.appendingPathComponent("argv.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func environment(_ command: String) -> String {
        (try? String(contentsOf: directory.appendingPathComponent("\(command).env"), encoding: .utf8)) ?? ""
    }
}

@Suite(.serialized)
struct MuseCLIUsageSourceProcessTests {
    @Test func emptyReplyRunsOnlyVersionAndUsageWithAScrubbedEnvironment() async throws {
        let fake = try FakeMuse()
        try fake.set("usage", fixture: "usage-no-usage")
        let capture = await fake.source(inherited: ["META_API_KEY": "k", "MUSE_AUTH_PATH": "/x"]).capture()
        #expect(capture == .noUsageReported)
        #expect(fake.argv == ["--version", "usage --json"])
        let env = fake.environment("usage")
        #expect(!env.contains("META_API_KEY"))
        #expect(!env.contains("MUSE_AUTH_PATH"))
        #expect(env.contains("MUSE_NO_AUTO_UPDATE=1"))
        #expect(env.contains("MUSE_LOGIN=0"))
    }

    @Test func signedOutStderrLineIsSeen() async throws {
        let fake = try FakeMuse()
        try fake.set("usage", fixture: "usage-signed-out")
        #expect(await fake.source().capture() == .failed(.signedOut))
    }

    @Test func belowTheFloorUsageNeverRuns() async throws {
        let fake = try FakeMuse()
        try Data("Muse Code 1.4.12 (x)\n".utf8).write(to: fake.directory.appendingPathComponent("version.stdout"))
        try fake.set("usage", fixture: "usage-no-usage")
        #expect(await fake.source().capture() == .failed(.updateRequired))
        #expect(fake.argv == ["--version"])
    }

    @Test func everyReadChecksTheVersionFirst() async throws {
        // The launcher picks its binary from a version file, so a passing version is never reused.
        let fake = try FakeMuse()
        try fake.set("usage", fixture: "usage-no-usage")
        let source = fake.source()
        _ = await source.capture()
        _ = await source.capture()
        #expect(fake.argv == ["--version", "usage --json", "--version", "usage --json"])
    }

    @Test func missingCLIIsReported() async {
        let source = MuseCLIUsageSource(
            resolveExecutable: { nil }, resolveLoginPath: { "/usr/bin" }, inheritedEnvironment: { [:] },
            workingDirectory: FileManager.default.temporaryDirectory.path, deadline: 1, versionDeadline: 1,
            interpreter: nil
        )
        #expect(await source.capture() == .failed(.cliMissing))
    }
}
