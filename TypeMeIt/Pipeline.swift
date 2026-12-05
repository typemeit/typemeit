import AppKit
import Foundation
import Observation

/// One dictation from Fn down to paste, and everything the pill needs to know.
@MainActor
@Observable
final class Pipeline {
    static let shared = Pipeline()

    typealias Phase = Shortcuts.Phase
    /// A mirror of `shortcuts.phase`, the one dictation phase, kept here so
    /// views can observe it. Only `onPhaseChanged` writes it; change the
    /// phase with `shortcuts.setPhase`.
    private(set) var phase: Phase = .idle { didSet { if phase == .idle { Updates.shared.remind() } } }
    let shortcuts = Shortcuts()
    let overlay = OverlayPanel()
    let capture = AudioCapture()
    private var settings: Settings { Settings.shared }
    private var store: Store { Store.shared }

    private var recordingStartedAt: Date?
    private var generation = 0
    private var copyPromptTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    /// Waits out `Fixed.recordingTail` between the stop and closing the microphone.
    private var tailTask: Task<Void, Never>?
    /// Transcription and clean-up of the stopped dictation, until it reaches
    /// the paste. Cancelling it stops the speech model and the clean-up.
    private var dictationTask: Task<Void, Never>?
    private var lastRecordingFirstBuffer = false
    /// Screen terms for the dictation in progress: nil until the read
    /// finishes. The read starts with the recording and is never waited
    /// for; a dictation shorter than the read goes without.
    private var screenTerms: [String]?
    /// The last read, reused when the next dictation goes into the same
    /// window soon after, so a run of short dictations is not a run of reads.
    private var lastScreen: (pid: pid_t, title: String?, at: ContinuousClock.Instant, terms: [String])?

    private init() {
        shortcuts.onPhaseChanged = { [weak self] phase in self?.phase = phase }
        shortcuts.onEvent = { [weak self] event in self?.handle(event) }
        SquareShortcutRecorder.listeningChanged = { [weak self] listening in self?.shortcuts.pauseHotKeys(listening) }
        capture.onLevel = { [weak self] level in
            Task { @MainActor in self?.overlay.setLevel(level) }
        }
        capture.onFirstBuffer = { [weak self] in
            Task { @MainActor in
                guard let self, self.overlay.model.state == .arming else { return }
                self.overlay.show(.recording)
            }
        }
        overlay.model.onPin = { [weak self] in self?.shortcuts.pinFromOverlay() }
        overlay.model.onStop = { [weak self] in self?.shortcuts.stopFromOverlay() }
        overlay.model.onCancel = { [weak self] in
            guard let self else { return }
            if case .copyPrompt = self.overlay.model.state { self.dismissCopyPrompt(); return }
            if case .learned = self.overlay.model.state { self.keepLearned(); return }
            self.shortcuts.cancelFromOverlay()
        }
        overlay.model.onCopy = { [weak self] in self?.copyFromPrompt() }
        overlay.model.onOpenAccessibility = { NSWorkspace.shared.open(SecureInput.accessibilitySettingsURL) }
        overlay.model.onKeep = { [weak self] in self?.keepLearned() }
        overlay.model.onUndo = { [weak self] in self?.undoLearned() }
        overlay.model.onOpenDictionary = { [weak self] in
            self?.keepLearned()
            AppState.shared.settingsTab = .dictionary
            NotificationCenter.default.post(name: MenuBarLabel.openSettings, object: nil)
        }
        overlay.model.onInstall = { [weak self] in self?.toastTask?.cancel(); self?.overlay.hide(); Updates.shared.install() }
    }

    func start() {
        Feedback.preload()
        if !shortcuts.install() {
            Log.app.error("Shortcuts not installed; Accessibility is missing")
        }
        if settings.postProcessingEnabled, settings.screenContextEnabled { Task.detached { await ScreenContext.prewarm() } }
        // Loading the model takes seconds; done here, the first dictation does not pay for it.
        if ModelStore.isInstalled { Task { await Transcriber.shared.preload() } }
        if Sandbox.hasMeetings { MeetingCoordinator.shared.start() }
    }

    /// A meeting is being recorded: the output stays unmuted and unpaused,
    /// since muting it would silence the far end for the user while the tap
    /// keeps recording it, and no cue plays into the call.
    private var meetingRecording: Bool { MeetingCoordinator.shared.recording != nil }

