import CoreGraphics
import Testing
@testable import TypeMeIt

@MainActor
struct MeetingColumnsTests {
    /// A meeting under a minute reads in seconds, as on its page, not "0m".
    @Test func underAMinuteIsSeconds() {
        #expect(MeetingsTab.length(12_000) == "12s")
        #expect(MeetingsTab.length(59_600) == "59s")
    }

    @Test func pastAMinuteIsMinutesThenHours() {
        #expect(MeetingsTab.length(60_000) == "1m")
        #expect(MeetingsTab.length(36_300_000) == "10h 05m")
    }

    @Test func wideRowsKeepWhoAndWhereWhole() {
        let columns = MeetingColumns.fit(place: MeetingColumns.placeMax, rowWidth: 1400)
        #expect(columns == MeetingColumns.Widths(who: MeetingColumns.who, place: MeetingColumns.placeMax))
    }

    @Test func beforeLayoutWhoAndWhereAreWhole() {
        let columns = MeetingColumns.fit(place: MeetingColumns.placeMax, rowWidth: nil)
        #expect(columns == MeetingColumns.Widths(who: MeetingColumns.who, place: MeetingColumns.placeMax))
    }

    /// In the narrowest window who gives way to its least first, then where.
    @Test func narrowRowsShrinkWhoBeforeWhere() {
        let narrow = MeetingColumns.fit(place: MeetingColumns.placeMax, rowWidth: 660)
        #expect(narrow.who == MeetingColumns.whoMin)
        #expect(narrow.place < MeetingColumns.placeMax)
    }

    /// Once who and where give way, the meeting column holds its least
    /// width: ten more points of row all go to where.
    @Test func theMeetingColumnHoldsItsLeast() {
        let rowWidth: CGFloat = 660, step: CGFloat = 10
        let narrow = MeetingColumns.fit(place: MeetingColumns.placeMax, rowWidth: rowWidth)
        let wider = MeetingColumns.fit(place: MeetingColumns.placeMax, rowWidth: rowWidth + step)
        #expect(wider.who == narrow.who)
        #expect(wider.place - narrow.place == step)
    }
}
