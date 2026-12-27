import Foundation

/// Folds echo out of a speakers call (docs/meetings.md D14). The mic and
/// the far end share one clock, so a run of the same words at the same
/// instant on both tracks is one utterance heard twice, and the copy that
/// arrived later is the echo: the far end's voice reaches the mic through
/// the speakers just after the far-end track has it, and the user's voice
/// comes back from the far end a round trip after the mic. Loudness cannot
/// decide it: the two capture chains differ in gain, and on the 25
/// September Slack call the echo on the mic was up to seven times louder
/// than the far end's own track. Nothing runs unless the echo detector
/// marked the meeting. Pure.
enum EchoFold {
    /// Two words are the same utterance when their starts fall within this.
    static let toleranceMs = 400
    /// A run this long is an echo; a single shared word is a coincidence.
    static let minimumRun = 2
    /// The far end's voice reached the mic 0 to 60 ms after the far-end
    /// track had it (median 20 ms over 33 runs on the 25 September call);
    /// the user's voice came back 140 ms after the mic had it. A run is the
    /// user's only when every word of it has the mic copy ahead by more than
    /// this: taking the middle word let one mispaired word decide, and
    /// deleted a far-end "So it's" from its own track on a 29-minute call.
    static let returnedVoiceMs = 100

    /// What the runs miss: far-end speech left on the mic, where the mic's
    /// transcript of the echo came out as other words ("the the" for "of the
    /// component") or only one word coincides. With the echo's lag and
    /// gain read from the call (`EchoLag`), an island of any length goes
    /// when the mic's level follows the far end's at that lag, the far end
    /// is speaking over it, and the mic is not much louder than the echo
    /// would be, which is the user talking over the far end. On six calls
    /// from 21 to 25 September, against AssemblyAI, this took the far-end
    /// words left on the user's side from 975 to 803 and kept all but 0.1%
    /// of the user's own; the fixed search it replaced looked 0 to 100 ms
    /// behind, and after a jump in the lag the echo of the 25 September
    /// lunch call sat at 60 ms ahead for 45 minutes.
    static let islandGapMs = 700
    /// How closely the island's level must follow the far end's at the read
    /// lag. Not measured.
    static let trackedCorrelation = 0.7
    /// Either side of the read lag, searched for the island's own.
    static let trackedSearchMs = 30
    /// A far-end word this close to the island, once moved by the lag, is the far end speaking over it.
    static let farEndOverlapMs = 200
    /// The mic's level over the echo the far end predicts, above which the
    /// island has the user's voice in it.
    static let userLouder = 3.0
    /// A short island whose level does not follow the far end's still goes
    /// when the far end is speaking over it and the mic is under
    /// `userLouder` times the echo the far end predicts. On calls through
    /// laptop speakers the echo is quiet (gain 0.04 to 0.14) and comes out of
    /// speech-to-text as other words, and over a few words its level
    /// correlates only 0.46 to 0.68 with the far end's. On five calls from
    /// 27 October to 13 November, heard by ear on 14 November (listen review
    /// `layout-1114`), such islands sat 0.7 to 4.6 times the predicted echo
    /// and the user's own words a median 715 times. Read against AssemblyAI's
    /// mic and far-end transcripts, a cut at 3 took 479 words that both
    /// tracks have, 33 of 56 phantom words heard by ear, and 4 words of the
    /// user's, all misheard; a cut at 5 took 49 of the 56 but also two of
    /// the user's sentences.
    static let quietEchoMaxWords = 6

    /// Without a read lag, as on a call with too little echo to read: an
    /// island of up to three words goes when the mic's level follows the far
    /// end's 0 to 100 ms behind and one of its words sounds like a far-end
    /// word said at the same moment. On the 25 September call echo islands
    /// correlated 0.83 to 0.99 and the user's own mostly under 0.4; the
    /// sounds-like test keeps a "yeah" said into a far-end pause.
    static let islandMaxWords = 3
    static let islandCorrelation = 0.8
    /// The mic's lag behind the far end searched, and the level either side
    /// of the island taken in with it.
    static let islandMaxLagMs = 100
    static let islandPadMs = 200
    /// How far apart a mic word and a far-end word may start and still be
    /// compared by sound. Not measured.
    static let soundsLikeWindowMs = 600
    /// Edits allowed as a share of the longer word: "gonna" sounds like
    /// "going", "how" does not sound like "Hugh".
    static let soundsLikeDistance = 0.4