    var isBusy: Bool { phase != .idle }

    // MARK: Events

    private func handle(_ event: ShortcutEvent) {
        switch event {
        case .recordingStarted: beginRecording()
        case .pinned:
            if settings.audioFeedback { playWhileMuted(.pin) }
            if overlay.model.isRecording { overlay.show(.pinned) }
        case .recordingEnded: endRecording()
        case .cancelled: cancel()
        case .copyLastRequested: copyLast()
        case .roomRequested: toggleRoom()
        }
    }

    /// The room shortcut and the menu: start a room recording, or stop the
    /// meeting that is running.
    func toggleRoom() {
        let coordinator = MeetingCoordinator.shared
        if coordinator.recording != nil { coordinator.stopMeeting() } else { coordinator.recordRoom() }
    }

    /// The newest transcript with any text goes to the clipboard.
    private func copyLast() {
        guard let entry = Store.shared.history.last(where: { !$0.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return }
        Output.copyToClipboard(entry.displayText)
        Log.app.info("Copied the newest transcript by shortcut")
    }

    /// The output device is muted while recording, so a cue played then has
    /// to lift the mute, sound, and put it back.
    private func playWhileMuted(_ kind: Feedback.Kind) {
        guard !meetingRecording else { return }
        let gen = generation
        let wasMuted = OutputMute.restore()
        let wait = wasMuted ? 0.08 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { Feedback.play(kind) }
        guard wasMuted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait + Feedback.duration(kind)) { [weak self] in
            if self?.phase.isCapturing == true, self?.generation == gen { OutputMute.mute() }
        }
    }

    /// The shortcuts have already moved to recording, or to pinned.
    private func beginRecording() {
        guard phase == .recording || phase == .pinned else { return }
        guard ModelStore.isInstalled else {
            shortcuts.setPhase(.idle)
            AppDelegate.shared?.showUpgrade()
            return
        }
        MissingPermission.refreshMicrophone()
        generation += 1
        recordingStartedAt = Date()
        copyPromptTask?.cancel()
        toastTask?.cancel()
        ReadBack.shared.finishNow()
        // No setPhase here: the shortcuts are already .recording, or .pinned
        // for a menu start, and .recording would undo that pin.
        if settings.muteWhileRecording, !meetingRecording { OutputMute.mute() }
        if settings.pauseWhileRecording, !meetingRecording { MediaPause.pause() }
        do {
            try capture.start(uid: settings.connectedMicrophoneUID())
            MeetingCoordinator.shared.dictationBegan(hostTime: mach_absolute_time())
        } catch {
            Log.audio.error("Could not start capture: \(error.localizedDescription)")
            DebugLog.write("Dictation not started: the mic failed to start: \(error.localizedDescription)")
            shortcuts.setPhase(.idle)
            OutputMute.restore()
            MediaPause.resume()
            // A toast still up from before would block this one.
            if overlay.model.state != .hidden { overlay.model.closeNow = true; overlay.hide() }
            showToast(.micFailed)
            return
        }
        overlay.show(.arming)
        screenTerms = nil
        if settings.postProcessingEnabled {
            if settings.screenContextEnabled { readScreen(generation: generation) }
            let terms = screenTerms ?? [], styles = settings.writingStyles
            Task { await PostProcessor.shared.prepare(screenTerms: terms, styles: styles) }
        }
        Task { await Transcriber.shared.preload() }
    }

