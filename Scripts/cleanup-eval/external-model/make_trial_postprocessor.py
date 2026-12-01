#!/usr/bin/env python3
"""Writes a copy of TypeMeIt/PostProcessor.swift whose model call is an HTTP request to a local sidecar
(sidecar_lvw.py or sidecar_fleet.py) instead of Apple Foundation Models. Everything else (gate, guards, local
clean-up, styles) is the shipped code, so `make eval` scores the candidate through the app's own path.

  make_trial_postprocessor.py <PostProcessor.swift> <out.swift>

Read at run time by the patched file:
  TRIAL_URL    sidecar endpoint, e.g. http://127.0.0.1:8765/clean
  TRIAL_GATE   "gate" (default): the model is called when the shipped gate says so; "all": on every dictation
  TRIAL_GUARDS "ours" (default): the app's rewrite, opening and kept-word guards judge the output;
               "card": they are skipped and the sidecar applies the model card's own guards
  TRIAL_TIMES  file that gets one line per model call: milliseconds
"""
import sys

src = open(sys.argv[1]).read()


def swap(old, new):
    global src
    assert src.count(old) == 1, f"expected one match for: {old[:60]}"
    src = src.replace(old, new)


swap("let processed = reason == nil ? nil : await run(",
     "let processed = (reason == nil && !TrialModel.everyDictation) ? nil : await run(")
swap("""            guard case .available = model.availability else { return nil }
            let session = ready ?? LanguageModelSession(model: model, instructions: instructions)
            let user = PostProcessor.prompt(for: transcript, keep: keep, hints: hints)
            do {
                let r = try await session.respond(to: user, generating: CleanedTranscript.self, options: GenerationOptions(sampling: .greedy, maximumResponseTokens: PostProcessor.responseTokenCap(for: transcript)))
                if Task.isCancelled { return nil }
                var out = ModelText.stripThinkBlock(r.content.cleanedText).trimmingCharacters(in: .whitespacesAndNewlines)
                if out.isEmpty { return nil }
""", """            _ = ready; _ = instructions
            do {
                let started = DispatchTime.now()
                let reply = try await TrialModel.clean(transcript)
                TrialModel.record(since: started)
                if Task.isCancelled { return nil }
                var out = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if out.isEmpty { return nil }
                if TrialModel.cardGuards { return out }
""")
src += """

enum TrialModel {
    private static let environment = ProcessInfo.processInfo.environment
    static let everyDictation = environment["TRIAL_GATE"] == "all"
    static let cardGuards = environment["TRIAL_GUARDS"] == "card"

    static func clean(_ transcript: String) async throws -> String {
        var request = URLRequest(url: URL(string: environment["TRIAL_URL"]!)!, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["text": transcript, "guards": cardGuards ? "card" : "ours"])
        let (body, _) = try await URLSession.shared.data(for: request)
        let reply = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        return reply?["text"] as? String ?? ""
    }

    static func record(since started: DispatchTime) {
        guard let path = environment["TRIAL_TIMES"] else { return }
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile(); handle.write(Data("\\(milliseconds)\\n".utf8)); try? handle.close()
        } else {
            try? Data("\\(milliseconds)\\n".utf8).write(to: URL(fileURLWithPath: path))
        }
    }
}
"""
open(sys.argv[2], "w").write(src)
