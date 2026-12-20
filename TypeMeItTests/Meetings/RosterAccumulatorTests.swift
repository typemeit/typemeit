import Testing
@testable import TypeMeIt

struct RosterAccumulatorTests {
    private func reading(_ roster: [String] = [], speaking: Set<String> = [], captions: [RosterReading.Caption] = []) -> RosterReading {
        RosterReading(roster: roster, speaking: speaking, captions: captions)
    }

    @Test func turnsBecomeSpans() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(reading(["Ana", "Ben"], speaking: ["Ana"]), atMs: 0)
        a.add(reading(["Ana", "Ben"], speaking: ["Ana"]), atMs: 1000)
        a.add(reading(["Ana", "Ben"], speaking: ["Ben"]), atMs: 2000)
        a.add(reading(["Ana", "Ben"]), atMs: 3000)
        #expect(a.finish(atMs: 3000) == MeetingNames(
            source: .speaking, roster: ["Ana", "Ben"], channel: nil,
            spans: [MeetingNames.Span(name: "Ana", startMs: 0, endMs: 2000), MeetingNames.Span(name: "Ben", startMs: 2000, endMs: 3000)],
            captions: nil))
    }

    @Test func aBlipShorterThanTheMinimumIsNotATurn() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(reading(["Ana"], speaking: ["Ana"]), atMs: 0)
        a.add(reading(["Ana"]), atMs: 200)
        #expect(a.finish(atMs: 500) == MeetingNames(source: .roster, roster: ["Ana"], channel: nil, spans: [], captions: nil))
    }

    @Test func twoTurnsAPollApartAreOne() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(reading(speaking: ["Ana"]), atMs: 0)
        a.add(reading(), atMs: 1000)
        a.add(reading(speaking: ["Ana"]), atMs: 1250)
        a.add(reading(), atMs: 2000)
        #expect(a.finish(atMs: 2000)?.spans == [MeetingNames.Span(name: "Ana", startMs: 0, endMs: 2000)])
    }

    @Test func anOpenTurnClosesAtTheEnd() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(reading(speaking: ["Ana"]), atMs: 1000)
        #expect(a.finish(atMs: 4000)?.spans == [MeetingNames.Span(name: "Ana", startMs: 1000, endMs: 4000)])
    }

    @Test func aGrowingCaptionLineIsOneCaption() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(reading(captions: [.init(name: "Ana", text: "so the")]), atMs: 0)
        a.add(reading(captions: [.init(name: "Ana", text: "so the plan is")]), atMs: 500)
        a.add(reading(captions: [.init(name: "Ben", text: "right")]), atMs: 1000)
        #expect(a.finish(atMs: 1000) == MeetingNames(
            source: .captions, roster: [], channel: nil, spans: [],
            captions: [MeetingNames.Caption(name: "Ana", startMs: 0, text: "so the plan is"), MeetingNames.Caption(name: "Ben", startMs: 1000, text: "right")]))
    }

    @Test func aCallWithNoNamesStillKeepsItsKey() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(RosterReading(call: "def-ghij-klm"), atMs: 0)
        #expect(a.finish(atMs: 1000) == MeetingNames(source: .roster, roster: [], channel: nil, spans: [], captions: nil, call: "def-ghij-klm"))
    }

    @Test func anotherCallsReadingIsLeftOut() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        let first = a.add(RosterReading(roster: ["Rafael"], call: "bcd-efgh-ijk", name: "Design review"), atMs: 0)
        let unread = a.add(RosterReading(roster: ["Oskar"]), atMs: 1000)
        let next = a.add(RosterReading(roster: ["Greta"], call: "cde-fghi-jkl", name: "Team standup"), atMs: 2000)
        #expect([first, unread, next] == [true, true, false])
        #expect(a.finish(atMs: 3000) == MeetingNames(
            source: .roster, roster: ["Rafael", "Oskar"], channel: nil, spans: [], captions: nil,
            call: "bcd-efgh-ijk", name: "Design review"))
    }

    @Test func onlyTheLockedCodeReadAgainShowsThisCall() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        #expect(!a.showsThisCall(RosterReading()))
        a.add(RosterReading(call: "bcd-efgh-ijk"), atMs: 0)
        #expect(a.showsThisCall(RosterReading(call: "bcd-efgh-ijk")))
        #expect(!a.showsThisCall(RosterReading(call: "cde-fghi-jkl")))
        #expect(!a.showsThisCall(RosterReading()))
    }

    @Test func anotherCallsNameIsLeftOutWhenNoCodeWasRead() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        let first = a.add(RosterReading(roster: ["Rafael"], name: "Design review"), atMs: 0)
        let same = a.add(RosterReading(roster: ["Oskar"], name: "Design review"), atMs: 1000)
        let next = a.add(RosterReading(roster: ["Greta"], name: "Team standup"), atMs: 2000)
        #expect([first, same, next] == [true, true, false])
        #expect(a.finish(atMs: 3000) == MeetingNames(
            source: .roster, roster: ["Rafael", "Oskar"], channel: nil, spans: [], captions: nil, name: "Design review"))
    }

    @Test func aFlickerShorterThanTheHoldIsOneTurn() {
        // Meet's highlight goes out between words.
        var a = RosterAccumulator(minimumSpanMs: 250, holdMs: 1000)
        for (ms, lit) in [(0, true), (250, false), (500, true), (750, false), (1000, false), (1250, false), (1500, false), (1750, false)] {
            a.add(reading(speaking: lit ? ["Ana"] : []), atMs: ms)
        }
        #expect(a.finish(atMs: 2000)?.spans == [MeetingNames.Span(name: "Ana", startMs: 0, endMs: 750)])
    }

    @Test func aPauseLongerThanTheHoldEndsTheTurn() {
        var a = RosterAccumulator(minimumSpanMs: 250, holdMs: 1000)
        a.add(reading(speaking: ["Ana"]), atMs: 0)
        a.add(reading(speaking: ["Ana"]), atMs: 1000)
        a.add(reading(), atMs: 1250)
        a.add(reading(), atMs: 2250)
        a.add(reading(speaking: ["Ana"]), atMs: 3000)
        a.add(reading(), atMs: 3500)
        #expect(a.finish(atMs: 4000)?.spans == [
            MeetingNames.Span(name: "Ana", startMs: 0, endMs: 1250), MeetingNames.Span(name: "Ana", startMs: 3000, endMs: 3500),
        ])
    }

    @Test func nothingReadIsNil() {
        var a = RosterAccumulator(minimumSpanMs: 250)
        a.add(reading(), atMs: 0)
        #expect(a.finish(atMs: 1000) == nil)
    }
}