    /// Reads the frontmost window in the background, stores the terms for
    /// dictation `gen` and prepares the clean-up session with them. A window
    /// read within `Fixed.screenReadReuse` is not read again: its terms are
    /// stored at once, for the caller's prepare.
    private func readScreen(generation gen: Int) {
        guard let target = Frontmost.capture(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        if let last = lastScreen, last.pid == pid, last.title == target.windowTitle, ContinuousClock.now - last.at < Fixed.screenReadReuse {
            screenTerms = last.terms
            return
        }
        let customWords = settings.matchedWords
        Task { [weak self] in
            let lines = await ScreenContext.captureLines(pid: pid)
            let terms = await ScreenContext.terms(from: lines, excluding: customWords)
            guard let self else { return }
            self.lastScreen = (pid, target.windowTitle, ContinuousClock.now, terms)
            guard self.generation == gen else { return }
            self.screenTerms = terms
            let styles = self.settings.writingStyles
            await PostProcessor.shared.prepare(screenTerms: terms, styles: styles)
        }
    }

    private func cancel() {
        // The shortcuts are idle already, so whether the mic was open is
        // not known here; cancelling a stopped capture does nothing.
        generation += 1
        shortcuts.setPhase(.idle)
        tailTask?.cancel()
        tailTask = nil
        capture.cancel()
        OutputMute.restore()
        MediaPause.resume()
        dictationTask?.cancel()
        overlay.hide()
    }

    /// Keeps recording for `Fixed.recordingTail`, then stops. A cancel in
    /// the meantime throws the recording away as usual.
    private func endRecording() {
        guard phase == .ending, tailTask == nil else { return }
        let gen = generation
        tailTask = Task { [weak self] in
            try? await Task.sleep(for: Fixed.recordingTail)
            guard let self, gen == self.generation else { return }
            self.tailTask = nil
            self.stopRecording()
        }
    }

    private func stopRecording() {
        guard phase == .ending else { return }
        let gen = generation
        let pcm = capture.stop()
        let stoppedAt = mach_absolute_time()
        let duration = Double(pcm.count) / 16000
        let durationMs = Int(duration * 1000)
        let wasMuted = OutputMute.restore()
        MediaPause.resume()
        if settings.audioFeedback, !meetingRecording {
            // The device takes a moment to come back from mute; a cue played
            // in the same instant is lost.
            let wait = wasMuted ? 0.08 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { Feedback.play(.stop) }
        }

        if duration < Fixed.minimumRecordingSeconds || AudioCapture.peak(pcm) < Fixed.silencePeak {
            Log.app.info("Empty recording discarded (\(duration) s)")
            DebugLog.write("Dictation discarded: \(durationMs) ms of audio, \(duration < Fixed.minimumRecordingSeconds ? "too short" : "silent")")
            shortcuts.setPhase(.idle)
            overlay.hide()
            return
        }

        let target = Frontmost.capture()
        let entryId = UUID()
        MeetingCoordinator.shared.dictationEnded(hostTime: stoppedAt, historyId: entryId)
        let recordingFile = settings.keepRecordings && settings.historyLimit >= 0 ? RecordingArchive.save(pcm, id: entryId) : nil
        shortcuts.setPhase(.transcribing)
        overlay.show(.transcribing)

        dictationTask = Task { [weak self] in
            guard let self else { return }
            let raw: Transcriber.Transcript
            let transcribeStart = ContinuousClock.now
            do {
                raw = try await Transcriber.shared.transcribeScored(pcm)
            } catch {
                if gen == self.generation {
                    Log.transcriber.error("\(error.localizedDescription)")
                    DebugLog.write("Dictation discarded: transcription failed (\(error.localizedDescription))")
                    self.finishIdle(discarding: recordingFile)
                } else if let recordingFile {
                    // Cancelled: the phase and pill may belong to a newer dictation, so only the recording goes.
                    RecordingArchive.delete([recordingFile])
                }
                return
            }
            guard gen == self.generation else {
                if let recordingFile { RecordingArchive.delete([recordingFile]) }
                return
            }
            let transcribeMs = Pipeline.elapsedMs(since: transcribeStart)
            Log.transcriber.info("Transcribed \(durationMs) ms of audio in \(transcribeMs) ms")
            await self.deliver(raw: raw, durationMs: durationMs, transcribeMs: transcribeMs, target: target, entryId: entryId, recordingFile: recordingFile, generation: gen)
        }
    }

    /// Returns to idle as if the dictation never happened. A recording saved
    /// for it would otherwise sit in the archive with no history entry.
    private func finishIdle(discarding recordingFile: String? = nil) {
        if let recordingFile { RecordingArchive.delete([recordingFile]) }
        shortcuts.setPhase(.idle)
        overlay.hide()
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        (ContinuousClock.now - start).milliseconds
    }

    private func deliver(raw: Transcriber.Transcript, durationMs: Int, transcribeMs: Int, target: Frontmost.Target?, entryId: UUID, recordingFile: String?, generation gen: Int) async {
        if ModelText.isBlank(raw.text) {
            DebugLog.write("Dictation discarded: transcript blank after \(durationMs) ms of audio")
            finishIdle(discarding: recordingFile)
            return
        }
        let styles = settings.writingStyles
        let requested = settings.postProcessingEnabled
        let matched = CustomWordMatcher.apply(raw.matcherWords, terms: store.terms(for: settings.matchedWords), isKnownWord: { word in MainActor.assumeIsolated { EnglishWord.isKnown(word) } })
        if matched.fixes > 0 { Log.postProcess.info("Custom words replaced \(matched.fixes) run(s)") }
        var finalText = matched.text
        var postProcessed: String?
        var postProcessMs: Int?
        var modelState: String?

        if requested {
            modelState = PostProcessor.state
            shortcuts.setPhase(.cleaningUp)
            overlay.show(.cleaningUp)
            let screenTerms = self.screenTerms ?? []
            if self.screenTerms == nil, settings.screenContextEnabled { Log.screenContext.info("Screen read not finished; cleaning up without it") }
            if !screenTerms.isEmpty { Log.screenContext.info("Screen terms: \(screenTerms.joined(separator: ", "), privacy: .private)") }
            let start = ContinuousClock.now
            let cleaned = await PostProcessor.shared.clean(matched, customWords: settings.matchedWords, screenTerms: screenTerms, styles: styles)
            let ms = Pipeline.elapsedMs(since: start)
            postProcessMs = ms
            Log.postProcess.info("Post-processing took \(ms) ms (\(cleaned.applied ? "applied" : "no result, local clean-up only"))")
            guard gen == generation else {
                if let recordingFile { RecordingArchive.delete([recordingFile]) }
                return
            }
            if cleaned.applied { postProcessed = cleaned.text }
            finalText = cleaned.text
        } else {
            finalText = LocalCleanup.run(ModelText.spokenSentenceEnds(finalText))
        }
        // Fillers alone ("um", "uh") clean down to nothing; that is silence, not a dictation.
        if finalText.isEmpty {
            DebugLog.write("Dictation discarded: clean-up left nothing of \"\(DebugLog.excerpt(raw.text))\"")
            finishIdle(discarding: recordingFile)
            return
        }

        if settings.askClaude, ClaudeRun.isAvailable, MeetingCoordinator.shared.canOffer, let request = WakePhrase.request(in: finalText) {
            DebugLog.write("Dictation asked by name: offered instead of typed, \"\(DebugLog.excerpt(raw.text))\"")
            // Kept like any dictation, with nothing typed; the answer joins it.
            let asked = HistoryEntry(
                id: entryId, timestamp: Date(), transcript: raw.text, postProcessed: postProcessed, postProcessRequested: requested,
                durationMs: durationMs, transcribeMs: transcribeMs, postProcessMs: postProcessMs, appId: target?.appId, appName: target?.appName,
                windowTitle: target?.windowTitle, dictionaryFixes: matched.fixes, recordingFile: recordingFile, question: Meeting.Question(atMs: 0, text: request))
            store.append(asked, limit: settings.historyLimit)
            finishIdle()
            MeetingCoordinator.shared.offerDictated(request, dictation: entryId, text: finalText)
            return
        }
        let typed = finalText
        // A space after each paste keeps the next dictation from running into this one.
        finalText += " "
        let focusedIsTextInput = Focus.focusedElementIsTextInput()
        // Once the text is on the clipboard, Cmd+V follows its delay; a
        // cancel from here on leaves the task alone, and the dictation is kept.
        dictationTask = nil
        let paste = Sandbox.postsKeys ? await Output.paste(finalText) : nil
        if paste == nil { Output.copyToClipboard(finalText) }
        let pasted = paste?.posted ?? false

        let entry = HistoryEntry(
            id: entryId, timestamp: Date(), transcript: raw.text, postProcessed: postProcessed, postProcessRequested: requested,
            modelState: modelState, styles: WritingStyle.allCases.filter(styles.contains), typed: typed,
            durationMs: durationMs, transcribeMs: transcribeMs, postProcessMs: postProcessMs, appId: target?.appId, appName: target?.appName, windowTitle: target?.windowTitle,
            dictionaryFixes: matched.fixes, recordingFile: recordingFile)
        store.append(entry, limit: settings.historyLimit)
        guard gen == generation else { return }

        shortcuts.setPhase(.idle)

        guard let paste else {
            DebugLog.write("Delivery to \(target?.appName ?? "unknown app"): copied for the user to paste, this build presses no keys")
            showCopied()
            return
        }
        if pasted, focusedIsTextInput == true, settings.learnFromCorrections {
            ReadBack.shared.start(pasted: finalText, historyId: entry.id, appId: target?.appId)
        }

        let appName = target?.appName ?? "unknown app"
        let focus = focusedIsTextInput.map { $0 ? "text input" : "not text input" } ?? "unknown"
        if !pasted || focusedIsTextInput == false {
            DebugLog.write("Delivery to \(appName): focus \(focus), Cmd+V \(pasted ? "posted" : "not posted") → copy prompt")
            showCopyPrompt(finalText, cantType: !pasted)
            return
        }
        // The role could not rule the paste out; whether anything reads the
        // clipboard can. A focused container (Zed's window, Finder's list)
        // looks the same either way.
        overlay.hide()
        let landed = await paste.landed(within: Fixed.pasteLandedWaitMs)
        guard gen == generation else { return }
        DebugLog.write("Delivery to \(appName): focus \(focus), Cmd+V posted, clipboard \(landed ? "read → done" : "not read within \(Fixed.pasteLandedWaitMs) ms → copy prompt")")
        if !landed { showCopyPrompt(finalText, cantType: false) }
    }

    // MARK: Copy prompt

    private var copyPromptText = ""

    private func showCopyPrompt(_ text: String, cantType: Bool) {
        copyPromptText = text
        overlay.show(.copyPrompt(cantType: cantType))
        copyPromptTask?.cancel()
        copyPromptTask = Task { [weak self] in
            try? await Task.sleep(for: Fixed.copyPromptTimeout)
            guard !Task.isCancelled, let self, case .copyPrompt = self.overlay.model.state else { return }
            self.overlay.hide()
        }
    }

    /// The store build's delivery: the transcript is on the clipboard and
    /// the pill says so. The next dictation takes it down.
    private func showCopied() {
        overlay.show(.copied)
        copyPromptTask?.cancel()
        copyPromptTask = Task { [weak self] in
            let ranOut = await ToastTiming.countDown(counting: { self?.overlay.model.isCounting(.copied) })
            guard ranOut, let self, self.overlay.model.state == .copied else { return }
            self.overlay.hide()
        }
    }

    private func copyFromPrompt() {
        Output.copyToClipboard(copyPromptText)
        overlay.model.copied = true
        copyPromptTask?.cancel()
        copyPromptTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.overlay.hide()
        }
    }

