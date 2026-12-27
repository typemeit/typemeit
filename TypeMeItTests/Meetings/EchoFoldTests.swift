import Foundation
import Testing
@testable import TypeMeIt

struct EchoFoldTests {
    /// Words 500 ms apart, each 300 ms long, starting at `startMs`.
    private func words(_ texts: [String], startMs: Int, offsetMs: Int = 0) -> [Transcriber.Word] {
        texts.enumerated().map { i, text in
            .at(text, startMs + i * 500 + offsetMs, startMs + i * 500 + 300 + offsetMs)
        }
    }

    /// A flat envelope at 100 Hz for 10 s.
    private func envelope(_ level: Float) -> [Float] { [Float](repeating: level, count: 1000) }

    @Test func aRunTheMicHeardJustAfterTheFarEndIsDroppedFromTheMic() {
        let mic = words(["hey", "guys", "are", "you", "ready"], startMs: 1000, offsetMs: 50)
        let others = words(["hey", "guys", "are", "you", "ready"], startMs: 1000)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: envelope(0.01), othersEnvelope: envelope(0.1), envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: [], others: others, droppedFromMic: 5, droppedFromOthers: 0))
    }

    @Test func theEchoGoesEvenWhenItIsTheLouderCopy() {
        // The 25 September call: the far end's own track seven times quieter than its echo.
        let mic = words(["send", "it", "in", "chunks"], startMs: 1000)
        let others = words(["send", "it", "in", "chunks."], startMs: 1000)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: envelope(0.0086), othersEnvelope: envelope(0.0012), envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: [], others: others, droppedFromMic: 4, droppedFromOthers: 0))
    }

    @Test func theUsersVoiceSentBackByTheFarEndIsDroppedFromTheFarEnd() {
        let mic = words(["oh", "yeah"], startMs: 1000)
        let others = words(["Oh", "yeah,"], startMs: 1000, offsetMs: 140)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: envelope(0.1), othersEnvelope: envelope(0.02), envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: mic, others: [], droppedFromMic: 0, droppedFromOthers: 2))
    }

    @Test func aLoneSharedWordIsACoincidence() {
        let mic = words(["yeah"], startMs: 1000)
        let others = words(["yeah"], startMs: 1000, offsetMs: 100)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: envelope(0.01), othersEnvelope: envelope(0.1), envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: mic, others: others, droppedFromMic: 0, droppedFromOthers: 0))
    }

    @Test func aDifferentWordBreaksTheRun() {
        let mic = words(["so", "we", "should", "go"], startMs: 1000)
        let others = words(["so", "no", "should", "go"], startMs: 1000, offsetMs: 100)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: envelope(0.01), othersEnvelope: envelope(0.1), envelopeHz: 100)
        // "so" stands alone; "should go" is a run.
        #expect(result.mic == [mic[0], mic[1]])
        #expect(result.others == others)
        #expect(result.droppedFromMic == 2)
    }

    @Test func wordsOutsideTheToleranceAreNotMatched() {
        let mic = words(["hey", "guys"], startMs: 1000)
        let others = words(["hey", "guys"], startMs: 1000, offsetMs: EchoFold.toleranceMs + 100)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: envelope(0.01), othersEnvelope: envelope(0.1), envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: mic, others: others, droppedFromMic: 0, droppedFromOthers: 0))
    }

    @Test func oneMispairedWordDoesNotMakeARunTheUsers() {
        // 25 September, 7:48: the mic's echo "so it's it's" paired its first
        // "it's" with the far end's, 140 ms ahead; "so" was 100 ms behind.
        let mic: [Transcriber.Word] = [
            .at("so", 468_860, 469_000),
            .at("it's", 469_020, 469_160),
        ]
        let others: [Transcriber.Word] = [
            .at("So", 468_760, 468_900),
            .at("it's", 469_160, 469_300),
        ]
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: [], othersEnvelope: [], envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: [], others: others, droppedFromMic: 2, droppedFromOthers: 0))
    }

    /// The far end's level, a rise and fall every 300 ms, and the mic
    /// hearing it at `gain` 20 ms later: an echo's envelope.
    private func echoing(gain: Float) -> (mic: [Float], others: [Float]) {
        let others = (0..<1000).map { Float(0.02 + 0.02 * sin(Double($0) * 2 * .pi / 30)) }
        let mic = (0..<1000).map { $0 < 2 ? 0 : gain * others[$0 - 2] }
        return (mic, others)
    }

    @Test func aLeftoverWordOfTheFarEndIsEcho() {
        // The tracks heard "going to" and "gonna": no run, but the mic's level follows the far end.
        let mic: [Transcriber.Word] = [.at("gonna", 5000, 5300)]
        let others: [Transcriber.Word] = [
            .at("going", 4950, 5100),
            .at("to", 5100, 5250),
        ]
        let (micEnvelope, othersEnvelope) = echoing(gain: 0.3)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: [], others: others, droppedFromMic: 1, droppedFromOthers: 0))
    }

    @Test func aYeahThatSoundsLikeNothingTheFarEndSaidStays() {
        let mic: [Transcriber.Word] = [.at("yeah", 5000, 5200)]
        let others: [Transcriber.Word] = [.at("today.", 4700, 5100)]
        let (micEnvelope, othersEnvelope) = echoing(gain: 0.3)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100)
        #expect(result.mic == mic)
    }

    @Test func aWordWhoseLevelDoesNotFollowTheFarEndStays() {
        let mic: [Transcriber.Word] = [.at("gonna", 5000, 5300)]
        let others: [Transcriber.Word] = [.at("going", 4950, 5100)]
        let (_, othersEnvelope) = echoing(gain: 0.3)
        let micEnvelope = (0..<1000).map { Float(0.05 + 0.04 * sin(Double($0) * 2 * .pi / 7)) }
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100)
        #expect(result.mic == mic)
    }

    @Test func withoutAReadLagAnIslandOfMoreThanThreeWordsIsLeftAlone() {
        let mic = words(["gonna", "gonna", "gonna", "gonna"], startMs: 5000)
        let others = words(["going", "going", "going", "going"], startMs: 5000, offsetMs: -50)
        let (micEnvelope, othersEnvelope) = echoing(gain: 0.3)
        let result = EchoFold.fold(mic: mic, others: others, micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100)
        #expect(result.mic == mic)
    }

    // With a read lag: a minute of call, the far end speaking in the even
    // seconds, and at 20 s the mic's transcript of its echo came out as other
    // words, so no run matched it.
    private let farEndSaid = ["in", "terms", "of", "the", "component"]
    private let micHeard = ["and", "then", "turns", "a", "compliment"]

    private func foldEcho(lagMs: Int, userFrom: Int? = nil, farEndAt: Int = 20_000) -> EchoFold.Result {
        let othersEnvelope = EchoSignal.farEnd(seconds: 60)
        var micEnvelope = EchoSignal.mic(hearing: othersEnvelope, gain: 0.3) { _ in lagMs }
        if let userFrom {
            // The user talking over the far end from `userFrom` for 3.5 s.
            for k in userFrom / 10 ..< (userFrom + 3500) / 10 { micEnvelope[k] += 0.2 }
        }
        return EchoFold.fold(mic: words(micHeard, startMs: 20_000), others: words(farEndSaid, startMs: farEndAt),
                             micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100)
    }

    @Test func aLongStretchOfEchoTheTranscriptsDisagreeOnGoes() {
        let result = foldEcho(lagMs: 60)
        #expect(result.mic.isEmpty)
        #expect(result.droppedFromMic == micHeard.count)
    }

    @Test func echoTheMicHeardAheadOfTheFarEndGoes() {
        // Outside the fixed 0 to 100 ms search, where the lunch call's echo sat for 45 minutes.
        let result = foldEcho(lagMs: -60)
        #expect(result.mic.isEmpty)
    }

    @Test func theUserTalkingOverTheFarEndStays() {
        let result = foldEcho(lagMs: 60, userFrom: 19_500)
        #expect(result.mic == words(micHeard, startMs: 20_000))
    }

    @Test func aStretchTheFarEndSaidNothingOverStays() {
        // The far end's transcript has nothing near it, so the mic's words are the only copy.
        let result = foldEcho(lagMs: 60, farEndAt: 40_000)
        #expect(result.mic == words(micHeard, startMs: 20_000))
    }

    /// A minute of call with the echo read at 60 ms, and over 19.8 to 21 s the
    /// mic flat at `level`, so its level does not follow the far end's there.
    // A one-word echo between the user's sentences, under `islandGapMs` from
    // both, so it shares their island.
    private func foldLoneWord(userSaysItToo: Bool) -> (mic: [Transcriber.Word], result: EchoFold.Result) {
        let mic: [Transcriber.Word] = [
            .at("cheers", 18_800, 19_100), .at("mate.", 19_200, 19_500),
            .at("Sorry?", 20_000, 20_300),
            .at("cheers", 20_800, 21_100), .at("again.", 21_200, 21_500),
        ]
        let others: [Transcriber.Word] = [.at("Sorry?", 19_980, 20_300)]
        let othersEnvelope = EchoSignal.farEnd(seconds: 60)
        var micEnvelope = EchoSignal.mic(hearing: othersEnvelope, gain: 0.3) { _ in 60 }
        let userSpans = userSaysItToo ? [1850 ..< 2160] : [1850 ..< 1960, 2070 ..< 2160]
        for span in userSpans {
            for k in span { micEnvelope[k] += Float(0.2 + 0.15 * sin(Double(k) * 2 * .pi / 7)) }
        }
        return (mic, EchoFold.fold(mic: mic, others: others, micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100))
    }

    @Test func aLoneEchoedWordBetweenTheUsersSentencesGoes() {
        let (mic, result) = foldLoneWord(userSaysItToo: false)
        #expect(result.mic == mic.filter { $0.text != "Sorry?" })
    }

    @Test func aLoneWordTheUserSaysWithTheFarEndStays() {
        let (mic, result) = foldLoneWord(userSaysItToo: true)
        #expect(result.mic == mic)
    }

    private func foldFlat(_ heard: [String], level: Float) -> EchoFold.Result {
        let othersEnvelope = EchoSignal.farEnd(seconds: 60)
        var micEnvelope = EchoSignal.mic(hearing: othersEnvelope, gain: 0.3) { _ in 60 }
        for k in 1980 ..< 2100 { micEnvelope[k] = level }
        return EchoFold.fold(mic: words(heard, startMs: 20_000), others: words(farEndSaid, startMs: 20_000),
                             micEnvelope: micEnvelope, othersEnvelope: othersEnvelope, envelopeHz: 100)
    }

    @Test func aFewWordsOfQuietEchoGoEvenWhenTheirLevelDoesNotFollowTheFarEnd() {
        let result = foldFlat(["a", "slides"], level: 0.3 * 0.06)
        #expect(result.mic.isEmpty)
    }

    @Test func aFewWordsTheUserSaysOverTheFarEndStay() {
        let result = foldFlat(["yep", "please"], level: 0.2)
        #expect(result.mic == words(["yep", "please"], startMs: 20_000))
    }

    @Test func soundsLikeTakesPrefixesAndCloseSpellings() {
        #expect(EchoFold.soundsLike("gonna", "going"))
        #expect(EchoFold.soundsLike("9", "9am"))
        #expect(EchoFold.soundsLike("dominique", "Dominik"))
        #expect(!EchoFold.soundsLike("how", "Hugh"))
        #expect(!EchoFold.soundsLike("yeah", "today."))
    }

    @Test func emptyTracksFoldToNothing() {
        let result = EchoFold.fold(mic: [], others: [], micEnvelope: [], othersEnvelope: [], envelopeHz: 100)
        #expect(result == EchoFold.Result(mic: [], others: [], droppedFromMic: 0, droppedFromOthers: 0))
    }
}
