import AppKit
import SwiftUI

/// The meetings page (docs/meetings.md 7.11): every meeting by day, filtered
/// by where, who and when, with what records now in a band above. A row says
/// how its transcription stands; a click opens the meeting's own page.
struct MeetingsTab: View {
    /// Shows the settings group that holds the meeting settings.
    var showSettings: () -> Void = {}
    @State private var store = MeetingStore.shared
    @State private var coordinator = MeetingCoordinator.shared
    @State private var settings = Settings.shared
    @State private var appState = AppState.shared
    @State private var diarizer = DiarizerModelStore.shared
    @State private var search = ""
    /// The where filter: an app's name, or a channel.
    @State private var place: String?
    /// The who filter: meetings with everyone in it.
    @State private var people: Set<String> = []
    @State private var when = SquareWhen.any
    @State private var from = ""
    @State private var to = ""
    @State private var whereOpen = false
    @State private var whoOpen = false
    @State private var whenOpen = false
    @State private var selection = ListSelection()
    @State private var boxFrames = ListBoxFrames()
    @State private var deletingPicked = false
    /// The meeting shown as its own page, or nil for the list.
    @State private var open: UUID?
    /// The page opens on its first unknown speaker's field.
    @State private var nameOnOpen = false
    /// The rows' width, which decides how much who and where give way.
    @State private var rowWidth: CGFloat?

    var body: some View {
        Group {
            if let id = open, let meeting = store.meeting(id) {
                MeetingPage(meeting: meeting, find: search.trimmingCharacters(in: .whitespaces), nameFirst: nameOnOpen) { open = nil }
                    // A meeting revealed over another's page gets a page of its own,
                    // not the last one's voice suggestions, open field and find.
                    .id(id)
            } else if store.meetings.isEmpty, coordinator.recording == nil {
                VStack(spacing: 0) {
                    SquarePageHeader(title: "meetings")
                    MeetingsFirstRun(record: { coordinator.recordRoom() }, showSettings: showSettings)
                }
            } else {
                list
            }
        }
        .onAppear(perform: reveal)
        .onChange(of: appState.revealMeeting) { _, _ in reveal() }
        // The sidebar's meetings: back to every meeting.
        .onChange(of: appState.sidebarClicks[.meetings]) { _, _ in
            open = nil
            search = ""
            place = nil
            people = []
            when = .any
            from = ""
            to = ""
        }
        .onChange(of: store.meetings.map(\.id)) { _, ids in
            if let id = open, !ids.contains(id) { open = nil }
            selection.picked.formIntersection(ids)
        }
    }

    /// The pill's `show` opens the meeting it names.
    private func reveal() {
        guard let id = appState.revealMeeting else { return }
        appState.revealMeeting = nil
        open = id
    }

    private var list: some View {
        let rows = filtered
        return VStack(alignment: .leading, spacing: 0) {
            SquarePageHeader(title: "meetings", count: counted(store.meetings.count, "meeting"), status: status,
                             linkTitle: "meeting settings", onLink: showSettings)
            toolbar(shown: rows.count)
            if let live = coordinator.recording { MeetingsLiveBand(live: live) }
            modelStatus
            if store.meetings.isEmpty {
                message { Text("nothing yet") }
            } else if rows.isEmpty {
                message {
                    HStack(spacing: 6) {
                        Text("no meetings match ·")
                        SquareLink(title: "clear the filters", size: 12, color: DesignTokens.Colors.ink2, action: clearFilters)
                    }
                }
            } else {
                let columns = MeetingColumns.fit(place: MeetingColumns.place(rows), rowWidth: rowWidth)
                MeetingColumns.head(columns).padding(.horizontal, SquareListColumns.page)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width - 2 * SquareListColumns.page } action: { rowWidth = $0 }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(MeetingsTab.lines(rows)) { line in
                            switch line {
                            case .day(_, let day, let date, let total):
                                SquareDayHeader(day: day, date: date, total: total, totalWidth: MeetingColumns.total(columns), trailing: MeetingColumns.trail)
                            case .row(let meeting):
                                MeetingRow(meeting: meeting, columns: columns, picked: $selection.box(meeting.id) { filtered.map(\.id) },
                                           drag: $selection.drag(meeting.id, frames: boxFrames) { filtered.map(\.id) },
                                           picking: !selection.picked.isEmpty,
                                           open: {
                                               nameOnOpen = false
                                               open = meeting.id
                                           },
                                           name: {
                                               nameOnOpen = true
                                               open = meeting.id
                                           },
                                           stop: { coordinator.stopTranscribing(meeting.id) })
                            }
                        }
                    }
                    .coordinateSpace(.named(squareListSpace))
                    .padding(.horizontal, SquareListColumns.page)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private func message(@ViewBuilder _ text: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            text()
                .font(Square.mono(12))
                .foregroundStyle(DesignTokens.Colors.ink2)
                .padding(.top, 40)
                .padding(.leading, SquareListColumns.page + SquareListColumns.lead)
            Spacer(minLength: 0)
        }
    }

