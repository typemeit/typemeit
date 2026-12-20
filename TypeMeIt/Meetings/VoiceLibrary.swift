import AVFoundation
import Foundation

/// The voices `VoiceNames` learns from (docs/meetings.md 8.7): for each
/// transcribed meeting, an embedding of every clip of every speaker, in
/// `SupportPaths.directory/Voices/<meeting id>.json`. Never in the meeting's own
/// folder, which the MCP reads and the user shares. Kept only while
/// `Settings.meetingLearnVoices` is on; turning it off deletes the folder.
/// Who a voice belongs to is read from the meetings each time names are
/// suggested, so a rename teaches it without a second copy of any name.
actor VoiceLibrary {
    static let shared = VoiceLibrary()
    nonisolated static let directory = SupportPaths.directory.appendingPathComponent("Voices", isDirectory: true)

    private struct VoiceFile: Codable {
        var dimensions: Int
        /// How the clips were embedded (`VoiceLibrary.embedding`); absent
        /// in files learned from zero-padded clips.
        var embedding: String?
        /// Each speaker's clip embeddings, `dimensions` Float32s apiece, end to end.
        var speakers: [String: Data]
        /// Each speaker's clips in the same order, as start and end ms in
        /// turn, so a voice can be played back; absent in files learned
        /// before the voices map.
        var times: [String: [Int]]?
    }

    /// Clips read and embedded at a time: about 10 MB of audio, where a
    /// whole hour's clips at once would be hundreds.
    private static let clipsPerBatch = 16

    /// What `Diarizer.voices(of:)` makes: clips tiled to fill the window.
    /// A clip under 6 s embedded zero-padded comes out unrelated to the same
    /// clip tiled (median cosine 0.0–0.16), so files from before are relearned.
    private static let embedding = "tiled"

    /// Bumped by `forgetAll`, so a meeting still being learned when the
    /// setting goes off is not written.
    private var generation = 0
    /// Meetings `forget` was told of, so a `learn` still running for one
    /// does not write its file back. They were deleted, or have no audio
    /// left to learn from, so no later `learn` is wanted for them either.
    private var forgotten: Set<UUID> = []
    /// Every file read so far, by meeting; `learn` and `forget` keep it current.
    private var voices: [UUID: [String: [[Float]]]] = [:]
    /// Each read file's clip times, where it has them.
    private var times: [UUID: [String: [Range<Int>]]] = [:]
    private var readAll = false
    /// The last model trained, with what it was trained on.
    private var cached: (key: String, model: VoiceNames.Model)?
    /// The model being trained, with what it is trained on. A meeting's page
    /// asks for suggestions on every change to any meeting, and the actor
    /// takes the next call while one waits on training: without this, each
    /// call that came in before the first finished started a training of its own.
    private var training: (key: String, task: Task<VoiceNames.Model?, Never>)?
    /// The voices map, with the `trainingSet` key it was made from: what
    /// `mapURL` holds.
    private struct MapFile: Codable {
        var key: String
        var map: VoiceMap?
    }
    private var mapped: MapFile?
    /// The map being made, with what it is made from.
    private var mapping: (key: String, task: Task<VoiceMap?, Never>)?

    private init() {}

    private static func url(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }
    /// Not a meeting id, so `learnedIDs` passes over it.
    private static let mapURL = directory.appendingPathComponent("map.json")

    // MARK: Learning

    /// Cuts the meeting's clips from its tracks in `folder` and keeps one
    /// embedding for each.
    func learn(_ meeting: Meeting, folder: URL) async {
        let generation = generation
        let started = ContinuousClock.now
        do {
            let longestMs = try await Diarizer.shared.voiceWindowSamples() / Meeting.framesPerMs
            let clips = VoiceNames.clips(of: meeting, longestMs: longestMs, shortestMs: Fixed.meetingVoiceShortestMs,
                                         crosstalkShare: Fixed.meetingVoiceCrosstalkShare, echoPadMs: Fixed.meetingVoiceEchoPadMs)
            let tracks = Dictionary(meeting.tracks.map { ($0.role, folder.appendingPathComponent($0.file)) }, uniquingKeysWith: { first, _ in first })
            var bySpeaker: [String: [[Float]]] = [:]
            var timesBySpeaker: [String: [Range<Int>]] = [:]
            for start in stride(from: 0, to: clips.count, by: VoiceLibrary.clipsPerBatch) {
                try Task.checkCancellation()
                let batch = Array(clips[start..<min(start + VoiceLibrary.clipsPerBatch, clips.count)])
                let audio = try await VoiceLibrary.read(batch, tracks: tracks)
                let embedded = try await Diarizer.shared.voices(of: audio)
                for (clip, vector) in zip(batch, embedded) where !vector.isEmpty {
                    bySpeaker[clip.speaker, default: []].append(vector)
                    timesBySpeaker[clip.speaker, default: []].append(clip.range)
                }
            }
            guard generation == self.generation, !forgotten.contains(meeting.id), let dimensions = bySpeaker.values.first?.first?.count else { return }
            let file = VoiceFile(dimensions: dimensions, embedding: VoiceLibrary.embedding, speakers: bySpeaker.mapValues { VoiceLibrary.data($0) },
                                 times: timesBySpeaker.mapValues { $0.flatMap { [$0.lowerBound, $0.upperBound] } })
            try FileManager.default.createDirectory(at: VoiceLibrary.directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(file).write(to: VoiceLibrary.url(for: meeting.id), options: .atomic)
            voices[meeting.id] = bySpeaker
            times[meeting.id] = timesBySpeaker
            // A relearned meeting keeps its clip counts, which is all `cached`'s key sees.
            cached = nil
            DebugLog.write("Meeting voices learned: \(counted(clips.count, "clip")) of \(counted(bySpeaker.count, "speaker")) in \(ContinuousClock.now - started)")
        } catch {
            Log.meetings.error("Could not learn the meeting's voices: \(error.localizedDescription)")
        }
    }

    /// Learns each done meeting whose audio was kept and whose voices are
    /// not here yet, or were embedded another way: when the setting goes
    /// on, and at launch. Voices embedded another way with no audio left to
    /// relearn from are deleted.
    func learnMissing(_ meetings: [(meeting: Meeting, folder: URL)]) async {
        var learnedAny = false
        for (meeting, folder) in meetings where meeting.isDone {
            let url = VoiceLibrary.url(for: meeting.id)
            if FileManager.default.fileExists(atPath: url.path) {
                guard VoiceLibrary.file(at: url) == nil else { continue }
                if meeting.audioFiles.isEmpty { forget([meeting.id]); continue }
                voices[meeting.id] = nil
                times[meeting.id] = nil
            }
            guard !meeting.audioFiles.isEmpty else { continue }
            await learn(meeting, folder: folder)
            learnedAny = true
        }
        if learnedAny { refreshMap() }
    }

    /// The meetings whose voices were learned before clips kept their
    /// times and whose audio is still here to relearn them from. The voices
    /// page relearns these when it opens, so only people who look at it
    /// pay for the work.
    func untimed(_ meetings: [(meeting: Meeting, folder: URL)]) -> [(meeting: Meeting, folder: URL)] {
        loadAll()
        return meetings.filter { voices[$0.meeting.id] != nil && times[$0.meeting.id] == nil && !$0.meeting.audioFiles.isEmpty }
    }

    func forget(_ ids: Set<UUID>) {
        forgotten.formUnion(ids)
        for id in ids {
            try? FileManager.default.removeItem(at: VoiceLibrary.url(for: id))
            voices[id] = nil
            times[id] = nil
        }
    }

    func forgetAll() {
        generation += 1
        try? FileManager.default.removeItem(at: VoiceLibrary.directory)
        voices = [:]
        times = [:]
        readAll = false
        cached = nil
        mapped = nil
        mapping?.task.cancel()
        mapping = nil
    }

    // MARK: Suggesting

    /// A name for each of the meeting's numbered speakers whose voice is
    /// someone's named in `meetings`, from `Fixed.meetingVoiceAskPosterior`.
    /// Nil when names that changed meanwhile cancelled the training: the
    /// call made for them has the answer.
    func suggestions(for meeting: Meeting, among meetings: [Meeting]) async -> [String: VoiceNames.Match]? {
        let unnamed = Set(SpeakerAssign.unknown(in: meeting).map(\.id))
        loadAll()
        guard !unnamed.isEmpty, let file = voices[meeting.id] else { return [:] }
        let heard = VoiceNames.regrouped(file, in: meeting)
        let (examples, key) = trainingSet(among: meetings)
        let model: VoiceNames.Model
        if let cached, cached.key == key {
            model = cached.model
        } else {
            let task: Task<VoiceNames.Model?, Never>
            if let training, training.key == key {
                task = training.task
            } else {
                // A training for names that have since changed is no longer wanted.
                training?.task.cancel()
                let trainingSet = examples
                task = Task.detached {
                    VoiceNames.Model.train(trainingSet, steps: Fixed.meetingVoiceTrainingSteps, rate: Fixed.meetingVoiceTrainingRate, momentum: Fixed.meetingVoiceTrainingMomentum)
                }
                training = (key, task)
            }
            let trained = await task.value
            if training?.key == key { training = nil }
            if task.isCancelled { return nil }
            guard let trained else { return [:] }
            cached = (key, trained)
            model = trained
        }
        let taken = meeting.speakers.filter { !SpeakerAssign.isUnknown($0) }.map(\.name)
        return VoiceNames.suggestions(for: heard.filter { unnamed.contains($0.key) }, taken: Set(taken),
                                      model: model, minimum: Fixed.meetingVoiceAskPosterior, minimumClips: Fixed.meetingVoiceMinimumClips)
    }

    /// How likely each person named in `meetings` is to be each of `heard`'s
    /// voices, for those with at least `Fixed.meetingVoiceMinimumClips`
    /// clips. Nil when fewer than two people have been learned. Trained
    /// apart from `suggestions`, so neither cancels the other's training.
    func posteriors(of heard: [String: [[Float]]], among meetings: [Meeting]) async -> [String: [String: Float]]? {
        loadAll()
        let examples = trainingSet(among: meetings).examples
        let trained = await Task.detached {
            VoiceNames.Model.train(examples, steps: Fixed.meetingVoiceTrainingSteps, rate: Fixed.meetingVoiceTrainingRate, momentum: Fixed.meetingVoiceTrainingMomentum)
        }.value
        guard let trained else { return nil }
        return heard.filter { $0.value.count >= Fixed.meetingVoiceMinimumClips }
            .mapValues { Dictionary(uniqueKeysWithValues: zip(trained.names, trained.posterior($0))) }
    }

    /// Every named voice in `meetings` laid out for the voices page. Made
    /// once for a set of names and clips and kept in `mapURL`, so opening
    /// the page reads a file; only a new name or clip makes it again. Nil
    /// with fewer than two people learned.
    func map(among meetings: [Meeting]) async -> VoiceMap? {
        loadAll()
        let (examples, key) = mapExamples(among: meetings)
        if let saved = savedMap(), saved.key == key { return saved.map }
        let task: Task<VoiceMap?, Never>
        if let mapping, mapping.key == key {
            task = mapping.task
        } else {
            mapping?.task.cancel()
            task = Task.detached(priority: .utility) { VoiceMap.make(examples) }
            mapping = (key, task)
        }
        let map = await task.value
        guard mapping?.key == key else { return map }
        mapping = nil
        let saved = MapFile(key: key, map: map)
        mapped = saved
        try? FileManager.default.createDirectory(at: VoiceLibrary.directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: VoiceLibrary.mapURL, options: .atomic)
        return map
    }

    /// The last map made, whatever names and clips it was made from: shown
    /// while a newer one is made.
    func lastMap() -> VoiceMap? { savedMap()?.map }

    /// Makes the map for the meetings as they are now, in the background,
    /// so the voices page has it when it opens.
    func refreshMap() {
        Task(priority: .background) {
            let meetings = await MainActor.run { MeetingStore.shared.meetings }
            _ = await map(among: meetings)
        }
    }

    private func savedMap() -> MapFile? {
        if mapped == nil, let data = try? Data(contentsOf: VoiceLibrary.mapURL) {
            mapped = try? JSONDecoder().decode(MapFile.self, from: data)
        }
        return mapped
    }

    /// `trainingSet`'s clips with where each came from, for the map. Its key
    /// also changes when a meeting gains clip times.
    private func mapExamples(among meetings: [Meeting]) -> (examples: [VoiceMap.Example], key: String) {
        var examples: [VoiceMap.Example] = []
        var timed = 0
        for other in meetings {
            guard let file = voices[other.id] else { continue }
            let clips = VoiceNames.regrouped(file, in: other)
            let clipTimes = times[other.id].map { VoiceNames.regrouped($0, in: other) }
            if clipTimes != nil { timed += 1 }
            for speaker in other.speakers {
                guard let name = VoiceNames.label(of: speaker), let vectors = clips[speaker.id] else { continue }
                let ranges = clipTimes?[speaker.id]
                for (i, vector) in vectors.enumerated() {
                    let range = ranges.flatMap { $0.indices.contains(i) ? $0[i] : nil }
                    examples.append(VoiceMap.Example(name: name, vector: vector,
                                                     source: VoiceMap.Source(meeting: other.id, speaker: speaker.id, startMs: range?.lowerBound, endMs: range?.upperBound)))
                }
            }
        }
        return (examples, trainingSet(among: meetings).key + "\ntimed \(timed)")
    }

    /// Every learned clip of every named speaker in `meetings`, with a key
    /// that changes whenever a name or a clip count does.
    private func trainingSet(among meetings: [Meeting]) -> (examples: [(name: String, vector: [Float])], key: String) {
        var examples: [(name: String, vector: [Float])] = []
        var trainedOn: [String] = []
        for other in meetings {
            guard let file = voices[other.id] else { continue }
            let clips = VoiceNames.regrouped(file, in: other)
            for speaker in other.speakers {
                guard let name = VoiceNames.label(of: speaker), let vectors = clips[speaker.id] else { continue }
                examples += vectors.map { (name, $0) }
                trainedOn.append("\(other.id) \(speaker.id) \(name) \(vectors.count)")
            }
        }
        return (examples, trainedOn.sorted().joined(separator: "\n"))
    }

    // MARK: Files

    /// The meetings whose voices are on disk, read without waiting on the actor.
    nonisolated static func learnedIDs() -> Set<UUID> {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
    }

    private func loadAll() {
        guard !readAll else { return }
        readAll = true
        for id in VoiceLibrary.learnedIDs() where voices[id] == nil {
            guard let file = VoiceLibrary.file(at: VoiceLibrary.url(for: id)) else { continue }
            voices[id] = file.speakers.mapValues { VoiceLibrary.vectors($0, dimensions: file.dimensions) }
            times[id] = file.times?.mapValues { flat in stride(from: 0, to: flat.count - 1, by: 2).map { flat[$0]..<flat[$0 + 1] } }
        }
    }

    /// The file's voices, or nil when it cannot be read or was embedded another way.
    private static func file(at url: URL) -> VoiceFile? {
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(VoiceFile.self, from: data),
              file.embedding == embedding else { return nil }
        return file
    }

    /// Runs off the actor.
    private nonisolated static func read(_ clips: [VoiceNames.Clip], tracks: [Meeting.Track.Role: URL]) async throws -> [[Float]] {
        var files: [Meeting.Track.Role: AVAudioFile] = [:]
        return try clips.map { clip in
            guard let url = tracks[clip.role] else { return [] }
            if files[clip.role] == nil { files[clip.role] = try AVAudioFile(forReading: url) }
            return try MeetingTranscriber.read(files[clip.role]!, range: clip.range)
        }
    }

    private static func data(_ vectors: [[Float]]) -> Data {
        vectors.flatMap { $0 }.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func vectors(_ data: Data, dimensions: Int) -> [[Float]] {
        let width = dimensions * MemoryLayout<Float>.size
        guard width > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count - width + 1, by: width).map { offset in
                (0..<dimensions).map { raw.loadUnaligned(fromByteOffset: offset + $0 * MemoryLayout<Float>.size, as: Float.self) }
            }
        }
    }
}
