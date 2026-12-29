import AVFoundation
import AppKit
import FoundationModels
import SwiftUI

struct OnboardingView: View {
    var finished: () -> Void
    var startRunning: () -> Void

    enum Step: Int, CaseIterable { case model, microphone, accessibility, cleanup, globeKey, tryIt }

    /// The steps this build shows: the 🌐 key matters only where Fn is the
    /// dictation key, and Accessibility only where the app presses keys.
    static let steps = Step.allCases.filter { ($0 != .globeKey || Sandbox.watchesFn) && ($0 != .accessibility || Sandbox.postsKeys) }

    /// Opens on the first step that is not yet satisfied, so a permission
    /// lost since the last launch (a reinstall, a signature change, a TCC
    /// reset) lands straight on its page.
    @State private var step: Step = OnboardingView.firstUnsatisfiedStep()
    @State private var modelStore = ModelStore.shared
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    private var micGranted: Bool { micStatus == .authorized }
    @State private var axGranted = Sandbox.postsKeys && ControlGrant.coversEveryApp()
    @State private var fnOK = SecureInput.fnKeyDoesNothing
    /// The one-click fix did not take, so the button opens Keyboard settings.
    @State private var fnNeedsSettings = false
    @State private var availability = PostProcessor.availability
    @State private var dictated = false
    /// Steps whose grant or continue press did not bring up the macOS
    /// prompt. macOS shows it once per app, so these steps offer System
    /// Settings instead.
    @State private var needsSettings: Set<Step> = []
    @State private var scratch = ""
    @FocusState private var scratchFocused: Bool
    @State private var store = Store.shared
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("step \(position + 1) of \(Self.steps.count)")
                    .font(DesignTokens.Fonts.micro.monospaced())
                    .foregroundStyle(DesignTokens.Colors.ink3)
                    .smokeClear()
                Text(title)
                    .font(DesignTokens.Fonts.display3)
                    .tracking(DesignTokens.Tracking.display3)
                    .foregroundStyle(DesignTokens.Colors.ink)
                    .smokeClear()
                Text(body_)
                    .font(DesignTokens.Fonts.body)
                    .foregroundStyle(DesignTokens.Colors.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .smokeClear()
            }
            content
                .smokeClear()
                .padding(.top, 24)
                .id(step)
                .transition(.opacity)
            // The footer's gap from the content; a tall step's image shrinks to keep it.
            Spacer(minLength: 28)
            HStack(spacing: 8) {
                StepDots(current: position, count: Self.steps.count)
                    .smokeClear()
                Spacer()
                if step == .tryIt, !dictated {
                    Button("skip") { finished() }
                        .buttonStyle(SquareButtonStyle(kind: .quiet))
                        .smokeClear()
                }
                Button(step == .tryIt ? "finish" : "continue") { continuePressed() }
                    .buttonStyle(SquareButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue && !(Sandbox.isStoreBuild && step == .microphone))
                    .smokeClear()
            }
        }
        .padding(28)
        .frame(width: 520, height: 560)
        .smokeBehind()
        .background(DesignTokens.Colors.paper)
        .tint(DesignTokens.Colors.ink)
        .animation(.easeOut(duration: DesignTokens.Duration.n2), value: step)
        .onReceive(poll) { _ in refresh() }
        .onChange(of: canContinue) { _, ok in if ok { advanceWhenSettled() } }
    }

    /// The clicks macOS 27.3 asks for in System Settings, in its own button names.
    private static let overrideSteps = [
        "press + and choose type me it",
        "press override system protections, not choose apps",
        "ok all five warnings, then allow",
    ]

    private var title: String {
        switch step {
        case .model: "speech model"
        case .microphone: "microphone"
        case .accessibility: ControlGrant.name
        case .globeKey: "the \(Shortcuts.fnKeyName) key"
        case .cleanup: "clean-up"
        case .tryIt: "try it"
        }
    }

    private var body_: String {
        switch step {
        case .model:
            Sandbox.postsKeys
                ? "hold \(Shortcuts.holdKeyName), speak, let go. a speech model on this mac transcribes your words, apple intelligence tidies them up, and the app types them where your cursor is. nothing leaves your computer."
                : "hold \(Shortcuts.holdKeyName), speak, let go. a speech model on this mac transcribes your words, apple intelligence tidies them up, and the app copies them for you to paste. nothing leaves your computer."
        case .microphone:
            Sandbox.isStoreBuild ? "type me it listens only while you dictate. the audio stays on this mac." : "type me it needs the microphone."
        case .accessibility: "lets type me it see the \(Shortcuts.fnKeyName) key from any app, type where your cursor is, and learn when you correct a word."
        case .globeKey: "system settings › keyboard › press \(Shortcuts.fnKeyName) key to → do nothing."
        case .cleanup: "apple intelligence tidies your words on this mac."
        case .tryIt: "hold \(Shortcuts.holdKeyName) and say something. let go when you are done."
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .model:
            ModelDownloadRows()
        case .microphone where Sandbox.isStoreBuild:
            storePermission("microphone", granted: micGranted, refused: micStatus == .denied, settings: SecureInput.microphoneSettingsURL)
        case .microphone:
            permission("microphone", granted: micGranted, grant: {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .denied { return false }
                AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in refresh() } }
                return true
            }, missing: { AVCaptureDevice.authorizationStatus(for: .audio) != .authorized }, settings: SecureInput.microphoneSettingsURL)
        case .accessibility:
            permission(ControlGrant.name, granted: axGranted, grant: {
                axGranted = ControlGrant.coversEveryApp(prompt: true)
                return true
            }, missing: { !ControlGrant.coversEveryApp() }, settings: SecureInput.accessibilitySettingsURL)
            if #available(macOS 27.3, *), !axGranted {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(Self.overrideSteps.enumerated()), id: \.offset) { index, instruction in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)")
                                .font(DesignTokens.Fonts.micro.monospaced())
                                .foregroundStyle(DesignTokens.Colors.ink3)
                            Text(instruction)
                                .font(DesignTokens.Fonts.body)
                                .foregroundStyle(DesignTokens.Colors.ink2)
                        }
                    }
                }
            }
        case .globeKey:
            SquareRows {
                SquareSettingsRow(label: "press \(Shortcuts.fnKeyName) key to", help: fnNeedsSettings && !fnOK ? "keyboard settings · the row below" : nil) {
                    if fnOK {
                        SquareStatus("do nothing", done: true)
                    } else if fnNeedsSettings {
                        Button("keyboard settings") { NSWorkspace.shared.open(SecureInput.keyboardSettingsURL) }
                            .buttonStyle(SquareButtonStyle(kind: .primary))
                    } else {
                        Button("set to do nothing") {
                            fnOK = SecureInput.setFnKeyToDoNothing()
                            if !fnOK { fnNeedsSettings = true; NSWorkspace.shared.open(SecureInput.keyboardSettingsURL) }
                        }
                        .buttonStyle(SquareButtonStyle(kind: .primary))
                    }
                }
            }
            FnKeyAnimation()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(DesignTokens.Colors.ruleControl, lineWidth: 0.5))
                .padding(.top, 12)
        case .cleanup:
            SquareRows {
                switch availability {
                case .available:
                    SquareSettingsRow(label: "apple intelligence") { SquareStatus("on", done: true) }
                case .unavailable(.appleIntelligenceNotEnabled):
                    SquareSettingsRow(label: "apple intelligence", help: "turn it on in system settings · this page moves on once it is on") {
                        Button("system settings") { NSWorkspace.shared.open(SecureInput.appleIntelligenceSettingsURL) }.buttonStyle(SquareButtonStyle(kind: .primary))
                    }
                case .unavailable(.modelNotReady):
                    SquareSettingsRow(label: "apple intelligence", help: "the download is in system settings. skip and it turns on by itself once done.") {
                        SquareStatus("downloading…")
                    }
                case .unavailable(.deviceNotEligible):
                    SquareSettingsRow(label: "apple intelligence") { SquareStatus("not available on this mac") }
                case .unavailable:
                    SquareSettingsRow(label: "apple intelligence") { SquareStatus("not available right now") }
                }
            }
        case .tryIt:
            VStack(alignment: .leading, spacing: 12) {
                if dictated, let last = store.newest {
                    SquareStatus("typed!", done: true)
                    Text(last.displayText)
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.Colors.ink)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Rectangle().fill(DesignTokens.Colors.inkA04))
                } else {
                    SquareStatus("waiting for a dictation…")
                    TextField("dictate into this field", text: $scratch)
                        .textFieldStyle(.plain)
                        .focused($scratchFocused)
                        .onAppear { scratchFocused = true }
                        .font(DesignTokens.Fonts.ui)
                        .padding(.horizontal, 10)
                        .frame(height: SquareButtonStyle.height)
                        .overlay(Rectangle().strokeBorder(scratchFocused ? DesignTokens.Colors.ink : DesignTokens.Colors.ruleControl, lineWidth: DesignTokens.hairline))
                }
            }
        }
    }

    private func permission(_ label: String, granted: Bool, grant: @escaping () -> Bool, missing: @escaping () -> Bool, settings: URL) -> some View {
        SquareRows {
            permissionRow(label, granted: granted, grant: grant, missing: missing, settings: settings)
        }
    }

    /// One button. "grant" asks macOS for the permission; `grant` returns
    /// false when it already knows the prompt cannot appear. macOS shows the
    /// prompt once per app, so if a moment later the permission is still
    /// `missing` and this app is still active, meaning no dialog took the
    /// focus, the prompt was used up on an earlier launch: the button becomes
    /// "system settings" and opens the pane straight away.
    private func permissionRow(_ label: String, granted: Bool, grant: @escaping () -> Bool, missing: @escaping () -> Bool, settings: URL) -> some View {
        let current = step
        let viaSettings = needsSettings.contains(current)
        return SquareSettingsRow(label: label, help: viaSettings && !granted ? "macos did not ask, so turn it on in system settings" : nil) {
            if granted {
                SquareStatus("granted", done: true)
            } else if viaSettings {
                Button("system settings") { NSWorkspace.shared.open(settings) }.buttonStyle(SquareButtonStyle(kind: .primary))
            } else {
                Button("grant") {
                    if !grant() { needsSettings.insert(current); NSWorkspace.shared.open(settings); return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        refresh()
                        if step == current, missing(), NSApp.isActive {
                            needsSettings.insert(current)
                            NSWorkspace.shared.open(settings)
                        }
                    }
                }.buttonStyle(SquareButtonStyle(kind: .primary))
            }
        }
    }

    /// The store build's permission row: state only. Asking is the continue
    /// button's job, since App Review wants the press that brings up a
    /// permission prompt to read "continue" (guideline 5.1.1(iv)). Once
    /// macOS has been answered, or will not ask again, the row offers
    /// System Settings.
    private func storePermission(_ label: String, granted: Bool, refused: Bool, settings: URL) -> some View {
        let unasked = needsSettings.contains(step)
        let subtitle: String? = granted ? nil : refused ? "off. turn it on in system settings." : unasked ? "macos did not ask, so turn it on in system settings" : nil
        return SquareRows {
            SquareSettingsRow(label: label, caption: subtitle) {
                if granted {
                    SquareStatus("granted", done: true)
                } else if refused || unasked {
                    Button("system settings") { NSWorkspace.shared.open(settings) }.buttonStyle(SquareButtonStyle(kind: .primary))
                }
            }
        }
    }

    /// In the store build, on a permission step not yet granted, the first
    /// press asks macOS. A refusal moves on, and a later press moves on
    /// whatever the answer: App Review wants the refusal respected.
    private func continuePressed() {
        guard Sandbox.isStoreBuild else { advance(); return }
        switch step {
        case .microphone where micStatus == .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    refresh()
                    // A grant moves on through `advanceWhenSettled`, after the check shows.
                    if !ok, step == .microphone { advance() }
                }
            }
        default:
            advance()
        }
    }

    private var canContinue: Bool {
        switch step {
        case .model: modelStore.state == .installed
        case .microphone: micGranted
        case .accessibility: axGranted
        case .globeKey: fnOK
        case .cleanup: if case .available = availability { true } else { false }
        case .tryIt: dictated
        }
    }

    private func advance() {
        if step == .tryIt { finished(); return }
        let next = Self.steps.first { $0.rawValue > step.rawValue } ?? .tryIt
        if next == .tryIt { startRunning() }
        move(to: next)
    }

    private var position: Int { Self.steps.firstIndex(of: step) ?? 0 }

    private func move(to next: Step) {
        step = next
    }

    /// A step whose requirement was just met moves on by itself, after a beat
    /// long enough to read the check. The try-it step waits for the button,
    /// and an arrival on an already-satisfied step does not fire here.
    private func advanceWhenSettled() {
        let current = step
        guard current != .tryIt else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DesignTokens.Duration.n4))
            if step == current, canContinue { advance() }
        }
    }

    /// Every permission the app cannot run without.
    static var permissionsGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && (!Sandbox.postsKeys || ControlGrant.coversEveryApp())
    }

    private static func firstUnsatisfiedStep() -> Step {
        // `-onboardingStep globeKey` opens on that step, for looking at one
        // whose requirement this Mac already meets.
        if let name = UserDefaults.standard.string(forKey: "onboardingStep"),
           let step = Step.allCases.first(where: { "\($0)" == name }) { return step }
        guard Settings.shared.onboardingComplete, ModelStore.isInstalled else { return .model }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { return .microphone }
        if Sandbox.postsKeys, !ControlGrant.coversEveryApp() { return .accessibility }
        if Sandbox.watchesFn, !SecureInput.fnKeyDoesNothing { return .globeKey }
        return .model
    }

    private func refresh() {
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        axGranted = Sandbox.postsKeys && ControlGrant.coversEveryApp()
        fnOK = SecureInput.fnKeyDoesNothing
        availability = PostProcessor.availability
        if step == .tryIt, let last = store.newest, Date().timeIntervalSince(last.timestamp) < 120 { dictated = true }
    }
}

