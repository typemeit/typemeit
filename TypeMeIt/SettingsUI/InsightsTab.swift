import SwiftUI

struct InsightsTab: View {
    @State private var store = Store.shared
    @State private var meetingStore = MeetingStore.shared
    @State private var when = SquareWhen.any
    @State private var from = ""
    @State private var to = ""
    @State private var whenOpen = false
    /// The where box's content at its own height, before the row sizes it.
    @State private var whereHeight: CGFloat = 0
    /// Calendar cell under the pointer, as its `YYYY-MM-DD` key.
    /// The streak cell whose day is shown; a click on the box outside the
    /// cells lets it go.
    @State private var selectedDay: String?
    /// The figures, kept across redraws that change neither the filter nor
    /// the data: a hover on the calendar, a resize.
    @State private var cache = FiguresCache()
    /// 0 for the figures, 1 for voices.
    @State private var section = 0
    @State private var voicesUpdating = false

    /// The meetings the when filter leaves.
    private var shownMeetings: [Meeting] {
        let time = WhenFilter(when, from: from, to: to)
        return meetingStore.meetings.filter { time.contains($0.started) }
    }

    /// The dictations the when filter leaves.
    private var shownHistory: [HistoryEntry] {
        let time = WhenFilter(when, from: from, to: to)
        return store.history.filter { time.contains($0.timestamp) }
    }

    private func stats(_ meetings: [Meeting]) -> InsightsStats {
        Insights.compute(shownHistory.map(InsightRow.init), meetings: meetings.filter { $0.isDone && $0.recordedHere }.map {
            InsightMeeting(started: $0.started, appId: $0.app?.bundleId, appName: $0.app?.name)
        })
    }

    private static let gaugeMax = 200.0
    /// Tonal ramp of ink, darkest for the largest share. Indexed by rank.
    private static let ramp: [Color] = [
        DesignTokens.Colors.ink, DesignTokens.Colors.inkA64, DesignTokens.Colors.inkA48, DesignTokens.Colors.inkA32,
        DesignTokens.Colors.inkA20, DesignTokens.Colors.inkA12, DesignTokens.Colors.inkA08, DesignTokens.Colors.inkA04,
    ]
    private static func tone(_ rank: Int) -> Color { ramp[min(rank, ramp.count - 1)] }

