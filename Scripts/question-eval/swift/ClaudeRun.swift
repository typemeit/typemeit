import Foundation

/// The part of the app's `ClaudeRun` that `QuestionCheck` uses: run `claude` with the check's
/// arguments and read the result from its JSON. The app's own file needs the rest of the app
/// (its debug log, sandbox check and run log), so the eval uses this instead. The arguments,
/// instructions and prompt are QuestionCheck's own.
final class ClaudeRun: @unchecked Sendable {
    struct Answer: Sendable, Equatable {
        let text: String
        let seconds: Double
        let costUSD: Double?
        let failed: Bool
    }

    static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let places = path + ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        return places.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent("claude") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private let arguments: [String]
    private let input: String
    private let folder: URL
    private let timeoutSeconds: Double
    private let executable: URL

    init?(arguments: [String], input: String, folder: URL, timeoutSeconds: Double) {
        guard let executable = Self.executable else { return nil }
        self.arguments = arguments
        self.input = input
        self.folder = folder
        self.timeoutSeconds = timeoutSeconds
        self.executable = executable
    }

    func answer() async -> Answer {
        let start = Date()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let failed = { Answer(text: "", seconds: Date().timeIntervalSince(start), costUSD: nil, failed: true) }
        do { try process.run() } catch { return failed() }
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timer)
        let output = await Task.detached { stdout.fileHandleForReading.readDataToEndOfFile() }.value
        process.waitUntilExit()
        timer.cancel()
        let seconds = Date().timeIntervalSince(start)
        guard process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              let text = json["result"] as? String,
              (json["is_error"] as? Bool) != true
        else { return failed() }
        return Answer(text: text, seconds: seconds, costUSD: json["total_cost_usd"] as? Double, failed: false)
    }
}