    struct Result: Equatable {
        var mic: [Transcriber.Word]
        var others: [Transcriber.Word]
        var droppedFromMic: Int
        var droppedFromOthers: Int
    }

    /// `micEnvelope` and `othersEnvelope` are RMS at `envelopeHz`, over meeting
    /// time. `lag` is read from them when not given; a caller folding a
    /// meeting a stretch at a time reads it once.
    static func fold(mic: [Transcriber.Word], others: [Transcriber.Word], micEnvelope: [Float], othersEnvelope: [Float], envelopeHz: Int,
                     lag: EchoLag? = nil) -> Result {
        let pairs = matches(mic: mic, others: others)
        var dropMic: Set<Int> = []
        var dropOthers: Set<Int> = []
        for run in runs(of: pairs) {
            let micLeads = run.map { others[$0.others].start.milliseconds - mic[$0.mic].start.milliseconds }
            if micLeads.allSatisfy({ $0 > returnedVoiceMs }) {
                for pair in run { dropOthers.insert(pair.others) }
            } else {
                for pair in run { dropMic.insert(pair.mic) }
            }
        }
        let keptOthers = others.enumerated().filter { !dropOthers.contains($0.offset) }.map(\.element)
        let lag = lag ?? EchoLag.read(micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: envelopeHz)
        let envelopes = Envelopes(mic: micEnvelope, others: othersEnvelope, hz: envelopeHz)
        for pair in pairs where !dropMic.contains(pair.mic) && !dropOthers.contains(pair.others)
        && isEchoedWord(mic[pair.mic], lag: lag, envelopes: envelopes) {
            dropMic.insert(pair.mic)
        }
        for island in islands(mic.indices.filter { !dropMic.contains($0) }, of: mic)
        where isEcho(island.map { mic[$0] }, others: keptOthers, lag: lag, envelopes: envelopes) {
            dropMic.formUnion(island)
        }
        return Result(
            mic: mic.enumerated().filter { !dropMic.contains($0.offset) }.map(\.element),
            others: keptOthers,
            droppedFromMic: dropMic.count, droppedFromOthers: dropOthers.count)
    }

    /// The kept mic words, by index, in groups no more than `islandGapMs` apart.
    private static func islands(_ indices: [Int], of words: [Transcriber.Word]) -> [[Int]] {
        var islands: [[Int]] = []
        for i in indices {
            if let last = islands.last?.last, words[i].start.milliseconds - words[last].end.milliseconds <= islandGapMs {
                islands[islands.count - 1].append(i)
            } else {
                islands.append([i])
            }
        }
        return islands
    }

    private struct Envelopes {
        let mic: [Float]
        let others: [Float]
        let hz: Int

        func frame(_ ms: Int) -> Int { ms * hz / 1000 }

        /// The peak correlation of the mic's level with the far end's over
        /// `from..<to` ms, searched `maxLagMs` either side of `centreMs`.
        func correlation(from: Int, to: Int, centreMs: Int, maxLagMs: Int) -> Double? {
            let a = max(0, frame(from)), b = min(mic.count, others.count, frame(to))
            guard a < b else { return nil }
            return EchoBleedDetector.peakCorrelation(
                ArraySlice(others[a..<b].map(Double.init)), ArraySlice(mic[a..<b].map(Double.init)),
                maxLag: frame(maxLagMs), centre: frame(centreMs))?.correlation
        }
    }

    private static func isEcho(_ island: [Transcriber.Word], others: [Transcriber.Word], lag: EchoLag, envelopes: Envelopes) -> Bool {
        guard let first = island.first, let last = island.last else { return false }
        let start = first.start.milliseconds, end = last.end.milliseconds
        guard let lagMs = lag.lagMs(at: start) else {
            guard island.count <= islandMaxWords,
                  let correlation = envelopes.correlation(from: start - islandPadMs, to: end + islandPadMs, centreMs: islandMaxLagMs / 2, maxLagMs: islandMaxLagMs / 2),
                  correlation >= islandCorrelation else { return false }
            return island.contains { word in
                others.contains { abs($0.start.milliseconds - word.start.milliseconds) <= soundsLikeWindowMs && soundsLike($0.text, word.text) }
            }
        }
        guard others.contains(where: { $0.start.milliseconds + lagMs - farEndOverlapMs < end && start < $0.end.milliseconds + lagMs + farEndOverlapMs })
        else { return false }
        let overEcho = levelOverEcho(from: start, to: end, lagMs: lagMs, gain: lag.gain(at: start), envelopes: envelopes)
        if let correlation = envelopes.correlation(from: start - islandPadMs, to: end + islandPadMs, centreMs: lagMs, maxLagMs: trackedSearchMs),
           correlation >= trackedCorrelation {
            return overEcho.map { $0 < userLouder } ?? true
        }
        return island.count <= quietEchoMaxWords && overEcho.map { $0 < userLouder } ?? false
    }

