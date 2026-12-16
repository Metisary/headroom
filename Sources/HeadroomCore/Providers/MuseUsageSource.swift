import Foundation

// MARK: - Capture

/// One allowance window as `muse usage --json` reported it. `usedPercent` can pass 100: the
/// CLI's wire schema allows it and Headroom keeps it as over quota.
public struct MuseAllowanceWindow: Sendable, Equatable {
    public let usedPercent: Double
    public let resetsAt: Date

    public init(usedPercent: Double, resetsAt: Date) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

/// The populated `allowance` member. The reply is close to `SubscriptionUsage` in the CLI's
/// exported wire schema, but names its time `asOfMs` and leaves out the session's length.
/// The tier is an id, not a display name, so it is not decoded.
public struct MuseAllowance: Sendable, Equatable {
    public let session: MuseAllowanceWindow
    public let sessionDurationMinutes: Int
    public let weekly: MuseAllowanceWindow
    /// When the CLI asked Meta's server for the reading. Printed by `--probe-muse` only: a live
    /// window carries no anchor, so an idle account's old reading never ages the footer.
    public let observedAt: Date?

    public init(session: MuseAllowanceWindow, sessionDurationMinutes: Int, weekly: MuseAllowanceWindow, observedAt: Date?) {
        self.session = session
        self.sessionDurationMinutes = sessionDurationMinutes
        self.weekly = weekly
        self.observedAt = observedAt
    }
}

/// Where a format-changed result came from. Logged by stage only: never the output.
public enum MuseFormatStage: String, Sendable, Equatable {
    /// Stdout that is not the expected JSON envelope.
    case usageOutput
    /// An envelope whose `schemaVersion` this build does not know.
    case schemaVersion
    /// A populated allowance with a non-finite, negative or missing value.
    case usageValues
    case outputTooLarge
}

public enum MuseTransientCause: String, Sendable, Equatable {
    case spawnFailed
    case unreadableVersion
    case deadline
    case unexpectedExit
    /// A nonzero exit that is not the signed-out line.
    case clientFailed
    /// `reason: no_allowance`. Not yet seen live, so it is not read as "no subscription".
    case noAllowance
    /// `reason: api_key`: an API key, not the account login, answered.
    case apiKey
    /// An empty allowance with a reason this build does not know.
    case unrecognizedReason
}

public enum MuseCaptureFailure: Sendable, Equatable {
    case cliMissing
    case updateRequired
    case signedOut
    case formatChanged(MuseFormatStage)
    case transient(MuseTransientCause)

    /// An unknown shape backs off like any decode failure. It is not a sticky stop: `usage`
    /// runs no model turn, so retrying it spends nothing.
    public var failureReason: FailureReason {
        switch self {
        case .cliMissing: .providerSetup(.museCLIMissing)
        case .updateRequired: .providerSetup(.museUpdateRequired)
        case .signedOut: .providerSetup(.museSignedOut)
        case .formatChanged: .decode("Couldn’t read Muse usage response")
        case .transient: .providerSetup(.museTransientCapture)
        }
    }
}

/// What one usage read found: the windows, an empty reply, or a typed failure. No tier,
/// account, hint text or raw output.
public enum MuseCapture: Sendable, Equatable {
    case allowance(MuseAllowance)
    /// `reason: server_sent_no_usage`. Signed in, but Meta's server sent no numbers, which
    /// also happens while the subscription is exhausted, so it is never 0% used.
    case noUsageReported
    case failed(MuseCaptureFailure)
}

public protocol MuseUsageSource: Sendable {
    func capture() async -> MuseCapture
}

// MARK: - Commands

/// The closed set of client invocations. Never `exec`, `login`, `logout` or a prompt.
enum MuseCommand: CaseIterable, Sendable {
    case version
    case usage

    var arguments: [String] {
        switch self {
        case .version: ["--version"]
        case .usage: ["usage", "--json"]
        }
    }

