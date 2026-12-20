import AVFoundation
import Foundation

/// The end-of-meeting pass (docs/meetings.md 7.10): read each track once
/// for its envelopes, cut it into chunks, transcribe each on the meeting
/// session, detect echo, merge the tracks into paragraphs, transcode and
/// return the finished meeting for the coordinator to publish. Runs in one
/// detached task per meeting; memory stays at one chunk.
enum MeetingTranscriber {
    /// Frames per envelope value: the peak envelope for the cutter is
    /// 100 ms, the RMS envelope for the echo detector 10 ms.
    static let peakEnvelopeMs = 100
    static let rmsEnvelopeHz = 100
    /// What a chunk the model could not read is written as.
    static let unreadable = "[unreadable]"

    enum Failure: LocalizedError {
        case cancelled
        var errorDescription: String? { "cancelled" }
    }

    /// How far a pass has got: the share of the audio transcribed, then the
    /// speakers, then the title and summary.
    enum Progress: Equatable, Sendable {
        case transcribing(Double)
        case findingSpeakers
        case summarising
    }

    /// Runs steps 1 to 5 and the transcode on `meeting` in `folder`, saving
    /// through `save` as it goes, the store unless a probe says otherwise.
    /// Returns the meeting `done`, `failed`, or `pending` when the model is
    /// not installed or the task was cancelled between chunks.
    static func run(_ start: Meeting, folder: URL, save: @escaping @Sendable (Meeting) async -> Void = MeetingTranscriber.saveToStore,
                    progress: @escaping @Sendable (Progress) -> Void) async -> Meeting {
        var meeting = start
        guard ModelStore.isInstalled else {
            meeting.transcription.state = .pending
            await save(meeting)
            return meeting
        }
        let began = ContinuousClock.now
        // A menu-bar accessory doing minutes of background work is what App Nap naps.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "transcribing a meeting")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        meeting.transcription.state = .running
        meeting.transcription.error = nil
        await save(meeting)
        DebugLog.write("Meeting transcription started: \(meeting.id) with \(counted(meeting.tracks.count, "track"))")
        do {
            var trackWords: [TrackWords] = []
            var rms: [Meeting.Track.Role: [Float]] = [:]
            var totalChunks = 0
            for track in meeting.tracks { totalChunks += try chunkCount(of: track, in: folder) }
            var doneChunks = meeting.transcription.done.values.reduce(0, +)
            let wordsBegan = ContinuousClock.now
            let terms = await MainActor.run { Store.shared.terms(for: Settings.shared.matchedWords) }
            let dictationSpans = meeting.dictations.map { Meeting.Span(startMs: $0.startMs, endMs: $0.endMs) }
            let gap = Duration.seconds(Fixed.meetingParagraphGapSeconds)
            for track in meeting.tracks {
                let url = folder.appendingPathComponent(track.file)
                let envelopes = try envelopes(of: url)
                rms[track.role] = envelopes.rms
                // The transcript shows while the last track is read, a
                // stretch at a time once every track has been read across
                // it, so each line has its speaker from the start. From the
                // tracks' loudness alone, known before the words are.
                let showing = trackWords.count == meeting.tracks.count - 1
                let echoOnMic = showing && meeting.kind == .call && rms[.mic].flatMap { mic in rms[.others].map { echo(mic: mic, others: $0) } } == .affected
                let lag = echoOnMic ? rms[.mic].flatMap { mic in rms[.others].map { EchoLag.read(micEnvelope: mic, othersEnvelope: $0, envelopeHz: rmsEnvelopeHz) } } : nil
                // Folded once each: the words before `settledTo`, which the
                // chunks still to come no longer change.
                var settled = meeting.tracks.map { TrackWords(role: speakerID(for: $0.role), words: []) }
                var settledTo = Duration.zero
                let cuts = ChunkCutter.cuts(peaks: envelopes.peaks, frameMs: peakEnvelopeMs, maxChunkMs: Fixed.meetingChunkSeconds * 1000,
                                            overlapMs: Fixed.meetingChunkOverlapSeconds * 1000, searchMs: Fixed.meetingChunkSearchSeconds * 1000)
                let scratch = folder.appendingPathComponent("words-\(track.role.rawValue).json")
                var words = (try? Data(contentsOf: scratch)).flatMap { try? StoredJSON.decoder.decode(TrackWords.self, from: $0) } ?? TrackWords(role: speakerID(for: track.role), words: [])
                let already = meeting.transcription.done[track.role.rawValue] ?? 0
                let file = try AVAudioFile(forReading: url)
                for (index, range) in cuts.enumerated() where index >= already {
                    if Task.isCancelled { throw Failure.cancelled }
                    // A chunk that never leaves the floor is done without a
                    // model call: a muted far end is otherwise decoded a chunk at a time.
                    let peakFrames = envelopes.peaks[(range.lowerBound / peakEnvelopeMs)..<min(envelopes.peaks.count, (range.upperBound + peakEnvelopeMs - 1) / peakEnvelopeMs)]
                    let transcribed: [Transcriber.Word]
                    if (peakFrames.max() ?? 0) < Fixed.meetingSilenceFloor {
                        transcribed = []
                    } else {
                        let chunk = try read(file, range: range)
                        transcribed = try await transcribeRetryingQuiet(chunk, range: range)
                    }
                    let longest = Duration.milliseconds(Fixed.meetingLongestWordMs)
                    let trimmed = transcribed.map { Transcriber.Word(text: $0.text, confidence: $0.confidence, start: $0.start, end: min($0.end, $0.start + longest)) }
                    words.words = ChunkStitch.append(trimmed, after: words.words, overlapMs: Fixed.meetingChunkOverlapSeconds * 1000)
                    try StoredJSON.fileEncoder.encode(words).write(to: scratch, options: .atomic)
                    meeting.transcription.done[track.role.rawValue] = index + 1
                    if showing {
                        // Under each track's speaker, down to the end of this
                        // chunk, without the far end's voice the mic picked
                        // up. Only the stretch since `settledTo` is folded, so
                        // a chunk costs the same late in a long meeting as early.
                        let readTo = Duration.milliseconds(range.upperBound)
                        var stretch = (trackWords + [words]).map { track in
                            TrackWords(role: track.role, words: track.words.filter { $0.start >= settledTo && $0.start < readTo })
                        }
                        if let lag, let mic = rms[.mic], let others = rms[.others],
                           let m = stretch.firstIndex(where: { $0.role == Meeting.Speaker.you }), let o = stretch.firstIndex(where: { $0.role == Meeting.Speaker.them }) {
                            let folded = EchoFold.fold(mic: stretch[m].words, others: stretch[o].words, micEnvelope: mic, othersEnvelope: others,
                                                       envelopeHz: rmsEnvelopeHz, lag: lag)
                            stretch[m].words = folded.mic
                            stretch[o].words = folded.others
                        }
                        let shown = zip(settled, stretch).map { TrackWords(role: $1.role, words: $0.words + $1.words) }
                        meeting.paragraphs = TranscriptMerge.paragraphs(tracks: shown, segments: nil, dictations: dictationSpans, gap: gap)
                        // The next chunk overlaps this one and may change the words it overlaps.
                        let nextFrom = cuts.indices.contains(index + 1) ? Duration.milliseconds(cuts[index + 1].lowerBound) : readTo
                        settled = zip(settled, stretch).map { TrackWords(role: $1.role, words: $0.words + $1.words.filter { $0.start < nextFrom }) }
                        settledTo = nextFrom
                    }
                    doneChunks += 1
                    progress(.transcribing(Double(doneChunks) / Double(max(totalChunks, 1))))
                    await save(meeting)
                }
                // The dictionary runs on the finished track, not per chunk, so
                // a term heard across a chunk seam is still one run.
                // On the main actor because `EnglishWord.isKnown` asks the
                // spell checker.
                let heard = words.words
                words.words = await MainActor.run { matched(heard, terms: terms, isKnownWord: { word in MainActor.assumeIsolated { EnglishWord.isKnown(word) } }) }
                trackWords.append(words)
            }

            meeting.transcription.asrMs = (ContinuousClock.now - wordsBegan).milliseconds

            if meeting.kind == .call, let mic = rms[.mic], let others = rms[.others] {
                meeting.echo = echo(mic: mic, others: others)
                if meeting.echo == .affected, let m = trackWords.firstIndex(where: { $0.role == Meeting.Speaker.you }), let o = trackWords.firstIndex(where: { $0.role == Meeting.Speaker.them }) {
                    let folded = EchoFold.fold(mic: trackWords[m].words, others: trackWords[o].words, micEnvelope: mic, othersEnvelope: others, envelopeHz: rmsEnvelopeHz)
                    trackWords[m].words = folded.mic
                    trackWords[o].words = folded.others
                    DebugLog.write("Meeting echo folded: \(counted(folded.droppedFromMic, "word")) off the mic, \(counted(folded.droppedFromOthers, "word")) off the far end")
                }
            }

            if Task.isCancelled { throw Failure.cancelled }
            progress(.findingSpeakers)
            // The far-end people the window showed talking (8.3): how many
            // the diarizer is told, and the name a one-voice far end takes.
            // The user is whoever the window lit while the mic spoke, else
            // the Mac's own name for them.
            let farEndWords = trackWords.first { $0.role == Meeting.Speaker.them }?.words ?? []
            let micWords = trackWords.first { $0.role == Meeting.Speaker.you }?.words ?? []
            let speakerMs = Fixed.meetingMinimumSpeakerSeconds * 1000
            let talkers = meeting.names.map {
                SpeakerCount.farEndTalkers(spans: $0.spans, farEnd: farEndWords, mic: micWords, lagMs: Fixed.meetingUILagMs, minimumMs: speakerMs)
            } ?? []
            let farEndSpoke = SpeakerCount.spoke(farEndWords, minimumMs: speakerMs)
            let userTile = meeting.names.flatMap {
                SpeakerCount.user(roster: $0.roster, macName: NSFullUserName(), spans: $0.spans, farEnd: farEndWords, mic: micWords,
                                  farEndSpoke: farEndSpoke, lagMs: Fixed.meetingUILagMs, minimumMs: speakerMs)
            }
            meeting.names?.user = userTile
            let userName = userTile ?? NSFullUserName()
            let count = meeting.names.flatMap { SpeakerCount.of($0, talkers: talkers, userName: userName) }
            let silent = meeting.names.map { names -> [String] in
                let roomTalkers = SpeakerCount.farEndTalkers(spans: names.spans, farEnd: farEndWords, mic: micWords, lagMs: Fixed.meetingUILagMs,
                                                             minimumMs: Fixed.meetingRoomTalkerSeconds * 1000)
                return RoomVoices.silentNames(names, userName: userName, talkers: roomTalkers)
            } ?? []
            DebugLog.write("Meeting roster: \(counted(talkers.count, "talker")) on the far end, \(counted(silent.count, "name")) taken to be beside the user")
            let previousSpeakers = meeting.speakers
            let speakersBegan = ContinuousClock.now
            let segments = await speakers(of: &meeting, in: folder, count: count)
            if Task.isCancelled { throw Failure.cancelled }
            // With the far end silent, the other people's lit tiles say which mic voice is theirs.
            let othersLit = farEndSpoke ? [] : (meeting.names?.spans ?? []).filter { !SpeakerAssign.isUser($0.name, userName: userName) }
            let room = await roomVoices(of: meeting, in: folder, silent: silent, othersLit: othersLit, farEnd: farEndWords,
                                        farEndVoices: max(talkers.count, 1), micEnvelope: rms[.mic])
            if Task.isCancelled { throw Failure.cancelled }
            meeting.transcription.speakersMs = (ContinuousClock.now - speakersBegan).milliseconds
            // New paragraphs carry no merges or removals, so nothing is left to undo.
            meeting.mergedSpeakers = nil
            meeting.removedSpeakers = nil
            meeting.removedParagraphs = nil
            meeting.paragraphs = TranscriptMerge.paragraphs(
                tracks: trackWords, segments: segments, micSegments: room?.segments, dictations: dictationSpans, gap: gap)
            // A word the segments did not reach keeps its track's label; that
            // speaker stays in the list so the row can name it.
            for role in meeting.tracks.map(\.role) {
                let id = speakerID(for: role)
                if meeting.paragraphs.contains(where: { $0.speaker == id }), !meeting.speakers.contains(where: { $0.id == id }) {
                    meeting.speakers.append(Meeting.Speaker(id: id, name: defaultName(for: role), isYou: role == .mic, talkMs: 0))
                }
            }
            // Names from the meeting window, when it was read (8.6): the
            // diarizer says how many and when, the meeting says who. Captions
            // are theirs, not ours, and go once they have been used.
            if let names = meeting.names {
                let aligned = SpeakerNaming.align(
                    speakers: meeting.speakers, segments: segments ?? [], paragraphs: meeting.paragraphs, names: names,
                    talkers: talkers, userName: userName, lagMs: Fixed.meetingUILagMs, captionMatch: Fixed.meetingCaptionMatch,
                    minOverlapMs: Fixed.meetingNameMinOverlapSeconds * 1000, margin: Fixed.meetingNameMargin)
                meeting.speakers = aligned.speakers
                meeting.paragraphs = aligned.paragraphs
                meeting.names?.captions = nil
                DebugLog.write("Meeting names aligned from \(names.source.rawValue): \(counted(meeting.speakers.filter { $0.nameSource != nil }.count, "speaker")) named")
            }
            // Added after the far end is named, which counts on the far-end
            // speakers being the only ones that are not the user.
            if let room {
                meeting.speakers += roomSpeakers(room.others, segments: room.segments, silent: silent, after: meeting.speakers.filter { !$0.isYou }.count, previous: previousSpeakers)
            }
            for i in meeting.speakers.indices {
                let id = meeting.speakers[i].id
                meeting.speakers[i].talkMs = meeting.paragraphs.filter { $0.speaker == id }.reduce(0) { $0 + max(0, $1.endMs - $1.startMs) }
            }
            // A speaker the diarizer found but no word landed on is not listed.
            let spoken = Set(meeting.paragraphs.map(\.speaker))
            meeting.speakers.removeAll { !$0.isYou && !spoken.contains($0.id) }
            meeting.transcription.asr = ModelStore.version
            await save(meeting)
            if Task.isCancelled { throw Failure.cancelled }
            // Before the transcode, while every track is still here even with
            // the audio setting off (8.7).
            if await MainActor.run(body: { Settings.shared.meetingLearnVoices }) {
                await VoiceLibrary.shared.learn(meeting, folder: folder)
                await VoiceLibrary.shared.refreshMap()
                // Before the summary and the hooks, so they have the names too.
                let meetings = await MainActor.run { MeetingStore.shared.meetings }
                let sure = (await VoiceLibrary.shared.suggestions(for: meeting, among: meetings) ?? [:]).filter(\.value.sure).mapValues(\.name)
                let named = SpeakerAssign.nameByVoice(sure, in: meeting)
                let newlyNamed = zip(meeting.speakers, named.speakers).filter { $0 != $1 }.count
                if newlyNamed > 0 {
                    meeting = named
                    await save(meeting)
                    DebugLog.write("Meeting speakers named by voice: \(counted(newlyNamed, "speaker"))")
                }
            }
            if Task.isCancelled { throw Failure.cancelled }
            if !meeting.paragraphs.isEmpty {
                progress(.summarising)
                let summaryBegan = ContinuousClock.now
                meeting.summary = await MeetingSummary.summarise(meeting.turns)
                meeting.transcription.summaryMs = (ContinuousClock.now - summaryBegan).milliseconds
            }
            if Task.isCancelled { throw Failure.cancelled }
            // The title ladder (9.2): what it was about, then who was there, then the app.
            if meeting.titleSource == .app, !meeting.paragraphs.isEmpty, let title = await MeetingSummary.title(summary: meeting.summary, turns: meeting.turns, callName: meeting.names?.name) {
                meeting.title = title
                meeting.titleSource = .generated
            } else if meeting.titleSource == .app, let title = meeting.names?.title(excluding: userName) {
                meeting.title = title
                meeting.titleSource = .roster
            }
            if Task.isCancelled { throw Failure.cancelled }
            meeting = await transcode(meeting, in: folder)
            // A pass cancelled before here runs again from these words.
            for track in meeting.tracks { try? FileManager.default.removeItem(at: folder.appendingPathComponent("words-\(track.role.rawValue).json")) }
            // Done last: the store publishes any done meeting it sees, and the
            // folder must not move while the transcode is still writing into it.
            meeting.transcription.state = .done
            meeting.transcription.tookMs = (ContinuousClock.now - began).milliseconds
            await save(meeting)
            DebugLog.write("Meeting transcribed: \(counted(meeting.paragraphs.count, "paragraph")) in \(meeting.transcription.tookMs ?? 0) ms, echo \(meeting.echo.rawValue)")
        } catch Failure.cancelled {
            meeting.transcription.state = .pending
            await save(meeting)
        } catch {
            Log.meetings.error("Meeting transcription failed: \(error.localizedDescription)")
            DebugLog.write("Meeting transcription failed: \(error.localizedDescription)")
            meeting.transcription.state = .failed
            meeting.transcription.error = error.localizedDescription
            await save(meeting)
        }
        return meeting
    }

