import Foundation

/// Official Cursor Agent browser-login handoff. Headroom observes only the wrapper's
/// redaction-safe exit marker and never reads or copies the stored credential.
public enum CursorCLI {
    public static let executableName = "cursor-agent"
    public static let loginCommand = "cursor-agent login"
    // Match the subscription probe and use the executable Headroom actually found.
    public static func manualLoginCommand(executablePath: String) -> String {
        "env -u CURSOR_API_KEY -u CURSOR_API_ENDPOINT \(interactiveExecutable(executablePath)) login"
    }

    public static func resolveExecutable() -> String? {
        CursorUsageCLIProbe.resolveCursorPath()
    }

    struct Launch: Sendable {
        let path: String
        let hostHandoff: Bool

        init?(_ candidate: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
            guard let candidate, FileManager.default.isExecutableFile(atPath: candidate) else { return nil }
            let host = home.appendingPathComponent(".grok/bin/agent-host")
            let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
            hostHandoff = resolved.path == host.resolvingSymlinksInPath().path
            if hostHandoff {
                guard let previous = CursorCLI.previousAgent(home: home) else { return nil }
                path = previous
            } else {
                path = candidate
            }
        }
    }

    private struct SwitchRecord: Decodable {
        struct Host: Decodable { let binaryPath: String }
        struct Previous: Decodable {
            let cursorVersion: String
            let cursorAgentTarget: String
        }
        let schema: Int
        let state: String
        let provider: String
        let grokHost: Host
        let previous: Previous
    }

    // The switch file can confirm an installed Cursor version, never supply a command.
    private static func previousAgent(home: URL) -> String? {
        let record = home.appendingPathComponent(".cursor/grok-switch.json")
        guard (try? record.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let data = try? Data(contentsOf: record),
              let entry = try? JSONDecoder().decode(SwitchRecord.self, from: data),
              entry.schema == 1, entry.state == "active", entry.provider == "cursor-cli",
              entry.grokHost.binaryPath == home.appendingPathComponent(".grok/bin/agent-host").path,
              entry.previous.cursorVersion.wholeMatch(of: /[0-9]{4}\.[0-9]{2}\.[0-9]{2}-[0-9a-f]+/) != nil
        else { return nil }

        let relative = ".local/share/cursor-agent/versions/\(entry.previous.cursorVersion)/cursor-agent"
        let agent = home.appendingPathComponent(relative)
        guard entry.previous.cursorAgentTarget == agent.path,
              agent.resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().appendingPathComponent(relative).path,
              (try? agent.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              FileManager.default.isExecutableFile(atPath: agent.path)
        else { return nil }
        return agent.path
    }

    // Only interactive launches forward to Grok. Keep status, version and the user's shell untouched.
    static func interactiveExecutable(
        _ path: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let quoted = shellQuoted(path)
        guard path.hasPrefix(home.appendingPathComponent(".local/share/cursor-agent/versions").path + "/"),
              let launch = Launch(home.appendingPathComponent(".local/bin/cursor-agent").path, home: home),
              launch.hostHandoff, launch.path == path else { return quoted }
        return "env CURSOR_AGENT_HOST_HANDOFF=1 \(quoted)"
    }

    public static func loginScript(
        executablePath: String?,
        completionMarker: SetupCompletionMarker? = nil
    ) -> String {
        let introduction = """
        #!/bin/zsh
        clear
        export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
        unset CURSOR_API_KEY CURSOR_API_ENDPOINT
        echo "Headroom is opening the official Cursor Agent sign-in flow."
        echo "Complete sign-in in the browser, then return to Headroom."
        echo "Headroom never receives your password or sign-in details."
        echo
        """

        guard let executablePath else {
            return introduction + "\n" + """
            echo "Cursor Agent was not found. Install or update it, then run: \(loginCommand)"
            echo
            echo "Press any key to close this window."
            read -k 1
            exit 127
            """
        }

        let executable = shellQuoted(executablePath)
        let invocation = "\(interactiveExecutable(executablePath)) login"
        let launch = completionMarker.map {
            SetupCompletionCommand.wrap(invocation, marker: $0, mode: .standard)
        } ?? "exec \(invocation)"
        return introduction + "\n" + """
        if [[ ! -x \(executable) ]]; then
          echo "Cursor Agent moved or can’t be opened. Reopen Headroom and try again."
          echo
          echo "Press any key to close this window."
          read -k 1
          exit 127
        fi
        \(launch)
        """
    }

    /// Fallback for CLI builds that ignore `--trust` in interactive mode (current builds
    /// honour it, so the probe normally never reaches this). The user makes the decision
    /// in the official CLI; Headroom only stages the same empty workspace used by its
    /// usage probe and passes no flag here. The interactive CLI exits on `/quit` or a
    /// double Ctrl+C; a single Ctrl+C is swallowed, which is why the instructions name
    /// both.
    public static func workspaceTrustCommand(executablePath: String, workspaceDirectory: String) -> String {
        let workspace = shellQuoted(workspaceDirectory)
        return "unset CURSOR_API_KEY CURSOR_API_ENDPOINT; cd \(workspace) && \(interactiveExecutable(executablePath)) --mode ask --workspace \(workspace)"
    }

    public static func workspaceTrustScript(
        executablePath: String,
        workspaceDirectory: String,
        completionMarker: SetupCompletionMarker? = nil
    ) -> String {
        approvalScript(
            executablePath: executablePath,
            workspaceDirectory: workspaceDirectory,
            completionMarker: completionMarker,
            reason: "Headroom needs Cursor Agent to trust its empty usage workspace.",
            instruction: "Choose [a] Trust this workspace. When the prompt appears, type /quit and press Return (or press Ctrl+C twice)."
        )
    }

    public static func mcpApprovalScript(
        executablePath: String,
        workspaceDirectory: String,
        completionMarker: SetupCompletionMarker? = nil
    ) -> String {
        approvalScript(
            executablePath: executablePath,
            workspaceDirectory: workspaceDirectory,
            completionMarker: completionMarker,
            reason: "Cursor Agent wants approval for configured external tools.",
            instruction: "Review Cursor Agent’s external tools. Approve only ones you trust; then type /quit and press Return (or press Ctrl+C twice)."
        )
    }

    private static func approvalScript(
        executablePath: String,
        workspaceDirectory: String,
        completionMarker: SetupCompletionMarker?,
        reason: String,
        instruction: String
    ) -> String {
        let executable = shellQuoted(executablePath)
        let invocation = workspaceTrustCommand(
            executablePath: executablePath,
            workspaceDirectory: workspaceDirectory
        )
        let launch = completionMarker.map {
            SetupCompletionCommand.wrap(invocation, marker: $0, mode: .standard)
        } ?? invocation
        return """
        #!/bin/zsh
        clear
        export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
        unset CURSOR_API_KEY CURSOR_API_ENDPOINT
        echo "\(reason)"
        echo "\(instruction)"
        echo "Headroom will check your usage again after this window closes."
        echo
        if [[ ! -x \(executable) ]]; then
          echo "Cursor Agent moved or can’t be opened. Reopen Headroom and try again."
          exit 127
        fi
        \(launch)
        """
    }

    private static func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