    /// Whether calls are asked about, and what the meetings take up.
    private var status: String {
        let asks = settings.meetingAsk ? "asks when a call starts" : "never asks"
        guard let usage = store.diskUsage else { return asks }
        return "\(asks) · \(ByteCountFormatter.string(fromByteCount: usage, countStyle: .file).lowercased())"
    }

    private func toolbar(shown: Int) -> some View {
        HStack(spacing: 8) {
            SquareField(placeholder: "search", text: $search, icon: "akar-search", findKey: true).frame(width: 220)
            SquareFilter(label: place ?? "where", active: place != nil, clear: { place = nil }, open: $whereOpen) {
                let items = whereItems
                SquareMenuList(items: items.map(\.item), minWidth: 232) { i in
                    place = items[i].value
                    whereOpen = false
                }
            }
            SquareFilter(label: people.isEmpty ? "who" : people.sorted().joined(separator: ", "), active: !people.isEmpty,
                         clear: { people = [] }, open: $whoOpen) {
                WhoMenu(people: $people, counts: personCounts)
            }
            SquareFilter(label: whenLabel, active: whenActive, clear: { when = .any; from = ""; to = "" }, open: $whenOpen) {
                SquareWhenPicker(when: $when, from: $from, to: $to)
            }
            Spacer(minLength: 0)
            if filtering, !store.meetings.isEmpty {
                Text("\(shown.formatted()) of \(store.meetings.count.formatted())")
                    .font(Square.mono(11))
                    .foregroundStyle(DesignTokens.Colors.ink2)
                Button("clear", action: clearFilters).buttonStyle(SquareButtonStyle(kind: .quiet, small: true))
            }
            if !selection.picked.isEmpty {
                let doomed = selection.picked.subtracting(coordinator.liveIDs)
                Button("delete \(selection.picked.count)") { deletingPicked.toggle() }
                    .buttonStyle(SquareButtonStyle())
                    .squareConfirmDelete(isPresented: $deletingPicked, title: "delete \(counted(doomed.count, "meeting"))?",
                                         detail: SquareDeleteConfirm.gone(doomed.count)) {
                        store.delete(ids: doomed)
                        selection.picked = []
                    }
            }
        }
        .padding(.top, 16)
        .padding(.horizontal, SquareListColumns.page)
        .padding(.bottom, 14)
    }

    /// The speaker model, while it downloads or when it could not.
    @ViewBuilder private var modelStatus: some View {
        switch diarizer.state {
        case .downloading(let received, let total):
            let fraction = Double(received) / Double(max(total, 1))
            HStack(spacing: 12) {
                Text("downloading the speaker model · \(Int(fraction * 100))%")
                    .font(Square.mono(11))
                    .foregroundStyle(DesignTokens.Colors.ink2)
                SquareBar(fraction: fraction)
            }
            .padding(.horizontal, SquareListColumns.page + SquareListColumns.lead)
            .padding(.bottom, 12)
        case .verifying:
            Text("checking the speaker model…")
                .font(Square.mono(11))
                .foregroundStyle(DesignTokens.Colors.ink2)
                .padding(.horizontal, SquareListColumns.page + SquareListColumns.lead)
                .padding(.bottom, 12)
        case .failed:
            HStack(spacing: 10) {
                SquareFailure(text: "the speaker model didn't download")
                Button("retry") { diarizer.download() }.buttonStyle(SquareButtonStyle(small: true))
            }
            .padding(.horizontal, SquareListColumns.page + SquareListColumns.lead)
            .padding(.bottom, 12)
        case .missing, .installed:
            EmptyView()
        }
    }

