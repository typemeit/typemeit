import FluidAudio
import Foundation

/// The speech model `ModelStore.active` names, through FluidAudio's Core ML
/// builds: Parakeet Ultra, or Cohere Transcribe 2.0 Nano when chosen in
/// settings. Loaded on first use and kept until the active model changes. Runs
/// are serialised here, one at a time, whichever of dictation or a meeting
/// chunk asks: the manager is an actor, but a run suspends the caller, and
/// two interleaved runs would share its caches.
actor Transcriber {
    static let shared = Transcriber()

    private enum Engine {
        case parakeet(AsrManager)
        case cohere(CoherePipeline, CoherePipeline.LoadedModels)
    }

    private var loaded: (model: SpeechModel, engine: Engine)?
    private let meetingAbortFlag = AbortFlag()
    /// Callers waiting for the run in flight, in order.
    private var runWaiters: [CheckedContinuation<Void, Never>] = []
    private var running = false

    final class AbortFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    enum Error: Swift.Error, LocalizedError {
        case aborted
        case noModel
        var errorDescription: String? {
            switch self {
            case .aborted: "Transcription cancelled"
            case .noModel: "No speech model is installed"
            }
        }
    }

    /// Nano's longest window, cut at the quietest point: the windows its
    /// eval ran (Scripts/asr-eval/cohereasr, `pause`). A choice: FluidAudio's
    /// English default slides 35 s windows instead.
    private static let cohereWindowSeconds: Float = 30

    private init() {}

    private func ensureLoaded() async throws -> Engine {
        guard let model = ModelStore.active else { throw Error.noModel }
        if let loaded, loaded.model == model { return loaded.engine }
        // The old model goes first, so two are never in memory at once.
        loaded = nil
        let started = ContinuousClock.now
        let warmUp = [Float](repeating: 0, count: Int(AudioCapture.targetFormat.sampleRate))
        let engine: Engine
        switch model {
        case .ultra:
            let models = try AsrModels.loadLocal(from: model.directory, version: .ultra)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            // The first run on a fresh load compiles for the Neural Engine, which
            // takes seconds; done here, the first dictation does not pay for it.
            var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
            _ = try? await manager.transcribe(warmUp, decoderState: &state)
            engine = .parakeet(manager)
        case .nano:
            let models = try await CoherePipeline.loadModels(encoderDir: model.directory, decoderDir: model.directory, vocabDir: model.directory,
                                                             model: .transcribe2Nano)
            let pipeline = CoherePipeline()
            _ = try? await pipeline.transcribe(audio: warmUp, models: models)
            engine = .cohere(pipeline, models)
        }
        loaded = (model, engine)
        Log.transcriber.info("Model loaded in \(ContinuousClock.now - started)")
        DebugLog.write("Speech model \(model.pin.version) loaded in \((ContinuousClock.now - started).milliseconds) ms")
        await ModelStore.modelLoaded(model)
        return engine
    }

    func preload() async {
        await acquire()
        defer { release() }
        do { _ = try await ensureLoaded() } catch { Log.transcriber.error("Preload failed: \(error.localizedDescription)") }
    }

    /// One word of a transcript with how sure the model was of it.
    struct Word: Sendable, Equatable, Codable {
        let text: String
        /// The lowest per-token probability among the word's tokens, as the
        /// decoder reports it for each token it emits: a confidence hint,
        /// not a calibrated probability. NaN when the model produced none.
        let confidence: Float
        let start: Duration
        let end: Duration

        init(text: String, confidence: Float, start: Duration, end: Duration) {
            self.text = text
            self.confidence = confidence
            self.start = start
            self.end = end
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            text = try container.decode(String.self, forKey: .text)
            confidence = try container.decodeIfPresent(Float.self, forKey: .confidence) ?? .nan
            start = try container.decode(Duration.self, forKey: .start)
            end = try container.decode(Duration.self, forKey: .end)
        }

        /// JSON has no NaN, so a word without a confidence is written without the key.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(confidence.isNaN ? nil : confidence, forKey: .confidence)
            try container.encode(start, forKey: .start)
            try container.encode(end, forKey: .end)
        }

        private enum CodingKeys: String, CodingKey { case text, confidence, start, end }
    }

    struct Transcript: Sendable {
        let text: String
        /// Empty when the model returned no token timings.
        let words: [Word]

        init(text: String, words: [Word]) {
            self.text = text
            self.words = words
        }

        /// Text is the words joined by single spaces, which keeps
        /// `text.split(whereSeparator: \.isWhitespace)` and `words` one to one.
        init(words: [Word]) {
            self.words = words
            text = words.map(\.text).joined(separator: " ")
        }

        /// Text without word rows.
        init(text: String) {
            self.text = text
            words = []
        }

        /// The text split on whitespace with confidence attached where the
        /// word rows line up with it one to one; otherwise every word is
        /// unknown, which the matcher treats as uncertain.
        var matcherWords: [CustomWordMatcher.Word] {
            let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == words.count, zip(parts, words).allSatisfy({ $0 == $1.text }) else {
                return parts.map { CustomWordMatcher.Word(text: $0, confidence: nil) }
            }
            return zip(parts, words).map { CustomWordMatcher.Word(text: $0, confidence: $1.confidence.isNaN ? nil : $1.confidence) }
        }
    }

    /// One token the decoder emitted, as FluidAudio's `TokenTiming` reports it:
    /// the piece, with a leading space when it starts a word.
    struct Token: Sendable, Equatable {
        let text: String
        let confidence: Float
        let start: TimeInterval
        let end: TimeInterval
    }

    /// Words from tokens. A word starts at a token with a leading space (or a
    /// space inside it) and runs to the next one; its time is the first
    /// token's start to the last token's end, and its confidence the lowest
    /// of its tokens'. Blank and padding pieces are dropped.
    static func words(from tokens: [Token]) -> [Word] {
        struct Open {
            var text: String
            var confidence: Float
            var start: TimeInterval
            var end: TimeInterval
        }
        var words: [Word] = []
        var open: Open?
        var boundary = true
        func close() {
            guard let finished = open else { return }
            words.append(Word(text: finished.text, confidence: finished.confidence, start: .seconds(finished.start), end: .seconds(finished.end)))
            open = nil
        }
        func lowest(_ a: Float, _ b: Float) -> Float { a.isNaN ? b : b.isNaN ? a : min(a, b) }
        for token in tokens where !token.text.isEmpty && token.text != "<blank>" && token.text != "<pad>" {
            if token.text.first?.isWhitespace == true { boundary = true }
            for (index, piece) in token.text.split(whereSeparator: \.isWhitespace).enumerated() {
                if index > 0 { boundary = true }
                if boundary { close() }
                boundary = false
                if var current = open {
                    current.text += piece
                    current.confidence = lowest(current.confidence, token.confidence)
                    current.end = token.end
                    open = current
                } else {
                    open = Open(text: String(piece), confidence: token.confidence, start: token.start, end: token.end)
                }
            }
            if token.text.last?.isWhitespace == true { boundary = true }
        }
        close()
        return words
    }

    /// pcm: mono Float32 at 16 kHz.
    func transcribe(_ pcm: [Float]) async throws -> String {
        try await transcribeScored(pcm).text
    }

    /// A dictation of any length: FluidAudio cuts what is longer than the
    /// model's window itself and keeps its memory flat.
    /// Cancelled through the caller's task, so a dictation cancelled while
    /// it waits its turn stays cancelled whoever asks next.
    func transcribeScored(_ pcm: [Float]) async throws -> Transcript {
        let started = ContinuousClock.now
        let transcript = try await run(pcm, aborted: { Task.isCancelled })
        Log.transcriber.info("Transcribed \(pcm.count / 16000) s of audio in \(ContinuousClock.now - started)")
        return transcript
    }

    // MARK: Meetings

    /// A meeting chunk. `pcm` is 16 kHz mono Float32, at most
    /// `Fixed.meetingChunkSeconds` long. Dictation waits at most one chunk.
    func transcribeMeetingChunk(_ pcm: [Float]) async throws -> Transcript {
        meetingAbortFlag.set(false)
        let started = ContinuousClock.now
        let transcript = try await run(pcm, aborted: meetingAbortFlag.get)
        Log.transcriber.info("Meeting chunk: \(pcm.count / 16000) s of audio in \(ContinuousClock.now - started)")
        DebugLog.write("Meeting chunk: \(pcm.count / 16000) s of audio in \((ContinuousClock.now - started).milliseconds) ms")
        return transcript
    }

    /// Stops the meeting chunk in flight, and only that: a run cannot be
    /// interrupted, so the flag discards its result when it returns.
    nonisolated func cancelMeeting() { meetingAbortFlag.set(true) }

    // MARK: Running

    private func run(_ pcm: [Float], aborted: () -> Bool) async throws -> Transcript {
        let asked = ContinuousClock.now
        await acquire()
        defer { release() }
        let queued = ContinuousClock.now - asked
        if queued > Fixed.slowTranscriberWait { DebugLog.write("Transcription waited \(queued.milliseconds) ms for the speech model's turn") }
        if aborted() { throw Error.aborted }
        let tokens: [Token]
        switch try await ensureLoaded() {
        case .parakeet(let manager):
            var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
            let result: ASRResult
            do {
                result = try await manager.transcribe(pcm, decoderState: &state)
            } catch ASRError.invalidAudioData {
                // Shorter than the model's minimum: nothing was said.
                return Transcript(words: [])
            }
            if aborted() { throw Error.aborted }
            guard let timings = result.tokenTimings else { return Transcript(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            tokens = timings.map { Token(text: $0.token, confidence: $0.confidence, start: $0.startTime, end: $0.endTime) }
        case .cohere(let pipeline, let models):
            let result = try await pipeline.transcribeLong(audio: pcm, models: models, language: .english, transcriptMode: .verbatim,
                                                           chunking: .pauseAligned(maxSeconds: Transcriber.cohereWindowSeconds))
            if aborted() { throw Error.aborted }
            if let error = result.alignmentError { DebugLog.write("Word times failed: \(error)") }
            guard let timings = result.tokenTimings else { return Transcript(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            tokens = timings.map { Transcriber.cohereToken(text: $0.token, start: $0.startTime, end: $0.endTime) }
        }
        return Transcript(words: Transcriber.words(from: tokens))
    }

    /// Nano times whole words, each starting with "▁" where Parakeet's
    /// tokens start with a space. Its confidence is 0 on nearly every word
    /// (31,304 of 31,306 on the eval's meetings), so none is kept: the
    /// matcher treats the word as unknown.
    static func cohereToken(text: String, start: TimeInterval, end: TimeInterval) -> Token {
        Token(text: text.replacingOccurrences(of: "\u{2581}", with: " "), confidence: .nan, start: start, end: end)
    }

    private func acquire() async {
        guard running else { running = true; return }
        await withCheckedContinuation { runWaiters.append($0) }
    }

    private func release() {
        if runWaiters.isEmpty { running = false } else { runWaiters.removeFirst().resume() }
    }
}
