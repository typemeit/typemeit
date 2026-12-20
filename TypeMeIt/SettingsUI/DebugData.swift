#if DEBUG
import SwiftUI

/// What a debug build's settings window shows: the store as it is, or a
/// made-up set of dictations, meetings, custom words and hooks that tests
/// the pages with the longest, shortest, emptiest and most numerous values
/// people produce. A made-up set is written to a temporary folder and read
/// back through the stores' own loaders; while it shows, nothing is saved
/// to the real store or the real settings. Picked on the bar at the bottom
/// of the window, or at launch with `-debugData worst`. Not in release builds.
enum DebugData: String, CaseIterable {
    case demo, worst, empty, one, huge

    /// How many dictations, meetings and custom words the huge set holds.
    static let hugeCount = 1_000

    var label: String {
        switch self {
        case .demo: "Demo data"
        case .worst: "Worst case"
        case .empty: "Empty"
        case .one: "One"
        case .huge: "\(DebugData.hugeCount.formatted()) rows"
        }
    }

    private static let defaultsKey = "debugData"

    static var stored: DebugData { DebugData(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .demo }

    @MainActor func show() {
        UserDefaults.standard.set(rawValue, forKey: DebugData.defaultsKey)
        guard self != .demo else {
            Store.shared.showFixture(in: nil)
            MeetingStore.shared.fixtureRoot = nil
            Settings.shared.hideFixture()
            return
        }
        let fixture = DebugFixture(self)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("typemeit-fixtures/\(rawValue)", isDirectory: true)
        let meetings = folder.appendingPathComponent(SupportPaths.meetingsRoot.lastPathComponent, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        do {
            try FileManager.default.createDirectory(at: meetings, withIntermediateDirectories: true)
            try StoredJSON.fileEncoder.encode(fixture.history).write(to: folder.appendingPathComponent(SupportPaths.historyFile.lastPathComponent))
            try StoredJSON.fileEncoder.encode(fixture.learned).write(to: folder.appendingPathComponent(Store.learnedName))
            var names: [String] = []
            for meeting in fixture.meetings {
                let name = MeetingFolder.name(started: meeting.started, zone: TimeZone(identifier: meeting.timeZone) ?? .current,
                                              duration: meeting.duration, title: meeting.title, existing: names)
                names.append(name)
                try MeetingFolder.write(meeting, to: meetings.appendingPathComponent(name, isDirectory: true))
            }
        } catch {
            Log.store.error("Could not write the \(rawValue) fixture: \(error.localizedDescription)")
        }
        Store.shared.showFixture(in: folder)
        MeetingStore.shared.fixtureRoot = meetings
        Settings.shared.showFixture(words: fixture.words, hooks: fixture.hooks)
    }
}

/// The data set the window shows, shared by the bar and anything else that
/// switches it.
@MainActor
@Observable
final class DebugDataChoice {
    static let shared = DebugDataChoice()
    var shown = DebugData.stored { didSet { if shown != oldValue { shown.show() } } }
}

/// The switch between the data sets, fixed at the bottom centre of the
/// settings window. Plain chrome, not part of the design under test.
struct DebugDataBar: View {
    @State private var choice = DebugDataChoice.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DebugData.allCases, id: \.self) { data in
                Button { choice.shown = data } label: {
                    Text(data.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.black.opacity(choice.shown == data ? 0.85 : 0.5))
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(choice.shown == data ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color(white: 0.85), in: RoundedRectangle(cornerRadius: 7))
        .padding(.bottom, 10)
        .environment(\.colorScheme, .light)
        .onAppear { if choice.shown != .demo { choice.shown.show() } }
    }
}

/// One made-up data set. Every name, address and line in it is invented.
private struct DebugFixture {
    var history: [HistoryEntry] = []
    var learned: [LearnedWord] = []
    var meetings: [Meeting] = []
    var words: [String] = []
    var hooks: [MeetingHook] = []

    init(_ data: DebugData) {
        switch data {
        case .demo, .empty: break
        case .worst: worst()
        case .one: one()
        case .huge: huge()
        }
        // Fixed ids, DEB10000-…-<place from the oldest>, so an open dictation
        // is still there after a switch away and back.
        for i in history.indices { history[i].id = UUID(uuidString: String(format: "DEB10000-0000-4000-8000-%012d", i + 1))! }
    }

    // MARK: Building blocks

    private static let calendar = Calendar.current
    private static let zone = TimeZone.current.identifier

    /// `days` before today at `hour`:`minute`.
    private static func day(_ days: Int, _ hour: Int, _ minute: Int) -> Date {
        let start = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: .now))!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start)!
    }

    private static func dictation(_ at: Date, heard: String, typed: String, app: (id: String, name: String)?, window: String? = nil,
                                  edited: String? = nil, seconds: Double = 6, question: Meeting.Question? = nil) -> HistoryEntry {
        HistoryEntry(timestamp: at, transcript: heard, postProcessed: typed == heard ? nil : typed, postProcessRequested: true,
                     modelState: "available", styles: WritingStyle.allCases, typed: question == nil ? typed : nil, edited: edited,
                     editedAt: edited == nil ? nil : at.addingTimeInterval(90), durationMs: Int(seconds * 1000),
                     transcribeMs: Int(seconds * 22), postProcessMs: typed == heard ? nil : 640, appId: app?.id, appName: app?.name,
                     windowTitle: window, dictionaryFixes: 0, question: question)
    }

    private static func speaker(_ id: String, _ name: String, talk minutes: Double, named: Bool = true) -> Meeting.Speaker {
        Meeting.Speaker(id: id, name: name, isYou: id == Meeting.Speaker.you, talkMs: Int(minutes * 60_000),
                        nameSource: named && id != Meeting.Speaker.you ? .captions : nil)
    }

    private static func meeting(_ n: Int, _ started: Date, minutes: Double, app: Meeting.App?, title: String,
                                speakers: [Meeting.Speaker], paragraphs: [Meeting.Paragraph], summary: String? = nil,
                                state: Meeting.Transcription.State = .done, error: String? = nil, farPeak: Float = 0.4) -> Meeting {
        let ms = Int(minutes * 60_000)
        let tracks = app == nil
            ? [Meeting.Track(role: .room, file: "room.caf", frames: ms * Meeting.framesPerMs, peak: 0.4)]
            : [Meeting.Track(role: .mic, file: "mic.caf", frames: ms * Meeting.framesPerMs, peak: 0.4),
               Meeting.Track(role: .others, file: "others.caf", frames: ms * Meeting.framesPerMs, peak: farPeak)]
        return Meeting(id: UUID(uuidString: String(format: "DEB00000-0000-4000-8000-%012d", n))!, kind: app == nil ? .room : .call,
                       started: started, timeZone: zone, ended: started.addingTimeInterval(minutes * 60), durationMs: ms, recordedMs: ms,
                       app: app, title: title, titleSource: .user, published: true, tracks: tracks, echo: .clean, bothSilentMs: 0,
                       dictations: [], speakers: speakers,
                       transcription: Meeting.Transcription(state: state, error: error, asr: "parakeet-tdt-0.6b-v3",
                                                            diarizer: state == .done ? "nemotron-3-diarization" : nil,
                                                            tookMs: state == .done ? Int(minutes * 1_900) : nil),
                       paragraphs: state == .done ? paragraphs : [], summary: summary)
    }

    /// Lines spread over `minutes`, each speaker in turn.
    private static func paragraphs(_ lines: [(String, String)], over minutes: Double) -> [Meeting.Paragraph] {
        let step = Int(minutes * 60_000) / max(lines.count, 1)
        return lines.enumerated().map { i, line in
            Meeting.Paragraph(speaker: line.0, startMs: i * step + 4_000, endMs: (i + 1) * step, text: line.1)
        }
    }

    private static let slack = (id: "com.tinyspeck.slackmacgap", name: "Slack")
    private static let teams = Meeting.App(bundleId: "com.microsoft.teams2", name: "Microsoft Teams (work or school)")
    private static let meet = Meeting.App(bundleId: "com.google.Chrome", name: "Google Meet")
    private static let zoom = Meeting.App(bundleId: "us.zoom.xos", name: "zoom.us")

    private static let longEmail = "bartholomew.fitzgerald@northwind-industries-holdings.example.com"
    private static let longURL = "https://drive.northwind-industries-holdings.example.com/d/1x9F3kQ7pLmZ0vR8tW2yB5nC4hJ6gA/view?usp=sharing&ts=6745a1b2"
    private static let longIdentifier = "getUserNotificationPreferencesForWorkspaceMembersWithElevatedPermissions"
    private static let longChannel = "#proj-northwind-q3-launch-readiness-war-room"

    // MARK: Worst case

    private mutating func worst() {
        let ramble = "Okay so where we landed on the onboarding flow is that the first screen asks for the workspace name and nothing else, "
            + "then the second screen does the invites, and we only show the plan picker once at least one person has accepted, "
            + "because the numbers from the last test said that people who saw pricing before anyone joined dropped off at almost twice the rate. "
            + "The open question is what happens to someone who skips the invites entirely, and I think the answer is that they land on an empty "
            + "dashboard with the invite link pinned at the top, not a modal, because the modal tested badly with the Contoso pilot group. "
            + "Can you mock that up before Thursday so we can put it in front of Aleksandra's team, and can you also check with Jo whether the "
            + "analytics events for the skip path are already firing, because if they aren't we won't be able to tell whether any of this worked."
        history = [
            Self.dictation(Self.day(400, 9, 41), heard: "send the invoice to accounts", typed: "Send the invoice to accounts.",
                           app: (id: "com.apple.mail", name: "Mail")),
            Self.dictation(Self.day(1, 0, 0), heard: "morning", typed: "Morning.", app: Self.slack),
            Self.dictation(Self.day(1, 23, 59),
                           heard: "rename \(Self.longIdentifier) to something shorter it doesn't fit on one line in the diff",
                           typed: "Rename \(Self.longIdentifier) to something shorter. It doesn't fit on one line in the diff.",
                           app: (id: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
                           window: "notification-preferences.ts — northwind-platform-monorepo (Workspace) — Cursor"),
            Self.dictation(.now.addingTimeInterval(-55 * 60), heard: "ok", typed: "OK.", app: (id: "com.mitchellh.ghostty", name: "Ghostty"),
                           window: "~/Documents/repos/northwind-platform-monorepo/packages/notification-preferences — zsh — 214×58"),
            Self.dictation(.now.addingTimeInterval(-40 * 60), heard: "TMI can you check whether the staging deploy finished",
                           typed: "TMI, can you check whether the staging deploy finished?", app: nil, question: Meeting.Question(
                               atMs: 0, text: "Can you check whether the staging deploy finished?",
                               answer: "Claude Code isn't signed in. Run claude in Terminal, sign in, then ask again.",
                               failed: true, outcome: .asked)),
            Self.dictation(.now.addingTimeInterval(-31 * 60),
                           heard: "um so basically what I'm I'm trying to say is like we we should probably you know move the the retro to to Thursday",
                           typed: "We should move the retro to Thursday.", app: Self.slack, seconds: 11),
            Self.dictation(.now.addingTimeInterval(-20 * 60),
                           heard: "Nguyễn Thị Minh Khai, Zoë Ångström-Øberg and Aleksandra Wiśniewska-Kowalczyk are joining the Thursday review, so can we book the big room instead",
                           typed: "Nguyễn Thị Minh Khai, Zoë Ångström-Øberg and Aleksandra Wiśniewska-Kowalczyk are joining the Thursday review, so can we book the big room instead?",
                           app: (id: "com.apple.iCal", name: "Calendar")),
            Self.dictation(.now.addingTimeInterval(-14 * 60), heard: "TMI what's the status of the DNS cutover and who owns the rollback plan",
                           typed: "TMI, what's the status of the DNS cutover and who owns the rollback plan?",
                           app: (id: "com.microsoft.teams2", name: "Microsoft Teams (work or school)"),
                           window: "Platform Infrastructure & Reliability (EMEA) | DNS cutover | Microsoft Teams",
                           question: Meeting.Question(
                               atMs: 0, text: "What's the status of the DNS cutover and who owns the rollback plan?",
                               answer: """
                               The cutover is **in progress**: 14 of 19 zones have moved, and the rest are waiting on the registrar.

                               | Zone | State | Owner |
                               | --- | --- | --- |
                               | northwind-industries-holdings.example.com | moved | Jo |
                               | api.northwind-industries-holdings.example.com | waiting on registrar | Aleksandra Wiśniewska-Kowalczyk |
                               | status.northwind-industries-holdings.example.com | not started | nobody yet |

                               The rollback plan is in \(Self.longURL), owned by \(Self.longEmail). Run `dig +short NS northwind-industries-holdings.example.com @1.1.1.1` to check a zone.
                               """,
                               outcome: .asked, calls: [
                                   Meeting.ToolCall(name: "mcp__linear__list_issues team: Platform Infrastructure & Reliability (EMEA), label: dns-cutover, state: In Progress",
                                                    result: "19 issues: NWH-4127 Move api zone (In Progress, Aleksandra Wiśniewska-Kowalczyk), NWH-4128 Move status zone (Todo, unassigned), NWH-4131 Registrar transfer lock (Blocked)"),
                                   Meeting.ToolCall(name: "Bash dig +short NS northwind-industries-holdings.example.com @1.1.1.1", result: nil),
                               ])),
            Self.dictation(.now.addingTimeInterval(-9 * 60), heard: "yes", typed: "Yes.", app: nil, edited: "Yes!"),
            Self.dictation(.now.addingTimeInterval(-6 * 60),
                           heard: "can you send the signed contract to \(Self.longEmail) and attach \(Self.longURL)",
                           typed: "Can you send the signed contract to \(Self.longEmail) and attach \(Self.longURL)?",
                           app: (id: "com.microsoft.Outlook", name: "Microsoft Outlook"),
                           window: "Re: Re: Fwd: Q3 launch readiness — contract countersignature needed before Friday (external) — \(Self.longEmail)"),
            Self.dictation(.now.addingTimeInterval(-2 * 60), heard: ramble.lowercased(), typed: ramble, app: Self.slack,
                           window: "\(Self.longChannel) (Channel) - Northwind Industries Holdings (EMEA) - Slack", seconds: 118),
        ]

        learned = [("wish nefska kovalchick", "Wiśniewska-Kowalczyk"), ("vishnevska kowalczyk", "Wiśniewska-Kowalczyk"),
                   ("wisniewska kowalchik", "Wiśniewska-Kowalczyk"), ("wish nevska", "Wiśniewska-Kowalczyk"),
                   ("visnevska kovalcik", "Wiśniewska-Kowalczyk"), ("post gress", "PostgreSQL"), ("cube cuttle", "kubectl"),
                   ("north wind industries holdings", "northwind-industries-holdings.example.com")]
            .map { LearnedWord(batchId: UUID(), heard: $0.0, meant: $0.1, source: "corrected", historyId: nil, learnedAt: Self.day(3, 10, 0)) }
        words = ["Wiśniewska-Kowalczyk", "northwind-industries-holdings.example.com", Self.longIdentifier, "Jo", "Q",
                 "Nguyễn Thị Minh Khai", "Contoso Enterprise Data Platform (CEDP)", "PostgreSQL", "kubectl", "Zoë Ångström-Øberg",
                 "Siobhán Ní Bhriain", "王小明", "Jean-Baptiste de la Rochefoucauld"]

        let longPrompt = "For each action item in the meeting, post one message to \(Self.longChannel) in the Northwind Industries Holdings (EMEA) workspace. "
            + "Each message names the owner as they appear in the speakers list, says what they agreed to do in one sentence, and gives the due date "
            + "if someone said one, worked out from the meeting's start. If nobody took an item on, post it anyway and say it has no owner. "
            + "Skip anything that's already in the channel from the last seven days, and never post the transcript itself."
        hooks = [
            MeetingHook(name: "post every action item to \(Self.longChannel) with its owner", prompt: longPrompt),
            MeetingHook.starter,
            MeetingHook(name: "x", prompt: "", on: false),
            MeetingHook(name: "linear tickets", prompt: "Open a Linear ticket for each action item, assigned to whoever took it on."),
            MeetingHook(name: "Résumé pour l'équipe", prompt: "Summarise the decisions for the team that wasn't there.", on: false),
        ]

        let you = Meeting.Speaker.you
        let cast: [(String, String, Double, Bool)] = [
            (you, "You", 9, true), ("s1", "Aleksandra Wiśniewska-Kowalczyk", 14, true), ("s2", "Bartholomew Fitzgerald III", 7, true),
            ("s3", "Jo", 1.5, true), ("s4", "Nguyễn Thị Minh Khai", 6, true), ("s5", "Zoë Ångström-Øberg", 4, true),
            ("s6", "王小明", 3, true), ("s7", "Siobhán Ní Bhriain", 2, true), ("s8", "Jean-Baptiste de la Rochefoucauld", 5, true),
            ("s9", "María José García-Hernández", 2.5, true), ("s10", "Dr. Priya Raman (she/her) – Platform Lead", 8, true),
            ("s11", Meeting.Speaker.numberedName(11), 0.4, false), ("s12", Meeting.Speaker.numberedName(12), 0.2, false),
            ("s13", "Oluwaseun Adebayo-Okonkwo", 3, true),
        ]
        let launchSpeakers = cast.map { Self.speaker($0.0, $0.1, talk: $0.2, named: $0.3) }
        let launchLines: [(String, String)] = [
            ("s1", "Can everyone hear me? I'm on the train, so shout if I drop."),
            (you, "We can. Shall we start with the date, since everything else hangs off it?"),
            ("s10", ramble),
            ("s3", "Yeah."),
            ("s2", "The contract went to \(Self.longEmail) yesterday and nobody has countersigned it yet."),
            ("s6", "我可以明天跟进。 I can chase it tomorrow."),
            ("s8", "Then the 15th, not the 8th. The listing needs a week on its own and review took six days last time."),
            ("s11", "Sorry, who's taking the notes?"),
            ("s4", "The doc is at \(Self.longURL) if anyone wants to follow along."),
            ("s13", "Fine by me."),
            ("s12", "Mm."),
            (you, "Good. Let's call it the 15th."),
        ]
        let summary = "The launch moves from the 8th to the 15th so the new pricing can be tested for a week first, and because the store listing "
            + "needs six days of review. Bartholomew chases the unsigned contract, Aleksandra owns the onboarding mock-up for Thursday, and Jo checks "
            + "the analytics events on the skip path. Nobody took on the status zone of the DNS cutover."
        var launch = Self.meeting(1, .now.addingTimeInterval(-75 * 60), minutes: 72, app: Self.meet,
                                  title: "Northwind × Contoso: Q3 launch readiness, pricing sign-off and the onboarding flow v12 (final, final)",
                                  speakers: launchSpeakers, paragraphs: Self.paragraphs(launchLines, over: 72), summary: summary)
        launch.names = MeetingNames(source: .captions, roster: cast.dropFirst().map(\.1), channel: nil, spans: [],
                                    call: "abc-defg-hij", name: "Northwind × Contoso — Q3 launch readiness (weekly, external guests)")
        launch.questions = [
            Meeting.Question(atMs: 600_000, text: "How many visitors did the pricing page get last week?",
                             answer: "About 2,400 over the last seven days, 310 a day on average.", outcome: .asked,
                             calls: [Meeting.ToolCall(name: "posthog query pricing page pageviews, last 14 days", result: "2,412 then 2,097")]),
            Meeting.Question(atMs: 1_800_000, text: "Who owns the status zone of the DNS cutover?", outcome: .dismissed),
            Meeting.Question(atMs: 3_000_000, text: "Is the contract with \(Self.longEmail) signed?",
                             answer: "The run stopped: Claude Code took longer than 120 seconds to answer.", failed: true, outcome: .asked),
        ]
        launch.hookRuns = [
            Meeting.HookRun(id: UUID(), name: hooks[0].name, prompt: longPrompt, ranAt: .now.addingTimeInterval(-60 * 60),
                            output: "Posted 4 messages to \(Self.longChannel):\n\n1. **Bartholomew Fitzgerald III**: chase the countersignature (due Friday)\n2. **Aleksandra Wiśniewska-Kowalczyk**: onboarding mock-up (due Thursday)\n3. **Jo**: check the skip-path analytics events (not set)\n4. No owner: the status zone of the DNS cutover",
                            failed: false, calls: (1...4).map { Meeting.ToolCall(name: "mcp__slack__slack_send_message channel: \(Self.longChannel) #\($0)", result: "ok") }),
            Meeting.HookRun(id: UUID(), name: "linear tickets", prompt: hooks[3].prompt, ranAt: .now.addingTimeInterval(-59 * 60),
                            output: "Claude Code exited with status 1: Error: MCP server \"linear\" failed to start (spawn npx ENOENT). Check that Node is installed and on the PATH Claude Code sees.",
                            failed: true),
        ]

        var huddle = Self.meeting(2, .now.addingTimeInterval(-3 * 60 * 60), minutes: 23,
                                  app: Meeting.App(bundleId: Self.slack.id, name: Self.slack.name),
                                  title: "\(Self.longChannel) huddle",
                                  speakers: [Self.speaker(you, "You", talk: 8), Self.speaker("s1", "Jo", talk: 9),
                                             Self.speaker("s2", Meeting.Speaker.numberedName(2), talk: 6, named: false)],
                                  paragraphs: Self.paragraphs([("s1", "Quick one."), (you, "Go on."), ("s2", "Is this the right huddle?")], over: 23))
        huddle.names = MeetingNames(source: .speaking, roster: ["Jo"], channel: Self.longChannel, spans: [], workspace: "Northwind Industries Holdings (EMEA)")

        let failed = Self.meeting(3, Self.day(1, 8, 2), minutes: 605, app: nil, title: "Room",
                                  speakers: [Self.speaker(you, "You", talk: 0)], paragraphs: [], state: .failed,
                                  error: "The speech model stopped on chunk 212 of 1,210: Core ML could not allocate 1.2 GB for the encoder because the Mac was low on memory. The finished chunks are kept.")
        let teams = Self.meeting(4, Self.day(1, 16, 30), minutes: 0.2, app: Self.teams, title: "1:1",
                                 speakers: [Self.speaker(you, "You", talk: 0.1), Self.speaker("s1", "Oluwaseun Adebayo-Okonkwo", talk: 0.1)],
                                 paragraphs: Self.paragraphs([("s1", "Wrong link, sorry!")], over: 0.2))
        var shared = Self.meeting(5, Self.day(1, 14, 0), minutes: 41, app: Self.zoom, title: "Pricing review",
                                  speakers: [Self.speaker(you, "You", talk: 10), Self.speaker("s1", "Bartholomew Fitzgerald III", talk: 31)],
                                  paragraphs: Self.paragraphs([("s1", "Here's where the numbers landed."), (you, "Go on.")], over: 41),
                                  summary: "One line.")
        shared.sharedBy = Self.longEmail
        let pending = Self.meeting(6, Self.day(1, 11, 15), minutes: 18, app: Self.zoom, title: "Standup",
                                   speakers: [Self.speaker(you, "You", talk: 0)], paragraphs: [], state: .pending)
        let silent = Self.meeting(7, Self.day(2, 10, 0), minutes: 6, app: Self.meet, title: "Standup",
                                  speakers: [Self.speaker(you, "You", talk: 0)], paragraphs: [])
        let oneSided = Self.meeting(8, Self.day(2, 15, 45), minutes: 31, app: Self.meet, title: "Interview: senior platform engineer, second round",
                                    speakers: [Self.speaker(you, "You", talk: 30)], paragraphs: Self.paragraphs([(you, "Can you hear me now?")], over: 31),
                                    farPeak: 0)
        let emoji = Self.meeting(9, Self.day(2, 17, 0), minutes: 9, app: Self.meet, title: "🚀 Launch sync",
                                 speakers: [Self.speaker(you, "You", talk: 4), Self.speaker("s1", "王小明", talk: 5)],
                                 paragraphs: Self.paragraphs([("s1", "好的。 Ship it."), (you, "Shipping.")], over: 9))
        let old = Self.meeting(10, Self.day(400, 9, 30), minutes: 64, app: Self.meet, title: "Kick-off",
                               speakers: [Self.speaker(you, "You", talk: 30), Self.speaker("s1", "Siobhán Ní Bhriain", talk: 34)],
                               paragraphs: Self.paragraphs([("s1", "Welcome, everyone.")], over: 64), summary: "The project starts.")
        meetings = [launch, huddle, failed, teams, shared, pending, silent, oneSided, emoji, old]
    }

    // MARK: One of everything

    private mutating func one() {
        history = [Self.dictation(.now.addingTimeInterval(-60), heard: "yes", typed: "Yes.", app: Self.slack)]
        learned = [LearnedWord(batchId: UUID(), heard: "post gress", meant: "PostgreSQL", source: "corrected", historyId: nil, learnedAt: Self.day(1, 10, 0))]
        words = ["PostgreSQL"]
        hooks = [MeetingHook(name: "summary", prompt: "Summarise the meeting.")]
        let you = Meeting.Speaker.you
        var single = Self.meeting(1, .now.addingTimeInterval(-10 * 60), minutes: 1, app: Self.meet, title: "Standup",
                                  speakers: [Self.speaker(you, "You", talk: 1), Self.speaker("s1", "Jo", talk: 0.5)],
                                  paragraphs: Self.paragraphs([("s1", "Done.")], over: 1), summary: "Done.")
        single.questions = [Meeting.Question(atMs: 10_000, text: "Is it done?", answer: "Yes.", outcome: .asked)]
        single.hookRuns = [Meeting.HookRun(id: UUID(), name: "summary", prompt: "Summarise the meeting.", ranAt: .now, output: "Done.", failed: false)]
        meetings = [single]
    }

    // MARK: Huge

    private mutating func huge() {
        let n = DebugData.hugeCount
        let apps = [Self.slack, (id: "com.apple.mail", name: "Mail"), (id: "com.anthropic.claudefordesktop", name: "Claude"),
                    (id: "com.microsoft.teams2", name: "Microsoft Teams (work or school)")]
        let lines = ["Can you move the retro to four?", "Thanks, that works for me.", "Ship it once the tests are green.",
                     "The deck is in the shared folder now. I moved the pricing slide to the end so it lands after the demo."]
        let span = 365.0 * 24 * 60 * 60
        history = (0..<n).map { i in
            let at = Date.now.addingTimeInterval(-span * Double(n - i) / Double(n))
            let line = lines[i % lines.count]
            return Self.dictation(at, heard: line.lowercased(), typed: line, app: apps[i % apps.count])
        }
        words = (0..<n).map { "Northwind term \($0 + 1)" }
        hooks = (1...40).map { MeetingHook(name: "hook \($0)", prompt: "Summarise the meeting.") }
        let you = Meeting.Speaker.you
        let people = ["Jo", "Aleksandra Wiśniewska-Kowalczyk", "Bartholomew Fitzgerald III", "Nguyễn Thị Minh Khai", "Zoë Ångström-Øberg"]
        meetings = (0..<n).map { i in
            let at = Date.now.addingTimeInterval(-span * Double(i + 1) / Double(n))
            let other = people[i % people.count]
            return Self.meeting(i + 1, at, minutes: Double(5 + i % 55), app: i % 3 == 0 ? nil : Self.meet, title: "Weekly sync \(n - i)",
                                speakers: [Self.speaker(you, "You", talk: 3), Self.speaker("s1", other, talk: 3)],
                                paragraphs: Self.paragraphs([("s1", "Morning."), (you, "Morning, let's start.")], over: 5),
                                summary: "The team went through the week's work.")
        }
    }
}
#endif
