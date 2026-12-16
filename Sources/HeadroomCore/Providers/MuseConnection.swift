import Foundation

/// Meta's official Muse Code CLI: where to find it, and the one environment rule every read
/// and the Terminal sign-in share. Headroom never reads Muse's credential file and never runs
/// `exec` or a prompt; sign-in is `muse login` in Terminal, observed only through the wrapper's
/// redaction-safe exit marker.
public enum MuseCLI {
    public static let executableName = "muse"
    public static let loginCommand = "muse login"
    public static let installationURL = URL(string: "https://dev.meta.ai/docs/muse-code")!

    /// `META_API_KEY` overrides the account login (pay-as-you-go, reason `api_key`), and every
    /// inherited `MUSE_*` can move the credential (`MUSE_AUTH_PATH`) or the update channel.
    /// `XDG_CONFIG_HOME` also moves the credential, and Headroom's value and Terminal's can
    /// differ, so reads, sign-in and reset all use the `HOME` default.
    public static let clearedVariables = ["META_API_KEY", "XDG_CONFIG_HOME"]
    public static let clearedVariablePrefix = "MUSE_"

    /// The launcher self-updates up to hourly unless told not to, and on an auth denial it may
    /// start a browser device-code login unless `MUSE_LOGIN=0`.
    public static let readVariables = [
        "MUSE_NO_AUTO_UPDATE": "1",
        "MUSE_LOGIN": "0",
    ]

    static let loginArguments = ["login"]
    static let logoutArguments = ["logout"]

    public static func resolveExecutable() -> String? {
        CLIExecutableResolver.resolve(named: executableName, fallbackPaths: fallbackPaths)
    }

    /// The launcher installs to `~/.local/bin`; a Finder launch has a bare PATH.
    static var fallbackPaths: [String] {
        [
            "\(NSHomeDirectory())/.local/bin/muse",
            "/opt/homebrew/bin/muse",
            "/usr/local/bin/muse",
        ]
    }

    /// The inherited environment with `META_API_KEY` and every `MUSE_*` removed, then only the
    /// two read flags and the login-shell PATH set.
    public static func environment(inherited: [String: String], loginPath: String) -> [String: String] {
        var result = inherited.filter { key, _ in
            !key.hasPrefix(clearedVariablePrefix) && !clearedVariables.contains(key)
        }
        readVariables.forEach { result[$0.key] = $0.value }
        result["PATH"] = loginPath
        return result
    }

    /// A Headroom-owned folder outside any repo.
    public static var defaultWorkingDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Headroom/MuseProbe", isDirectory: true)
    }

    /// The clipboard fallback (Terminal refused the script).
    public static func manualLoginCommand(executablePath: String, purpose: SetupHandoffPurpose = .setup) -> String {
        let executable = shellQuoted(executablePath)
        let login = ([executable] + loginArguments).joined(separator: " ")
        let commands = purpose == .reset
            ? "\(([executable] + logoutArguments).joined(separator: " ")); \(login)"
            : login
        return "zsh -c \(shellQuoted("(\(signInEnvironmentLines.joined(separator: "; ")); \(commands))"))"
    }

    /// The Terminal script. It ends with the login's own status, because
    /// `SetupCompletionCommand.wrap` records the last command's status.
    public static func loginScript(
        executablePath: String?,
        purpose: SetupHandoffPurpose = .setup,
        completionMarker: SetupCompletionMarker? = nil
    ) -> String {
        let introduction = (
            [
                "#!/bin/zsh",
                "clear",
                "export PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH\"",
            ]
            + signInEnvironmentLines
            + [
                "echo \"Headroom is opening the official Muse Code sign-in.\"",
                "echo \"Sign in with your Meta account in the browser, then return to Headroom.\"",
                "echo \"Headroom never receives your password or sign-in details.\"",
                "echo",
            ]
        ).joined(separator: "\n")

        guard let executablePath else {
            return introduction + "\n" + """
            echo "Muse Code was not found. Install it from \(installationURL.absoluteString)"
            echo "then run: \(loginCommand)"
            echo
            echo "Press any key to close this window."
            read -k 1
            exit 127
            """
        }

        let executable = shellQuoted(executablePath)
        let invocation = signInInvocation(executable: executable, purpose: purpose)
        let launch = completionMarker.map {
            SetupCompletionCommand.wrap(invocation, marker: $0, mode: .standard)
        } ?? invocation
        return introduction + "\n" + """
        if [[ ! -x \(executable) ]]; then
          echo "Muse Code moved or can’t be opened. Reopen Headroom and try again."
          echo
          echo "Press any key to close this window."
          read -k 1
          exit 127
        fi
        \(launch)
        """
    }

    /// The sign-in keeps the read's clearing rule but not `MUSE_LOGIN=0`, which would stop the
    /// login it asks for. `(k)parameters[(I)…]` is zsh: every parameter whose name matches.
    static var signInEnvironmentLines: [String] {
        [
            "for name in ${(k)parameters[(I)\(clearedVariablePrefix)*]}; do unset \"$name\"; done",
            "unset \(clearedVariables.joined(separator: " "))",
            "export MUSE_NO_AUTO_UPDATE=1",
        ]
    }

    /// A reset's logout status is ignored (nothing to sign out of is not a failure), and the
    /// login always runs.
    private static func signInInvocation(executable: String, purpose: SetupHandoffPurpose) -> String {
        let login = ([executable] + loginArguments).joined(separator: " ")
        let logout = purpose == .reset
            ? ([executable] + logoutArguments).joined(separator: " ") + "\necho\n"
            : ""
        return """
        typeset headroom_signin_status=0
        \(logout)\(login)
        headroom_signin_status=$?
        if (( headroom_signin_status == 0 )); then
          echo "Sign-in finished. Headroom is checking your Muse account."
        else
          echo "Sign-in didn’t finish. Return to Headroom to try again."
        fi
        ( exit $headroom_signin_status )
        """
    }

    static func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