    // MARK: Filtering

    private var filtering: Bool {
        place != nil || !people.isEmpty || whenActive || !search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func clearFilters() {
        place = nil
        people = []
        when = .any
        from = ""
        to = ""
        search = ""
    }

    private var filtered: [Meeting] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let time = WhenFilter(when, from: from, to: to)
        return store.meetings.filter { m in
            if let place, MeetingsTab.app(of: m) != place, MeetingsTab.channel(of: m) != place { return false }
            if !people.isEmpty, !people.isSubset(of: Set(MeetingsTab.others(in: m))) { return false }
            if !time.contains(m.started) { return false }
            if !q.isEmpty, !MeetingsTab.matches(m, q) { return false }
            return true
        }
    }

    /// Whether the search finds `query` in the meeting's title, summary,
    /// speakers' names or what was said.
    nonisolated static func matches(_ meeting: Meeting, _ query: String) -> Bool {
        let fields = [meeting.shownTitle, meeting.summary ?? ""] + meeting.speakers.map(\.name) + meeting.paragraphs.map(\.text)
        return fields.contains { TextSearch.matches($0, query) }
    }

    /// The meeting's app, as the list and the where filter name it.
    static func app(of meeting: Meeting) -> String {
        meeting.kind == .room ? "room" : meeting.app?.name.lowercased() ?? "call"
    }

    /// A huddle's channel, which the where filter lists under its app.
    static func channel(of meeting: Meeting) -> String? { meeting.names?.channel }

    /// What the who filter calls every speaker still labelled by number.
    nonisolated static let unknownPerson = "unknown"

    /// Everyone in it but you, by the names they go by; every speaker still
    /// labelled by number is the one `unknownPerson`.
    nonisolated static func others(in meeting: Meeting) -> [String] {
        meeting.speakers.filter { !$0.isYou }.map { SpeakerAssign.isUnknown($0) ? unknownPerson : $0.name }
    }

