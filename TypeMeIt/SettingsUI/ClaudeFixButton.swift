import AppKit
import SwiftUI

/// The check's one button, in settings and on the hooks page: the fix for
/// what stops Claude Code, else a check. Coming back to the app after
/// installing or logging in checks again.
struct ClaudeFixButton: View {
    @State private var check = ClaudeCheck.shared

    var body: some View {
        Group {
            if let rollback = check.rollback {
                Button("use \(rollback)") { check.rollBack(to: rollback) }.buttonStyle(SquareButtonStyle(kind: .primary))
            } else {
                switch check.blocker {
                case .notInstalled:
                    Button("install") { NSWorkspace.shared.open(ClaudeRun.installPage) }.buttonStyle(SquareButtonStyle(kind: .primary))
                case .storeBuild:
                    Button("download") { NSWorkspace.shared.open(Fixed.websiteURL) }.buttonStyle(SquareButtonStyle(kind: .primary))
                case .loggedOut:
                    Button("log in", action: Self.openLogin).buttonStyle(SquareButtonStyle(kind: .primary))
                default:
                    Button(failed ? "check again" : "check") { check.run() }
                        .buttonStyle(SquareButtonStyle())
                        .disabled(busy)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if check.blocker == .notInstalled || check.blocker == .loggedOut { check.run() }
        }
    }

    private var failed: Bool {
        if case .failed = check.status { true } else { false }
    }

    private var busy: Bool {
        switch check.status {
        case .checking, .installing: true
        default: false
        }
    }

    /// Opens Terminal on `claude auth login`, which signs in through the browser.
    private static func openLogin() {
        guard let claude = ClaudeRun.executable else { return }
        let quoted = "'" + claude.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = FileManager.default.temporaryDirectory.appending(path: "claude-login.command")
        do {
            try "#!/bin/zsh\n\(quoted) auth login\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        } catch {
            DebugLog.write("Claude login: couldn't write \(script.path): \(error)")
            return
        }
        NSWorkspace.shared.open(script)
    }
}