    var sizeCap: Int {
        switch self {
        case .version: 4_096
        case .usage: 64 * 1_024
        }
    }
}

struct MuseRunOutput: Sendable, Equatable {
    var exitCode: Int32?
    var stdout: Data
    var overflowed: Bool
    var timedOut: Bool
    /// Stderr carried the verified signed-out line. Stderr itself is never kept.
    var printedSignedOutLine: Bool = false
}

// MARK: - Classification

enum MuseUsageClassifier {
    /// Verified on 1.4.28 with an empty config home and no TTY: exit 1, empty stdout, and
    /// "muse usage: not logged in: run `muse login` first" on stderr.
    static let signedOutLine = "not logged in: run `muse login` first"
    static let signedOutStderrLine = "muse usage: \(signedOutLine)"
    /// Stderr is held only up to this cap, only to match the one pinned line, then dropped.
    static let stderrCap = 4_096

    /// True only when a whole stderr line is the pinned signed-out line, so an error that
    /// quotes the phrase is not read as a sign-out.
    static func isSignedOutStderr(_ data: Data) -> Bool {
        !(data.count > stderrCap) && String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .contains { $0.trimmingCharacters(in: .whitespaces) == signedOutStderrLine }
    }
    static let supportedSchemaVersion = 1
    static let noUsageReason = "server_sent_no_usage"
    static let noAllowanceReason = "no_allowance"
    static let apiKeyReason = "api_key"

    static func classifyVersion(_ output: MuseRunOutput?) -> MuseCaptureFailure? {
        guard let output, output.exitCode == 0, !output.overflowed,
              let version = MuseVersion(versionOutput: String(decoding: output.stdout, as: UTF8.self))
        else { return .transient(.unreadableVersion) }
        return version < MuseCLIUsageSource.minimumVersion ? .updateRequired : nil
    }

    static func classifyUsage(_ output: MuseRunOutput) -> MuseCapture {
        if output.overflowed { return .failed(.formatChanged(.outputTooLarge)) }
        if output.timedOut { return .failed(.transient(.deadline)) }
        switch output.exitCode {
        case 0:
            guard let envelope = try? JSONDecoder().decode(MuseUsageEnvelopeDTO.self, from: output.stdout) else {
                return .failed(.formatChanged(.usageOutput))
            }
            return classify(envelope)
        case 1:
            if output.printedSignedOutLine, isBlank(output.stdout) { return .failed(.signedOut) }
            // A failing exit never yields a reading, not even "No reading yet", but a failing
            // empty reply's reason still names it.
            if let envelope = try? JSONDecoder().decode(MuseUsageEnvelopeDTO.self, from: output.stdout),
               envelope.schemaVersion == supportedSchemaVersion, envelope.allowance == nil,
               envelope.reason != noUsageReason {
                return classifyEmpty(reason: envelope.reason)
            }
            return .failed(.transient(.clientFailed))
        default:
            return .failed(.transient(.unexpectedExit))
        }
    }

    private static func classify(_ envelope: MuseUsageEnvelopeDTO) -> MuseCapture {
        guard envelope.schemaVersion == supportedSchemaVersion else {
            return .failed(.formatChanged(.schemaVersion))
        }
        guard let allowance = envelope.allowance else { return classifyEmpty(reason: envelope.reason) }
        guard let parsed = allowance.allowance else { return .failed(.formatChanged(.usageValues)) }
        return .allowance(parsed)
    }

    private static func classifyEmpty(reason: String?) -> MuseCapture {
        switch reason {
        case noUsageReason: .noUsageReported
        case noAllowanceReason: .failed(.transient(.noAllowance))
        case apiKeyReason: .failed(.transient(.apiKey))
        default: .failed(.transient(.unrecognizedReason))
        }
    }

    private static func isBlank(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).allSatisfy(\.isWhitespace)
    }
}

struct MuseUsageEnvelopeDTO: Decodable {
    let schemaVersion: Int
    let allowance: MuseAllowanceDTO?
    let reason: String?
}

struct MuseAllowanceDTO: Decodable {
    struct Window: Decodable {
        let usedPercent: Double
        let windowDurationMins: Double?
        let resetsAtMs: Double
    }

    /// The live reply's time (1.5.0). `observedAtMs` is the wire schema's name for it.
    let asOfMs: Double?
    let observedAtMs: Double?
    let window: Window
    let weekly: Window

    /// Bounds that keep `Int` conversion and the countdown formatter from trapping on a
    /// finite but absurd value: a year of minutes, and resets before the year 2286.
    static let maximumDurationMinutes: Double = 366 * 24 * 60
    static let maximumResetsAtMs: Double = 1e13
    /// `muse usage --json` prints no session length (1.5.0). The CLI's wire schema calls this
    /// window "the provider's 5-hour-class block", so a missing length is five hours.
    static let defaultDurationMinutes: Double = 300