    /// "Any app", then each app by how many meetings it had, its channels
    /// under it.
    private var whereItems: [(value: String?, item: SquareMenuList.Item)] {
        var apps: [String: Int] = [:]
        var channels: [String: [String: Int]] = [:]
        for m in store.meetings {
            let app = MeetingsTab.app(of: m)
            apps[app, default: 0] += 1
            if let channel = MeetingsTab.channel(of: m) { channels[app, default: [:]][channel, default: 0] += 1 }
        }
        var out: [(value: String?, item: SquareMenuList.Item)] = [
            (nil, SquareMenuList.Item(label: "any app", checked: place == nil, count: store.meetings.count.formatted())),
        ]
        for (app, count) in apps.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) {
            out.append((app, SquareMenuList.Item(label: app, checked: place == app, count: count.formatted())))
            for (channel, n) in (channels[app] ?? [:]).sorted(by: { $0.key < $1.key }) {
                out.append((channel, SquareMenuList.Item(label: channel, checked: place == channel, count: n.formatted(), indent: true)))
            }
        }
        return out
    }

    /// Everyone met, by how many meetings they were in.
    private var personCounts: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for m in store.meetings {
            for name in Set(MeetingsTab.others(in: m)) { counts[name, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    private var whenActive: Bool { WhenFilter(when, from: from, to: to).narrows }

    private var whenLabel: String { WhenFilter(when, from: from, to: to).label }

    // MARK: Rows

    /// The meetings under a line for each day, newest first, the day saying
    /// how many there were and how long they ran.
    static func lines(_ rows: [Meeting], calendar: Calendar = .current) -> [DayLine<Meeting>] {
        DayLine.lines(rows, on: \.started, total: { day in
            "\(counted(day.count, "meeting")) · \(MeetingsTab.length(day.reduce(0) { $0 + $1.durationMs }))"
        }, calendar: calendar)
    }

    /// "45s" under a minute, "11m", or "1h 12m" past the hour.
    static func length(_ ms: Int) -> String {
        guard ms >= 60_000 else { return Meeting.durationLabel(.milliseconds(ms)) }
        let minutes = Int((Double(ms) / 60_000).rounded())
        return minutes >= 60 ? String(format: "%dh %02dm", minutes / 60, minutes % 60) : "\(minutes)m"
    }
}

/// The meetings list's own columns beside the shared ones: who, where and
/// its length. The head, the days and the rows share them.
enum MeetingColumns {
    static let who: CGFloat = 170
    /// The narrowest who gets in a narrow window before where gives way too.
    static let whoMin: CGFloat = 100
    /// The narrowest the meeting column gets while who and where can give
    /// way: room for a title and the line under it, such as a failure and
    /// its retry.
    static let meetingMin: CGFloat = 200
    /// The widest the where column grows before names truncate.
    static let placeMax: CGFloat = 160
    /// How tall and wide a meeting's square is drawn, so it fits the row.
    static let square: CGFloat = 30

    /// The widths of who and where in one list.
    struct Widths: Equatable {
        var who: CGFloat
        var place: CGFloat
    }

    /// The where column's own name, the narrowest it gets.
    @MainActor private static var placeHead: CGFloat {
        ("where" as NSString).size(withAttributes: [.font: Square.appKitMono(12)]).width.rounded(.up)
    }

    /// The where column fits the widest app or channel shown, up to placeMax.
    @MainActor static func place(_ meetings: [Meeting]) -> CGFloat {
        let font = Square.appKitMono(11)
        let widest = meetings.map { (MeetingsTab.app(of: $0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(placeMax, max(widest.rounded(.up), placeHead))
    }

    /// Who at its full width and where at `place`, while rows `rowWidth`
    /// wide leave the meeting column `meetingMin`; past that who gives way,
    /// down to `whoMin`, and then where.
    @MainActor static func fit(place: CGFloat, rowWidth: CGFloat?) -> Widths {
        guard let rowWidth else { return Widths(who: who, place: place) }
        // The select box and the columns that keep their width, with the
        // five gaps between the row's six columns.
        let fixed = SquareListColumns.lead + SquareListColumns.time + square + length + trail + 5 * SquareListColumns.gap
        let room = rowWidth - fixed - meetingMin
        let fittedWho = min(who, max(whoMin, room - place))
        return Widths(who: fittedWho, place: min(place, max(placeHead, room - fittedWho)))
    }

    static let length: CGFloat = 48
    /// How far the columns sit inside the row's right edge.
    static let trail: CGFloat = 12
    /// A day's total sits over who, where and the length.
    static func total(_ columns: Widths) -> CGFloat { columns.who + columns.place + length + 2 * SquareListColumns.gap }

    static func head(_ columns: Widths) -> some View {
        SquareListHead(trailing: trail) {
            Text("time").frame(width: SquareListColumns.time, alignment: .leading)
            Text("meeting").frame(maxWidth: .infinity, alignment: .leading)
            Text("who").frame(width: columns.who, alignment: .leading)
            Text("where").frame(width: columns.place, alignment: .leading)
            Text("length").frame(width: length, alignment: .trailing)
        }
    }
}

/// What records now: where, how loud each side is, the time so far, and
/// stop. It names no one. Its own view, so the levels, which change with
/// every audio buffer, and the second's tick redraw only the band.
private struct MeetingsLiveBand: View {
    let live: MeetingCoordinator.Live
    @State private var coordinator = MeetingCoordinator.shared
    @State private var store = MeetingStore.shared

    var body: some View {
        TimelineView(.periodic(from: live.started, by: 1)) { timeline in
            SquareLiveBand(place: live.kind == .room ? "the room" : store.meeting(live.id)?.app?.name.lowercased() ?? "a call",
                           time: TranscriptRender.timestamp(ms: Int(max(0, timeline.date.timeIntervalSince(live.started)) * 1000)),
                           you: Double(coordinator.levels.mic),
                           call: coordinator.levels.others.map(Double.init),
                           stop: { coordinator.stopMeeting() },
                           transcribeNow: { coordinator.transcribeNow() },
                           transcribeBusy: coordinator.snapshotting)
        }
        .padding(.horizontal, SquareListColumns.page)
        .padding(.bottom, 12)
    }
}

/// The square of the meeting being recorded: the recorder's levels, kept as
/// a short history so each column of `SquareLevels` is a recent moment. Its
/// own view, so the levels redraw only the square.
struct LiveLevelsSquare: View {
    /// How often a column's worth of level is taken.
    private static let sample = Duration.milliseconds(100)

    let side: CGFloat
    @State private var coordinator = MeetingCoordinator.shared
    @State private var you: [Double] = []
    @State private var call: [Double]?

    var body: some View {
        SquareLevels(you: you, call: call, side: side)
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: LiveLevelsSquare.sample)
                    let levels = coordinator.levels
                    you = Array((you + [Double(levels.mic)]).suffix(SquareLevels.columns))
                    call = levels.others.map { Array(((call ?? []) + [Double($0)]).suffix(SquareLevels.columns)) }
                }
            }
    }
}

/// A meeting in the list: its select box under the pointer, when, its title
/// over its summary or how its transcription stands, who was in it, where
/// and how long. A click on the rest opens its page.
private struct MeetingRow: View {
    let meeting: Meeting
    let columns: MeetingColumns.Widths
    @Binding var picked: Bool
    let drag: ListBoxDrag
    /// Something is picked, so every box shows.
    let picking: Bool
    let open: () -> Void
    /// Opens the page on its first unknown speaker.
    let name: () -> Void
    let stop: () -> Void
    @State private var coordinator = MeetingCoordinator.shared
    @State private var store = MeetingStore.shared
    @State private var diarizer = DiarizerModelStore.shared
    @State private var hovering = false
    /// The fingerprint, worked out again only
    /// when the meeting changes.
    @State private var square: MeetingFingerprint?

    var body: some View {
        HStack(spacing: SquareListColumns.edge) {
            Toggle("select", isOn: $picked)
                .toggleStyle(SquareTickStyle(faint: true))
                .labelsHidden()
                .listBoxDrag(drag)
                .frame(width: SquareListColumns.tick)
                .opacity(hovering || picking || picked ? 1 : 0)
                .help(picked ? "deselect" : "select · drag or shift-click for a range")
            Button(action: open) {
                HStack(alignment: .center, spacing: SquareListColumns.gap) {
                    Text(meeting.started.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .font(Square.mono(12))
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Colors.ink2)
                        .frame(width: SquareListColumns.time, alignment: .leading)
                    if coordinator.recording?.id == meeting.id {
                        LiveLevelsSquare(side: MeetingColumns.square)
                    } else {
                        SquareFingerprint(content: .of(meeting, square, coordinator: coordinator),
                                          cell: MeetingColumns.square / CGFloat(MeetingFingerprint.side))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(meeting.shownTitle)
                            .font(Square.sans(13.5))
                            .foregroundStyle(DesignTokens.Colors.ink)
                            .lineLimit(1)
                            .help(meeting.shownTitle)
                        state
                            .hidden()
                            .anchorPreference(key: MeetingStateBounds.self, value: .bounds) { $0 }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Text(people.count > 1 ? "\(people.count)" : "")
                            .font(Square.mono(11))
                            .monospacedDigit()
                            .foregroundStyle(DesignTokens.Colors.ink3)
                            .frame(width: 16, alignment: .leading)
                        Text(whoLine)
                            .font(Square.sans(12))
                            .foregroundStyle(DesignTokens.Colors.ink2)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(width: columns.who, alignment: .leading)
                    .help("\(counted(people.count, "person")): \(whoLine)")
                    Text(MeetingsTab.app(of: meeting))
                        .font(Square.mono(11))
                        .foregroundStyle(DesignTokens.Colors.ink3)
                        .lineLimit(1)
                        .frame(width: columns.place, alignment: .leading)
                        .help(MeetingsTab.app(of: meeting))
                    // A length never truncates or wraps; "10h 05m" reaches
                    // into the gap before it.
                    Text(MeetingsTab.length(meeting.durationMs))
                        .font(Square.mono(12))
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Colors.ink)
                        .fixedSize()
                        .frame(width: MeetingColumns.length, alignment: .trailing)
                }
                .padding(.leading, SquareListColumns.inset)
                .padding(.trailing, MeetingColumns.trail)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The state's own buttons sit over the row's, not inside its
            // label, where the keyboard and VoiceOver would not reach them.
            .overlayPreferenceValue(MeetingStateBounds.self) { stateBounds in
                GeometryReader { geometry in
                    if let stateBounds {
                        let stateFrame = geometry[stateBounds]
                        state
                            .frame(width: stateFrame.width, height: stateFrame.height, alignment: .leading)
                            .offset(x: stateFrame.minX, y: stateFrame.minY)
                    }
                }
            }
        }
        .background(hovering ? DesignTokens.Colors.inkA04 : .clear)
        .overlay(alignment: .top) { SquareRule() }
        .onHover { hovering = $0 }
        .onChange(of: meeting, initial: true) { _, changed in square = changed.fingerprint }
    }

    /// Everyone else with a name first, then you.
    private var people: [String] {
        let others = meeting.speakers.filter { !$0.isYou && !SpeakerAssign.isUnknown($0) }.map(\.name)
        return others + (meeting.speakers.contains(where: \.isYou) ? ["you"] : [])
    }

    private var whoLine: String { people.joined(separator: ", ") }

    /// The summary, or while it transcribes how far it has got and a pause,
    /// or what the meeting is waiting for. Its text lets clicks through to
    /// the row's button under it.
    @ViewBuilder private var state: some View {
        switch MeetingState.phase(meeting, coordinator: coordinator, store: store, diarizer: diarizer) {
        case .transcribing(let run):
            // Finding speakers and summarising show in the square and the
            // title, not in words. A pause takes effect between chunks, so
            // it shows only while there are chunks left.
            if case .transcribing = run.progress {
                HStack(spacing: 10) {
                    // As wide as at 100%, so the pause holds still as the percentage grows.
                    ZStack(alignment: .leading) {
                        Text(MeetingTranscriber.Progress.transcribing(1).label).hidden()
                        Text(run.stopRequested ? "pausing…" : run.progress.label)
                    }
                    .font(Square.mono(11))
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.Colors.ink2)
                    .allowsHitTesting(false)
                    if !run.stopRequested { stopButton }
                }
            } else {
                heldLine
            }
        case .queued:
            HStack(spacing: 10) {
                Text(MeetingPhase.queuedLabel).font(Square.mono(11)).foregroundStyle(DesignTokens.Colors.ink2).allowsHitTesting(false)
                stopButton
            }
        case .summarising:
            heldLine
        case .needs:
            MeetingChips(meeting: meeting)
        case .unknownSpeakers(let unknown):
            Button(counted(unknown, "unknown speaker"), action: name)
                .buttonStyle(SquareButtonStyle(small: true))
        case .summary(let summary):
            Text(summary)
                .font(Square.sans(12))
                .foregroundStyle(DesignTokens.Colors.ink2)
                .lineLimit(1)
                .allowsHitTesting(false)
        case .live(let call):
            Text(call)
                .font(Square.mono(11))
                .foregroundStyle(DesignTokens.Colors.ink2)
                .lineLimit(1)
                .allowsHitTesting(false)
        case .none:
            EmptyView()
        }
    }

    /// The state line's height with nothing in it, so the row keeps its
    /// height between transcribing and the summary.
    private var heldLine: some View {
        Text(MeetingTranscriber.Progress.transcribing(1).label).font(Square.mono(11)).hidden()
    }

    /// A small pause in ink-3 that only shows an edge under the pointer.
    /// The finished chunks are kept, so carrying on starts where it paused.
    private var stopButton: some View {
        Button(action: stop) { SquareIcon("akar-pause", size: 8) }
            .buttonStyle(SquareIconButtonStyle(side: 18))
            .help("pause transcribing")
            .accessibilityLabel("pause transcribing")
    }
}

/// Where a row's button leaves room for its state.
private struct MeetingStateBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// What the list and the page say about a meeting under its title, first
/// that applies: its transcription running, waiting its turn, its summary
/// being written, what it needs, the call it is recording, speakers left to
/// name, its summary.
enum MeetingPhase: Equatable {
    case transcribing(MeetingCoordinator.Transcribing)
    case queued
    case summarising
    /// `MeetingChips` has something to show.
    case needs
    /// Recording: the Meet code or Slack channel the call's window showed.
    case live(String)
    case unknownSpeakers(Int)
    case summary(String)
    case none

    static let queuedLabel = "waiting to transcribe"
}

/// What a finished or stalled meeting still needs, as the list and the page
/// show it: transcribe one that was put off, add speakers, the failure and
/// retry, the missing speech model, an unavailable folder.
enum MeetingState {
    @MainActor
    static func phase(_ m: Meeting, coordinator: MeetingCoordinator, store: MeetingStore, diarizer: DiarizerModelStore) -> MeetingPhase {
        phase(m, transcribing: coordinator.transcribing, queued: coordinator.queued.contains(m.id), summarising: coordinator.summarising.contains(m.id),
              hasChips: hasChips(m, coordinator: coordinator, store: store, diarizer: diarizer), recording: coordinator.recording?.id == m.id)
    }

    static func phase(_ m: Meeting, transcribing: MeetingCoordinator.Transcribing?, queued: Bool, summarising: Bool, hasChips: Bool,
                      recording: Bool = false) -> MeetingPhase {
        if let transcribing, transcribing.id == m.id { return .transcribing(transcribing) }
        if queued { return .queued }
        if summarising { return .summarising }
        if hasChips { return .needs }
        if recording, let call = m.names?.call { return .live(call) }
        if m.isDone, case let unknown = SpeakerAssign.unknown(in: m).count, unknown > 0 { return .unknownSpeakers(unknown) }
        if let summary = m.summary, !summary.isEmpty { return .summary(summary) }
        return .none
    }

    @MainActor
    static func hasChips(_ m: Meeting, coordinator: MeetingCoordinator, store: MeetingStore, diarizer: DiarizerModelStore) -> Bool {
        waitingForModel(m) || coordinator.isWaiting(m.id) || canAddSpeakers(m, coordinator: coordinator, diarizer: diarizer)
            || m.onlyYourSide || m.transcription.state == .failed || folderMissing(m, store: store)
    }

    static func waitingForModel(_ m: Meeting) -> Bool { m.transcription.state == .pending && !ModelStore.isInstalled }

    @MainActor
    static func canAddSpeakers(_ m: Meeting, coordinator: MeetingCoordinator, diarizer: DiarizerModelStore) -> Bool {
        m.isDone && m.transcription.diarizer == nil && !m.audioFiles.isEmpty && diarizer.state == .installed && !coordinator.liveIDs.contains(m.id)
    }

    @MainActor
    static func folderMissing(_ m: Meeting, store: MeetingStore) -> Bool { !m.published && m.isDone && !store.folderAvailable }
}

/// A meeting's chips: plain facts in tags, a failure in full ink, and the
/// one button each needs.
struct MeetingChips: View {
    let meeting: Meeting
    @State private var coordinator = MeetingCoordinator.shared
    @State private var store = MeetingStore.shared
    @State private var diarizer = DiarizerModelStore.shared

    var body: some View {
        let m = meeting
        let waitingForModel = MeetingState.waitingForModel(m)
        HStack(spacing: 6) {
            if !waitingForModel, coordinator.isWaiting(m.id) {
                // Paused partway, it carries on from the next chunk.
                Button(m.transcription.done.values.contains { $0 > 0 } ? "carry on" : "transcribe") {
                    if let latest = store.meeting(m.id) { coordinator.enqueue(latest) }
                }
                    .buttonStyle(SquareButtonStyle(kind: .primary, small: true))
            }
            if MeetingState.canAddSpeakers(m, coordinator: coordinator, diarizer: diarizer) {
                Button("add speakers") { coordinator.transcribeAgain(m.id) }.buttonStyle(SquareButtonStyle(small: true))
            }
            if m.onlyYourSide { SquareTag(text: "only your side").allowsHitTesting(false) }
            if m.transcription.state == .failed {
                SquareFailure(text: "transcription failed").allowsHitTesting(false)
                Button("retry") { coordinator.retry(m.id) }.buttonStyle(SquareButtonStyle(small: true))
            }
            if waitingForModel {
                SquareTag(text: "waiting for the speech model").allowsHitTesting(false)
                Button("download") { ModelStore.shared.download() }.buttonStyle(SquareButtonStyle(small: true))
            }
            if MeetingState.folderMissing(m, store: store) { SquareFailure(text: "meetings folder unavailable").allowsHitTesting(false) }
        }
    }
}

/// The who filter's menu: a field to find someone, everyone met with how
/// many meetings they were in, ticked to narrow the list to meetings with
/// all of them.
private struct WhoMenu: View {
    @Binding var people: Set<String>
    let counts: [(name: String, count: Int)]
    @State private var find = ""

    private static let width: CGFloat = 232

    var body: some View {
        let shown = counts.filter { find.isEmpty || $0.name.localizedCaseInsensitiveContains(find) }
        SquarePanel(padding: EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)) {
            VStack(alignment: .leading, spacing: 0) {
                SquareField(placeholder: "find someone", text: $find, icon: "akar-search")
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                SquareMenuLines(items: shown.map { SquareMenuList.Item(label: $0.name, checked: people.contains($0.name), count: $0.count.formatted(),
                                                                                  italic: $0.name == MeetingsTab.unknownPerson) }) { i in
                    let name = shown[i].name
                    if people.contains(name) { people.remove(name) } else { people.insert(name) }
                }
                Text("meetings with everyone you tick")
                    .font(Square.sans(11.5))
                    .foregroundStyle(DesignTokens.Colors.ink2)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
            }
            .frame(width: WhoMenu.width)
        }
        .fixedSize()
    }
}

/// The page before the first meeting: what a call brings up, and the room
/// recorded by hand, with its shortcut once one is set.
private struct MeetingsFirstRun: View {
    let record: () -> Void
    let showSettings: () -> Void
    @State private var settings = Settings.shared

    private static let width: CGFloat = 680

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            Text("nothing recorded yet")
                .font(Square.mono(30))
                .tracking(-0.6)
                .foregroundStyle(DesignTokens.Colors.ink)
            HStack(alignment: .top, spacing: 40) {
                card("01", "on a call") {
                    // What a call brings up, to look at rather than click.
                    SquarePrompt(mark: .icon("akar-people-group"), message: Text("record this meeting?"), dismiss: "not now") {
                        Button("record") {}.buttonStyle(SquareButtonStyle(kind: .primary))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                card("02", "in a room") {
                    HStack(spacing: 12) {
                        Button(action: record) {
                            Label { Text("record the room") } icon: { Rectangle().frame(width: 8, height: 8) }
                        }
                        .buttonStyle(SquareButtonStyle(kind: .primary))
                        if let combo = settings.recordRoomShortcut {
                            HStack(spacing: 4) { ForEach(combo.caps, id: \.self) { SquareKeycap($0) } }
                        } else {
                            SquareLink(title: "set a shortcut", color: DesignTokens.Colors.ink2, action: showSettings)
                        }
                    }
                }
            }
        }
        .frame(width: MeetingsFirstRun.width, alignment: .leading)
        .padding(.horizontal, 60)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card(_ number: String, _ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(number).font(Square.mono(11)).foregroundStyle(DesignTokens.Colors.ink3)
                Text(title).font(Square.mono(16)).foregroundStyle(DesignTokens.Colors.ink)
            }
            content()
        }
        .padding(.top, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { SquareRule(color: DesignTokens.Colors.ink) }
    }
}

extension MeetingTranscriber.Progress {
    /// The line a meeting shows while its pass runs.
    var label: String {
        switch self {
        case .transcribing(let fraction): "transcribing · \(Int(fraction * 100))%"
        case .findingSpeakers: "finding speakers"
        case .summarising: "summarising"
        }
    }
}