/// One square per step: ink for the steps reached, ink-a08 for the rest.
/// A square per step, inked up to the current one. Moving on dithers the
/// next square in over the square parts' steps; going back dithers it out.
private struct StepDots: View {
    var current: Int
    var count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each square's ink, 0...16, while one changes; nil once they have landed.
    @State private var moving: [Int]?
    @State private var run: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                SquareDither(level: level(i), color: DesignTokens.Colors.ink)
                    .background(DesignTokens.Colors.inkA08)
                    .frame(width: 8, height: 8)
            }
        }
        .onChange(of: current) { was, now in step(from: was, to: now) }
        .onDisappear { run?.cancel() }
    }

    private func level(_ i: Int) -> Int {
        if let moving, moving.indices.contains(i) { return moving[i] }
        return i <= current ? 16 : 0
    }

    private func step(from was: Int, to now: Int) {
        run?.cancel()
        run = nil
        guard !reduceMotion else {
            moving = nil
            return
        }
        let start = moving ?? (0..<count).map { $0 <= was ? 16 : 0 }
        let end = (0..<count).map { $0 <= now ? 16 : 0 }
        run = Task {
            var step = 0
            guard await SquarePixel.run({
                step += 1
                moving = zip(start, end).map { SquarePixel.level(from: $0, to: $1, step: step) }
                return step < SquarePixel.steps
            }) else { return }
            moving = nil
            run = nil
        }
    }
}