    /// Nil when a value the windows need is not finite, is negative or out of bounds, or the
    /// session window names a duration that is not a positive whole number of minutes.
    var allowance: MuseAllowance? {
        let duration = window.windowDurationMins ?? Self.defaultDurationMinutes
        guard duration.isFinite, duration > 0,
              duration == duration.rounded(), !(duration > Self.maximumDurationMinutes),
              let session = Self.parse(window), let weekly = Self.parse(weekly)
        else { return nil }
        let observedAt = (asOfMs ?? observedAtMs).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1_000) : nil }
        return MuseAllowance(session: session, sessionDurationMinutes: Int(duration), weekly: weekly, observedAt: observedAt)
    }

    private static func parse(_ window: Window) -> MuseAllowanceWindow? {
        guard window.usedPercent.isFinite, window.usedPercent >= 0,
              window.resetsAtMs > 0, window.resetsAtMs < Self.maximumResetsAtMs
        else { return nil }
        return MuseAllowanceWindow(
            usedPercent: window.usedPercent,
            resetsAt: Date(timeIntervalSince1970: window.resetsAtMs / 1_000)
        )
    }
}

// MARK: - Source

/// Runs the official client's `muse usage --json` and returns a typed capture. One instance
/// serves the one Muse account, on its own serial lane.
public actor MuseCLIUsageSource: MuseUsageSource {
    /// Generous, so a token refresh inside the launcher is never killed mid-write. Past this
    /// the process group is terminated.
    public static let defaultDeadline: TimeInterval = 50
    public static let defaultVersionDeadline: TimeInterval = 10
    /// The oldest version whose JSON reply has been observed; 1.5.0 is the other. `usage` arrived
    /// in 1.4.13; the versions before this one are unverified.
    public static let minimumVersion = MuseVersion(major: 1, minor: 4, patch: 28)

    private let resolveExecutable: @Sendable () -> String?
    private let resolveLoginPath: @Sendable () -> String
    private let inheritedEnvironment: @Sendable () -> [String: String]
    private let workingDirectory: String
    private let deadline: TimeInterval
    private let versionDeadline: TimeInterval
    /// Tests only: spawn `interpreter <executable> …` so fake CLIs run as `/bin/sh <script>`.
    private let interpreter: String?

    private var resolved: (executable: String, loginPath: String)?

    public init(
        resolveExecutable: @escaping @Sendable () -> String? = { MuseCLI.resolveExecutable() },
        resolveLoginPath: @escaping @Sendable () -> String = {
            CLIExecutableResolver.resolveLoginPath(
                fallback: "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            )
        },
        inheritedEnvironment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
        workingDirectory: String = MuseCLI.defaultWorkingDirectory.path,
        deadline: TimeInterval = MuseCLIUsageSource.defaultDeadline,
        versionDeadline: TimeInterval = MuseCLIUsageSource.defaultVersionDeadline
    ) {
        self.init(
            resolveExecutable: resolveExecutable,
            resolveLoginPath: resolveLoginPath,
            inheritedEnvironment: inheritedEnvironment,
            workingDirectory: workingDirectory,
            deadline: deadline,
            versionDeadline: versionDeadline,
            interpreter: nil
        )
    }

    init(
        resolveExecutable: @escaping @Sendable () -> String?,
        resolveLoginPath: @escaping @Sendable () -> String,
        inheritedEnvironment: @escaping @Sendable () -> [String: String],
        workingDirectory: String,
        deadline: TimeInterval,
        versionDeadline: TimeInterval,
        interpreter: String?
    ) {
        self.resolveExecutable = resolveExecutable
        self.resolveLoginPath = resolveLoginPath
        self.inheritedEnvironment = inheritedEnvironment
        self.workingDirectory = workingDirectory
        self.deadline = deadline
        self.versionDeadline = versionDeadline
        self.interpreter = interpreter
    }

    public func capture() async -> MuseCapture {
        guard let (executable, loginPath) = await resolvedExecutable() else { return .failed(.cliMissing) }
        let environment = MuseCLI.environment(inherited: inheritedEnvironment(), loginPath: loginPath)
        try? FileManager.default.createDirectory(atPath: workingDirectory, withIntermediateDirectories: true)

        // Below the floor the read is refused before `usage` runs. Every read asks: the launcher
        // picks its binary from a version file, so its own path and date prove nothing.
        let version = await run(.version, executable: executable, environment: environment)
        if let failure = MuseUsageClassifier.classifyVersion(version) { return .failed(failure) }

        guard let usage = await run(.usage, executable: executable, environment: environment) else {
            return .failed(.transient(.spawnFailed))
        }
        return MuseUsageClassifier.classifyUsage(usage)
    }

    /// A routine poll reuses the last path; a user request or a path that is no longer
    /// executable searches again. A missing CLI is never cached.
    private func resolvedExecutable() async -> (String, String)? {
        if let resolved, !UserRequestedProbeContext.isUserRequested,
           FileManager.default.isExecutableFile(atPath: resolved.executable) {
            return resolved
        }
        resolved = nil
        let resolveExecutable = resolveExecutable
        let resolveLoginPath = resolveLoginPath
        let found: ResolvedLaunch? = await CLIProcessThread.run {
            guard let path = resolveExecutable(), FileManager.default.isExecutableFile(atPath: path) else {
                return nil
            }
            return ResolvedLaunch(executable: path, loginPath: resolveLoginPath())
        }
        guard let found else { return nil }
        resolved = (found.executable, found.loginPath)
        return (found.executable, found.loginPath)
    }

    private struct ResolvedLaunch: Sendable {
        let executable: String
        let loginPath: String
    }

    private func run(_ command: MuseCommand, executable: String, environment: [String: String]) async -> MuseRunOutput? {
        let interpreter = interpreter
        let workingDirectory = workingDirectory
        let deadline = command == .version ? versionDeadline : deadline
        return await CLIProcessThread.run {
            MuseProcessRunner.run(
                command,
                executable: executable,
                interpreter: interpreter,
                environment: environment,
                workingDirectory: workingDirectory,
                deadline: deadline
            )
        }
    }
}

/// One spawn through `StdioChildProcess`: its own session, stdin from `/dev/null`, a size cap,
/// a whole-group terminate, and stderr watched only for the fixed signed-out line.
enum MuseProcessRunner {
    static func run(
        _ command: MuseCommand,
        executable: String,
        interpreter: String?,
        environment: [String: String],
        workingDirectory: String,
        deadline: TimeInterval
    ) -> MuseRunOutput? {
        let launchPath = interpreter ?? executable
        let arguments = (interpreter.map { [$0, executable] } ?? [executable]) + command.arguments
        guard let process = StdioChildProcess.spawn(
            path: launchPath,
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            stdin: .nullDevice,
            stderr: .watch
        ) else { return nil }
        defer { process.terminate() }

        let end = Date().addingTimeInterval(deadline)
        var output = Data()
        var chunk = Data()
        var overflowed = false
        var errorOpen = true
        var errorText = Data()
        while Date() < end, process.readOutput(
            into: &chunk,
            errorOpen: &errorOpen,
            deadline: end,
            onError: { error in
                if !(errorText.count > MuseUsageClassifier.stderrCap) { errorText.append(error) }
            }
        ) {
            if !overflowed {
                output.append(chunk)
                if output.count > command.sizeCap {
                    overflowed = true
                    output = Data()
                }
            }
            chunk.removeAll(keepingCapacity: true)
        }
        let exitCode = process.exitCode(within: max(0, end.timeIntervalSinceNow))
        return MuseRunOutput(
            exitCode: exitCode,
            stdout: output,
            overflowed: overflowed,
            timedOut: exitCode == nil && !(Date() < end),
            printedSignedOutLine: MuseUsageClassifier.isSignedOutStderr(errorText)
        )
    }
}

/// `muse --version` prints `Muse Code 1.4.28 (1.4.28-R10562.1)`.
public struct MuseVersion: Sendable, Equatable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Anchored at the start of the trimmed output, so a warning printed first is unreadable
    /// rather than guessed past.
    public init?(versionOutput: String) {
        let text = versionOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.firstMatch(of: /^(?:Muse Code )?v?(\d+)\.(\d+)\.(\d+)/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3)
        else { return nil }
        self.init(major: major, minor: minor, patch: patch)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
