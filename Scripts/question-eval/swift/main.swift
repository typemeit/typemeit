import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Runs one system over the items qeval.py wrote, through the app's own question code:
///
/// - `rule`: what the app offers without asking anyone. A question said to the app by name
///   (`WakePhrase`), or a sentence ending in a question mark that `QuestionRule` lets through.
/// - `haiku`: `QuestionCheck` on every item, as the app runs it (Claude Code on Haiku). The
///   user's past answers are left out: the eval has none.
/// - `rule-haiku`: the shipped pair, the rule first and the check on what it lets through.
/// - `apple`: `QuestionCheck`'s own instructions and prompt on Apple Intelligence, guided to
///   ask or skip, in place of Claude Code.
///
/// usage: runner SYSTEM ITEMS.jsonl OUT.jsonl [--custom-words a,b]
/// OUT is appended to: items already in it are skipped, so a long run picks up where it stopped.
struct Item: Decodable {
    let id: String
    let text: String
    let context: [String]
}

struct Line: Encodable {
    let id: String
    let show: Bool
    let ms: Double
    var verdict: String? = nil
}

#if canImport(FoundationModels)
@Generable
enum Reply {
    case ask
    case skip
}
#endif

@main
struct Runner {
    static func ms(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// What the app offers before any check: said to the app by name, or a question the rule likes.
    static func rule(_ text: String, customWords: [String]) -> (show: Bool, addressed: Bool) {
        if WakePhrase.request(in: text) != nil { return (true, true) }
        return (text.hasSuffix("?") && QuestionRule.offers(text, customWords: customWords), false)
    }

    /// The app offers a question the check could not answer, so `failed` shows too.
    static func haiku(_ item: Item) async -> Line {
        let start = ContinuousClock.now
        let (verdict, _) = await QuestionCheck.run(question: item.text, context: item.context, wanted: [], unwanted: [])
        return Line(id: item.id, show: verdict != .notAQuestion, ms: ms(since: start), verdict: verdict.rawValue)
    }

    static func apple(_ item: Item) async -> Line {
        let start = ContinuousClock.now
        #if canImport(FoundationModels)
        let session = LanguageModelSession(instructions: QuestionCheck.instructions(wanted: [], unwanted: []))
        do {
            let reply = try await session.respond(to: QuestionCheck.prompt(question: item.text, context: item.context), generating: Reply.self)
            let asks = reply.content == .ask
            return Line(id: item.id, show: asks, ms: ms(since: start), verdict: asks ? "question" : "notAQuestion")
        } catch {
            return Line(id: item.id, show: true, ms: ms(since: start), verdict: "failed")
        }
        #else
        return Line(id: item.id, show: false, ms: ms(since: start), verdict: "failed")
        #endif
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 4 else {
            print("usage: runner rule|haiku|rule-haiku|apple ITEMS.jsonl OUT.jsonl [--custom-words a,b]")
            exit(64)
        }
        let system = args[1]
        let customWords = args.firstIndex(of: "--custom-words").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }?
            .split(separator: ",").map(String.init) ?? []
        if system == "apple" {
            #if canImport(FoundationModels)
            guard case .available = SystemLanguageModel.default.availability else { print("Apple Intelligence is not available on this Mac"); exit(2) }
            #else
            print("Apple Intelligence needs macOS 26"); exit(2)
            #endif
        }
        if system == "haiku" || system == "rule-haiku", ClaudeRun.executable == nil {
            print("Claude Code is not installed: no claude on PATH or in ~/.local/bin"); exit(2)
        }

        let decoder = JSONDecoder()
        let items = try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n")
            .map { try decoder.decode(Item.self, from: Data($0.utf8)) }
        let outURL = URL(fileURLWithPath: args[3])
        if !FileManager.default.fileExists(atPath: outURL.path) { _ = FileManager.default.createFile(atPath: outURL.path, contents: nil) }
        struct Done: Decodable { let id: String }
        let done = Set((try? String(contentsOf: outURL, encoding: .utf8))?.split(separator: "\n")
            .compactMap { try? decoder.decode(Done.self, from: Data($0.utf8)).id } ?? [])
        let out = try FileHandle(forWritingTo: outURL)
        defer { try? out.close() }
        _ = try out.seekToEnd()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        let todo = items.filter { !done.contains($0.id) }
        for (n, item) in todo.enumerated() {
            let result: Line
            switch system {
            case "rule":
                let start = ContinuousClock.now
                let offered = rule(item.text, customWords: customWords)
                result = Line(id: item.id, show: offered.show, ms: ms(since: start))
            case "haiku":
                result = await haiku(item)
            case "rule-haiku":
                let start = ContinuousClock.now
                let offered = rule(item.text, customWords: customWords)
                if offered.addressed {
                    result = Line(id: item.id, show: true, ms: ms(since: start), verdict: "addressed")
                } else if offered.show {
                    let checked = await haiku(item)
                    result = Line(id: item.id, show: checked.show, ms: ms(since: start), verdict: checked.verdict)
                } else {
                    result = Line(id: item.id, show: false, ms: ms(since: start))
                }
            case "apple":
                result = await apple(item)
            default:
                print("unknown system \(system)"); exit(64)
            }
            var line = try encoder.encode(result)
            line.append(UInt8(ascii: "\n"))
            try out.write(contentsOf: line)
            if system != "rule", (n + 1) % 25 == 0 { print("\(n + 1)/\(todo.count)") }
        }
    }
}
