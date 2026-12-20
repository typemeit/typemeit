import AppKit
import ApplicationServices
import Foundation

/// One element of a meeting window, flattened: what the rules in
/// `RosterRules` look at. Built from the accessibility tree, which for
/// Chromium and Electron mirrors the page's roles, labels and text.
struct AXNode: Equatable, Sendable {
    var depth: Int
    var role: String
    var subrole: String?
    var title: String?
    var description: String?
    var value: String?
    var domIdentifier: String?
    var domClasses: [String] = []
    var selected = false

    /// Every text the element carries, in the order a reader would say it.
    var texts: [String] { [title, description, value].compactMap { $0 }.filter { !$0.isEmpty } }
}

/// Reads the meeting's own window while it records (docs/meetings.md 8.6,
/// 9.2): who is in the call and who it shows speaking, by `RosterRules`, and
/// which call it is, the Meet code from the tab's address or the huddle's
/// channel from a Slack window's title, so a rejoin of the same call is
/// joined and another call is not. The whole window is walked every
/// `Fixed.meetingRosterWalkSeconds`; between walks only the participant
/// tiles it found are read again, every `Fixed.meetingSpeakingPollMs`,
/// which is a few dozen elements rather than the page. No new permission:
/// the app already has Accessibility.
final class Roster: @unchecked Sendable {
    enum Target: String, Sendable {
        case meet, slackHuddle

        /// The Chromium browsers Meet is read from.
        static let meetBrowsers: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"]
        static let slack = "com.tinyspeck.slackmacgap"

        /// The meeting app's target, or nil when names cannot be read from it.
        static func of(_ owner: ProcessOwner.Owner) -> Target? {
            if owner.bundleID == slack { return .slackHuddle }
            return meetBrowsers.contains(owner.bundleID) ? .meet : nil
        }

        var bundleIDs: Set<String> { self == .meet ? Target.meetBrowsers : [Target.slack] }

        /// Electron honours `AXManualAccessibility`; Chromium, `AXEnhancedUserInterface`.
        var activation: String { self == .slackHuddle ? "AXManualAccessibility" : "AXEnhancedUserInterface" }
    }

    let target: Target
    private let pid: pid_t
    /// The Meet call picked from several open at once; nil reads every Meet
    /// tab shown. Nil when only one was open, so a next call joined in the
    /// same tab is still read and ends this meeting (`RosterAccumulator.add`).
    private let call: RosterRules.Meet.Call?
    private let now: @Sendable () -> Int?
    private let queue = DispatchQueue(label: "it.typeme.typemeit.meeting-roster", qos: .utility)
    private let lock = NSLock()
    private var accumulator = RosterAccumulator(minimumSpanMs: Fixed.meetingSpeakingPollMs, holdMs: Fixed.meetingSpeakingHoldMs)
    private var timer: DispatchSourceTimer?
    private var lastMs = 0
    private var readings = 0
    /// The tiles the last walk found, when it ran and the call and name it read;
    /// touched only on `queue`.
    private var tiles: [AXUIElement] = []
    private var walked: ContinuousClock.Instant?
    private var walkedCall: String?
    private var walkedName: String?
    private var showingOtherCall = false
    private var showingRecordedCall = false
    private var loggedUnreadCode = false

    /// The last reading was of a call other than this meeting's, or showed
    /// one in place of the picked call.
    var showsOtherCall: Bool {
        lock.lock()
        defer { lock.unlock() }
        return showingOtherCall
    }

    /// The last reading showed this meeting's call: the Meet code or huddle
    /// channel it was locked to, read again. False when either went unread.
    var showsRecordedCall: Bool {
        lock.lock()
        defer { lock.unlock() }
        return showingRecordedCall
    }

    /// `now` gives meeting time in ms, nil until the recording's clock starts.
    init?(owner: ProcessOwner.Owner, call: RosterRules.Meet.Call? = nil, now: @escaping @Sendable () -> Int?) {
        guard let target = Target.of(owner), let pid = Roster.pid(of: owner) else { return nil }
        self.target = target
        self.pid = pid
        self.call = call
        self.now = now
    }