    static func saveToStore(_ meeting: Meeting) async {
        await MainActor.run { MeetingStore.shared.save(meeting) }
    }

    /// The far end is `them`, the mic `you`, a room `room`.
    /// Whether the far end's voice reached the mic, from the two tracks' loudness.
    private static func echo(mic: [Float], others: [Float]) -> Meeting.Echo {
        let verdict = EchoVerdict.verdict(EchoBleedDetector.analyse(micEnvelope: mic, othersEnvelope: others, envelopeHz: rmsEnvelopeHz))
        if verdict != .affected, EchoLag.read(micEnvelope: mic, othersEnvelope: others, envelopeHz: rmsEnvelopeHz).showsEcho { return .affected }
        return verdict
    }

    static func speakerID(for role: Meeting.Track.Role) -> String {
        switch role {
        case .mic: Meeting.Speaker.you
        case .others: Meeting.Speaker.them
        case .room: Meeting.Speaker.room
        }
    }

    static func defaultName(for role: Meeting.Track.Role) -> String {
        switch role {
        case .mic: "You"
        case .others: Meeting.Speaker.themName
        case .room: "Room"
        }
    }

    // MARK: Speakers (docs/meetings.md 8.3)

    /// Diarizes the far-end track of a call or the one track of a room.
    /// Speakers become `s1…sN` in first-appearance order named Speaker 1…N,
    /// keeping the name the same id had before and where it came from, so
    /// naming does not overwrite one the user gave; a call whose far
    /// end has one speaker stays `Them`. Without the model the meeting
    /// transcribes as before, and the download starts for the next one.
    /// The diarizer failing keeps the transcript with `Them` or `Room`.
    /// `count` is what the call's window said about its far end.
    private static func speakers(of meeting: inout Meeting, in folder: URL, count: SpeakerCount?) async -> [SpeakerSegment]? {
        let role: Meeting.Track.Role = meeting.kind == .call ? .others : .room
        guard let track = meeting.tracks.first(where: { $0.role == role }) else { return nil }
        guard DiarizerModelStore.isInstalled else {
            await MainActor.run { DiarizerModelStore.shared.download() }
            return nil
        }
        // A speakers call with echo on the mic side never feeds the mic into embeddings (8.3); the far end is diarized alone.
        let segments: [SpeakerSegment]
        do {
            let spans = farEndSpans(meeting.names)
            let run = try await Diarizer.shared.run(url: folder.appendingPathComponent(track.file), count: count, spans: spans)
            // The user's own tile names nobody on the far end.
            let tiles = SpeakerMerge.tiles(of: run.segments, spans: spans).filter { !SpeakerAssign.isUser($0.value, in: meeting) }
            segments = SpeakerMerge.absorbingShort(run.segments, embeddings: run.embeddings, minimumMs: Fixed.meetingMinimumSpeakerSeconds * 1000, tiles: tiles)
        } catch {
            Log.meetings.error("Diarization failed; keeping \(defaultName(for: role)): \(error.localizedDescription)")
            DebugLog.write("Meeting diarization failed: \(error.localizedDescription)")
            return nil
        }
        meeting.transcription.diarizer = DiarizerModelStore.pipelineName
        var order: [String] = []
        for segment in segments.sorted(by: { $0.startMs < $1.startMs }) where !order.contains(segment.speaker) { order.append(segment.speaker) }
        guard !order.isEmpty else { return nil }
        let previous = meeting.speakers
        meeting.speakers = meeting.speakers.filter { $0.isYou }
        if meeting.kind == .call, order.count == 1 {
            let them = Meeting.Speaker.them
            let before = previous.first { $0.id == them }
            meeting.speakers.append(Meeting.Speaker(id: them, name: before?.name ?? defaultName(for: .others), isYou: false, talkMs: 0, nameSource: before?.nameSource))
            DebugLog.write("Meeting speakers: 1 on the \(role.rawValue) track\(count.map { ", told \($0)" } ?? "")")
            return nil
        }
        let ids = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, "s\($0 + 1)") })
        let renamed = segments.map { SpeakerSegment(speaker: ids[$0.speaker]!, startMs: $0.startMs, endMs: $0.endMs) }
        let carried = SpeakerNaming.carried(previous.filter { !$0.isYou }, segments: renamed)
        for (i, original) in order.enumerated() {
            let id = ids[original]!
            let before = carried[id]
            meeting.speakers.append(Meeting.Speaker(id: id, name: before?.name ?? Meeting.Speaker.numberedName(i + 1), isYou: false, talkMs: 0, nameSource: before?.nameSource))
        }
        DebugLog.write("Meeting speakers: \(counted(order.count, "speaker")) on the \(role.rawValue) track\(count.map { ", told \($0)" } ?? "")")
        return renamed
    }

    /// The window's speaking spans moved onto the far-end track's clock.
    private static func farEndSpans(_ names: MeetingNames?) -> [MeetingNames.Span] {
        (names?.spans ?? []).map { MeetingNames.Span(name: $0.name, startMs: $0.startMs - Fixed.meetingUILagMs, endMs: $0.endMs - Fixed.meetingUILagMs) }
    }

    /// The mic track of a call split between the user and the people beside
    /// them (`RoomVoices`). With voices learned, the mic is diarized on
    /// every call and each voice is checked against the user's learned voice
    /// (`RoomVoices.heardAsUser`), trained on every other meeting. When that
    /// does not recognise the user, the mic is split only when the roster
    /// lists someone who never lit a tile: the user alone would otherwise
    /// risk being split in two, with nobody to name the second half. That
    /// split is capped at the user, the silent names and, on an
    /// echo-affected call, the far end's voices coming back.
    private static func roomVoices(of meeting: Meeting, in folder: URL, silent: [String], othersLit: [MeetingNames.Span], farEnd: [Transcriber.Word], farEndVoices: Int, micEnvelope: [Float]?) async -> RoomVoices.Split? {
        let (learned, otherMeetings) = await MainActor.run { (Settings.shared.meetingLearnVoices, MeetingStore.shared.meetings.filter { $0.id != meeting.id }) }
        guard meeting.kind == .call, !silent.isEmpty || learned, let micEnvelope, DiarizerModelStore.isInstalled,
              let track = meeting.tracks.first(where: { $0.role == .mic }) else { return nil }
        let url = folder.appendingPathComponent(track.file)
        do {
            let run = try await Diarizer.shared.run(url: url)
            let loudness = { (segments: [SpeakerSegment]) in RoomVoices.loudness(segments, envelope: micEnvelope, envelopeHz: rmsEnvelopeHz) }
            if learned {
                let segments = SpeakerMerge.absorbingShort(run.segments, embeddings: run.embeddings, minimumMs: Fixed.meetingMinimumSpeakerSeconds * 1000)
                let echo = RoomVoices.echoVoices(segments, farEnd: farEnd, echoShare: Fixed.meetingEchoVoiceShare)
                let micVoicePrints = try await Diarizer.shared.voices(of: segments.filter { !echo.contains($0.speaker) }, in: url)
                let posteriors = await VoiceLibrary.shared.posteriors(of: micVoicePrints, among: otherMeetings) ?? [:]
                let userVoices = RoomVoices.heardAsUser(posteriors, user: VoiceNames.youName, sure: Fixed.meetingVoiceUserPosterior)
                if !userVoices.isEmpty {
                    let split = RoomVoices.split(segments, echo: echo, loudness: loudness(segments), heardAsUser: userVoices)
                    DebugLog.write("Meeting room voices: \(counted(Set(segments.map(\.speaker)).count, "voice")) on the mic, \(echo.count) echo, \(userVoices.values.filter { $0 }.count) heard as the user, \(counted(split?.others.count ?? 0, "person")) beside the user")
                    return split
                }
                DebugLog.write("Meeting room voices: the user's voice was not recognised on the mic")
            }
            guard !silent.isEmpty else { return nil }
            let cap = 1 + silent.count + (meeting.echo == .affected ? farEndVoices : 0)
            let capped = SpeakerMerge.capped(run.segments, embeddings: run.embeddings, maximum: cap)
            let segments = SpeakerMerge.absorbingShort(capped, embeddings: run.embeddings, minimumMs: Fixed.meetingMinimumSpeakerSeconds * 1000)
            let echo = RoomVoices.echoVoices(segments, farEnd: farEnd, echoShare: Fixed.meetingEchoVoiceShare)
            let split = RoomVoices.split(segments, echo: echo, loudness: loudness(segments), othersLit: othersLit)
            DebugLog.write("Meeting room voices: \(counted(Set(segments.map(\.speaker)).count, "voice")) on the mic, \(echo.count) echo, \(counted(split?.others.count ?? 0, "person")) beside the user")
            return split
        } catch {
            Log.meetings.error("Mic diarization failed; keeping You: \(error.localizedDescription)")
            DebugLog.write("Meeting room voices failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// The speakers for the people beside the user. A name the user gave
    /// stays with the voice that talked where that person did
    /// (`SpeakerNaming.carried`); one person beside the user and one silent
    /// name takes it; otherwise they are numbered on from the far end's `after`.
    private static func roomSpeakers(_ ids: [String], segments: [SpeakerSegment], silent: [String], after: Int, previous: [Meeting.Speaker]) -> [Meeting.Speaker] {
        let carried = SpeakerNaming.carried(previous.filter { RoomVoices.isVoice($0.id) }, segments: segments.filter { ids.contains($0.speaker) })
        return ids.enumerated().map { i, id in
            if let renamed = carried[id], renamed.nameSource == .user {
                return Meeting.Speaker(id: id, name: renamed.name, isYou: false, talkMs: 0, nameSource: .user)
            }
            if ids.count == 1, silent.count == 1 {
                return Meeting.Speaker(id: id, name: silent[0], isYou: false, talkMs: 0, nameSource: .roster)
            }
            return Meeting.Speaker(id: id, name: Meeting.Speaker.numberedName(after + i + 1), isYou: false, talkMs: 0)
        }
    }

    // MARK: Audio

    /// The user's dictionary applied as dictation applies it. A replaced
    /// run becomes one word spanning the run's time, as sure as its least
    /// sure word.
    static func matched(_ words: [Transcriber.Word], terms: [CustomWordMatcher.Term], isKnownWord: (String) -> Bool) -> [Transcriber.Word] {
        let matcherWords = words.map { CustomWordMatcher.Word(text: $0.text, confidence: $0.confidence.isNaN ? nil : $0.confidence) }
        let outcome = CustomWordMatcher.apply(matcherWords, terms: terms, isKnownWord: isKnownWord)
        guard outcome.fixes > 0 else { return words }
        return outcome.pieces.map { piece in
            let run = words[piece.source]
            return Transcriber.Word(text: piece.text, confidence: run.map(\.confidence).filter { !$0.isNaN }.min() ?? .nan, start: run.first!.start, end: run.last!.end)
        }
    }

    private static func chunkCount(of track: Meeting.Track, in folder: URL) throws -> Int {
        let file = try AVAudioFile(forReading: folder.appendingPathComponent(track.file))
        let ms = Int(file.length) / Meeting.framesPerMs
        let chunk = Fixed.meetingChunkSeconds * 1000
        return ms <= chunk ? 1 : Int((Double(ms - chunk) / Double(chunk - Fixed.meetingChunkOverlapSeconds * 1000)).rounded(.up)) + 1
    }

    /// One pass over the file: the 100 ms peak envelope for the cutter and
    /// the 10 ms RMS envelope for the echo detector.
    private static func envelopes(of url: URL) throws -> (peaks: [Float], rms: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let rate = Int(file.processingFormat.sampleRate)
        let peakFrames = rate * peakEnvelopeMs / 1000
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)) else { return ([], []) }
        var peaks: [Float] = []
        var rms = EchoBleedDetector.RMSEnvelope(sampleRate: rate, hz: rmsEnvelopeHz)
        var peakAcc: Float = 0, peakCount = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(rate))
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData?[0] else { break }
            for i in 0..<n {
                let v = data[i]
                peakAcc = max(peakAcc, abs(v)); peakCount += 1
                rms.add(v)
                if peakCount == peakFrames { peaks.append(peakAcc); peakAcc = 0; peakCount = 0 }
            }
        }
        if peakCount > 0 { peaks.append(peakAcc) }
        return (peaks, rms.envelope)
    }

    /// A chunk's samples, read a second at a time. One read of a whole
    /// chunk from a kept Opus track does not come back: on the 29 September
    /// call's 28-minute mic track, 120 s in one read ran past 90 s without
    /// finishing, and the same 120 s a second at a time took 0.05 s.
    static func read(_ file: AVAudioFile, range: Range<Int>) throws -> [Float] {
        let count = range.count * Meeting.framesPerMs
        let block = AVAudioFrameCount(file.processingFormat.sampleRate)
        file.framePosition = min(AVAudioFramePosition(range.lowerBound * Meeting.framesPerMs), file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: block) else { return [] }
        var samples: [Float] = []
        samples.reserveCapacity(count)
        while samples.count < count, file.framePosition < file.length {
            try file.read(into: buffer, frameCount: min(block, AVAudioFrameCount(count - samples.count)))
            guard buffer.frameLength > 0, let data = buffer.floatChannelData?[0] else { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        }
        return samples
    }

    /// Transcribes one chunk, offsetting every word to meeting time. A chunk
    /// that fails leaves one `[unreadable]` word for its span.
    private static func transcribe(_ chunk: [Float], range: Range<Int>) async throws -> [Transcriber.Word] {
        do {
            return try await run(chunk, offsetMs: range.lowerBound)
        } catch Transcriber.Error.aborted {
            throw Failure.cancelled
        } catch {
            Log.meetings.error("Chunk at \(range.lowerBound) ms failed: \(error.localizedDescription)")
            return [unreadableWord(range)]
        }
    }

    /// A chunk with speech that came back empty is tried once more,
    /// trimmed to its speech and louder.
    private static func transcribeRetryingQuiet(_ chunk: [Float], range: Range<Int>) async throws -> [Transcriber.Word] {
        let words = try await transcribe(chunk, range: range)
        guard words.isEmpty, QuietSpeech.hasSpeech(chunk), let boosted = QuietSpeech.boosted(chunk) else { return words }
        let start = range.lowerBound + boosted.offsetFrames / Meeting.framesPerMs
        let retried = try await transcribe(boosted.pcm, range: start..<(start + boosted.pcm.count / Meeting.framesPerMs))
        DebugLog.write("Meeting chunk at \(range.lowerBound) ms was empty; the louder retry gave \(counted(retried.count, "word"))")
        return retried
    }

    private static func run(_ pcm: [Float], offsetMs: Int) async throws -> [Transcriber.Word] {
        let transcript = try await Transcriber.shared.transcribeMeetingChunk(pcm)
        let offset = Duration.milliseconds(offsetMs)
        return transcript.words.map { Transcriber.Word(text: $0.text, confidence: $0.confidence, start: $0.start + offset, end: $0.end + offset) }
    }

    private static func unreadableWord(_ range: Range<Int>) -> Transcriber.Word {
        Transcriber.Word(text: unreadable, confidence: .nan, start: .milliseconds(range.lowerBound), end: .milliseconds(range.upperBound))
    }

    // MARK: After the words

    /// Each raw `<role>.caf` becomes `<role>.opus.caf`, and is deleted only
    /// once the copy reopens with the right length. With the audio setting
    /// off the tracks are deleted and nothing is written.
    private static func transcode(_ meeting: Meeting, in folder: URL) async -> Meeting {
        var meeting = meeting
        let keep = await MainActor.run { Settings.shared.meetingKeepAudio }
        for i in meeting.tracks.indices {
            let caf = folder.appendingPathComponent(meeting.tracks[i].file)
            guard meeting.tracks[i].file == "\(meeting.tracks[i].role.rawValue).caf" else { continue }
            if !keep {
                try? FileManager.default.removeItem(at: caf)
                continue
            }
            let kept = folder.appendingPathComponent(meeting.tracks[i].role.rawValue + Meeting.keptAudioSuffix)
            do {
                guard try MeetingFolder.transcode(from: caf, to: kept) else {
                    Log.meetings.error("Transcoded \(kept.lastPathComponent) came back short; keeping the CAF")
                    continue
                }
                try FileManager.default.removeItem(at: caf)
                meeting.tracks[i].file = kept.lastPathComponent
            } catch {
                Log.meetings.error("Could not transcode \(caf.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return meeting
    }
}