    var body: some View {
        let (s, m) = cache.figures(for: figuresKey) {
            let shown = shownMeetings
            return (stats(shown), MeetingInsights.compute(shown))
        }
        VStack(spacing: 0) {
            toolbar
            if section == 1 {
                VoiceInsights(updating: $voicesUpdating)
            } else {
            // Scrolls only when the window is too short for the page.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 12) {
                        SquareStat(label: "words dictated", value: s.totalWords.formatted(), caption: monthCaption(s))
                        wpmCard(s)
                        SquareStat(label: "fixes", value: (s.dictionaryFixes + s.postProcessFixes).formatted(), caption: fixCaption(s))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    // The where box sets the row's height, rounded up to whole app
                    // rows, so the last app shown has the same room below it as
                    // the first has above; the rest of the apps scroll.
                    let rowBox = appsBoxHeight(covering: whereHeight)
                    HStack(alignment: .top, spacing: 12) {
                        SquareBox(title: "where") {
                            categories(s)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whereHeight = $0 }
                                .frame(height: rowBox, alignment: .top)
                        }
                        .frame(maxWidth: .infinity)
                        SquareBox(title: "apps · \(s.totalApps)") {
                            ScrollView { topApps(s) }
                                .scrollBounceBehavior(.basedOnSize)
                                .frame(height: rowBox)
                        }
                        .frame(width: 330)
                    }
                    SquareBox(title: s.currentStreak > 0 ? "\(s.currentStreak) day streak · longest \(s.longestStreak)" : "streak · longest \(s.longestStreak)") {
                        calendar(s)
                    }
                    ColumnsOrStack {
                        SquareBox(title: "length") { length(s) }
                        SquareBox(title: "speed") { speed(s) }
                    }
                    meetings(m)
                }
                .padding([.horizontal, .bottom], 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    /// The figures and voices tabs, where this build has meetings, and the
    /// when filter, which only the figures use.
    private var toolbar: some View {
        let time = WhenFilter(when, from: from, to: to)
        return HStack(spacing: 16) {
            if Sandbox.hasMeetings {
                SquareTabStrip(tabs: [SquareTab(name: "overview"), SquareTab(name: "voices", state: voicesUpdating ? .running : .idle)],
                               picked: $section)
            }
            if section == 0 {
                SquareFilter(label: time.label, active: time.narrows, clear: { when = .any; from = ""; to = "" }, open: $whenOpen) {
                    SquareWhenPicker(when: $when, from: $from, to: $to)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 16)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private var figuresKey: FiguresCache.Key {
        FiguresCache.Key(when: when, from: from, to: to,
                         today: Calendar.current.startOfDay(for: .now),
                         history: store.revision, meetings: meetingStore.revision)
    }

    /// What an empty box says: nothing has happened, or nothing in the time
    /// the filter leaves.
    private var empty: String { WhenFilter(when, from: from, to: to).narrows ? "no matches" : "nothing yet" }

    /// Time in meetings, your share of the talk on calls, and how long one runs.
    private func meetings(_ m: MeetingStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("meetings").font(Square.mono(11)).foregroundStyle(DesignTokens.Colors.ink2)
            HStack(alignment: .top, spacing: 12) {
                SquareStat(label: "in meetings", value: m.meetings == 0 ? "–" : InsightsTab.span(m.totalMs),
                           caption: m.meetings == 0 ? empty : "\(counted(m.meetings, "meeting")) · \(InsightsTab.span(m.thisMonthMs)) this month")
                SquareStat(label: "you talked", value: m.callTalkMs == 0 ? "–" : "\(Int((Double(m.yourTalkMs) / Double(m.callTalkMs) * 100).rounded()))%",
                           caption: m.callTalkMs == 0 ? "no calls yet" : "of the talk on calls · \(InsightsTab.span(m.yourTalkMs))")
                SquareStat(label: "typical meeting", value: m.medianMs.map { Meeting.durationLabel(.milliseconds($0)) } ?? "–",
                           caption: typicalCaption(m))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `longest 47m · most on slack`.
    private func typicalCaption(_ m: MeetingStats) -> String {
        guard let longest = m.longestMs else { return empty }
        let most = m.topApp.map { " · most on \($0.lowercased())" } ?? ""
        return "longest \(Meeting.durationLabel(.milliseconds(longest)))" + most
    }

    private func monthCaption(_ s: InsightsStats) -> String {
        let delta: String
        if s.wordsPreviousMonthSoFar > 0 {
            let pct = Int((Double(s.wordsThisMonth - s.wordsPreviousMonthSoFar) / Double(s.wordsPreviousMonthSoFar) * 100).rounded())
            delta = (pct >= 0 ? "+" : "") + "\(pct)% this month"
        } else {
            delta = "\(s.wordsThisMonth.formatted()) this month"
        }
        return "\(delta) · \(counted(s.totalDictations, "dictation"))"
    }

    /// The fixes as a share of everything dictated, then the two kinds of fix
    /// they are made of.
    private func fixCaption(_ s: InsightsStats) -> String {
        // Each count keeps its noun on its line: "17 clean-ups", never "17" then "clean-ups".
        let breakdown = [counted(s.dictionaryFixes, "word"), counted(s.postProcessFixes, "clean-up")]
            .map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
            .joined(separator: " · ")
        guard s.totalWords > 0 else { return breakdown }
        let share = Double(s.dictionaryFixes + s.postProcessFixes) / Double(s.totalWords) * 100
        return String(format: "%.1f%% of words · ", share) + breakdown
    }

    private static let percentileColumns: [(name: String, value: KeyPath<Percentiles, Int>)] = [
        ("p50", \.p50), ("p75", \.p75), ("p90", \.p90), ("p95", \.p95),
    ]
    private static let percentileColumnWidth: CGFloat = 56

    /// How long one dictation runs and how much it says, by percentile.
    private func length(_ s: InsightsStats) -> some View {
        VStack(spacing: 0) {
            percentileHeader
            percentileRow("speech", s.audioMs, InsightsTab.duration)
            SquareRule(color: DesignTokens.Colors.inkA20)
            percentileRow("words", s.wordsPerDictation, { $0.formatted() })
        }
    }

    /// How long each half of the pipeline takes over one dictation, by
    /// percentile, so the slow tail shows next to the typical run.
    private func speed(_ s: InsightsStats) -> some View {
        VStack(spacing: 0) {
            percentileHeader
            percentileRow("speech", s.transcribeMs, InsightsTab.duration)
            SquareRule(color: DesignTokens.Colors.inkA20)
            percentileRow("apple intelligence", s.cleanUpMs, InsightsTab.duration,
                          detail: s.cleanUpMs == nil ? "no clean-ups yet" : nil)
        }
    }

    private var percentileHeader: some View {
        HStack(spacing: 12) {
            Spacer()
            ForEach(InsightsTab.percentileColumns, id: \.name) { column in
                Text(column.name).font(Square.mono(10)).foregroundStyle(DesignTokens.Colors.ink3)
                    .frame(width: InsightsTab.percentileColumnWidth, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 4)
    }

    private func percentileRow(_ label: String, _ value: Percentiles?, _ format: @escaping (Int) -> String, detail: String? = nil) -> some View {
        HStack(spacing: 12) {
            Text(label).font(Square.sans(12)).fixedSize()
            Spacer()
            if let detail { Text(detail).font(Square.sans(11)).foregroundStyle(DesignTokens.Colors.ink3).fixedSize() }
            ForEach(InsightsTab.percentileColumns, id: \.name) { column in
                Text(value.map { format($0[keyPath: column.value]) } ?? "–")
                    .font(Square.mono(12)).foregroundStyle(DesignTokens.Colors.ink2)
                    .frame(width: InsightsTab.percentileColumnWidth, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// Milliseconds under a second, seconds above it.
    private static func duration(_ ms: Int) -> String {
        ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000)
    }

    /// `2.5× faster than typing · 4.2 h saved`, or `slower than typing`
    /// with no saving when speaking came out slower; the gauge under it
    /// gives both speeds.
    private func wpmCaption(_ s: InsightsStats) -> String {
        guard let wpm = s.wordsPerMinute, wpm > 0 else { return "not yet" }
        guard wpm >= Insights.typingWPM else { return "slower than typing" }
        let faster = String(format: "%.1f× faster than typing", wpm / Insights.typingWPM)
        guard let saved = s.timeSavedMs, saved > 0 else { return faster }
        return "\(faster) · \(InsightsTab.span(saved)) saved"
    }

    /// Minutes under an hour, hours above it. The space before the unit
    /// doesn't break, so a wrapped caption never leaves "h saved" alone.
    private static func span(_ ms: Int) -> String {
        let minutes = Double(ms) / 60_000
        return minutes < 60 ? "\(Int(minutes.rounded()))\u{00A0}min" : String(format: "%.1f\u{00A0}h", minutes / 60)
    }

    private func wpmCard(_ s: InsightsStats) -> some View {
        let wpm = s.wordsPerMinute ?? 0
        return SquareStat(label: "words per minute", value: wpm > 0 ? "\(Int(wpm.rounded()))" : "–", caption: wpmCaption(s)) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(DesignTokens.Colors.inkA08).frame(height: 6)
                    Rectangle().fill(DesignTokens.Colors.ink).frame(width: geo.size.width * min(1, wpm / InsightsTab.gaugeMax), height: 6)
                    Rectangle().fill(DesignTokens.Colors.ink2).frame(width: 1.5, height: 12)
                        .offset(x: geo.size.width * (Insights.typingWPM / InsightsTab.gaugeMax), y: 0)
                }
            }
            .frame(height: 12).padding(.top, 8)
            HStack { Text("typing \(Int(Insights.typingWPM))"); Spacer(); Text("you \(Int(wpm.rounded()))") }.font(Square.mono(10)).foregroundStyle(DesignTokens.Colors.ink3)
        }
    }

    private func categories(_ s: InsightsStats) -> some View {
        let total = max(1, s.categories.reduce(0) { $0 + $1.dictations })
        return VStack(alignment: .leading, spacing: 10) {
            if s.categories.isEmpty {
                Text(empty).font(Square.sans(12)).foregroundStyle(DesignTokens.Colors.ink2)
            } else {
                GeometryReader { geo in
                    let shown = s.categories.filter { $0.dictations > 0 }
                    let usable = geo.size.width - 2 * CGFloat(max(0, shown.count - 1))
                    HStack(spacing: 2) {
                        ForEach(Array(s.categories.enumerated()), id: \.element.category) { i, c in
                            if c.dictations > 0 {
                                Rectangle().fill(InsightsTab.tone(i))
                                    .frame(width: usable * CGFloat(c.dictations) / CGFloat(total))
                            }
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                    .clipped()
                }
                .frame(height: 10)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    ForEach(Array(s.categories.enumerated()), id: \.element.category) { i, c in
                        HStack(spacing: 6) {
                            Rectangle().fill(InsightsTab.tone(i)).frame(width: 8, height: 8)
                            Text(c.category.displayName.lowercased()).font(Square.sans(12))
                            Spacer()
                            Text("\(Int((Double(c.dictations) / Double(total) * 100).rounded()))%").font(Square.mono(12)).foregroundStyle(DesignTokens.Colors.ink2)
                        }
                    }
                }
            }
        }
        .padding(14)
    }

    /// One app row, and the room above the first and below the last.
    private static let appRowHeight: CGFloat = 26
    private static let appsPadding: CGFloat = 8

    /// The least height of whole app rows, with their padding, that is at
    /// least `height`.
    private func appsBoxHeight(covering height: CGFloat) -> CGFloat {
        let rows = max(1, ((height - 2 * InsightsTab.appsPadding) / InsightsTab.appRowHeight).rounded(.up))
        return 2 * InsightsTab.appsPadding + rows * InsightsTab.appRowHeight
    }

    private func topApps(_ s: InsightsStats) -> some View {
        let meetings = s.topApps.map { $0.meetings > 0 ? counted($0.meetings, "meeting") : "" }
        let meetingsWidth = max(InsightsTab.meetingsColumnWidth,
                                meetings.map { ($0 as NSString).size(withAttributes: [.font: Square.appKitMono(12)]).width.rounded(.up) }.max() ?? 0)
        return VStack(spacing: 0) {
            if s.topApps.isEmpty {
                Text(empty).font(Square.sans(12)).foregroundStyle(DesignTokens.Colors.ink2)
                    .frame(maxWidth: .infinity, minHeight: InsightsTab.appRowHeight, alignment: .leading)
            }
            ForEach(Array(s.topApps.enumerated()), id: \.element.name) { i, a in
                HStack(spacing: 10) {
                    Text(a.name.lowercased()).font(Square.sans(12)).lineLimit(1).help(a.name.lowercased())
                    Spacer()
                    Text(a.words > 0 ? counted(a.words, "word") : "").font(Square.mono(12)).foregroundStyle(DesignTokens.Colors.ink2)
                        .fixedSize()
                    Text(meetings[i]).font(Square.mono(12)).foregroundStyle(DesignTokens.Colors.ink2)
                        .frame(width: meetingsWidth, alignment: .trailing)
                }
                .frame(height: InsightsTab.appRowHeight)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, InsightsTab.appsPadding)
    }

    /// Fits `12 meetings` in the apps list; it grows to fit more.
    private static let meetingsColumnWidth: CGFloat = 84

    private static let calendarWeeks = 16

    /// One cell a day for the last sixteen weeks, shaded by how many
    /// dictations it saw; a day with only a meeting takes the lightest active
    /// shade. Clicking a cell puts its date and counts where the legend sits,
    /// so nothing moves.
    private func calendar(_ s: InsightsStats) -> some View {
        let byDate = Dictionary(uniqueKeysWithValues: s.activity.map { ($0.date, $0) })
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weeks = InsightsTab.calendarWeeks
        let start = cal.date(byAdding: .day, value: -(weeks * 7 - 1), to: today)!
        let maxCount = max(1, s.activity.map(\.dictations).max() ?? 1)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return HStack(alignment: .bottom, spacing: 12) {
            HStack(spacing: 3) {
                ForEach(0..<weeks, id: \.self) { w in
                    VStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { d in
                            let date = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                            let key = f.string(from: date)
                            let n = byDate[key]?.dictations ?? 0
                            let met = (byDate[key]?.meetings ?? 0) > 0
                            Rectangle()
                                .fill(DesignTokens.Colors.ink.opacity(n == 0 ? (met ? 0.3 : 0.08) : 0.3 + 0.7 * Double(n) / Double(maxCount)))
                                .frame(width: 11, height: 11)
                                .overlay(Rectangle().strokeBorder(DesignTokens.Colors.ink, lineWidth: selectedDay == key ? 1 : 0))
                                .onTapGesture { selectedDay = selectedDay == key ? nil : key }
                        }
                    }
                }
            }
            Spacer()
            if let shown = selectedDay {
                Text(InsightsTab.dayCaption(shown, byDate[shown]))
                    .font(Square.mono(10)).foregroundStyle(DesignTokens.Colors.ink3)
            } else {
                HStack(spacing: 4) {
                    Text("less").font(Square.mono(10)).foregroundStyle(DesignTokens.Colors.ink3)
                    ForEach([0.08, 0.3, 0.55, 0.8, 1.0], id: \.self) { o in Rectangle().fill(DesignTokens.Colors.ink.opacity(o)).frame(width: 9, height: 9) }
                    Text("more").font(Square.mono(10)).foregroundStyle(DesignTokens.Colors.ink3)
                }
            }
        }
        .padding(14)
        .contentShape(Rectangle())
        .onTapGesture { selectedDay = nil }
    }

    /// `thu 12 sep · 14 dictations · 1,203 words · 2 meetings`, or `thu 12 sep · nothing`.
    static func dayCaption(_ key: String, _ day: DayActivity?) -> String {
        let iso = DateFormatter(); iso.dateFormat = "yyyy-MM-dd"
        let shown = DateFormatter(); shown.dateFormat = "EEE d MMM"
        let date = iso.date(from: key).map { shown.string(from: $0).lowercased() } ?? key
        guard let day, day.dictations > 0 || day.meetings > 0 else { return "\(date) · nothing" }
        var parts = [date]
        if day.dictations > 0 { parts += [counted(day.dictations, "dictation"), counted(day.words, "word")] }
        if day.meetings > 0 { parts.append(counted(day.meetings, "meeting")) }
        return parts.joined(separator: " · ")
    }
}

/// The insights page's figures and what they were worked out from.
@MainActor private final class FiguresCache {
    struct Key: Equatable {
        let when: SquareWhen
        let from: String
        let to: String
        /// The when presets move on at midnight.
        let today: Date
        let history: Int
        let meetings: Int
    }

    private var key: Key?
    private var figures: (InsightsStats, MeetingStats)?

    func figures(for key: Key, compute: () -> (InsightsStats, MeetingStats)) -> (InsightsStats, MeetingStats) {
        if key == self.key, let figures { return figures }
        let fresh = compute()
        self.key = key
        figures = fresh
        return fresh
    }
}