    private static func pid(of owner: ProcessOwner.Owner) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: owner.bundleID).first { $0.activationPolicy == .regular }?.processIdentifier
    }

    /// The Meet calls open in the owner's windows, for the prompt to ask
    /// which one to record. Empty for an app that is not a Meet browser.
    static func meetCalls(owner: ProcessOwner.Owner) -> [RosterRules.Meet.Call] {
        guard Target.of(owner) == .meet, let pid = pid(of: owner) else { return [] }
        let windows = children(AXUIElementCreateApplication(pid), kAXWindowsAttribute).map { window in
            RosterRules.Meet.Window(
                areas: webAreas(under: window).compactMap { area in
                    guard let address = url(of: area), address.host == "meet.google.com" else { return nil }
                    return (address.absoluteString, string(area, kAXTitleAttribute))
                },
                // A tab button's value is 1 for the window's selected tab.
                tabs: tabButtons(under: window).compactMap { tab in
                    string(tab, kAXTitleAttribute).map { ($0, number(tab, kAXValueAttribute) == 1) }
                })
        }
        return RosterRules.Meet.calls(in: windows)
    }

    func start() {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(root, target.activation as CFString, kCFBooleanTrue)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .milliseconds(Fixed.meetingSpeakingPollMs))
        timer.setEventHandler { @Sendable [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
        DebugLog.write("Meeting names: reading the \(target.rawValue) window")
    }

    private func poll() {
        guard let ms = now() else { return }
        var reading: RosterReading
        var movedToOtherCall = false
        if let walked, ContinuousClock.now - walked < .seconds(Fixed.meetingRosterWalkSeconds), !tiles.isEmpty {
            var nodes: [AXNode] = [], elements: [AXUIElement] = []
            for tile in tiles { Roster.walk(tile, depth: 0, maxDepth: Roster.tileDepthLimit, into: &nodes, elements: &elements) }
            reading = RosterRules.read(nodes, target: target)
            reading.call = walkedCall
            reading.name = walkedName
            // Tiles that no longer answer have left the page, as when the
            // call ends: the next poll walks it again.
            if nodes.isEmpty { tiles = [] }
        } else {
            let window = Roster.meetingNodes(pid: pid, target: target, call: call)
            var whole = RosterRules.read(window.nodes, target: target)
            whole.call = target == .meet ? window.meetCode : whole.channel
            if target == .meet {
                let titles = window.nodes.lazy.filter { $0.role == "AXWebArea" }.compactMap(\.title)
                whole.name = titles.compactMap(RosterRules.Meet.name(inTitle:)).first
                whole.call = whole.call ?? titles.compactMap(RosterRules.Meet.code(inTitle:)).first
                if whole.call == nil, !whole.roster.isEmpty, !loggedUnreadCode {
                    loggedUnreadCode = true
                    DebugLog.write("Meeting names: no Meet code in the call's address \(window.meetPath ?? "not read") or title")
                }
            }
            tiles = RosterRules.tileRoots(window.nodes, target: target).map { window.elements[$0] }
            // A call picked from several: its page showing nobody (left,
            // closed or behind another tab) while another call's page is on
            // screen means the user has gone to that call.
            movedToOtherCall = call != nil && tiles.isEmpty && window.otherCode != nil
            walked = ContinuousClock.now
            walkedCall = whole.call
            walkedName = whole.name
            reading = whole
        }
        lock.lock()
        showingOtherCall = !accumulator.add(reading, atMs: ms) || movedToOtherCall
        showingRecordedCall = !showingOtherCall && accumulator.showsThisCall(reading)
        lastMs = ms
        readings += 1
        lock.unlock()
    }

    /// What has been read so far, with polling left running.
    func peek() -> MeetingNames? {
        lock.lock()
        defer { lock.unlock() }
        var copy = accumulator
        return copy.finish(atMs: lastMs)
    }

    /// Stops polling, clears the activation attribute, and returns what was read.
    func finish() -> MeetingNames? {
        timer?.cancel()
        timer = nil
        queue.sync {}
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), target.activation as CFString, kCFBooleanFalse)
        lock.lock()
        defer { lock.unlock() }
        let names = accumulator.finish(atMs: lastMs)
        DebugLog.write("Meeting names: \(counted(names?.roster.count ?? 0, "name")), \(counted(names?.spans.count ?? 0, "speaking span")), call \(names?.call ?? "not read"), name \(names?.name ?? "not read") after \(counted(readings, "reading"))")
        return names
    }

    // MARK: Capture (dev builds)

    /// Every window's title, and the elements of the meeting's part of the
    /// app one per line: for Meet, each web area on meet.google.com or in a
    /// window whose title says Meet, which is where a picture-in-picture call
    /// sits; for Slack, every window.
    static func windowLines(pid: pid_t, target: Target) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        var lines: [String] = []
        for window in children(app, kAXWindowsAttribute) {
            let title = string(window, kAXTitleAttribute) ?? ""
            lines.append("window \(title)")
            var nodes: [AXNode] = [], elements: [AXUIElement] = []
            switch target {
            case .slackHuddle:
                walk(window, depth: 0, maxDepth: depthLimit, into: &nodes, elements: &elements)
            case .meet:
                for area in webAreas(under: window) {
                    let address = url(of: area)
                    guard address?.host == "meet.google.com" || title.localizedCaseInsensitiveContains("meet") else { continue }
                    lines.append("area \(address?.absoluteString ?? "no address")")
                    walk(area, depth: 0, maxDepth: depthLimit, into: &nodes, elements: &elements)
                }
            }
            lines += nodes.map(line)
        }
        return lines
    }

    private static func line(_ node: AXNode) -> String {
        let parts: [String?] = [
            node.role, node.subrole.map { "(\($0))" }, node.title.map { "title=\($0)" }, node.description.map { "desc=\($0)" },
            node.value.map { "value=\($0)" }, node.domIdentifier.map { "#\($0)" },
            node.domClasses.isEmpty ? nil : node.domClasses.map { "." + $0 }.joined(separator: " "), node.selected ? "selected" : nil,
        ]
        return String(repeating: " ", count: node.depth) + parts.compactMap { $0 }.joined(separator: " ")
    }

    // MARK: The tree

    /// The meeting's part of the app: for Meet, the web area of the tab on
    /// meet.google.com; for Slack, every window, since a huddle can sit in
    /// the main window as well as its own, walked no deeper than its tiles.
    /// Each node's element beside it, and the Meet code and path from the
    /// tab's address, for Meet. With `call`, only its page is walked, and
    /// `otherCode` is the code of another call's page on screen.
    static func meetingNodes(pid: pid_t, target: Target, call: RosterRules.Meet.Call? = nil) -> (nodes: [AXNode], elements: [AXUIElement], meetCode: String?, meetPath: String?, otherCode: String?) {
        let app = AXUIElementCreateApplication(pid)
        var nodes: [AXNode] = [], elements: [AXUIElement] = []
        var code: String?, path: String?, otherCode: String?
        for window in children(app, kAXWindowsAttribute) {
            switch target {
            case .slackHuddle:
                walk(window, depth: 0, maxDepth: slackDepthLimit, into: &nodes, elements: &elements)
            case .meet:
                for area in webAreas(under: window) {
                    guard let address = url(of: area), address.host == "meet.google.com" else { continue }
                    if let call, !call.isShown(address: address.absoluteString, title: string(area, kAXTitleAttribute)) {
                        otherCode = otherCode ?? RosterRules.Meet.code(in: address.absoluteString)
                        continue
                    }
                    code = code ?? RosterRules.Meet.code(in: address.absoluteString)
                    path = path ?? address.path
                    walk(area, depth: 0, maxDepth: depthLimit, into: &nodes, elements: &elements)
                }
            }
        }
        return (nodes, elements, code, path, otherCode)
    }

    /// A walk of the meeting window stops after this many elements or this
    /// many levels down, so a huge page cannot stall the poll. Not measured.
    private static let nodeLimit = 20_000
    private static let depthLimit = 80
    /// Pipit (MIT) reads huddle tiles from 24 levels down; the rest of the
    /// main window is deeper and not wanted.
    private static let slackDepthLimit = 32
    /// A tile's name and speaking marker: six levels down on the 25
    /// September Meet capture, one for a Slack tile.
    private static let tileDepthLimit = 12

    /// Read in one round trip per element: a Meet page is a few thousand
    /// elements, and one call per attribute would take longer than a poll.
    private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                     kAXValueAttribute, "AXDOMIdentifier", "AXDOMClassList", kAXSelectedAttribute, kAXChildrenAttribute]

    private static func walk(_ element: AXUIElement, depth: Int, maxDepth: Int, into nodes: inout [AXNode], elements: inout [AXUIElement]) {
        guard depth < maxDepth, nodes.count < nodeLimit else { return }
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let v = values as? [AnyObject], v.count == attributes.count else { return }
        func text(_ i: Int) -> String? { (v[i] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var node = AXNode(depth: depth, role: text(0) ?? "")
        node.subrole = text(1)
        node.title = text(2)
        node.description = text(3)
        node.value = text(4)
        node.domIdentifier = text(5)
        node.domClasses = v[6] as? [String] ?? []
        node.selected = (v[7] as? Bool) ?? false
        nodes.append(node)
        elements.append(element)
        for child in v[8] as? [AXUIElement] ?? [] { walk(child, depth: depth + 1, maxDepth: maxDepth, into: &nodes, elements: &elements) }
    }

    private static func webAreas(under element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        guard depth < depthLimit else { return [] }
        if string(element, kAXRoleAttribute) == "AXWebArea" { return [element] }
        return children(element, kAXChildrenAttribute).flatMap { webAreas(under: $0, depth: depth + 1) }
    }

    /// The browser's tabs in a window's tab strip, which sits above the
    /// web area: 9 levels down in Chrome on 18 November 2026.
    private static func tabButtons(under element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        guard depth < tabStripDepthLimit else { return [] }
        let role = string(element, kAXRoleAttribute)
        if role == "AXWebArea" { return [] }
        if role == kAXRadioButtonRole, string(element, kAXSubroleAttribute) == "AXTabButton" { return [element] }
        return children(element, kAXChildrenAttribute).flatMap { tabButtons(under: $0, depth: depth + 1) }
    }

    private static let tabStripDepthLimit = 16

    private static func url(of element: AXUIElement) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success else { return nil }
        return value as? URL ?? (value as? String).flatMap(URL.init(string:))
    }

    private static func children(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func number(_ element: AXUIElement, _ attribute: String) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.intValue
    }
}
