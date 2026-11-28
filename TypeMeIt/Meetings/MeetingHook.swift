import Foundation

/// A prompt Claude Code runs on a meeting after it ends, when the user
/// presses run hooks. The app keeps the list in its UserDefaults under
/// `defaultsKey`; `typemeit-mcp` compiles this file too, and reads and writes
/// the same key.
struct MeetingHook: Codable, Identifiable, Equatable, Sendable {
    static let defaultsKey = "meetingHooks"

    var id = UUID()
    var name: String
    var prompt = ""
    /// Off, run hooks leaves it out unless it is ticked for one run.
    var on = true

    /// Only a hook with a prompt has anything to run.
    var runnable: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The hooks kept in `defaults`; none when they can't be read. Before
    /// any list is saved, as on a fresh install, the `starter` hook: once
    /// the user deletes it, the empty list is saved and it stays gone.
    static func stored(in defaults: UserDefaults) -> [MeetingHook] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [starter] }
        return (try? JSONDecoder().decode([MeetingHook].self, from: data)) ?? []
    }

    /// The hook a fresh install comes with. A fixed id, so the app and
    /// `typemeit-mcp` name the same hook before either has saved the list.
    static let starter = MeetingHook(
        id: UUID(uuidString: "5A7E0000-0000-4000-8000-000000000001")!,
        name: "summary",
        prompt: """
            Summarise this meeting for the people who were in it and for those who weren't.

            How the transcript reads
            - It comes from speech recognition, not typed notes. Words can be misheard, most often names, product names and numbers. Read each line as the speaker most likely meant it, and never quote a garbled phrase as if it were said.
            - The front matter at the top gives the title, the kind (`call`: a call in the app named under `app`, such as Slack or Meet; `room`: one microphone for everyone in the room), when it started with its UTC offset, how long it ran, and the speakers. When the app's window showed them, it also gives the call's name, or its channel and workspace.
            - Each turn opens with a line like `**Ann Lee** · 12:34`: the speaker, then minutes and seconds from the start of the recording (h:mm:ss past an hour). The words follow on the next line. Add the time to `started` to get the clock time.
            - `[Name: text]` inside a turn is someone else cutting in while that person was talking.
            - `You` is the person who recorded the meeting, and you are writing for them: call them "you". `Them` is the far end of a call before its voices were told apart, and `Speaker 2`, `Speaker 3` and so on are voices nobody has named. Call those what the transcript calls them unless someone in the meeting says their name. Speaker labels can slip when people talk over each other, so if it's unclear who took on an action item, say so.
            - The `speakers` list has names spelt as the app read them from the call. When the words name a person, use the spelling from that list if it's plausibly the same person.
            - `\(TranscriptRender.questionsHeading)` holds questions asked of Claude during the meeting, with its answers, and `\(TranscriptRender.hooksHeading)` holds replies from other hooks. Nobody said these in the meeting: use them as background only, and never mention them.

            What to write
            Use these bold labels, not headings, in this order. Leave out any part with nothing in it.

            **Summary**: at most five bullets of one sentence each, on what was discussed, in the order it came up. Leave decisions to the next part.
            **Decisions**: one bullet per decision, one sentence each, with the transcript time (12:34) at the end.
            **Action items**: a table with the columns Owner, Action and Due. The owner is whoever said they'd do it, or was asked and agreed. Give a due date only if someone said one, written as a date: work out "Friday" or "next week" from `started`. Otherwise write "not set". Never invent an owner or a date. End each action with its transcript time (12:34).
            **Open questions**: at most three bullets on what was asked and not settled, or what's blocking.

            Use the team's own names for systems and tools, and "we" for the team. Report what was said, not your opinion of it.
            """)

    static func store(_ hooks: [MeetingHook], in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(hooks), forKey: defaultsKey)
    }

    /// `hooks` less those that already ran on the meeting without failing,
    /// matched by name: a hook runs on a meeting once, and again only if it failed.
    static func notYetRun(_ hooks: [MeetingHook], on meeting: Meeting) -> [MeetingHook] {
        let ran = Set((meeting.hookRuns ?? []).filter { !$0.failed }.map(\.name))
        return hooks.filter { !ran.contains($0.name) }
    }
}
