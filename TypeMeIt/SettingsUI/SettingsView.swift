import SwiftUI

enum SettingsTab: String, CaseIterable {
    // The order the sidebar lists them in.
    case meetings, hooks, history, dictionary, insights, settings

    /// The tabs this build shows. Insights are built on window titles, which
    /// the sandbox cannot read, so a sandboxed build has no insights page.
    static var available: [SettingsTab] {
        allCases.filter { ($0 != .insights || Sandbox.readsOtherApps) && ($0 != .meetings && $0 != .hooks || Sandbox.hasMeetings) }
    }

    var title: String { self == .history ? "dictations" : rawValue }

    var icon: String {
        switch self {
        case .insights: "akar-statistic-up"
        case .history: "akar-chat-dots"
        case .meetings: "akar-people-group"
        case .hooks: "akar-thunder"
        case .dictionary: "akar-text-align-left"
        case .settings: "akar-gear"
        }
    }
}

/// The window: the sidebar, and the chosen page under its title. A page's
/// title carries its count and state, and a link to its settings.
struct SettingsView: View {
    @State private var tab = SettingsTab.available[0]
    /// The settings page's open groups, kept while other pages are shown.
    @State private var openSections: Set<SettingsSection> = []
    /// The group a page's link asked for, for the settings page to scroll to.
    @State private var reveal: SettingsSection?
    /// Pages built once and kept, hidden while another shows: history, built
    /// just after the window opens, and insights once visited. Rebuilding
    /// them on every visit was what made going back to them slow.
    @State private var kept: Set<SettingsTab> = []
    @State private var appState = AppState.shared
    @State private var settings = Settings.shared
    @State private var store = Store.shared
    @State private var meetings = MeetingStore.shared
    @State private var coordinator = MeetingCoordinator.shared
    /// `.key` while this window is in front.
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var scheme

    /// How far under the title bar the sidebar's mark sits, clear of the
    /// window's buttons.
    private static let markDrop: CGFloat = 27

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                header
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(DesignTokens.Colors.paper)
        }
        .tint(DesignTokens.Colors.ink)
        #if DEBUG
        .overlay(alignment: .bottom) {
            // Left out of -snapshot's pictures, which are the website's shots.
            if UserDefaults.standard.string(forKey: "snapshot") == nil { DebugDataBar() }
        }
        #endif
        .frame(minWidth: 900, minHeight: 640)
        .background(ScreenFill())
        .onAppear { takeRequestedTab(); Updates.shared.checkNow(); appState.visibleTab = tab }
        .onDisappear { appState.visibleTab = nil }
        .onChange(of: appState.settingsTab) { _, _ in takeRequestedTab() }
        .onChange(of: tab) { old, now in
            appState.visibleTab = now
            // Kept from the first time it is left, the window may open on it.
            if old == .insights { kept.insert(.insights) }
            // A kept page never disappears, so its audio is stopped here.
            if old == .history { RecordingPlayer.shared.stop() }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            kept.insert(.history)
        }
        .onChange(of: activeState) { _, state in if state == .key { Updates.shared.checkNow() } }
    }

    private var sidebar: some View {
        // Ticks only while a meeting records, for the clock in the cloud's tooltip.
        TimelineView(.animation(minimumInterval: 1, paused: coordinator.recording == nil)) { context in
            SquareSidebar(
                items: SettingsTab.available.map { SquareSidebar.Item(page: $0, title: $0.title, icon: $0.icon) },
                selection: Binding(get: { tab }, set: { picked in
                    tab = picked
                    AppState.shared.sidebarClicks[picked, default: 0] += 1
                }),
                recording: recordingLabel(at: context.date),
                level: coordinator.levels.mic,
                tint: cloudTint,
                record: { coordinator.recordRoom() },
                stop: { coordinator.stopMeeting() },
                showsFoot: Sandbox.hasMeetings
            )
        }
        .safeAreaPadding(.top, SettingsView.markDrop)
    }

    /// History and meetings draw their own, which a dictation's or a
    /// meeting's page replaces.
    @ViewBuilder private var header: some View {
        switch tab {
        case .history, .meetings, .hooks:
            EmptyView()
        case .dictionary:
            SquarePageHeader(title: tab.title, count: counted(settings.customWords.count, "word"), status: learnedStatus)
        case .insights, .settings:
            SquarePageHeader(title: tab.title)
        }
    }

    @ViewBuilder private var page: some View {
        ZStack {
            keptPage(.history) { HistoryTab(showSettings: { open(.onThisMac) }) }
            keptPage(.insights) { InsightsTab() }
            switch tab {
            case .history, .insights: EmptyView()
            case .meetings: MeetingsTab(showSettings: { open(.meetings) })
            case .hooks: HooksPage()
            case .dictionary: DictionaryTab()
            case .settings: OnePageSettings(open: $openSections, reveal: $reveal)
            }
        }
    }

    /// A kept page: there while it shows, and once built, hidden and out of
    /// reach while another page shows.
    @ViewBuilder private func keptPage(_ page: SettingsTab, @ViewBuilder _ content: () -> some View) -> some View {
        if kept.contains(page) || tab == page {
            let shown = tab == page
            content()
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .disabled(!shown)
                .accessibilityHidden(!shown)
        }
    }

    /// Where the meeting is and how long it has run, as "slack · 12:04".
    private func recordingLabel(at now: Date) -> String? {
        guard let live = coordinator.recording else { return nil }
        let place = live.kind == .room ? "room" : meetings.meeting(live.id)?.app?.name.lowercased() ?? "call"
        let elapsed = Duration.seconds(max(0, now.timeIntervalSince(live.started)))
        let hour = Duration.seconds(60 * 60)
        return "\(place) · \(elapsed.formatted(.time(pattern: elapsed < hour ? .minuteSecond : .hourMinuteSecond)))"
    }

    /// The recording cloud in the colour the user chose, as the palette
    /// draws it.
    private var cloudTint: Color {
        SquareCloudPalette.tint(settings.cloudChoice, scheme: scheme)
    }

    private var learnedStatus: String? {
        let learned = settings.customWords.filter { store.learnedRecord(for: $0) != nil }.count
        return learned > 0 ? "\(learned) learned from corrections" : nil
    }

    /// Shows the settings page with the group open and in view.
    private func open(_ group: SettingsSection) {
        openSections.insert(group)
        reveal = group
        tab = .settings
    }

    private func takeRequestedTab() {
        guard let requested = appState.settingsTab else { return }
        if requested == .settings, let section = appState.revealSection {
            open(section)
            appState.revealSection = nil
        } else {
            tab = requested
        }
        appState.settingsTab = nil
    }
}

/// Grows the window to fill its screen, clear of the menu bar and Dock,
/// each time it opens; a window already open keeps the size it was given.
private struct ScreenFill: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Filler() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Filler: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // SwiftUI sizes and places the window after its content joins
            // it, so the fill waits a turn to come after that.
            Task { @MainActor in
                guard let screen = window.screen ?? NSScreen.main else { return }
                window.setFrame(screen.visibleFrame, display: true, animate: true)
            }
        }
    }
}