    private func dismissCopyPrompt() {
        copyPromptTask?.cancel()
        overlay.hide()
    }

    func copyLastTranscript() {
        if let e = store.newest { Output.copyToClipboard(e.displayText) }
    }

    // MARK: Learned-words toast

    func showLearnedToast(batchId: UUID, words: [String]) {
        guard !words.isEmpty else { return }
        showToast(.learned(batchId: batchId, words: words))
    }

    /// Shows a pill that hides itself after `ToastTiming.timeout`, not
    /// counting time the pointer rests on it. Only while nothing else is on
    /// screen: a toast must not cover a dictation.
    /// - Returns: false when the overlay was busy and nothing was shown.
    @discardableResult
    func showToast(_ state: OverlayModel.State) -> Bool {
        guard phase == .idle, overlay.model.state == .hidden else { return false }
        overlay.show(state)
        toastTask?.cancel()
        // A standing toast, such as a ready update, stays up until one of
        // its buttons answers it.
        guard !state.isStanding else { return true }
        toastTask = Task { [weak self] in
            let ranOut = await ToastTiming.countDown(counting: { self?.overlay.model.isCounting(state) })
            guard ranOut, let self, self.overlay.model.state == state else { return }
            self.overlay.hide()
        }
        return true
    }

    private func keepLearned() {
        toastTask?.cancel()
        if case .updateReady(let version) = overlay.model.state { Updates.shared.putOff(version) }
        overlay.hide()
    }

    private func undoLearned() {
        // The batch named by the toast on screen: a later batch's toast may have been refused.
        guard case .learned(let shownBatch, _) = overlay.model.state else { overlay.hide(); return }
        toastTask?.cancel()
        LearningCoordinator.shared.undo(batchId: shownBatch)
        overlay.show(.undone)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: ToastTiming.undoneLinger)
            guard !Task.isCancelled else { return }
            self?.overlay.hide()
        }
    }
}