    /// A lone mic word that the far end said too, at the same moment: echo
    /// when the mic's level over the word follows the far end's at the read
    /// lag. Its island can't decide it: a one-word echo such as "Sorry?"
    /// sits under `islandGapMs` from the user's own sentences and joins
    /// their island. Level over the echo can't either: on an 18-minute call
    /// on 18 December single echoed words sat 9 to 26 times the predicted
    /// echo and words of the user's 0.5 to 6. Their correlation split them:
    /// five echoed words 0.78 to 0.97, the user's own doubled "uh" -0.21.
    private static func isEchoedWord(_ word: Transcriber.Word, lag: EchoLag, envelopes: Envelopes) -> Bool {
        let start = word.start.milliseconds
        guard let lagMs = lag.lagMs(at: start),
              let correlation = envelopes.correlation(from: start, to: word.end.milliseconds, centreMs: lagMs, maxLagMs: trackedSearchMs)
        else { return false }
        return correlation >= trackedCorrelation
    }

    /// The median of the mic's level over what the echo alone would give it
    /// over `from..<to` ms, the far end's level at `lagMs` before times the
    /// gain. Nil without a gain or with the window off either envelope.
    private static func levelOverEcho(from: Int, to: Int, lagMs: Int, gain: Double?, envelopes: Envelopes) -> Double? {
        guard let gain, gain > 0 else { return nil }
        let a = envelopes.frame(from), b = max(a + 1, envelopes.frame(to)), shift = envelopes.frame(lagMs)
        guard a - shift >= 0, b - shift <= envelopes.others.count, b <= envelopes.mic.count else { return nil }
        let ratios = (a..<b).map { Double(envelopes.mic[$0]) / (gain * Double(envelopes.others[$0 - shift]) + .leastNonzeroMagnitude) }
        return EchoLag.median(ratios)
    }

    /// The same word, one a prefix of the other ("9", "9am"), or within
    /// `soundsLikeDistance` edits.
    static func soundsLike(_ a: String, _ b: String) -> Bool {
        let a = normalised(a), b = normalised(b)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.hasPrefix(b) || b.hasPrefix(a) { return true }
        return Double(ModelText.levenshtein(a, b)) <= soundsLikeDistance * Double(max(a.count, b.count))
    }

    struct Pair: Equatable { let mic: Int; let others: Int }

    /// Mic words paired with a far-end word of the same text within the
    /// tolerance, each far-end word used once, in time order.
    static func matches(mic: [Transcriber.Word], others: [Transcriber.Word]) -> [Pair] {
        var pairs: [Pair] = []
        var used: Set<Int> = []
        var j = 0
        for (i, word) in mic.enumerated() {
            let start = word.start.milliseconds
            while j < others.count, others[j].start.milliseconds < start - toleranceMs { j += 1 }
            var best: (index: Int, distance: Int)?
            var k = j
            while k < others.count, others[k].start.milliseconds <= start + toleranceMs {
                if !used.contains(k), normalised(others[k].text) == normalised(word.text) {
                    let distance = abs(others[k].start.milliseconds - start)
                    if best == nil || distance < best!.distance { best = (k, distance) }
                }
                k += 1
            }
            if let best {
                used.insert(best.index)
                pairs.append(Pair(mic: i, others: best.index))
            }
        }
        return pairs
    }

    /// Consecutive pairs on both tracks, `minimumRun` or longer.
    static func runs(of pairs: [Pair]) -> [[Pair]] {
        var runs: [[Pair]] = []
        var current: [Pair] = []
        for pair in pairs {
            if let last = current.last, pair.mic == last.mic + 1, pair.others == last.others + 1 {
                current.append(pair)
            } else {
                if current.count >= minimumRun { runs.append(current) }
                current = [pair]
            }
        }
        if current.count >= minimumRun { runs.append(current) }
        return runs
    }

    static func normalised(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
